module Analytics
  # The chained CTEs that follow a visitor through a funnel: s0 is everyone who
  # reached step 1 in the period, and each s<n> is the subset of s<n-1> that
  # reached step n+1 at or after their previous step and inside the funnel's
  # window. Every CTE has one row per visitor_hash and a `t`, the moment that
  # step was first reached.
  #
  # Shared by Analytics::FunnelReport (which counts each CTE) and
  # Analytics::FunnelTimeseries (which groups them by the bucket of s0.t), so
  # the step semantics described on FunnelReport exist in exactly one place.
  class FunnelChain
    def initialize(funnel:, steps:, scope:)
      @funnel = funnel
      @steps = steps
      @scope = scope
    end

    # [sql, binds]: the comma-joined CTE bodies, to follow a WITH.
    def ctes
      ctes = []
      binds = []
      base_sql, base_binds = @scope.raw_conditions(table: "e")

      @steps.each_with_index do |step, index|
        match_sql, match_binds = step_predicate(step)

        if index.zero?
          # Everyone who reached step 1 within the reporting window.
          ctes << <<~SQL
            s0 AS (
              SELECT e.visitor_hash, MIN(e.occurred_at) AS t
              FROM events e
              WHERE #{base_sql}
                AND #{match_sql}
              GROUP BY e.visitor_hash
            )
          SQL
          binds.concat(base_binds).concat(match_binds)
        else
          # Only events for the same visitor, at or after the previous step,
          # and inside the funnel's completion window measured from step 1.
          ctes << <<~SQL
            s#{index} AS (
              SELECT p.visitor_hash, MIN(e.occurred_at) AS t
              FROM s#{index - 1} p
              JOIN events e
                ON e.site_id = ?
               AND e.visitor_hash = p.visitor_hash
               AND e.occurred_at >= p.t
               AND e.occurred_at <= p.t + (? * INTERVAL '1 second')
               AND #{match_sql}
              GROUP BY p.visitor_hash
            )
          SQL
          binds.concat([@scope.site.id, @funnel.window_seconds]).concat(match_binds)
        end
      end

      [ctes.join(", "), binds]
    end

    private

    # What it takes to reach one step: any one of its conditions, each of which
    # is a kind and a matcher that have to hold together.
    #
    # The kind test is not redundant with the matcher. A pageview condition
    # compares `path` and an event condition compares `event_name`, so without
    # it a custom event named "/pricing" would satisfy a step that asks for the
    # /pricing page — the same rule Analytics::GoalReport applies for the same
    # reason. Binds are collected in the order the fragments are concatenated,
    # which is the order the caller must keep.
    def step_predicate(step)
      binds = []

      parts = step.conditions.map do |condition|
        kind_sql = condition.pageview? ? "e.event_name = 'pageview'" : "e.event_name <> 'pageview'"
        match_sql, match_binds = condition.matcher.to_sql("e.#{condition.match_column}")
        binds.concat(match_binds)

        "(#{kind_sql} AND #{match_sql})"
      end

      ["(#{parts.join(' OR ')})", binds]
    end
  end
end
