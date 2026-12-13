module Analytics
  module Query
    # What a chart query evaluates to: the shared x-axis, and one line per
    # series. Values are Float, or nil where the series has no value for that
    # bucket (a rate over zero visitors) — a gap in the line, never a zero
    # that did not happen.
    class Chart < Dry::Struct
      class Line < Dry::Struct
        attribute :label, Types::Strict::String
        attribute :values, Types::Strict::Array.of(Types::Strict::Float.optional)
      end

      # count | percent | number — the single y-axis every line shares.
      attribute :family, Types::Strict::Symbol.enum(:count, :percent, :number)
      attribute :interval, Types::Strict::String
      attribute :buckets, Types::Strict::Array.of(Types.Instance(ActiveSupport::TimeWithZone))
      attribute :lines, Types::Strict::Array.of(Types.Instance(Line))
      # Plain-language caveats to print under the chart, such as funnel
      # buckets still inside their completion window.
      attribute :notes, Types::Strict::Array.of(Types::Strict::String)

      def empty? = lines.all? { |line| line.values.all? { |v| v.nil? || v.zero? } }
    end
  end
end
