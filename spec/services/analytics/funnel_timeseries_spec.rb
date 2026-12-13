require "rails_helper"

RSpec.describe Analytics::FunnelTimeseries do
  let(:site) { create(:site, timezone: "Asia/Kolkata") }
  let(:period) { Analytics::Period.new("custom", site: site, from: "2026-03-02", to: "2026-03-04") }
  let(:day) { ->(n) { Time.utc(2026, 3, 1 + n, 6) } }
  let(:funnel) do
    create(:funnel, site: site, window_seconds: 3600,
                    steps: [{ name: "Home", match_value: "/" },
                            { name: "Pricing", match_value: "/pricing" },
                            { name: "Signed up", matches: [{ kind: "event", match_value: "Signup" }] }])
  end

  def call(**opts) = described_class.call(funnel: funnel, period: period, now: Time.utc(2026, 6, 1), **opts)

  describe "Success" do
    before do
      # Day 1: a completes, b stops at pricing, c stops at home.
      create_event(site, visitor: "a", at: day.(1), path: "/")
      create_event(site, visitor: "a", at: day.(1) + 5.minutes, path: "/pricing")
      create_event(site, visitor: "a", at: day.(1) + 9.minutes, event_name: "Signup")
      create_event(site, visitor: "b", at: day.(1), path: "/")
      create_event(site, visitor: "b", at: day.(1) + 1.minute, path: "/pricing")
      create_event(site, visitor: "c", at: day.(1), path: "/", country_code: "FR")
      # Day 3: d enters, and reaches pricing only after the one-hour window.
      create_event(site, visitor: "d", at: day.(3), path: "/")
      create_event(site, visitor: "d", at: day.(3) + 2.hours, path: "/pricing")
    end

    it "counts each step per bucket of the day visitors entered" do
      points = call.value!

      expect(points.map(&:steps)).to eq([[3, 2, 1], [0, 0, 0], [1, 0, 0]])
      expect(points.map(&:conversion_rate)).to eq([33.3, nil, 0.0])
      expect(points.first.step_rate(1)).to eq(66.7)
    end

    it "adds up to FunnelReport's totals, because each visitor is in one bucket" do
      report = Analytics::FunnelReport.call(funnel: funnel, period: period).value!
      points = call.value!

      expect(points.sum(&:entered)).to eq(report.entered)
      expect(points.sum(&:completed)).to eq(report.completed)
    end

    it "applies filters" do
      fr = call(filters: Analytics::Filters.new(country: "FR")).value!

      expect(fr.map(&:entered)).to eq([1, 0, 0])
    end

    it "marks the buckets whose entrants have not had the whole window yet" do
      points = described_class.call(funnel: funnel, period: period, now: day.(3) + 30.minutes).value!

      # Entrants of 3 March had until an hour after its end; 4 March's are
      # still inside theirs.
      expect(points.map(&:settling)).to eq([false, false, true])
    end
  end

  describe "Failure" do
    it "refuses a funnel with too few steps" do
      funnel.funnel_steps.last(2).each(&:destroy)

      expect(described_class.call(funnel: funnel.reload, period: period)).to eq(Dry::Monads::Failure(:not_enough_steps))
    end

    it "refuses a step with nothing to match" do
      FunnelStepCondition.where(funnel_step: funnel.funnel_steps.last).delete_all

      expect(described_class.call(funnel: funnel.reload, period: period)).to eq(Dry::Monads::Failure(:step_without_a_match))
    end
  end
end
