module Analytics
  # The visitors/pageviews chart.
  #
  # Returns one point per bucket across the whole period, including buckets
  # with no traffic — a chart that silently omits empty days draws a
  # misleadingly smooth line. The buckets come from Analytics::Buckets.
  class Timeseries < ApplicationService
    Point = Struct.new(:bucket, :visitors, :pageviews, keyword_init: true)

    def initialize(site:, period:, filters: Filters.new)
      @scope = Scope.new(site: site, period: period, filters: filters)
    end

    def call
      rows = fetch
      indexed = rows.index_by { |row| row["bucket"].in_time_zone(@scope.site.timezone) }

      Success(
        buckets.map do |bucket|
          row = indexed[bucket]
          Point.new(
            bucket: bucket,
            visitors: row&.fetch("visitors", 0).to_i,
            pageviews: row&.fetch("pageviews", 0).to_i
          )
        end
      )
    end

    private

    def period = @scope.period

    # See Analytics::Buckets for why the series is generated in Ruby and why
    # the snap to each interval's start is load-bearing.
    def buckets
      Buckets.for(period, @scope.site.timezone)
    end

    def fetch
      if period.interval == "hour"
        @scope.hourly_aggregated? ? hourly_from_aggregate : from_raw
      elsif @scope.aggregated?
        daily_from_aggregates
      else
        from_raw
      end
    end

    # Native hourly buckets — visitors is already the exact distinct count for
    # each hour, so it can be read straight out.
    def hourly_from_aggregate
      where, binds = @scope.aggregate_conditions

      @scope.select_all(<<~SQL, binds)
        SELECT bucket, visitors, pageviews
        FROM events_by_hour
        WHERE #{where}
        ORDER BY bucket
      SQL
    end

    # Coarser than an hour. Pageviews are additive so they are summed out of
    # events_by_hour, but visitors are NOT — summing hourly unique counts would
    # count a visitor once for every hour they were active. Unique visitors per
    # bucket therefore come from visitor_days, where a DISTINCT over the
    # re-bucketed rows is exact.
    def daily_from_aggregates
      where, binds = @scope.aggregate_conditions
      bucket = @scope.bucket_expression("bucket")

      @scope.select_all(<<~SQL, binds * 2)
        SELECT
          COALESCE(v.bucket, p.bucket) AS bucket,
          COALESCE(v.visitors, 0)      AS visitors,
          COALESCE(p.pageviews, 0)     AS pageviews
        FROM (
          SELECT #{bucket} AS bucket, COUNT(DISTINCT visitor_hash) AS visitors
          FROM visitor_days WHERE #{where} GROUP BY 1
        ) v
        FULL OUTER JOIN (
          SELECT #{bucket} AS bucket, SUM(pageviews) AS pageviews
          FROM events_by_hour WHERE #{where} GROUP BY 1
        ) p USING (bucket)
        ORDER BY 1
      SQL
    end

    # Filtered, or a timezone whose offset does not align to the aggregate
    # buckets. Exact, and bounded by the (site_id, occurred_at) index.
    #
    # The volume series is pageviews, except under an event filter, where it is
    # the matching events (see Scope#volume_expression) — the chart's second
    # line would otherwise sit at zero while the visitors line shows the very
    # people who fired the event.
    def from_raw
      where, binds = @scope.raw_conditions
      bucket = @scope.bucket_expression

      @scope.select_all(<<~SQL, binds)
        SELECT
          #{bucket}                    AS bucket,
          COUNT(DISTINCT visitor_hash) AS visitors,
          #{@scope.volume_expression}  AS pageviews
        FROM events
        WHERE #{where}
        GROUP BY 1
        ORDER BY 1
      SQL
    end
  end
end
