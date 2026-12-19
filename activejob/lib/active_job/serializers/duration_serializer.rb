# frozen_string_literal: true

require "bigdecimal"
require "active_support/duration"

module ActiveJob
  module Serializers
    class DurationSerializer < ObjectSerializer # :nodoc:
      def serialize(duration)
        value = duration.value
        # A BigDecimal is stored as the String JSON already turned it into, so older versions can read the payload.
        value = value.to_s if value.is_a?(BigDecimal)
        # Ideally duration.parts would be wrapped in an array before passing to Arguments.serialize,
        # but we continue passing the bare hash for backwards compatibility:
        super("value" => value, "parts" => Arguments.serialize(duration.parts.to_a))
      end

      def deserialize(hash)
        value = hash["value"]
        # A String value is a BigDecimal, including in payloads written by older versions.
        value = BigDecimal(value, exception: false) || value if value.is_a?(String)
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
