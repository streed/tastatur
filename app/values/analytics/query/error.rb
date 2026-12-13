module Analytics
  module Query
    # Why a query could not be charted, in words meant for the person who wrote
    # it. `position` is the 0-based character offset the problem starts at,
    # when there is one, so the editor can point at it.
    class Error < Dry::Struct
      attribute :message, Types::Strict::String
      attribute? :position, Types::Strict::Integer.optional

      def to_s
        position ? "#{message} (at character #{position + 1})" : message
      end
    end
  end
end
