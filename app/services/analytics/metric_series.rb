module Analytics
  # The four base metrics a chart query is built from, one value per bucket,
  # for one filter set:
  #
  #   visitors   distinct visitor_hash in the bucket        (a unique count)
  #   sessions   distinct session_hash in the bucket        (a unique count)
  #   pageviews  pageview events in the bucket              (additive)
  #   events     custom (non-pageview) events in the bucket (additive)
  #
  # Analytics::Query::Run asks for one of these per distinct filter set in a
  # query, so `visitors; pageviews; events{event="Signup"}` is two scans, not
  # three.
  #
  # Unique counts are computed per bucket and NEVER summed across buckets
  # (CLAUDE.md §8). Every path below either reads a per-bucket distinct count
  # directly (events_by_hour at hourly grain, raw events) or re-buckets a
  # daily per-visitor/per-session rollup and counts DISTINCT over it
  # (visitor_days, session_days), which is exact.
  #
  # Under filters, `sessions` counts sessions with at least one matching event
  # in the bucket — the qualifying set, which is what a filtered session count
  # means. Nothing session-grain is rolled up here, so the qualify-then-roll-up
  # concern in Scope#session_qualified_conditions does not arise.
  class MetricSeries < ApplicationService
    METRICS = %i[visitors sessions pageviews events].freeze
    Point = Struct.new(:bucket, *METRICS, keyword_init: true)

    def initialize(site:, period:, filters: Filters.new)
      @scope = Scope.new(site: site, period: period, filters: filters)
    end

    def call
      indexed = Buckets.index(fetch, timezone)

      Success(
        Buckets.for(@scope.period, timezone).map do |bucket|
          row = indexed[bucket] || {}
          Point.new(bucket: bucket, **METRICS.to_h { |metric| [metric, row[metric.to_s].to_i] })
        end
      )
    end

    private

    def timezone = @scope.site.timezone

    def fetch
      if @scope.period.interval == "hour"
        @scope.hourly_aggregated? ? hourly_from_aggregate : from_raw
      elsif @scope.aggregated?
        daily_from_aggregates
      else
        from_raw
      end
    end

    # Native hourly buckets: every column is already exact for its hour.
    #
    # custom_events counts the engagement beacon too, and events_by_hour cannot
    # be redefined without losing its history, so engagements_by_hour is
    # subtracted here and in daily_from_aggregates. See
    # db/migrate/20261218120000_create_engagements_by_hour.rb.
    def hourly_from_aggregate
      where, binds = @scope.aggregate_conditions

      @scope.select_all(<<~SQL, binds * 2)
        SELECT h.bucket, h.visitors, h.sessions, h.pageviews,
               h.custom_events - COALESCE(g.engagements, 0) AS events
        FROM (SELECT * FROM events_by_hour WHERE #{where}) h
        LEFT JOIN (SELECT bucket, engagements FROM engagements_by_hour WHERE #{where}) g
          USING (bucket)
      SQL
    end

    # Coarser than an hour. Volumes sum out of events_by_hour; the unique
    # counts come from the per-day rollups, re-bucketed, with a DISTINCT over
    # the hashes so a visitor active on three days of a week is one visitor.
    def daily_from_aggregates
      where, binds = @scope.aggregate_conditions
      bucket = @scope.bucket_expression("bucket")

      @scope.select_all(<<~SQL, binds * 4)
        SELECT
          COALESCE(v.bucket, s.bucket, p.bucket) AS bucket,
          COALESCE(v.visitors, 0)                AS visitors,
          COALESCE(s.sessions, 0)                AS sessions,
          COALESCE(p.pageviews, 0)               AS pageviews,
          COALESCE(p.events, 0) - COALESCE(g.engagements, 0) AS events
        FROM (
          SELECT #{bucket} AS bucket, COUNT(DISTINCT visitor_hash) AS visitors
          FROM visitor_days WHERE #{where} GROUP BY 1
        ) v
        FULL OUTER JOIN (
          SELECT #{bucket} AS bucket, COUNT(DISTINCT session_hash) AS sessions
          FROM session_days WHERE #{where} GROUP BY 1
        ) s USING (bucket)
        FULL OUTER JOIN (
          SELECT #{bucket} AS bucket, SUM(pageviews) AS pageviews, SUM(custom_events) AS events
          FROM events_by_hour WHERE #{where} GROUP BY 1
        ) p USING (bucket)
        LEFT JOIN (
          SELECT #{bucket} AS bucket, SUM(engagements) AS engagements
          FROM engagements_by_hour WHERE #{where} GROUP BY 1
        ) g ON g.bucket = p.bucket
      SQL
    end

    # Filtered, or a timezone whose offset does not align to the aggregate
    # buckets. Exact, and bounded by the (site_id, occurred_at) index.
    def from_raw
      where, binds = @scope.raw_conditions
      bucket = @scope.bucket_expression

      @scope.select_all(<<~SQL, binds)
        SELECT
          #{bucket}                                        AS bucket,
          COUNT(DISTINCT visitor_hash)                     AS visitors,
          COUNT(DISTINCT session_hash)                     AS sessions,
          COUNT(*) FILTER (WHERE event_name = 'pageview')  AS pageviews,
          COUNT(*) FILTER (WHERE #{Event.custom_sql})      AS events
        FROM events
        WHERE #{where}
        GROUP BY 1
      SQL
    end
  end
end
