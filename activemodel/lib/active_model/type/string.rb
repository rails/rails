# frozen_string_literal: true

module ActiveModel
  module Type
    # Active Model \String \Type
    # ==========================
    #
    # Attribute type for strings. It is registered under the `:string` key.
    #
    # Values are coerced to strings using their `to_s` method. Boolean values
    # are treated differently, however: `true` will be cast to `"t"` and
    # `false` will be cast to `"f"`.
    #
    # String values are copied into mutable strings, so dirty tracking has to
    # check whether a string has been changed in place. See
    # ActiveModel::Type::ImmutableString for the counterpart that casts to frozen
    # strings.
    class String < Value
      def initialize(**args)
        @true  = -(args.delete(:true)&.to_s  || "t")
        @false = -(args.delete(:false)&.to_s || "f")
        super
      end

      def type
        :string
      end

      def serialize(value)
        case value
        when ::Numeric, ::Symbol, ActiveSupport::Duration then value.to_s
        when true then @true
        when false then @false
        else super
        end
      end

      def serialize_cast_value(value) # :nodoc:
        value
      end

      def changed_in_place?(raw_old_value, new_value)
        if new_value.is_a?(::String)
          raw_old_value != new_value
        end
      end

      def to_immutable_string # :nodoc:
        ImmutableString.new(
          true: @true,
          false: @false,
          limit: limit,
          precision: precision,
          scale: scale,
        )
      end

      def as_schema_json
        super.merge!("true" => @true, "false" => @false)
      end

      def init_from_schema_json(coder, references)
        super
        @true = coder["true"]
        @false = coder["false"]
      end

      private
        def cast_value(value)
          case value
          when ::String then ::String.new(value)
          when true then @true
          when false then @false
          else value.to_s
          end
        end
    end
  end
end
