module Analytics
  module Query
    # The point-and-click half of the chart editor: a query as a list of rows,
    # each one "a measure, optionally narrowed by one filter, optionally
    # smoothed / totalled / compared, optionally named".
    #
    # Two directions:
    #
    #   to_query(lines)    rows -> query text. query_builder_controller.js does
    #                      the same in the browser as the author clicks, and
    #                      MUST produce the same text; the spec for this module
    #                      pins the shapes both emit.
    #   from_query(text)   query text -> rows, when every series is a shape the
    #                      builder can show, or nil. This is what lets a saved
    #                      chart reopen as rows rather than as text, and it is
    #                      deliberately strict: a query the rows cannot represent
    #                      exactly is left as text, never approximated.
    #
    # The builder covers the common charts. The language covers the rest —
    # arithmetic, several filters, property filters — and the editor always
    # shows the text, so nothing the builder cannot say is out of reach.
    module Builder
      MEASURES = {
        "visitors" => "Visitors",
        "sessions" => "Visits",
        "pageviews" => "Pageviews",
        "events" => "Event count",
        "event_rate" => "Event conversion rate",
        "funnel" => "Funnel conversion rate",
        "funnel_entered" => "Funnel starts",
        "funnel_completed" => "Funnel completions"
      }.freeze

      EVENT_MEASURES = %w[events event_rate].freeze
      FUNNEL_MEASURES = %w[funnel funnel_entered funnel_completed].freeze
      PLAIN_METRICS = %w[visitors sessions pageviews].freeze

      TRANSFORMS = {
        "" => "As is",
        "rolling:7" => "7-interval average",
        "rolling:28" => "28-interval average",
        "cumulative" => "Running total",
        "previous" => "Previous period"
      }.freeze

      Line = Struct.new(:measure, :event, :funnel, :transform, :filter_dimension, :filter_value, :label,
                        keyword_init: true) do
        def self.blank = new(measure: "visitors", transform: "")
      end

      module_function

      def to_query(lines)
        lines.map { |line| line_to_query(line) }.join("\n")
      end

      def line_to_query(line)
        quote = ->(text) { "\"#{Builtins.escape(text.to_s)}\"" }
        filter = line.filter_dimension.present? && line.filter_value.present? ? { line.filter_dimension => line.filter_value } : {}
        selector = lambda do |pairs|
          pairs.empty? ? "" : "{#{pairs.map { |key, value| "#{key}=#{quote.call(value)}" }.join(', ')}}"
        end

        base =
          case line.measure
          when *PLAIN_METRICS then "#{line.measure}#{selector.call(filter)}"
          when "events" then "events#{selector.call({ 'event' => line.event.to_s }.merge(filter))}"
          when "event_rate"
            "rate(visitors#{selector.call({ 'event' => line.event.to_s }.merge(filter))}, visitors#{selector.call(filter)})"
          when *FUNNEL_MEASURES then "#{line.measure}(#{quote.call(line.funnel)})"
          end

        wrapped =
          case line.transform.to_s
          when /\Arolling:(\d+)\z/ then "rolling(#{base}, #{Regexp.last_match(1)})"
          when "cumulative" then "cumulative(#{base})"
          when "previous" then "previous(#{base})"
          else base
          end

        line.label.present? ? "#{wrapped} as #{quote.call(line.label)}" : wrapped
      end

      def from_query(text)
        parsed = Parser.parse(text)
        return nil if parsed.failure?

        lines = parsed.value!.series.map { |series| line_from(series) }
        lines.all? ? lines : nil
      end

      def line_from(series)
        node = series.expression
        transform = ""

        if node.is_a?(Ast::Call) && %w[rolling cumulative previous].include?(node.name)
          case node.name
          when "rolling"
            size = node.args[1]
            return nil unless node.args.size == 2 && size.is_a?(Ast::Number) && TRANSFORMS.key?("rolling:#{size.value}")

            transform = "rolling:#{size.value}"
          else
            return nil unless node.args.size == 1

            transform = node.name
          end
          node = node.args[0]
        end

        measure = measure_from(node)
        measure && Line.new(**measure, transform: transform, label: series.label)
      end

      # One measure, recognised exactly or not at all.
      def measure_from(node)
        case node
        when Ast::Metric
          event = node.filters["event"]
          rest = node.filters.except("event")
          return nil if rest.size > 1 || rest.keys.any? { |key| Filters.property?(key) }

          dimension, value = rest.first
          if PLAIN_METRICS.include?(node.name) && event.nil?
            { measure: node.name, filter_dimension: dimension, filter_value: value }
          elsif node.name == "events" && event
            { measure: "events", event: event, filter_dimension: dimension, filter_value: value }
          end
        when Ast::Call
          if node.name == "rate" && node.args.size == 2 && node.args.all?(Ast::Metric)
            part, whole = node.args
            return nil unless part.name == "visitors" && whole.name == "visitors"
            return nil unless part.filters["event"] && part.filters.except("event") == whole.filters

            inner = measure_from(whole)
            inner && { measure: "event_rate", event: part.filters["event"],
                       filter_dimension: inner[:filter_dimension], filter_value: inner[:filter_value] }
          elsif FUNNEL_MEASURES.include?(node.name) && node.args.size == 1 && node.args.first.is_a?(Ast::Text)
            { measure: node.name, funnel: node.args.first.value }
          end
        end
      end
    end
  end
end
