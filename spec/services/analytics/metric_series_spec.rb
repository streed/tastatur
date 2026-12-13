require "rails_helper"

# The aggregates are read with materialized_only = false, so recent events
# inserted inside this example's transaction are visible through them without
# a refresh (see spec/services/analytics/site_totals_spec.rb). Every event here
# is therefore recent.
RSpec.describe Analytics::MetricSeries do
  let(:site) { create(:site, timezone: "Etc/UTC") }
  let(:everything) { Analytics::Filters.new(hostname: "example.com") } # matches every event, forces the raw path

  before do
    create_event(site, visitor: "a", session: "a1", at: 2.days.ago.beginning_of_day + 1.hour)
    create_event(site, visitor: "a", session: "a1", at: 2.days.ago.beginning_of_day + 2.hours, event_name: "Signup")
    create_event(site, visitor: "a", session: "a2", at: 2.days.ago.beginning_of_day + 9.hours)
    create_event(site, visitor: "b", session: "b1", at: 2.days.ago.beginning_of_day + 3.hours)
    create_event(site, visitor: "a", session: "a3", at: 1.day.ago.beginning_of_day + 1.hour)
  end

  def series(period, filters = Analytics::Filters.new)
    described_class.call(site: site, period: period, filters: filters).value!
  end

  def counts(points) = points.map { |p| p.to_h.except(:bucket) }

  it "counts each metric per bucket" do
    points = series(Analytics::Period.parse("7d", site: site), everything)
    two_days_ago = points.find { |p| p.bucket.to_date == 2.days.ago.to_date }

    expect(two_days_ago.to_h.except(:bucket)).to eq(visitors: 2, sessions: 3, pageviews: 3, events: 1)
    expect(points.size).to eq(7)
  end

  # §8: unique counts come from a DISTINCT per bucket, never a sum of finer
  # buckets. Visitor a is active in three different hours of one day.
  it "reads the daily aggregates and agrees with the raw scan" do
    period = Analytics::Period.parse("7d", site: site)
    scope = Analytics::Scope.new(site: site, period: period)
    expect(scope.aggregated?).to be(true)

    expect(counts(series(period))).to eq(counts(series(period, everything)))
  end

  it "reads the hourly aggregate and agrees with the raw scan" do
    period = Analytics::Period.parse("yesterday", site: site)
    expect(period.interval).to eq("hour")

    expect(counts(series(period))).to eq(counts(series(period, everything)))
  end

  it "re-buckets by week without summing unique visitors across days" do
    period = Analytics::Query::Window.new(from: 14.days.ago.utc.beginning_of_day, to: Time.current.utc.tomorrow.beginning_of_day,
                                          interval: "week", zone: ActiveSupport::TimeZone["Etc/UTC"])

    aggregated = series(period)
    expect(counts(aggregated)).to eq(counts(series(period, everything)))
    expect(aggregated.sum(&:visitors)).to be <= 4
  end
end
