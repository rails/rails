# frozen_string_literal: true

module ActiveRecord
  module Type
    class Serialized < ActiveSupport::Delegation::DelegateClass(ActiveModel::Type::Value) # :nodoc:
      undef to_yaml if method_defined?(:to_yaml)

      include ActiveModel::Type::Helpers::Mutable
      include QueryPredicates::Decorator

      attr_reader :subtype, :coder

      def initialize(subtype, coder, comparable: false, default: nil)
        @subtype = subtype
        @coder = coder
        @comparable = comparable
        @default = default
        super(subtype)
      end

      def deserialize(value)
        if default_value?(value)
          value
        else
          coder.load(super)
        end
      end

      def serialize(value)
        return if value.nil?
        # When the value matches the coder's empty value we normally persist
        # +nil+ (so a nullable column stays NULL). But if the column has a
        # non-null database default, collapsing to NULL would either violate a
        # NOT NULL constraint or silently discard the default, so serialize the
        # value normally instead. See rails/rails#46351.
        unless default_value?(value) && @default.nil?
          super coder.dump(value)
        end
      end

      define_method(:inspect, Kernel.instance_method(:inspect))

      def changed_in_place?(raw_old_value, value)
        return false if value.nil?

        if @comparable
          return deserialize(raw_old_value) != value
        end

        raw_new_value = encoded(value)

        return true if raw_old_value.nil? != raw_new_value.nil?

        if subtype.mutable?
          subtype.changed_in_place?(raw_old_value, raw_new_value)
        else
          raw_old_value != subtype.serialize(raw_new_value)
        end
      end

      def accessor
        ActiveRecord::Store::IndifferentHashAccessor
      end

      def assert_valid_value(value)
        if coder.respond_to?(:assert_valid_value)
          coder.assert_valid_value(value, action: "serialize")
        end
      end

      def force_equality?(value)
        coder.respond_to?(:object_class) && value.is_a?(coder.object_class)
      end

      def serialized? # :nodoc:
        true
      end

      def ==(other)
        self.class == other.class &&
          subtype == other.subtype &&
          coder == other.coder
      end
      alias eql? ==

      def hash
        [self.class, subtype, coder].hash
      end

      def freezable? # :nodoc:
        false
      end

      private
        # Prevent Ruby 4.0 "delegator does not forward private method" warning.
        # Kernel#inspect calls instance_variables_to_inspect which, without this,
        # triggers Delegator#respond_to_missing? for a private method.
        define_method(:instance_variables_to_inspect, Kernel.instance_method(:instance_variables))

        def default_value?(value)
          value == coder.load(nil)
        end

        def encoded(value)
          return if default_value?(value)
          payload = coder.dump(value)
          if payload && @subtype.binary?
            ActiveModel::Type::Binary::Data.new(payload)
          else
            payload
          end
        end
    end
  end
end
