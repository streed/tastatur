require "rails_helper"

RSpec.describe QueryChartHelper, type: :helper do
  let(:buckets) { (1..3).map { |d| Time.utc(2026, 7, d).in_time_zone("Etc/UTC") } }

  def chart(lines, family: :count)
    Analytics::Query::Chart.new(
      family: family, interval: "day", buckets: buckets, notes: [],
      lines: lines.map { |label, values| Analytics::Query::Chart::Line.new(label: label, values: values) }
    )
  end

  it "says so plainly when there is nothing to plot" do
    expect(helper.query_chart(chart([]))).to include("No data in this period")
  end

  it "draws one stroked path per line, coloured by position" do
    markup = helper.query_chart(chart([["A", [1.0, 2.0, 3.0]], ["B", [3.0, 2.0, 1.0]], ["C", [0.0, 1.0, 0.0]]]))

    QueryChartHelper::COLORS.first(3).each { |color| expect(markup).to include(%(stroke="#{color}")) }
    expect(markup).not_to include(QueryChartHelper::COLORS[3])
  end

  it "names the lines in a legend once there are two or more" do
    expect(helper.query_chart(chart([["Only", [1.0, 2.0, 3.0]]]))).not_to include("<ul")
    expect(helper.query_chart(chart([["One", [1.0, 2.0, 3.0]], ["Two", [1.0, 1.0, 1.0]]])))
      .to include("<ul").and include("One").and include("Two")
  end

  # A nil is "nothing to compute", not zero: the line breaks rather than
  # dropping to the axis.
  it "breaks the line at a missing value" do
    markup = helper.query_chart(chart([["Rate", [10.0, nil, 30.0]]], family: :percent))
    strokes = markup.scan(/<path d="([^"]+)" fill="none"/).flatten

    # Two segments, in each of the two drawings (desktop and phone).
    expect(strokes.size).to eq(4)
    expect(strokes).to all(start_with("M"))
  end

  it "formats the axis, tooltip values and table for the chart's family" do
    markup = helper.query_chart(chart([["Rate", [12.5, 50.0, nil]]], family: :percent))

    expect(markup).to include(">50%<")
    expect(markup).to include("<td>12.5%</td>").and include("<td>–</td>")
    expect(markup).to include(CGI.escapeHTML(%(["12.5%"])))
  end

  it "keeps ticks readable for small fractions" do
    markup = helper.query_chart(chart([["Pages per visit", [0.2, 0.35, 0.4]]], family: :number))

    expect(markup).to include(">0.1<").and include(">0.4<")
  end

  it "carries every point in a visually hidden table" do
    markup = helper.query_chart(chart([["A", [1.0, 2.0, 3.0]]]))

    expect(markup).to include('class="sr-only"')
    expect(markup.scan('scope="row"').size).to eq(3)
    expect(markup).to include("<caption>A per day</caption>")
  end

  it "escapes labels the author typed" do
    markup = helper.query_chart(chart([["<b>x</b>", [1.0, 2.0, 3.0]], ["y", [1.0, 1.0, 1.0]]]))

    expect(markup).not_to include("<b>x</b>")
  end

  it "prints the chart's notes under it" do
    with_note = chart([["A", [1.0, 2.0, 3.0]]]).new(notes: ["Still settling."])

    expect(helper.query_chart(with_note)).to include("Still settling.")
  end

  describe "#funnel_trend_chart" do
    let(:site) { create(:site) }
    let(:funnel) do
      create(:funnel, site: site, steps: (1..8).map { |i| { name: "S#{i}", match_value: "/#{i}" } })
    end
    let(:points) do
      buckets.map do |bucket|
        Analytics::FunnelTimeseries::Point.new(bucket: bucket, steps: [10, 8, 7, 6, 5, 4, 3, 2], settling: bucket == buckets.last)
      end
    end

    it "keeps the conversion line when a long funnel has more steps than a chart has lines" do
      result = helper.funnel_trend_chart(funnel, points, interval: "day")

      expect(result.lines.size).to eq(QueryChartHelper::COLORS.size)
      expect(result.lines.last.label).to eq("8. S8")
      expect(result.lines.last.values).to eq([20.0, 20.0, 20.0])
      expect(result.family).to eq(:percent)
      expect(result.notes.join).to include("last point is still settling")
    end
  end
end
