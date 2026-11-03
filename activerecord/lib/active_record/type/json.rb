# frozen_string_literal: true

require "active_support/json"

module ActiveRecord
  module Type
    class Json < ActiveModel::Type::Value
      include ActiveModel::Type::Helpers::Mutable

      def type
        :json
      end

      def deserialize(value)
        return value unless value.is_a?(::String)
        begin
          ActiveSupport::JSON.decode(value)
        rescue JSON::ParserError => e
          # NOTE: This may hide json with duplicate keys. We don't really want to just ignore it
          # but it's the best we can do in order to still allow updating columns that somehow already
          # contain invalid json from some other source.
          # See https://github.com/rails/rails/pull/55536
          ActiveSupport.error_reporter.report(e, source: "application.active_record")
          nil
        end
      end

      def serialize(value)
        ActiveSupport::JSON::Encoding.encode_without_escape(value) unless value.nil?
      end

      #: (top, top) -> bool
      def changed_in_place?(raw_old_value, new_value)
        old_value = deserialize(raw_old_value)
        old_value != new_value && old_value != cast(new_value)
      end

      def accessor
        ActiveRecord::Store::StringKeyedHashAccessor
      end
    end
  end
end
