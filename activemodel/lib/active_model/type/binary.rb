# frozen_string_literal: true

require "active_support/core_ext/object/json"

module ActiveModel
  module Type
    # Active Model \Binary \Type
    # ==========================
    #
    # Attribute type for representation of binary data. This type is registered
    # under the `:binary` key.
    #
    # Non-string values are coerced to strings using their `to_s` method.
    class Binary < Value
      def type
        :binary
      end

      #: () -> bool
      def binary?
        true
      end

      def cast(value)
        if value.is_a?(Data)
          value.to_s
        else
          value = super
          value = value.b if ::String === value && value.encoding != Encoding::BINARY
          value
        end
      end

      def serialize(value)
        return if value.nil?
        Data.new(super)
      end

      #: (top, top) -> bool
      def changed_in_place?(raw_old_value, value)
        old_value = deserialize(raw_old_value)
        old_value != value
      end

      class Data # :nodoc:
        def initialize(value)
          value = value.to_s
          value = value.b unless value.encoding == Encoding::BINARY
          @value = value
        end

        def to_s
          @value
        end
        alias_method :to_str, :to_s

        def as_json(options = nil)
          @value.as_json(options)
        end

        def hex
          @value.unpack1("H*")
        end

        def ==(other)
          other == to_s || super
        end
      end
    end
  end
end
