module ChartHelper
  # Charts are rendered server-side as inline SVG.
  #
  # There is no charting library and no npm build step. That is a deliberate
  # fit with what this product is: a privacy tool should not ask its users to
  # load a third-party script bundle, and an analytics dashboard whose own page
  # pulls 300KB of JavaScript to draw a line is not making the argument it
  # claims to make. Inline SVG also means the chart is in the HTML — it renders
  # with JavaScript disabled, prints correctly, and can be read by a screen
  # reader through the table view.
  #
  # Mark specs follow the data-viz house style: 2px lines with round caps, a
  # ~10% area wash, hairline solid gridlines, and end markers with a 2px
  # surface ring so they stay legible where they cross the line.

  WIDTH = 960
  HEIGHT = 260
  # The SVG scales uniformly to its container (see the viewBox note below), so
  # everything in it — axis text included — shrinks by the same factor. On a
  # phone that factor is ~0.3 and the axis becomes unreadable. The fix is a
  # second SVG drawn at phone proportions, swapped in below the `sm`
  # breakpoint, so the type lands near its designed size on both.
  MOBILE_WIDTH = 400
  MOBILE_HEIGHT = 230
  PAD = { top: 16, right: 16, bottom: 26, left: 44 }.freeze

  SERIES = {
    visitors: { color: "var(--color-signal)", label: "Visitors" },
    pageviews: { color: "var(--color-petrol)", label: "Pageviews" }
  }.freeze

  # points: Array<Analytics::Timeseries::Point>
  #
  # `volume_label` names the second series — "Pageviews" normally, "Events"
  # when the dashboard is filtered to a custom event and the series carries
  # matching events instead (see Analytics::Scope#volume_expression).
  # `lead` is the series the dashboard counts in (its Count switch): drawn on
  # top with its area wash, the other as a muted line behind it.
  def timeseries_chart(points, interval:, volume_label: "Pageviews", lead: :visitors)
    return content_tag(:p, "No data in this period.", class: "text-sm text-muted py-12 text-center") if points.blank?

    tag.div(class: "relative", data: { controller: "chart" }) do
      safe_join([
        chart_svg(points, volume_label, WIDTH, HEIGHT, lead, css: "hidden sm:block w-full h-auto"),
        chart_svg(points, volume_label, MOBILE_WIDTH, MOBILE_HEIGHT, lead, css: "sm:hidden block w-full h-auto"),
        tooltip_element(points, interval, volume_label),
        # The same numbers as a real table, visually hidden.
        #
        # `role="img"` with an aria-label is the minimum, and it is what this had:
        # it tells a screen reader "visitors and pageviews over 52 intervals,
        # peaking at 1,240" and then stops. That is a caption, not the data. Someone
        # who cannot see the line has no way to answer "what happened in March",
        # which is the only question the chart exists to answer.
        #
        # A table is the standard alternative and costs nothing to anyone else,
        # since it is removed from the visual flow rather than merely hidden —
        # `display: none` would take it out of the accessibility tree too.
        sr_only_data_table(points, interval, volume_label)
      ])
    end
  end

  private

  def chart_svg(points, volume_label, width, height, lead, css:)
    plot_w = width - PAD[:left] - PAD[:right]
    plot_h = height - PAD[:top] - PAD[:bottom]

    # BOTH series bound the scale. Scaling to pageviews alone — which is what
    # this used to do — drew the visitors line above the plot area whenever a
    # bucket had more visitors than pageviews, and the viewBox then clipped it
    # to nothing. That is every bucket on an event-filtered dashboard (its
    # volume is matching events, its visitors the people who fired them), and
    # it is reachable unfiltered too: a visitor whose only event in a bucket is
    # a custom event counts toward visitors and adds no pageview.
    max = [points.flat_map { |p| [p.visitors, p.pageviews] }.max.to_i, 1].max
    ticks = axis_ticks(max)
    scale_max = [ticks.last, 1].max

    x = ->(i) { PAD[:left] + (points.size == 1 ? plot_w / 2.0 : (i.to_f / (points.size - 1)) * plot_w) }
    y = ->(v) { PAD[:top] + plot_h - ((v.to_f / scale_max) * plot_h) }

    # Uniform scaling (the default "meet"), not preserveAspectRatio="none":
    # stretching the viewBox horizontally would squash the axis labels and
    # the end markers into ellipses. Scaling uniformly keeps text and marks
    # proportional at any container width.
    tag.svg(
      viewBox: "0 0 #{width} #{height}",
      class: css,
      role: "img",
      aria: { label: chart_description(points, volume_label) }
    ) do
      safe_join([
        gridlines(ticks, scale_max, x, y, plot_w),
        # The lead series last, so it is drawn on top.
        *%i[pageviews visitors].sort_by { |key| key == lead ? 1 : 0 }.map do |key|
          series_path(points, key, x, y, plot_h, muted: key != lead)
        end,
        hover_targets(points, x, plot_h, plot_w)
      ])
    end
  end

  # Round tick values so the axis reads 0 / 500 / 1,000 rather than 0 / 437 / 874.
  def axis_ticks(max, count: 4)
    magnitude = 10**Math.log10([max, 1].max).floor
    step = [1, 2, 2.5, 5, 10].map { |m| m * magnitude }.find { |s| (max.to_f / s) <= count } || magnitude * 10
    top = (max.to_f / step).ceil * step
    (0..(top / step).round).map { |i| (i * step).round }
  end

  def gridlines(ticks, scale_max, _x, y, plot_w)
    safe_join(
      ticks.map do |value|
        py = y.call(value)
        safe_join([
          tag.line(x1: PAD[:left], x2: PAD[:left] + plot_w, y1: py, y2: py,
                   class: value.zero? ? "baseline" : "gridline"),
          tag.text(number_to_human(value, units: { thousand: "k", million: "M" }, format: "%n%u"),
                   x: PAD[:left] - 8, y: py + 3, class: "axis-text", "text-anchor": "end")
        ])
      end
    )
  end

  def series_path(points, key, x, y, plot_h, muted: false)
    values = points.map { |p| p.public_send(key) }
    line = values.each_with_index.map { |v, i| "#{i.zero? ? 'M' : 'L'}#{x.call(i).round(2)},#{y.call(v).round(2)}" }.join(" ")
    area = "#{line} L#{x.call(values.size - 1).round(2)},#{PAD[:top] + plot_h} L#{x.call(0).round(2)},#{PAD[:top] + plot_h} Z"
    color = SERIES[key][:color]

    last_index = values.size - 1

    # A muted series keeps its line, at half strength, and gives up the area
    # wash and end marker to the lead.
    stroke = tag.path(d: line, fill: "none", stroke: color, "stroke-width": "2",
                      "stroke-opacity": (muted ? "0.5" : nil),
                      "stroke-linejoin": "round", "stroke-linecap": "round",
                      "vector-effect": "non-scaling-stroke")
    return stroke if muted

    safe_join([
      tag.path(d: area, fill: color, "fill-opacity": "0.10", stroke: "none"),
      stroke,
      # End marker: r=4 (8px) with a 2px ring in the surface colour so it stays
      # readable where the two series cross.
      tag.circle(cx: x.call(last_index).round(2), cy: y.call(values[last_index]).round(2), r: 4,
                 fill: color, stroke: "var(--color-surface)", "stroke-width": "2")
    ])
  end

  # Invisible full-height bands, one per bucket — the hit target is the whole
  # column, not the 8px dot, so hovering is forgiving.
  def hover_targets(points, x, plot_h, plot_w)
    band = points.size > 1 ? (x.call(1) - x.call(0)) : plot_w

    safe_join(
      points.each_with_index.map do |point, i|
        tag.rect(
          x: (x.call(i) - band / 2).round(2), y: PAD[:top], width: band.round(2), height: plot_h,
          fill: "transparent",
          data: {
            chart_target: "band", index: i,
            visitors: point.visitors, pageviews: point.pageviews
          }
        )
      end
    )
  end

  def tooltip_element(points, interval, volume_label)
    labels = points.map { |p| bucket_label(p.bucket, interval) }

    tag.div(
      class: "pointer-events-none absolute hidden card px-3 py-2 text-xs z-10",
      data: { chart_target: "tooltip", labels: labels.to_json, volume_label: volume_label.downcase }
    )
  end

  def bucket_label(time, interval)
    case interval
    when "hour"  then time.strftime("%-d %b, %H:%M")
    when "week"  then "Week of #{time.strftime('%-d %b %Y')}"
    when "month" then time.strftime("%B %Y")
    else time.strftime("%a %-d %b %Y")
    end
  end

  def chart_description(points, volume_label)
    "Visitors and #{volume_label.downcase} over #{points.size} intervals, " \
      "peaking at #{points.map(&:visitors).max} visitors."
  end

  # Every plotted point, as a table, for anyone not reading the picture.
  def sr_only_data_table(points, interval, volume_label)
    tag.div(class: "sr-only") do
      tag.table do
        safe_join([
          tag.caption("Visitors and #{volume_label.downcase} per #{interval}"),
          tag.thead(tag.tr(safe_join([
            tag.th(interval.to_s.capitalize, scope: "col"),
            tag.th("Visitors", scope: "col"),
            tag.th(volume_label, scope: "col")
          ]))),
          tag.tbody(safe_join(points.map do |point|
            tag.tr(safe_join([
              tag.th(bucket_label(point.bucket, interval), scope: "row"),
              tag.td(point.visitors),
              tag.td(point.pageviews)
            ]))
          end))
        ])
      end
    end
  end
end
