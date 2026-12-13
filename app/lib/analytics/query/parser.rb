module Analytics
  module Query
    # Turns the text of a chart query into an Ast::Program.
    #
    #   program  := series ((NEWLINE | ";") series)*
    #   series   := expr ("as" STRING)?
    #   expr     := term (("+" | "-") term)*
    #   term     := unary (("*" | "/") unary)*
    #   unary    := "-" unary | primary
    #   primary  := NUMBER | STRING | "(" expr ")"
    #             | NAME "(" (expr ("," expr)*)? ")"      a function call
    #             | NAME ("{" filter ("," filter)* "}")?  a metric
    #   filter   := NAME ("." NAME)? "=" STRING           country="DE", props.plan="pro"
    #
    # Newlines separate series except inside brackets, so a long call can wrap.
    # `#` starts a comment that runs to the end of the line.
    #
    # Only syntax is decided here. Whether `rolling` takes two arguments, or a
    # funnel by that name exists, is Run's business: it knows the site.
    class Parser
      include Dry::Monads[:result]

      MAX_LENGTH = 2_000
      MAX_DEPTH = 24
      MAX_NUMBER = 1e12

      Token = Struct.new(:type, :value, :position)

      # Raised inside the parser only, and always rescued by #parse, which
      # turns it into a Failure. It is how a recursive descent unwinds.
      class Abort < StandardError
        attr_reader :position

        def initialize(message, position)
          super(message)
          @position = position
        end
      end

      def self.parse(text) = new(text).parse

      def initialize(text)
        @text = text.to_s
      end

      def parse
        return Failure(Error.new(message: "The query is empty.")) if @text.strip.empty?
        if @text.length > MAX_LENGTH
          return Failure(Error.new(message: "The query is longer than #{MAX_LENGTH} characters."))
        end

        @tokens = tokenize
        @index = 0
        @depth = 0
        Success(program)
      rescue Abort => e
        Failure(Error.new(message: e.message, position: e.position))
      end

      private

      # --- Tokens -------------------------------------------------------------

      PUNCTUATION = %w[( ) { } , = + - * / . ;].freeze

      def tokenize
        tokens = []
        nesting = 0
        i = 0

        while i < @text.length
          char = @text[i]

          case char
          when "\n"
            tokens << Token.new(:newline, "\n", i) if nesting.zero?
            i += 1
          when /\s/
            i += 1
          when "#"
            i += 1 while i < @text.length && @text[i] != "\n"
          when /[A-Za-z_]/
            start = i
            i += 1 while i < @text.length && @text[i].match?(/[A-Za-z0-9_]/)
            tokens << Token.new(:name, @text[start...i], start)
          when /[0-9]/
            start = i
            i += 1 while i < @text.length && @text[i].match?(/[0-9]/)
            if @text[i] == "." && @text[i + 1].to_s.match?(/[0-9]/)
              i += 1
              i += 1 while i < @text.length && @text[i].match?(/[0-9]/)
            end
            literal = @text[start...i]
            value = literal.include?(".") ? literal.to_f : literal.to_i
            # A 400-digit literal is Infinity as a float, and Infinity times a
            # zero-visitor day is NaN, which no chart can draw. Nothing a chart
            # needs to multiply by is anywhere near this.
            raise Abort.new("Numbers in a query are at most #{MAX_NUMBER.to_i}.", start) if value > MAX_NUMBER
            tokens << Token.new(:number, value, start)
          when "\"", "'"
            start = i
            value, i = string_at(i)
            tokens << Token.new(:string, value, start)
          when *PUNCTUATION
            nesting += 1 if "({".include?(char)
            nesting -= 1 if ")}".include?(char) && nesting.positive?
            tokens << Token.new(char == ";" ? :newline : char, char, i)
            i += 1
          else
            raise Abort.new("Unexpected character #{char.inspect}.", i)
          end
        end

        tokens << Token.new(:end, nil, @text.length)
      end

      # A quoted string, either quote, with \" \' and \\ escapes. Returns the
      # value and the index after the closing quote.
      def string_at(start)
        quote = @text[start]
        i = start + 1
        value = +""

        while i < @text.length
          char = @text[i]
          if char == "\\" && i + 1 < @text.length
            value << @text[i + 1]
            i += 2
          elsif char == quote
            return [value, i + 1]
          elsif char == "\n"
            break
          else
            value << char
            i += 1
          end
        end

        raise Abort.new("This string is never closed — add a #{quote}.", start)
      end

      # --- Grammar ------------------------------------------------------------

      def program
        series = []
        loop do
          skip_newlines
          break if peek.type == :end

          series << series_line
          unless %i[newline end].include?(peek.type)
            raise Abort.new("Expected a new line or ; before #{describe(peek)}.", peek.position)
          end
        end

        raise Abort.new("The query has no series in it.", 0) if series.empty?

        Ast::Program.new(series: series)
      end

      def series_line
        start = peek.position
        expression = expr
        source = @text[start...previous_end].strip
        label = nil

        if name?("as")
          advance
          label = expect(:string, "a quoted label after `as`").value
          raise Abort.new("A label cannot be empty.", previous.position) if label.strip.empty?
        end

        Ast::Series.new(expression: expression, label: label&.strip&.first(80), source: source)
      end

      def expr
        nested do
          node = term
          while %w[+ -].include?(peek.type)
            operator = advance
            node = Ast::Binary.new(operator: operator.value, left: node, right: term, position: operator.position)
          end
          node
        end
      end

      def term
        node = unary
        while %w[* /].include?(peek.type)
          operator = advance
          node = Ast::Binary.new(operator: operator.value, left: node, right: unary, position: operator.position)
        end
        node
      end

      def unary
        return primary unless peek.type == "-"

        token = advance
        Ast::Negate.new(operand: nested { unary }, position: token.position)
      end

      def primary
        token = peek

        case token.type
        when :number
          advance
          Ast::Number.new(value: token.value, position: token.position)
        when :string
          advance
          Ast::Text.new(value: token.value, position: token.position)
        when "("
          advance
          node = expr
          expect(")", "a closing )")
          node
        when :name
          advance
          peek.type == "(" ? call(token) : metric(token)
        else
          raise Abort.new("Expected a metric, a function or a number, found #{describe(token)}.", token.position)
        end
      end

      def call(name)
        expect("(", "(")
        args = []

        unless peek.type == ")"
          args << expr
          while peek.type == ","
            advance
            args << expr
          end
        end

        expect(")", "a closing ) or a , before the next argument")
        Ast::Call.new(name: name.value, args: args, position: name.position)
      end

      def metric(name)
        filters = {}

        if peek.type == "{"
          advance
          loop do
            key, position = filter_key
            expect("=", "= after #{key.delete_prefix(Filters::PROPERTY_PREFIX)}")
            value = expect(:string, "a quoted value").value
            raise Abort.new("#{key} is filtered twice in one selector.", position) if filters.key?(key)

            filters[key] = value
            break unless peek.type == ","

            advance
          end
          expect("}", "a closing } or a , before the next filter")
        end

        Ast::Metric.new(name: name.value, filters: filters, position: name.position)
      end

      # `country`, or `props.plan` — returned in Analytics::Filters' spelling.
      def filter_key
        token = expect(:name, "a filter name such as country or props.plan")
        return [token.value, token.position] unless token.value == "props" && peek.type == "."

        advance
        property = expect(:name, "a property name after props.")
        ["#{Filters::PROPERTY_PREFIX}#{property.value}", token.position]
      end

      # --- Plumbing -----------------------------------------------------------

      # Depth is bounded so a pathological query fails with a message rather
      # than exhausting the stack.
      def nested
        @depth += 1
        raise Abort.new("The query is nested too deeply.", peek.position) if @depth > MAX_DEPTH

        yield
      ensure
        @depth -= 1
      end

      def peek = @tokens[@index]
      def previous = @tokens[@index - 1]

      def previous_end
        token = previous
        return token.position + 1 unless %i[name number string].include?(token.type)

        # Strings are recorded at their opening quote; find the closing one.
        token.type == :string ? string_at(token.position).last : token.position + token.value.to_s.length
      end

      def advance
        token = @tokens[@index]
        @index += 1 unless token.type == :end
        token
      end

      def name?(word) = peek.type == :name && peek.value == word

      def expect(type, what)
        return advance if peek.type == type

        raise Abort.new("Expected #{what}, found #{describe(peek)}.", peek.position)
      end

      def skip_newlines
        advance while peek.type == :newline
      end

      def describe(token)
        case token.type
        when :end then "the end of the query"
        when :newline then "the end of the line"
        when :string then "the text #{token.value.inspect}"
        when :name, :number then "`#{token.value}`"
        else "`#{token.value}`"
        end
      end
    end
  end
end
