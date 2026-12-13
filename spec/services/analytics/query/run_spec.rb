require "rails_helper"

RSpec.describe Analytics::Query::Run do
  # A half-hour offset, so no period lines up with the UTC-bucketed continuous
  # aggregates and every read takes the raw path (the aggregate path has its own
  # spec in metric_series_spec.rb). Events at 12:00 UTC are 17:30 the same day
  # here, so the buckets are still the calendar days the events are written on.
  let(:site) { create(:site, timezone: "Asia/Kolkata") }
  let(:period) { Analytics::Period.new("custom", site: site, from: "2026-03-02", to: "2026-03-08") }
  let(:day) { ->(n) { Time.utc(2026, 3, 1 + n, 12) } } # day.(1) is the period's first day

  def run(query, filters: Analytics::Filters.new, on: period)
    described_class.call(site: site, period: on, query: query, filters: filters)
  end

  def values(query, **)
    run(query, **).value!.lines.map(&:values)
  end

  before do
    # Day 1: two visitors from DE, one of them signs up.
    create_event(site, visitor: "a", at: day.(1), path: "/")
    create_event(site, visitor: "a", at: day.(1) + 1.minute, path: "/pricing")
    create_event(site, visitor: "a", at: day.(1) + 2.minutes, event_name: "Signup", props: { plan: "pro" })
    create_event(site, visitor: "b", at: day.(1), path: "/")
    # Day 2: one visitor from FR, three pageviews.
    3.times { |i| create_event(site, visitor: "c", at: day.(2) + i.minutes, country_code: "FR") }
    # Day 4: visitor a returns.
    create_event(site, visitor: "a", at: day.(4))
  end

  describe "Success" do
    it "draws one line per series over one bucket per day, empty days included" do
      chart = run("visitors\npageviews").value!

      expect(chart.buckets.size).to eq(7)
      expect(chart.interval).to eq("day")
      expect(chart.family).to eq(:count)
      expect(chart.lines.map(&:label)).to eq(%w[visitors pageviews])
      expect(chart.lines[0].values).to eq([2.0, 1.0, 0.0, 1.0, 0.0, 0.0, 0.0])
      expect(chart.lines[1].values).to eq([3.0, 3.0, 0.0, 1.0, 0.0, 0.0, 0.0])
    end

    it "counts sessions and custom events" do
      sessions, events = values("sessions\nevents")

      expect(sessions.first(2)).to eq([2.0, 1.0])
      expect(events.first(2)).to eq([1.0, 0.0])
    end

    it "applies a selector, properties included" do
      de, fr, pro = values("visitors{country=\"DE\"}; visitors{country=\"FR\"}; events{event=\"Signup\", props.plan=\"pro\"}")

      expect(de.first(2)).to eq([2.0, 0.0])
      expect(fr.first(2)).to eq([0.0, 1.0])
      expect(pro.first(2)).to eq([1.0, 0.0])
    end

    it "uses the label when one is given" do
      expect(run('visitors as "People"').value!.lines.first.label).to eq("People")
    end

    it "computes a rate, leaving a gap where there is nothing to divide by" do
      rate, = values('rate(visitors{event="Signup"}, visitors)')

      expect(rate.first(3)).to eq([50.0, 0.0, nil])
      expect(run('rate(visitors{event="Signup"}, visitors)').value!.family).to eq(:percent)
    end

    it "does arithmetic bucket by bucket" do
      per_visit, = values("pageviews / sessions")

      expect(per_visit.first(3)).to eq([1.5, 3.0, nil])
    end

    it "broadcasts literals" do
      doubled, = values("pageviews * 2 + 1")

      expect(doubled.first(2)).to eq([7.0, 7.0])
    end

    it "keeps a running total of an additive series" do
      total, = values("cumulative(pageviews)")

      expect(total).to eq([3.0, 6.0, 6.0, 7.0, 7.0, 7.0, 7.0])
    end

    # The first point of a rolling average is a full average: the window is
    # extended into the past rather than averaging fewer points at the start.
    it "averages over a window that reaches back before the period" do
      create_event(site, visitor: "z", at: day.(0), path: "/") # the day before the period

      rolled, = values("rolling(pageviews, 2)")

      expect(rolled.first(3)).to eq([2.0, 3.0, 1.5])
    end

    it "keeps the interval when the extended window would have changed it" do
      long = Analytics::Period.new("custom", site: site, from: "2026-01-01", to: "2026-03-31")
      chart = run("rolling(visitors, 7)", on: long).value!

      expect(chart.interval).to eq("day")
      expect(chart.buckets.size).to eq(90)
    end

    it "lays the previous period over this one" do
      create_event(site, visitor: "old", at: day.(1) - 7.days)

      previous, = values("previous(visitors)")

      expect(previous.first).to eq(1.0)
      expect(previous.size).to eq(7)
    end

    it "ANDs the widget's own filters into every metric, with the selector winning" do
      fr = Analytics::Filters.new(country: "FR")
      all_fr, de = values("visitors\nvisitors{country=\"DE\"}", filters: fr)

      expect(all_fr.first(2)).to eq([0.0, 1.0])
      expect(de.first(2)).to eq([2.0, 0.0])
    end

    it "reads each distinct filter set once" do
      expect(Analytics::MetricSeries).to receive(:call).twice.and_call_original

      run("visitors\npageviews\nsessions{country=\"DE\"}\nvisitors{country=\"DE\"}")
    end

    context "with a funnel" do
      let!(:funnel) do
        create(:funnel, site: site, name: "Pricing",
                        steps: [{ name: "Home", match_value: "/" }, { name: "Pricing", match_value: "/pricing" }])
      end

      it "charts its conversion by the day visitors entered" do
        rate, = values('funnel("Pricing")')
        entered, completed, step = values(<<~QUERY)
          funnel_entered("Pricing")
          funnel_completed("Pricing")
          funnel_step("Pricing", 2)
        QUERY

        expect(rate.first(3)).to eq([50.0, 0.0, nil])
        expect(entered.first(2)).to eq([2.0, 1.0])
        expect(completed.first(2)).to eq([1.0, 0.0])
        expect(step.first).to eq(1.0)
      end

      it "notes the points still inside the funnel's window" do
        recent = Analytics::Period.parse("7d", site: site)

        expect(run('funnel("Pricing")', on: recent).value!.notes.join).to include("still settling")
      end
    end
  end

  # An Infinity or NaN cannot be drawn: the chart helper raises on it, and one
  # such widget would take down its dashboard, public share link included.
  it "turns a value too large for a float into a gap rather than Infinity" do
    huge = values("visitors#{" * 999999999999" * 26}").first

    expect(huge.first(3)).to eq([nil, nil, 0.0])
    expect(huge).to all(satisfy { |v| v.nil? || v.finite? })
  end

  describe "Failure" do
    def error(query, **) = run(query, **).failure

    it "counts the widget's own property filters toward the limit" do
      own = Analytics::Filters.new((1..10).to_h { |i| ["props:k#{i}", "v"] })
      expect(own.applied.size).to eq(10)

      expect(error('visitors{props.extra="v"}', filters: own).message).to include("counting the widget's own filters")
    end

    it "passes syntax errors through" do
      expect(error("visitors{").message).to include("Expected")
    end

    it "names the metrics when one is unknown" do
      expect(error("people").message).to include("Unknown metric `people`").and include("visitors, sessions")
    end

    it "explains a metric used as a function" do
      expect(error("visitors(1)").message).to include("visitors is a metric")
    end

    it "refuses an unknown filter field and lists the real ones" do
      expect(error('visitors{city="Berlin"}').message).to include("`city` cannot be filtered on").and include("country")
    end

    it "refuses pageviews of a custom event, which is always zero" do
      expect(error('pageviews{event="Signup"}').message).to include("always zero")
    end

    # CLAUDE.md §8: distinct counts are never summed across buckets.
    it "refuses a running total of unique visitors" do
      expect(error("cumulative(visitors)").message).to include("cannot total").and include("pageviews or events")
    end

    it "refuses a running total of a percentage" do
      expect(error('cumulative(rate(visitors{event="Signup"}, visitors))').message).to include("means nothing")
    end

    it "keeps a percentage and a count off one axis" do
      message = error("visitors\nrate(visitors{event=\"Signup\"}, visitors)").message
      expect(message).to include("a percentage but the first series is a count")
    end

    it "refuses a bare number as a series" do
      expect(error("7").message).to include("is a number, not a series")
    end

    it "checks arity and argument kinds" do
      expect(error("rolling(visitors)").message).to include("rolling takes 2 arguments")
      expect(error("rolling(visitors, 1)").message).to include("whole number from 2 to 90")
      expect(error("rate(visitors, 100)").message).to include("needs a series here")
      expect(error("funnel(visitors)").message).to include("funnel's name in quotes")
    end

    it "refuses a funnel that does not exist on this site" do
      create(:funnel, name: "Elsewhere") # another site's

      expect(error('funnel("Elsewhere")').message).to include('no funnel named "Elsewhere"')
    end

    it "refuses a step number the funnel does not have" do
      create(:funnel, site: site, name: "Two")

      expect(error('funnel_step("Two", 3)').message).to include("has 2 steps")
    end

    it "refuses more series than a chart carries" do
      expect(error((["visitors"] * 7).join("\n")).message).to include("at most 6 series")
    end

    it "refuses a query that would need too many scans" do
      query = (1..5).map { |i| %w[a b c].map { |p| "visitors{page=\"/#{p}#{i}\"}" }.join(" + ") }.join("\n")

      expect(error(query).message).to include("more than 12 separate scans")
    end

    it "reports where the problem is" do
      expect(error("visitors\npeople").position).to eq(9)
    end
  end

  describe ".check" do
    it "succeeds with the chart's family, reading no events" do
      expect(Analytics::MetricSeries).not_to receive(:call)

      expect(described_class.check(site: site, query: "visitors").value!).to eq(:count)
    end

    it "fails with the same errors as a run" do
      expect(described_class.check(site: site, query: "cumulative(visitors)").failure.message).to include("cannot total")
    end
  end
end
