require "rails_helper"

# The builder's rows and the query text must say the same thing in both
# directions. query_builder_controller.js writes the same text as
# Builder.line_to_query does; these shapes are the contract between them, so a
# change to one side that is not made to the other shows up here as a query
# that no longer reopens as the rows that wrote it.
RSpec.describe Analytics::Query::Builder do
  def line(**attrs) = described_class::Line.new(transform: "", **attrs)

  describe ".line_to_query" do
    {
      { measure: "visitors" } => "visitors",
      { measure: "pageviews", filter_dimension: "country", filter_value: "DE" } => 'pageviews{country="DE"}',
      { measure: "events", event: "Signup" } => 'events{event="Signup"}',
      { measure: "events", event: "Signup", filter_dimension: "device", filter_value: "mobile" } =>
        'events{event="Signup", device="mobile"}',
      { measure: "event_rate", event: "Signup" } => 'rate(visitors{event="Signup"}, visitors)',
      { measure: "event_rate", event: "Signup", filter_dimension: "country", filter_value: "DE" } =>
        'rate(visitors{event="Signup", country="DE"}, visitors{country="DE"})',
      { measure: "funnel", funnel: "Checkout" } => 'funnel("Checkout")',
      { measure: "funnel_entered", funnel: "Checkout" } => 'funnel_entered("Checkout")',
      { measure: "visitors", transform: "rolling:7" } => "rolling(visitors, 7)",
      { measure: "pageviews", transform: "cumulative" } => "cumulative(pageviews)",
      { measure: "visitors", transform: "previous", label: "Last period" } => 'previous(visitors) as "Last period"',
      { measure: "funnel", funnel: 'Say "hi"' } => 'funnel("Say \"hi\"")'
    }.each do |attrs, query|
      it "writes #{query}" do
        expect(described_class.line_to_query(line(**attrs))).to eq(query)
      end
    end

    it "leaves the filter out until both halves are filled in" do
      expect(described_class.line_to_query(line(measure: "visitors", filter_dimension: "country"))).to eq("visitors")
    end
  end

  describe ".from_query" do
    it "reopens everything the rows can write as the same rows" do
      lines = [
        line(measure: "visitors", label: "People"),
        line(measure: "pageviews", filter_dimension: "country", filter_value: "DE", transform: "rolling:28"),
        line(measure: "events", event: "Signup", transform: "cumulative"),
        line(measure: "event_rate", event: "Signup", filter_dimension: "device", filter_value: "mobile"),
        line(measure: "funnel_completed", funnel: "Checkout", transform: "previous")
      ]

      reopened = described_class.from_query(described_class.to_query(lines))

      expect(reopened.map { |l| l.to_h.compact_blank }).to eq(lines.map { |l| l.to_h.compact_blank })
    end

    # Approximating would silently change the chart the next time the rows
    # wrote over it, so anything the rows cannot say exactly stays text.
    [
      "pageviews / sessions",
      'visitors{country="DE", device="mobile"}',
      'visitors{props.plan="pro"}',
      "rolling(visitors, 3)",
      'rate(visitors{event="Signup"}, visitors{country="DE"})',
      'rate(sessions{event="Signup"}, sessions)',
      "cumulative(rolling(pageviews, 7))",
      "visitors{event=\"Signup\"}"
    ].each do |query|
      it "declines #{query}" do
        expect(described_class.from_query(query)).to be_nil
      end
    end

    it "declines a query that does not parse" do
      expect(described_class.from_query("visitors{")).to be_nil
    end
  end
end
