require "rails_helper"

RSpec.describe Analytics::Query::Parser do
  def parse(text) = described_class.parse(text)
  def series(text) = parse(text).value!.series

  describe "Success" do
    it "reads one series per line" do
      lines = series("visitors\npageviews")

      expect(lines.map(&:source)).to eq(%w[visitors pageviews])
      expect(lines.map(&:expression)).to all(be_a(Analytics::Query::Ast::Metric))
    end

    it "also separates series with semicolons" do
      expect(series("visitors; pageviews; sessions").size).to eq(3)
    end

    it "reads a selector into Analytics::Filters' own keys, properties included" do
      metric = series('visitors{country="DE", props.plan="pro"}').first.expression

      expect(metric.name).to eq("visitors")
      expect(metric.filters).to eq("country" => "DE", "props:plan" => "pro")
    end

    it "keeps a label apart from the source" do
      line = series('rate(visitors{event="Signup"}, visitors) as "Signup rate"').first

      expect(line.label).to eq("Signup rate")
      expect(line.source).to eq('rate(visitors{event="Signup"}, visitors)')
    end

    it "accepts single quotes and escapes inside strings" do
      call = series(%q{funnel('Say \'hi\'') as "A \"quoted\" label"}).first

      expect(call.expression.args.first.value).to eq("Say 'hi'")
      expect(call.label).to eq('A "quoted" label')
    end

    it "gives * and / precedence over + and -" do
      expression = series("visitors + pageviews * 2").first.expression

      expect(expression.operator).to eq("+")
      expect(expression.right.operator).to eq("*")
    end

    it "lets brackets and calls wrap across lines without starting a new series" do
      lines = series("rate(\n  visitors{event=\"Signup\"},\n  visitors\n)\npageviews")

      expect(lines.size).to eq(2)
      expect(lines.first.expression.name).to eq("rate")
    end

    it "ignores comments and blank lines" do
      expect(series("# traffic\n\nvisitors # people\n\n").map(&:source)).to eq(["visitors"])
    end

    it "reads integers and decimals" do
      expression = series("visitors * 1.5 + 2").first.expression

      expect(expression.left.right.value).to eq(1.5)
      expect(expression.right.value).to eq(2)
    end

    it "reads unary minus" do
      expect(series("-visitors").first.expression).to be_a(Analytics::Query::Ast::Negate)
    end
  end

  describe "Failure" do
    {
      "" => "The query is empty.",
      "   \n  " => "The query is empty.",
      "visitors{country=\"DE\"" => "Expected a closing }",
      "visitors visitors" => "Expected a new line or ;",
      "\"never closed" => "never closed",
      "visitors{country=DE}" => "Expected a quoted value",
      "visitors{country=\"DE\", country=\"FR\"}" => "filtered twice",
      "visitors as" => "a quoted label",
      "visitors as \"  \"" => "cannot be empty",
      "rate(visitors" => "a closing )",
      "visitors @ 2" => "Unexpected character",
      "* visitors" => "Expected a metric, a function or a number",
      "visitors * #{"9" * 400}" => "Numbers in a query are at most",
      "visitors * 1000000000001" => "Numbers in a query are at most"
    }.each do |text, message|
      it "refuses #{text.inspect}" do
        result = parse(text)

        expect(result).to be_failure
        expect(result.failure.message).to include(message)
      end
    end

    it "points at where the problem is" do
      expect(parse("visitors\npageviews pageviews").failure.position).to eq(19)
    end

    it "refuses a query longer than the stored column allows" do
      expect(parse("visitors\n" * 300).failure.message).to include("longer than 2000")
    end

    it "refuses nesting deep enough to threaten the stack" do
      expect(parse("#{'(' * 40}visitors#{')' * 40}").failure.message).to include("nested too deeply")
    end
  end
end
