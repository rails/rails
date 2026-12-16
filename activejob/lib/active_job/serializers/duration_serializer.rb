# frozen_string_literal: true

require "active_support/duration"

module ActiveJob
  module Serializers
    class DurationSerializer < ObjectSerializer # :nodoc:
      def serialize(duration)
        # Ideally duration.parts would be wrapped in an array before passing to Arguments.serialize,
        # but we continue passing the bare hash for backwards compatibility:
        super("value" => Arguments.serialize_argument(duration.value), "parts" => Arguments.serialize(duration.parts.to_a))
      end

      def deserialize(hash)
        value = Arguments.deserialize([hash["value"]]).first
        parts = Arguments.deserialize(hash["parts"].to_h)
        # `parts` is originally a hash, but will have been flattened to an array by Arguments.serialize
        klass.new(value, parts.to_h)
      end

      def klass
        ActiveSupport::Duration
      end
    end
  end
end
