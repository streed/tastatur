require "rails_helper"

# The engagement beacon (Event::ENGAGEMENT) across the reports.
#
# It is one row per spell of a page being visible, sent as the visitor hides or
# closes it, and it exists to move the end of a visit to when they actually left.
# So it has exactly two effects to hold: visit duration counts it, and nothing
# that counts custom events does. Each report is asked here, rather than in its
# own spec file, because the failure this guards against is one report being
# missed — the list is the point.
#
# Aggregates are real-time (materialized_only = false), so recent rows inserted in
# this example's transaction are visible through them; see metric_series_spec.rb.
RSpec.describe "The engagement beacon in reports" do
  let(:site) { create(:site, timezone: "Etc/UTC", k_anonymity_threshold: 0) }
  let(:base) { 2.days.ago.utc.beginning_of_day + 12.hours }

  before do
    delete_all_events
    Tastatur::TestDatabase.clear_materialized_aggregates!

    # A one-page visit, read for four minutes. Before the beacon this lasted 0s.
    create_event(site, visitor: "a", session: "a1", path: "/", is_entry: true, at: base)
    create_event(site, visitor: "a", session: "a1", path: "/", event_name: Event::ENGAGEMENT,
                       at: base + 4.minutes)

    # A two-page visit with a real custom event, left two minutes after the
    # second page.
    create_event(site, visitor: "b", session: "b1", path: "/", is_entry: true, at: base + 1.hour)
    create_event(site, visitor: "b", session: "b1", path: "/pricing", at: base + 1.hour + 1.minute)
    create_event(site, visitor: "b", session: "b1", path: "/pricing", event_name: "Signup",
                       at: base + 1.hour + 2.minutes)
    create_event(site, visitor: "b", session: "b1", path: "/pricing", event_name: Event::ENGAGEMENT,
                       at: base + 1.hour + 3.minutes)
  end

  let(:everything) { Analytics::Filters.new(hostname: "example.com") } # forces the raw path

  describe "visit duration" do
    def summary(period, filters = Analytics::Filters.new)
      Analytics::Summary.call(site: site, period: period, filters: filters).value!
    end

    let(:period) { Analytics::Period.new("7d", site: site) }

    it "runs to the moment the visitor left, from the aggregate" do
      expect(Analytics::Scope.new(site: site, period: period).aggregated?).to be(true)

      # (240s + 180s) / 2. Without the beacon: (0s + 60s) / 2.
      expect(summary(period).avg_duration).to eq(210)
    end

    it "agrees on the raw path" do
      expect(summary(period, everything).avg_duration).to eq(210)
    end

    it "leaves bounce rate alone: a one-page visit is still a bounce" do
      expect(summary(period).bounce_rate).to eq(50.0)
    end

    it "is not a pageview" do
      expect(summary(period).pageviews).to eq(3)
    end
  end

  describe "the custom events panel" do
    def panel
      report = Analytics::Dashboard.call(site: site, period: Analytics::Period.new("30d", site: site)).value!
      report.breakdowns.find { |p| p[:dimension] == "event" }
    end

    it "shows the customer's events and not the beacon" do
      expect(panel[:result].rows.map(&:value)).to contain_exactly("Signup")
    end

    it "agrees on the single-dimension path" do
      rows = Analytics::Breakdown.call(site: site, period: Analytics::Period.new("30d", site: site),
                                       dimension: "event").value!.rows
      expect(rows.map(&:value)).to contain_exactly("Signup")
    end
  end

  describe "the events series" do
    def series(period, filters = Analytics::Filters.new)
      Analytics::MetricSeries.call(site: site, period: period, filters: filters).value!
    end

    def events_in(points) = points.sum(&:events)

    it "counts only the custom event, from the daily aggregates" do
      period = Analytics::Period.parse("7d", site: site)
      expect(events_in(series(period))).to eq(1)
    end

    it "counts only the custom event, from the hourly aggregate" do
      period = Analytics::Query::Window.new(from: base.beginning_of_day, to: base.beginning_of_day + 1.day,
                                            interval: "hour", zone: ActiveSupport::TimeZone["Etc/UTC"])
      expect(Analytics::Scope.new(site: site, period: period).hourly_aggregated?).to be(true)

      expect(events_in(series(period))).to eq(1)
    end

    it "counts only the custom event, from the raw scan" do
      expect(events_in(series(Analytics::Period.parse("7d", site: site), everything))).to eq(1)
    end
  end

  it "is not counted in the sites index totals" do
    totals = Analytics::SiteTotals.call(sites: [site]).value!.for_site(site)

    expect(totals.custom_events).to eq(1)
    expect(totals.pageviews).to eq(3)
  end

  it "does not satisfy an event goal that matches it" do
    create(:goal, site: site, kind: "event", match_type: "wildcard", match_value: "*engage*")

    rows = Analytics::GoalReport.call(site: site, period: Analytics::Period.new("7d", site: site)).value!
    expect(rows.sum(&:conversions)).to eq(0)
  end

  it "does not satisfy a funnel step that matches it" do
    funnel = create(:funnel, site: site, steps: [
                      { name: "Landed", match_value: "/" },
                      { name: "Engaged", kind: "event", match_type: "wildcard", match_value: "*engage*" }
                    ])

    result = Analytics::FunnelReport.call(funnel: funnel, period: Analytics::Period.parse("30d", site: site)).value!
    expect(result.steps.map(&:visitors)).to eq([2, 0])
  end

  # Visitor b went / -> /pricing -> Signup -> left. What follows Signup is the
  # end of the visit, not a step named $engagement.
  it "is not a step in Journeys, even with events included" do
    result = Analytics::PageFlow.call(site: site, period: Analytics::Period.parse("30d", site: site),
                                      prefix: ["/pricing", Analytics::FlowStep.event("Signup")],
                                      direction: :forward, filters: Analytics::Filters.new,
                                      include_events: true).value!

    expect(result.branches.reject(&:terminal?)).to be_empty
    expect(result.branches.select(&:terminal?).sum(&:visitors)).to eq(1)
  end

  # It arrives as the visitor leaves, so counting it would show them as here for
  # five minutes after they went.
  it "does not count a visitor who has left as current" do
    delete_all_events
    create_event(site, visitor: "gone", event_name: Event::ENGAGEMENT, at: 1.minute.ago)

    expect(Analytics::Realtime.call(site: site).value!).to eq(0)
  end
end
