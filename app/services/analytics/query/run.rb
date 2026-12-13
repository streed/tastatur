module Analytics
  module Query
    # Parses, checks and evaluates a chart query against one site and period.
    #
    #   Run.call(site:, period:, query: "visitors\nrate(visitors{event=\"Signup\"}, visitors)")
    #   # => Success(Chart) | Failure(Error)
    #
    # Three passes:
    #
    #   1. Parser    text -> Ast::Program, syntax only.
    #   2. check     every name resolved against Builtins and this site
    #                (metrics, filter fields, funnels), every function given
    #                the arguments it takes, and a UNIT worked out for every
    #                node. Units are what stop cumulative(visitors) — a sum of
    #                distinct counts, forbidden by CLAUDE.md §8 — and what keep
    #                a percentage and a count off one y-axis.
    #   3. evaluate  each metric's numbers come from Analytics::MetricSeries
    #                and each funnel's from Analytics::FunnelTimeseries, then
    #                the arithmetic is done in Ruby, bucket by bucket.
    #
    # SQL is issued once per distinct (window, filter set) and once per
    # (funnel, window): `visitors; pageviews` is one scan, and the same metric
    # named twice is read once. No string the user typed reaches SQL except as
    # a bind parameter: filter keys go through Analytics::Filters' allowlist,
    # funnels are looked up by name and used by id.
    #
    # `filters` are the widget's own saved filters, ANDed into every metric and
    # funnel in the query. A selector naming the same field wins.
    class Run < ApplicationService
      MAX_SERIES = 6
      MAX_SCANS = 12

      # Raised by the checker and evaluator, rescued in #call. Never escapes.
      class Invalid < StandardError
        attr_reader :position

        def initialize(message, position = nil)
          super(message)
          @position = position
        end
      end

      # Parse and check without reading a single event: everything a save
      # needs to know (does it parse, does every name resolve, do the units
      # agree) for the cost of a funnel lookup. Success(family) | Failure(Error).
      def self.check(site:, query:, filters: Filters.new)
        new(site: site, period: nil, query: query, filters: filters).check
      end

      def check
        parsed = Parser.parse(@query)
        return parsed if parsed.failure?

        series_limit!(parsed.value!)
        Success(check_program(parsed.value!))
      rescue Invalid => e
        Failure(Error.new(message: e.message, position: e.position))
      end

      def initialize(site:, period:, query:, filters: Filters.new)
        @site = site
        @period = period
        @query = query
        @base_filters = filters
        @metric_cache = {}
        @funnel_cache = {}
        @funnels = {}
      end

      def call
        parsed = Parser.parse(@query)
        return parsed if parsed.failure?

        program = parsed.value!
        series_limit!(program)
        family = check_program(program)
        window = Window.from_period(@period)
        buckets = Buckets.for(window, @site.timezone)

        lines = program.series.map do |series|
          values = as_series(evaluate(series.expression, window), buckets.size)
          Chart::Line.new(label: series.label || series.source, values: values)
        end

        Success(Chart.new(family: family, interval: window.interval, buckets: buckets,
                          lines: lines, notes: notes(window)))
      rescue Invalid => e
        Failure(Error.new(message: e.message, position: e.position))
      end

      private

      # --- Checking -----------------------------------------------------------

      def series_limit!(program)
        return if program.series.size <= MAX_SERIES

        raise Invalid, "A chart holds at most #{MAX_SERIES} series; this query has #{program.series.size}."
      end

      def check_program(program)
        families = program.series.map do |series|
          unit = unit_of(series.expression)
          if unit == :scalar
            raise Invalid.new("`#{series.source}` is a number, not a series. Chart a metric such as visitors.",
                              series.expression.position)
          end

          [Builtins::FAMILIES.fetch(unit), series]
        end

        first_family, = families.first
        mismatch = families.find { |family, _| family != first_family }
        if mismatch
          raise Invalid.new(
            "`#{mismatch.last.source}` is #{describe_family(mismatch.first)} but the first series is " \
            "#{describe_family(first_family)}. One chart has one scale: put them in separate widgets.",
            mismatch.last.expression.position
          )
        end

        first_family
      end

      def describe_family(family)
        { count: "a count", percent: "a percentage", number: "a ratio" }.fetch(family)
      end

      def unit_of(node)
        case node
        when Ast::Number then :scalar
        when Ast::Text
          raise Invalid.new("A quoted name can only be a funnel's name inside funnel(…).", node.position)
        when Ast::Metric then check_metric(node)
        when Ast::Negate then unit_of(node.operand)
        when Ast::Binary then check_binary(node)
        when Ast::Call then check_call(node)
        end
      end

      def check_metric(node)
        spec = Builtins::METRICS[node.name]
        unless spec
          hint = Builtins::FUNCTIONS.key?(node.name) ? " #{node.name} is a function: #{Builtins::FUNCTIONS[node.name][:signature]}." : ""
          raise Invalid.new("Unknown metric `#{node.name}`. The metrics are #{Builtins::METRICS.keys.join(', ')}.#{hint}",
                            node.position)
        end

        node.filters.each do |key, value|
          if Filters.property?(key)
            name = key.delete_prefix(Filters::PROPERTY_PREFIX)
            if name.length > Filters::MAX_PROPERTY_KEY
              raise Invalid.new("Property names are at most #{Filters::MAX_PROPERTY_KEY} characters.", node.position)
            end
          elsif !Filters::DIMENSIONS.key?(key)
            raise Invalid.new("`#{key}` cannot be filtered on. Use one of #{Builtins.field_names.join(', ')}, or props.name for an event property.",
                              node.position)
          end
          raise Invalid.new("A filter value cannot be empty.", node.position) if value.empty?
          raise Invalid.new("A filter value is at most #{Filters::MAX_VALUE} characters.", node.position) if value.length > Filters::MAX_VALUE
        end

        # Counted after the widget's own filters are merged in: Filters keeps
        # only the first MAX_PROPERTY_FILTERS, and silently dropping one would
        # draw a broader series than the query says.
        merged = @base_filters.applied.merge(node.filters)
        if merged.count { |key, _| Filters.property?(key) } > Filters::MAX_PROPERTY_FILTERS
          raise Invalid.new("At most #{Filters::MAX_PROPERTY_FILTERS} property filters, counting the widget's own filters.", node.position)
        end

        # pageview rows have event_name 'pageview', so an event filter leaves a
        # pageviews series structurally empty. Say so rather than draw zero.
        if node.name == "pageviews" && filters_for(node)["event"].present?
          raise Invalid.new("pageviews{event=…} is always zero: a pageview is not a custom event. " \
                            "Use events{event=\"…\"} or visitors{event=\"…\"}.", node.position)
        end

        spec[:unit]
      end

      def check_binary(node)
        left = unit_of(node.left)
        right = unit_of(node.right)
        return :scalar if left == :scalar && right == :scalar

        case node.operator
        when "+", "-"
          return right if left == :scalar
          return left if right == :scalar
          return left if left == right

          if Builtins::FAMILIES[left] == Builtins::FAMILIES[right]
            # Mixing a unique count into a sum makes the result non-additive.
            return :unique
          end

          raise Invalid.new("Cannot #{node.operator == '+' ? 'add' : 'subtract'} #{describe_family(Builtins::FAMILIES[right])} " \
                            "#{node.operator == '+' ? 'to' : 'from'} #{describe_family(Builtins::FAMILIES[left])}.", node.position)
        when "*"
          return right if left == :scalar
          return left if right == :scalar

          :number
        when "/"
          return left if right == :scalar

          :number
        end
      end

      def check_call(node)
        spec = Builtins::FUNCTIONS[node.name]
        unless spec
          hint = Builtins::METRICS.key?(node.name) ? " #{node.name} is a metric; filter it with braces: #{node.name}{country=\"DE\"}." : ""
          raise Invalid.new("Unknown function `#{node.name}`. The functions are #{Builtins::FUNCTIONS.keys.join(', ')}.#{hint}",
                            node.position)
        end

        case node.name
        when "rate"
          arity!(node, 2)
          node.args.each { |arg| series_arg!(node, arg) }
          :percent
        when "rolling"
          arity!(node, 2)
          unit = series_arg!(node, node.args[0])
          rolling_size(node)
          unit
        when "cumulative"
          arity!(node, 1)
          unit = series_arg!(node, node.args[0])
          return :count if unit == :count

          reason =
            if unit == :unique
              "it counts each visitor once per interval, so adding intervals up counts the same person again " \
                "every day they return. Use it on pageviews or events"
            else
              "a running total of #{describe_family(Builtins::FAMILIES.fetch(unit))} means nothing"
            end
          raise Invalid.new("cumulative() cannot total `#{source_of(node.args[0])}`: #{reason}.", node.position)
        when "previous"
          arity!(node, 1)
          series_arg!(node, node.args[0])
        when "funnel", "funnel_entered", "funnel_completed"
          arity!(node, 1)
          funnel_arg!(node)
          node.name == "funnel" ? :percent : :unique
        when "funnel_step"
          arity!(node, 2)
          funnel = funnel_arg!(node)
          step_number(node, funnel)
          :unique
        end
      end

      def arity!(node, count)
        return if node.args.size == count

        raise Invalid.new("#{node.name} takes #{count} argument#{'s' unless count == 1}: " \
                          "#{Builtins::FUNCTIONS[node.name][:signature]}.", node.position)
      end

      def series_arg!(node, arg)
        unit = unit_of(arg)
        return unit unless unit == :scalar

        raise Invalid.new("#{node.name} needs a series here, not a number: #{Builtins::FUNCTIONS[node.name][:signature]}.",
                          arg.position)
      end

      def funnel_arg!(node)
        arg = node.args.first
        unless arg.is_a?(Ast::Text)
          raise Invalid.new("#{node.name} takes the funnel's name in quotes: #{Builtins::FUNCTIONS[node.name][:signature]}.",
                            arg.position)
        end

        @funnels[arg.value] ||= @site.funnels.includes(funnel_steps: :conditions).find_by(name: arg.value) ||
                                raise(Invalid.new("There is no funnel named #{arg.value.inspect} on this site.", arg.position))
      end

      def rolling_size(node)
        arg = node.args[1]
        value = arg.is_a?(Ast::Number) ? arg.value : nil
        return value if value.is_a?(Integer) && Builtins::ROLLING_RANGE.cover?(value)

        raise Invalid.new("rolling's second argument is how many intervals to average: a whole number from " \
                          "#{Builtins::ROLLING_RANGE.min} to #{Builtins::ROLLING_RANGE.max}.", arg.position)
      end

      def step_number(node, funnel)
        arg = node.args[1]
        count = funnel.funnel_steps.size
        value = arg.is_a?(Ast::Number) ? arg.value : nil
        return value if value.is_a?(Integer) && value.between?(1, count)

        raise Invalid.new("#{funnel.name.inspect} has #{count} steps; funnel_step takes a step number from 1 to #{count}.",
                          arg.position)
      end

      def source_of(node)
        node.is_a?(Ast::Metric) ? node.name : "that"
      end

      # --- Evaluating ---------------------------------------------------------
      #
      # A node evaluates to a Float (a literal) or an Array of Float|nil, one
      # per bucket of the window it was evaluated over.

      def evaluate(node, window)
        case node
        when Ast::Number then node.value.to_f
        when Ast::Metric
          metric_points(window, filters_for(node)).map { |point| point.public_send(node.name).to_f }
        when Ast::Negate then map_values(evaluate(node.operand, window)) { |v| -v }
        when Ast::Binary
          combine(evaluate(node.left, window), evaluate(node.right, window)) { |a, b| apply(node.operator, a, b) }
        when Ast::Call then evaluate_call(node, window)
        end
      end

      def evaluate_call(node, window)
        case node.name
        when "rate"
          combine(evaluate(node.args[0], window), evaluate(node.args[1], window)) do |part, whole|
            whole.zero? ? nil : (part / whole) * 100
          end
        when "rolling" then rolling(node, window)
        when "cumulative"
          total = 0.0
          evaluate(node.args[0], window).map { |v| v.nil? ? nil : (total += v) }
        when "previous"
          size = Buckets.for(window, @site.timezone).size
          values = evaluate(node.args[0], window.previous)
          values.first(size) + Array.new([size - values.size, 0].max)
        when "funnel"
          funnel_points(node, window).map(&:conversion_rate).map { |v| v&.to_f }
        when "funnel_entered"
          funnel_points(node, window).map { |p| p.entered.to_f }
        when "funnel_completed"
          funnel_points(node, window).map { |p| p.completed.to_f }
        when "funnel_step"
          step = node.args[1].value - 1
          funnel_points(node, window).map { |p| p.steps.fetch(step).to_f }
        end
      end

      # Trailing mean over the last n buckets, computed over a window extended
      # n-1 buckets into the past so the first point is a full average rather
      # than an average of one.
      def rolling(node, window)
        size = node.args[1].value
        extended = window.extend_back(size - 1)
        values = evaluate(node.args[0], extended)
        wanted = Buckets.for(window, @site.timezone).size

        averaged = values.each_index.map do |i|
          slice = values[[0, i - size + 1].max..i].compact
          slice.empty? ? nil : slice.sum / slice.size
        end
        averaged.last(wanted)
      end

      def apply(operator, a, b)
        case operator
        when "+" then a + b
        when "-" then a - b
        when "*" then a * b
        when "/" then b.zero? ? nil : a / b
        end
      end

      # Element-wise over series, broadcasting a literal. A nil on either side
      # is a nil out: there is no value to compute with.
      def combine(left, right)
        if left.is_a?(Array) && right.is_a?(Array)
          left.zip(right).map { |a, b| a.nil? || b.nil? ? nil : yield(a, b) }
        elsif left.is_a?(Array)
          left.map { |a| a.nil? ? nil : yield(a, right) }
        elsif right.is_a?(Array)
          right.map { |b| b.nil? ? nil : yield(left, b) }
        else
          yield(left, right)
        end
      end

      def map_values(value, &)
        value.is_a?(Array) ? value.map { |v| v.nil? ? nil : yield(v) } : yield(value)
      end

      # Non-finite values become gaps. Literals are capped in the parser, but
      # a product of large counts can still overflow, and one NaN would take
      # the whole dashboard down at render (and a public share link with it).
      def as_series(value, size)
        values = value.is_a?(Array) ? value : Array.new(size, value)
        values.map { |v| finite(v) }
      end

      def finite(value)
        return nil if value.nil?

        float = value.to_f
        float.finite? ? float.round(4) : nil
      end

      # --- Fetching -----------------------------------------------------------

      def filters_for(node)
        Filters.new(@base_filters.applied.merge(node.filters))
      end

      def metric_points(window, filters)
        key = [window.cache_key, filters.applied]
        @metric_cache[key] ||= begin
          budget!
          MetricSeries.call(site: @site, period: window, filters: filters).value!
        end
      end

      def funnel_points(node, window)
        funnel = @funnels.fetch(node.args.first.value)
        key = [funnel.id, window.cache_key]
        @funnel_cache[key] ||= begin
          budget!
          case FunnelTimeseries.call(funnel: funnel, period: window, filters: @base_filters)
          # `*points`: a Success holding an Array is matched element-wise.
          in Success(*points) then points
          in Failure(:not_enough_steps) | Failure(:step_without_a_match)
            raise Invalid.new("The funnel #{funnel.name.inspect} is not complete: it needs at least #{Funnel::MIN_STEPS} steps, each with something to match.",
                              node.position)
          end
        end
      end

      def budget!
        return if @metric_cache.size + @funnel_cache.size < MAX_SCANS

        raise Invalid.new("This query needs more than #{MAX_SCANS} separate scans. Use fewer distinct filters or split it into two widgets.")
      end

      def notes(window)
        @funnel_cache.filter_map do |(funnel_id, window_key), points|
          next unless window_key == window.cache_key

          settling = points.count(&:settling)
          next if settling.zero?

          funnel = @funnels.values.find { |f| f.id == funnel_id }
          "The last #{settling == 1 ? 'point' : "#{settling} points"} of #{funnel.name.inspect} " \
            "#{settling == 1 ? 'is' : 'are'} still settling: visitors who started then have not yet had " \
            "the funnel's whole window to finish."
        end
      end
    end
  end
end
