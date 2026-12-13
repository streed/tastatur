module Analytics
  module Query
    # The parsed shape of a chart query. Built by Analytics::Query::Parser,
    # checked and evaluated by Analytics::Query::Run. Nothing here touches the
    # database: a funnel is still only a name, and a metric's filters are still
    # only words, until Run resolves them.
    module Ast
      class Node < Dry::Struct
        # Where in the source this node starts, for error messages.
        attribute :position, Types::Strict::Integer
      end

      # A bare number: the 100 in `x * 100`, the 7 in `rolling(x, 7)`.
      class Number < Node
        attribute :value, Types::Strict::Float | Types::Strict::Integer
      end

      # A quoted string. Only ever a function argument — a funnel's name.
      class Text < Node
        attribute :value, Types::Strict::String
      end

      # One of the base metrics, with its filters: `visitors{country="DE"}`.
      # `filters` uses Analytics::Filters' own keys ("country", "props:plan"),
      # so the selector and the dashboard filter bar share one vocabulary.
      class Metric < Node
        attribute :name, Types::Strict::String
        attribute :filters, Types::Strict::Hash.map(Types::Strict::String, Types::Strict::String)
      end

      class Call < Node
        attribute :name, Types::Strict::String
        attribute :args, Types::Strict::Array.of(Types.Instance(Node))
      end

      class Binary < Node
        attribute :operator, Types::Strict::String.enum("+", "-", "*", "/")
        attribute :left, Types.Instance(Node)
        attribute :right, Types.Instance(Node)
      end

      class Negate < Node
        attribute :operand, Types.Instance(Node)
      end

      # One line of the chart: an expression and what to call it. `source` is
      # the expression's own text, which is the label when no `as` is given.
      class Series < Dry::Struct
        attribute :expression, Types.Instance(Node)
        attribute? :label, Types::Strict::String.optional
        attribute :source, Types::Strict::String
      end

      class Program < Dry::Struct
        attribute :series, Types::Strict::Array.of(Types.Instance(Series))
      end
    end
  end
end
