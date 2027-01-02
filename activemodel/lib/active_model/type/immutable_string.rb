# frozen_string_literal: true

require "active_model/type/string"

module ActiveModel
  module Type
    # Active Model \ImmutableString \Type
    # ===================================
    #
    # Attribute type to represent immutable strings. It casts incoming values to
    # frozen strings.
    #
    # ```
    # class Person
    #   include ActiveModel::Attributes
    #
    #   attribute :name, :immutable_string
    # end
    #
    # person = Person.new
    # person.name = 1
    #
    # person.name # => "1"
    # person.name.frozen? # => true
    # ```
    #
    # This class is a specialization of ActiveModel::Type::String. It performs
    # coercion in the same way, and can be configured in the same way. However,
    # since its values are frozen, dirty tracking doesn't have to account for
    # in-place mutation.
    class ImmutableString < String
      include Helpers::Immutable

      # Values from the database aren't shared with the application, so they can
      # be frozen without copying them first.
      def deserialize(value) # :nodoc:
        value.is_a?(::String) ? value.freeze : super
      end

      def to_immutable_string # :nodoc:
        self
      end

      private
        def cast_value(value)
          case value
          when true then @true
          when false then @false
          else
            # `to_s` may return a string that the caller still holds, such as
            # `value` itself, so freeze a copy of it.
            string = value.to_s
            string.frozen? ? string : string.dup.freeze
          end
        end
    end
  end
end
