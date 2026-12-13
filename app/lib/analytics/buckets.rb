module Analytics
  # The bucket starts a chart's x-axis is drawn on, one per interval across the
  # period, including buckets with no traffic.
  #
  # Extracted from Analytics::Timeseries so every series on a chart — the
  # traffic chart, a query widget, a funnel over time — is matched against the
  # same buckets by the same equality. Two copies of this would drift, and a
  # drift here is the bug documented below: a flat line at zero.
  #
  # The gap filling is done in Ruby rather than with generate_series in SQL on
  # purpose. Stepping a timestamptz by '1 day' across a daylight-saving boundary
  # is only correct if the database session's TimeZone happens to be set to the
  # site's zone, which is a fragile thing to depend on. ActiveSupport gets DST
  # right, and the series is at most a few hundred entries.
  module Buckets
    # Step size, and how to snap a timestamp to the start of its bucket.
    #
    # THE SNAP IS LOAD-BEARING. `time_bucket` aligns to its own origin, not to
    # whatever date the report happens to start on, and the series generated here
    # is matched against its output by equality. Starting the series at
    # `period.from` therefore produced buckets that existed in Ruby and nowhere in
    # the result set, so every lookup missed and every point read zero.
    #
    # It was invisible for day and hour reports, where `period.from` is already
    # midnight and already aligned, and total for the two coarser intervals.
    # Measured on the 12-month preset: Ruby generated 52 Friday-aligned weeks, the
    # database returned Monday-aligned ones, and the chart drew a flat line at zero
    # against 17,286 real pageviews.
    #
    # `:monday` is passed explicitly rather than relying on `Date.beginning_of_week`:
    # `time_bucket`'s week origin is 2000-01-03, a Monday, and it has no idea what
    # Rails is configured to think. Verified against the running TimescaleDB for
    # all four intervals across four timezones and six dates including DST
    # transitions — ActiveSupport and `time_bucket` agree on every one.
    SERIES = {
      "hour" => [1.hour, ->(time) { time.beginning_of_hour }],
      "day" => [1.day, ->(time) { time.beginning_of_day }],
      "week" => [1.week, ->(time) { time.beginning_of_week(:monday) }],
      "month" => [1.month, ->(time) { time.beginning_of_month }]
    }.freeze

    module_function

    # Snapping can start the series slightly before `period.from` — a 12-month
    # report beginning on a Friday starts at the preceding Monday. That is
    # correct: the SQL still only counts events inside the period, so the first
    # bucket is a partial one, which is exactly how `time_bucket` treats it.
    def for(period, timezone)
      step, snap = SERIES.fetch(period.interval)
      zone = ActiveSupport::TimeZone[timezone]

      cursor = snap.call(period.from.in_time_zone(zone))
      series = []
      while cursor < period.to
        series << cursor
        cursor += step
      end
      series
    end

    # SQL rows keyed by their bucket in the site's zone, ready to be looked up
    # by the starts `for` returns.
    def index(rows, timezone, column: "bucket")
      rows.index_by { |row| row[column].in_time_zone(timezone) }
    end
  end
end
