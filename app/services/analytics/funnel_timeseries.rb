module Analytics
  # A funnel over time: for each bucket, how many visitors ENTERED the funnel
  # then (reached step 1), and how many of those went on to reach each later
  # step within the funnel's window.
  #
  # A visitor belongs to the bucket of the moment they first reached step 1 in
  # the period (s0.t), not the bucket in which they converted. That is what
  # makes the rate per bucket mean something — "of the people who started on
  # Tuesday, how many finished" — and it means each visitor is counted in
  # exactly one bucket, so the per-bucket entered counts add up to
  # FunnelReport's total.
  #
  # SETTLING BUCKETS. A bucket whose entrants have not yet had the funnel's
  # whole window to finish reports a rate that will still rise. Those points
  # are flagged rather than hidden, so the chart can say so instead of drawing
  # a cliff at the right-hand edge that is only the present arriving.
  #
  # Like FunnelReport, nothing here is k-suppressed; see
  # .claude/rules/deliberate-analytics-reports.md.
  class FunnelTimeseries < ApplicationService
    Point = Struct.new(:bucket, :steps, :settling, keyword_init: true) do
      def entered = steps.first
      def completed = steps.last

      # Percent of entrants who completed, or nil when nobody entered — a gap
      # in the line, not a misleading zero.
      def conversion_rate
        entered.zero? ? nil : ((completed.to_f / entered) * 100).round(1)
      end

      # Percent of entrants who reached step `index` (0-based).
      def step_rate(index)
        entered.zero? ? nil : ((steps.fetch(index).to_f / entered) * 100).round(1)
      end
    end

    def initialize(funnel:, period:, filters: Filters.new, now: Time.current)
      @funnel = funnel
      @scope = Scope.new(site: funnel.site, period: period, filters: filters)
      @now = now
    end

    def call
      steps = @funnel.funnel_steps.includes(:conditions).to_a
      return Failure(:not_enough_steps) if steps.size < Funnel::MIN_STEPS
      return Failure(:step_without_a_match) if steps.any? { |step| step.conditions.empty? }

      indexed = Buckets.index(execute(steps), timezone)
      step_count = steps.size

      Success(
        Buckets.for(@scope.period, timezone).map do |bucket|
          row = indexed[bucket] || {}
          Point.new(
            bucket: bucket,
            steps: Array.new(step_count) { |i| row["step_#{i}"].to_i },
            settling: settling?(bucket)
          )
        end
      )
    end

    private

    def timezone = @scope.site.timezone

    def execute(steps)
      ctes, binds = FunnelChain.new(funnel: @funnel, steps: steps, scope: @scope).ctes
      joins = (1...steps.size).map { |i| "LEFT JOIN s#{i} USING (visitor_hash)" }
      counts = ["COUNT(*) AS step_0"] + (1...steps.size).map { |i| "COUNT(s#{i}.visitor_hash) AS step_#{i}" }

      @scope.select_all(<<~SQL, binds)
        WITH #{ctes}
        SELECT #{@scope.bucket_expression('s0.t')} AS bucket, #{counts.join(', ')}
        FROM s0
        #{joins.join("\n")}
        GROUP BY 1
      SQL
    end

    # The last entrant of this bucket arrives at its end, and has the funnel's
    # window from then to finish.
    def settling?(bucket)
      step, = Buckets::SERIES.fetch(@scope.period.interval)
      bucket + step + @funnel.window > @now
    end
  end
end
