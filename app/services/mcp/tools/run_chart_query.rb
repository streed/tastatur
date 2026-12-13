module Mcp
  module Tools
    # The chart query language, for an agent: the same text a dashboard chart
    # widget stores, evaluated by the same service (Analytics::Query::Run), so
    # an agent can work out a query and hand it to a person to pin.
    class RunChartQuery < Base
      NAME = "run_chart_query".freeze
      DESCRIPTION = begin
        metrics = Analytics::Query::Builtins::METRICS.map { |name, spec| "#{name} (#{spec[:description]})" }.join("; ")
        functions = Analytics::Query::Builtins::FUNCTIONS.values.map { |spec| "#{spec[:signature]}: #{spec[:description]}" }.join(" ")
        "Evaluate a chart query: one or more series over time, one per line, with the same bucket size as " \
          "get_timeseries. A series is a metric, optionally filtered in braces " \
          "(visitors{country=\"DE\", props.plan=\"pro\"}; the filter names are the filter keys of the other tools), " \
          "combined with + - * / and functions, and optionally named with `as \"Label\"`. " \
          "Metrics: #{metrics}. Functions: #{functions} " \
          "All series in one query must share a unit (counts, percentages, or ratios). " \
          "Example: rate(visitors{event=\"Signup\"}, visitors) as \"Signup rate\"".freeze
      end
      PROPERTIES = Base::PERIOD_PROPERTIES.except(:compare).merge(
        query: { type: "string", description: "The chart query. Separate series with newlines or ;." }
      ).freeze
      REQUIRED = %i[query].freeze
      CONTRACT = McpChartQueryContract

      private

      def run
        case Analytics::Query::Run.call(site: site, period: period, query: args[:query])
        in Success(chart)
          result(data(chart), notes(chart))
        in Failure(error)
          Failure(unavailable: "The query does not work: #{error}")
        end
      end

      def data(chart)
        {
          period: period_data, unit: chart.family.to_s,
          series: chart.lines.map do |line|
            {
              label: line.label,
              points: chart.buckets.zip(line.values).map { |bucket, value| { bucket_start: iso(bucket), value: value } }
            }
          end
        }
      end

      def notes(chart)
        notes = ["A null value means there was nothing to compute for that bucket (for example a rate over zero visitors), not zero."]
        if chart.lines.any?
          notes << "Do not add up a series of unique visitors or sessions across buckets: someone active on several days is counted in each."
        end
        notes + chart.notes
      end
    end
  end
end
