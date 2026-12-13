module Analytics
  module Query
    # Everything the language knows by name, in one table: the base metrics,
    # the functions, and the ready-made queries the builder offers. The parser,
    # the checker, the builder UI, the docs page and the MCP tool's description
    # all read from here, so a function added once appears everywhere.
    module Builtins
      # Units decide two things: what a function will accept, and which series
      # may share a chart (one y-axis, so one family — see FAMILIES).
      #
      #   unique   a distinct count per bucket. NOT additive across buckets
      #            (CLAUDE.md §8), so cumulative() refuses it.
      #   count    an additive count per bucket.
      #   percent  0–100.
      #   number   anything else a division produces: pages per visitor.
      #   scalar   a bare number literal; never a series on its own.
      METRICS = {
        "visitors" => { unit: :unique, description: "Unique visitors in each interval." },
        "sessions" => { unit: :unique, description: "Visits (sessions) in each interval." },
        "pageviews" => { unit: :count, description: "Pageviews in each interval." },
        "events" => { unit: :count,
                      description: "Custom events in each interval. Usually narrowed to one: events{event=\"Signup\"}." }
      }.freeze

      # Families that may share one y-axis. A percentage and a count on one
      # chart needs two scales, and two scales on one chart is the mistake
      # this refuses to make.
      FAMILIES = { unique: :count, count: :count, percent: :percent, number: :number }.freeze

      FUNCTIONS = {
        "rate" => {
          signature: "rate(part, whole)",
          description: "part as a percentage of whole: rate(visitors{event=\"Signup\"}, visitors) is the signup conversion rate."
        },
        "rolling" => {
          signature: "rolling(series, n)",
          description: "Average of the last n intervals, to smooth out a noisy line. Looks back before the period so the first point is a full average."
        },
        "cumulative" => {
          signature: "cumulative(series)",
          description: "Running total. Only for pageviews and events: unique visitors cannot be added up across days."
        },
        "previous" => {
          signature: "previous(series)",
          description: "The same series over the previous period of the same length, laid over this one."
        },
        "funnel" => {
          signature: "funnel(\"name\")",
          description: "Percentage of visitors who started the funnel in each interval and completed it."
        },
        "funnel_step" => {
          signature: "funnel_step(\"name\", n)",
          description: "Visitors who started the funnel in each interval and reached step n."
        },
        "funnel_entered" => {
          signature: "funnel_entered(\"name\")",
          description: "Visitors who reached the funnel's first step in each interval."
        },
        "funnel_completed" => {
          signature: "funnel_completed(\"name\")",
          description: "Visitors who started the funnel in each interval and reached its last step."
        }
      }.freeze

      ROLLING_RANGE = 2..90

      # Ready-made queries for the builder's "Start from" menu. `needs` names
      # what the template has a placeholder for, which the builder fills in
      # from the site's own events and funnels before offering it.
      TEMPLATES = [
        { key: "traffic", label: "Visitors and pageviews",
          query: "visitors\npageviews" },
        { key: "smoothed", label: "Visitors, 7-interval average",
          query: "visitors\nrolling(visitors, 7) as \"7-interval average\"" },
        { key: "versus_previous", label: "Visitors vs previous period",
          query: "visitors as \"This period\"\nprevious(visitors) as \"Previous period\"" },
        { key: "pages_per_visit", label: "Pages per visit",
          query: "pageviews / sessions as \"Pages per visit\"" },
        { key: "event_rate", label: "Conversion rate for an event", needs: :event,
          query: "rate(visitors{event=\"%<event>s\"}, visitors) as \"%<event>s rate\"" },
        { key: "event_total", label: "Running total of an event", needs: :event,
          query: "cumulative(events{event=\"%<event>s\"}) as \"%<event>s, total\"" },
        { key: "funnel_rate", label: "Funnel conversion over time", needs: :funnel,
          query: "funnel(\"%<funnel>s\") as \"Conversion\"" },
        { key: "funnel_volume", label: "Funnel starts and completions", needs: :funnel,
          query: "funnel_entered(\"%<funnel>s\") as \"Started\"\nfunnel_completed(\"%<funnel>s\") as \"Completed\"" }
      ].freeze

      # A selector field is a filter-bar dimension ("country"), or a custom
      # event property spelled props.name.
      def self.field_names
        Filters::DIMENSIONS.keys
      end

      # The template's query with its placeholders filled. Quotes inside the
      # substituted name are escaped so a funnel called `Say "hi"` still parses.
      def self.render_template(template, event: nil, funnel: nil)
        format(template.fetch(:query), event: escape(event.to_s), funnel: escape(funnel.to_s))
      end

      def self.escape(text)
        text.gsub("\\") { "\\\\" }.gsub("\"") { "\\\"" }
      end
    end
  end
end
