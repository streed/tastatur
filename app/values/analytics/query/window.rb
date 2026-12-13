module Analytics
  module Query
    # A period with its bucket size PINNED.
    #
    # Analytics::Period derives its interval from its length, which is right
    # for a report and wrong here: rolling(visitors, 7) over 90 days of daily
    # buckets has to look 6 days further back, and 96 days is long enough for
    # Period to switch to weekly buckets. The extended series would then line up
    # with nothing. A Window keeps the interval it was born with through every
    # extension and shift.
    #
    # It answers the same four messages Scope and Buckets ask of a Period
    # (from, to, interval, postgres_interval), so every existing service takes
    # one unchanged.
    class Window
      attr_reader :from, :to, :interval

      def self.from_period(period)
        new(from: period.from, to: period.to, interval: period.interval, zone: period.zone)
      end

      def initialize(from:, to:, interval:, zone:)
        @from = from
        @to = to
        @interval = interval
        @zone = zone
      end

      def postgres_interval
        { "hour" => "1 hour", "day" => "1 day", "week" => "7 days", "month" => "1 month" }.fetch(interval)
      end

      def step = Buckets::SERIES.fetch(interval).first

      # The same window, starting `count` buckets earlier. Stepped in the site's
      # zone so a day is a calendar day across a DST change.
      def extend_back(count)
        start = from.in_time_zone(@zone)
        self.class.new(from: (start - (step * count)).utc, to: to, interval: interval, zone: @zone)
      end

      # The window of the same length immediately before this one.
      def previous
        span = to - from
        self.class.new(from: from - span, to: from, interval: interval, zone: @zone)
      end

      def cache_key = [from.to_i, to.to_i, interval]
    end
  end
end
