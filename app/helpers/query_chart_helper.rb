module QueryChartHelper
  # Draws an Analytics::Query::Chart: up to six lines on one y-axis.
  #
  # The same rules as ChartHelper, which draws the fixed visitors/pageviews
  # chart and is left alone: server-rendered inline SVG, no chart library, a
  # desktop and a phone drawing, a hover layer added by Stimulus
  # (series_chart_controller.js), and every number repeated in a visually
  # hidden table.
  #
  # What differs, because the lines here are whatever the query says:
  #
  #   - Colours are assigned by POSITION in the query, in the fixed order of
  #     COLORS, so a line keeps its colour when another is added after it.
  #   - A value can be nil (a rate over zero visitors). The line breaks there
  #     instead of dropping to a zero that did not happen.
  #   - The y-axis is formatted for the chart's family: counts, percentages, or
  #     plain ratios with decimals.
  #   - A legend names the lines whenever there are two or more.

  COLORS = %w[
    var(--color-signal) var(--color-petrol) var(--color-series-3)
    var(--color-series-4) var(--color-series-5) var(--color-series-6)
  ].freeze

  # The area wash helps one or two lines and muddies more.
  WASH_LIMIT = 2

  def query_chart(chart)
    if chart.lines.empty? || chart.buckets.empty?
      return content_tag(:p, "No data in this period.", class: "text-sm text-muted py-12 text-center")
    end

    tag.div(class: "space-y-3") do
      safe_join([
        (query_chart_legend(chart) if chart.lines.size > 1),
        tag.div(class: "relative", data: { controller: "series-chart" }) do
          safe_join([
            query_chart_svg(chart, ChartHelper::WIDTH, ChartHelper::HEIGHT, css: "hidden sm:block w-full h-auto"),
            query_chart_svg(chart, ChartHelper::MOBILE_WIDTH, ChartHelper::MOBILE_HEIGHT, css: "sm:hidden block w-full h-auto"),
            query_chart_tooltip(chart),
            query_chart_table(chart)
          ])
        end,
        *chart.notes.map { |note| tag.p(note, class: "text-[12px] text-muted") }
      ].compact)
    end
  end

  # A funnel's trend as a chart: for every step after the first, the share of
  # each interval's entrants who reached it (step 1 is 100% by definition and
  # would only flatten the scale). A funnel has up to eight steps and a chart
  # carries six lines, so a longer funnel keeps its first five later steps and
  # its last — the last is the conversion rate, which is never the one dropped.
  def funnel_trend_chart(funnel, points, interval:)
    steps = funnel.funnel_steps.to_a
    indexes = (1...steps.size).to_a
    indexes = indexes.first(COLORS.size - 1) + [indexes.last] if indexes.size > COLORS.size

    lines = indexes.map do |index|
      Analytics::Query::Chart::Line.new(
        label: "#{index + 1}. #{steps[index].name.presence || "Step #{index + 1}"}",
        values: points.map { |point| point.step_rate(index) }
      )
    end

    settling = points.count(&:settling)
    notes = []
    if settling.positive?
      notes << "The last #{settling == 1 ? 'point is' : "#{settling} points are"} still settling: " \
               "visitors who entered then have not yet had the funnel's whole window to finish."
    end

    Analytics::Query::Chart.new(family: :percent, interval: interval, buckets: points.map(&:bucket),
                                lines: lines, notes: notes)
  end

  # A value as the axis, tooltip and table print it.
  def query_chart_value(value, family)
    return "–" if value.nil?

    case family
    when :percent then "#{number_with_precision(value, precision: 1, strip_insignificant_zeros: true)}%"
    when :number then number_with_precision(value, precision: 2, strip_insignificant_zeros: true)
    else number_with_delimiter(value.round)
    end
  end

  private

  def query_chart_legend(chart)
    tag.ul(class: "flex flex-wrap gap-x-4 gap-y-1 text-[12px] text-ink-2") do
      safe_join(chart.lines.each_with_index.map do |line, i|
        tag.li(class: "flex items-center gap-1.5") do
          safe_join([
            tag.span(class: "inline-block w-3 h-0.5 rounded", style: "background: #{COLORS[i]}"),
            tag.span(line.label)
          ])
        end
      end)
    end
  end

  def query_chart_svg(chart, width, height, css:)
    pad = ChartHelper::PAD
    plot_w = width - pad[:left] - pad[:right]
    plot_h = height - pad[:top] - pad[:bottom]

    values = chart.lines.flat_map(&:values).compact
    ticks = query_chart_ticks(values.min.to_f, values.max.to_f)
    low = ticks.first
    high = ticks.last
    span = (high - low).nonzero? || 1.0

    count = chart.buckets.size
    x = ->(i) { pad[:left] + (count == 1 ? plot_w / 2.0 : (i.to_f / (count - 1)) * plot_w) }
    y = ->(v) { pad[:top] + plot_h - (((v.to_f - low) / span) * plot_h) }
    baseline = y.call([[0.0, low].max, high].min)

    tag.svg(viewBox: "0 0 #{width} #{height}", class: css, role: "img",
            aria: { label: query_chart_description(chart) }) do
      safe_join([
        query_chart_gridlines(ticks, chart.family, y, plot_w),
        *chart.lines.each_with_index.map do |line, i|
          query_chart_line(line.values, COLORS[i], x, y, baseline, wash: chart.lines.size <= WASH_LIMIT)
        end,
        query_chart_bands(chart, x, plot_h, plot_w)
      ])
    end
  end

  # Round ticks spanning the data, including zero unless every value is
  # negative. Works for fractions too: a pages-per-visit chart between 1.2
  # and 2.4 gets 0 / 0.5 / … / 2.5, not four ticks that all round to 0.
  def query_chart_ticks(min, max, count: 4)
    low = [min, 0.0].min
    high = [max, 0.0].max
    high = low + 1.0 if high == low

    raw = (high - low) / count
    magnitude = 10**Math.log10(raw).floor
    step = [1, 2, 2.5, 5, 10].map { |m| m * magnitude }.find { |s| ((high - low) / s) <= count } || magnitude * 10

    first = (low / step).floor * step
    last = (high / step).ceil * step
    (0..((last - first) / step).round).map { |i| (first + (i * step)).round(10) }
  end

  def query_chart_gridlines(ticks, family, y, plot_w)
    pad = ChartHelper::PAD
    safe_join(ticks.map do |value|
      py = y.call(value)
      safe_join([
        tag.line(x1: pad[:left], x2: pad[:left] + plot_w, y1: py, y2: py,
                 class: value.zero? ? "baseline" : "gridline"),
        tag.text(query_chart_axis_label(value, family), x: pad[:left] - 8, y: py + 3,
                                                        class: "axis-text", "text-anchor": "end")
      ])
    end)
  end

  def query_chart_axis_label(value, family)
    case family
    when :percent then "#{number_with_precision(value, precision: 1, strip_insignificant_zeros: true)}%"
    when :number then number_with_precision(value, precision: 2, strip_insignificant_zeros: true)
    else number_to_human(value, units: { thousand: "k", million: "M" }, format: "%n%u")
    end
  end

  # A run of consecutive non-nil values is one segment; a nil ends it.
  def query_chart_line(values, color, x, y, baseline, wash:)
    segments = values.each_with_index.slice_when { |(a, _), (b, _)| a.nil? != b.nil? }
                     .reject { |run| run.first.first.nil? }

    marks = segments.flat_map do |run|
      d = run.each_with_index.map { |(v, i), j| "#{j.zero? ? 'M' : 'L'}#{x.call(i).round(2)},#{y.call(v).round(2)}" }.join(" ")
      first_i = run.first.last
      last_i = run.last.last
      parts = []
      if wash
        area = "#{d} L#{x.call(last_i).round(2)},#{baseline.round(2)} L#{x.call(first_i).round(2)},#{baseline.round(2)} Z"
        parts << tag.path(d: area, fill: color, "fill-opacity": "0.08", stroke: "none")
      end
      parts << tag.path(d: d, fill: "none", stroke: color, "stroke-width": "2",
                        "stroke-linejoin": "round", "stroke-linecap": "round",
                        "vector-effect": "non-scaling-stroke")
      # A single isolated point has no length to stroke; give it a dot.
      parts << tag.circle(cx: x.call(first_i).round(2), cy: y.call(run.first.first).round(2), r: 2.5, fill: color) if run.size == 1
      parts
    end

    last = values.rindex { |v| !v.nil? }
    if last
      marks << tag.circle(cx: x.call(last).round(2), cy: y.call(values[last]).round(2), r: 4,
                          fill: color, stroke: "var(--color-surface)", "stroke-width": "2")
    end

    safe_join(marks)
  end

  def query_chart_bands(chart, x, plot_h, plot_w)
    count = chart.buckets.size
    band = count > 1 ? (x.call(1) - x.call(0)) : plot_w

    safe_join(chart.buckets.each_index.map do |i|
      tag.rect(x: (x.call(i) - band / 2).round(2), y: ChartHelper::PAD[:top], width: band.round(2), height: plot_h,
               fill: "transparent",
               data: { series_chart_target: "band", index: i,
                       values: chart.lines.map { |line| query_chart_value(line.values[i], chart.family) }.to_json })
    end)
  end

  def query_chart_tooltip(chart)
    tag.div(
      class: "pointer-events-none absolute hidden card px-3 py-2 text-xs z-10",
      data: {
        series_chart_target: "tooltip",
        labels: chart.buckets.map { |bucket| bucket_label(bucket, chart.interval) }.to_json,
        series: chart.lines.each_with_index.map { |line, i| { label: line.label, color: COLORS[i] } }.to_json
      }
    )
  end

  def query_chart_description(chart)
    names = chart.lines.map(&:label).to_sentence
    "#{names} over #{chart.buckets.size} intervals."
  end

  def query_chart_table(chart)
    tag.div(class: "sr-only") do
      tag.table do
        safe_join([
          tag.caption("#{chart.lines.map(&:label).to_sentence} per #{chart.interval}"),
          tag.thead(tag.tr(safe_join([
            tag.th(chart.interval.capitalize, scope: "col"),
            *chart.lines.map { |line| tag.th(line.label, scope: "col") }
          ]))),
          tag.tbody(safe_join(chart.buckets.each_with_index.map do |bucket, i|
            tag.tr(safe_join([
              tag.th(bucket_label(bucket, chart.interval), scope: "row"),
              *chart.lines.map { |line| tag.td(query_chart_value(line.values[i], chart.family)) }
            ]))
          end))
        ])
      end
    end
  end
end
