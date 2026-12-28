# frozen_string_literal: true

module ActiveRecord
  # Active Record \Timestamp
  # ========================
  #
  # Active Record automatically timestamps create and update operations if the
  # table has fields named `created_at/created_on` or
  # `updated_at/updated_on`.
  #
  # Timestamping can be turned off by setting:
  #
  # ```
  # config.active_record.record_timestamps = false
  # ```
  #
  # Timestamps are in UTC by default but you can use the local timezone by setting:
  #
  # ```
  # config.active_record.default_timezone = :local
  # ```
  #
  # Time Zone aware attributes
  # --------------------------
  #
  # Active Record keeps all the `datetime` and `time` columns
  # timezone aware. By default, these values are stored in the database as UTC
  # and converted back to the current `Time.zone` when pulled from the database.
  #
  # This feature can be turned off completely by setting:
  #
  # ```
  # config.active_record.time_zone_aware_attributes = false
  # ```
  #
  # You can also specify that only `datetime` columns should be time-zone
  # aware (while `time` should not) by setting:
  #
  # ```
  # ActiveRecord::Base.time_zone_aware_types = [:datetime]
  # ```
  #
  # You can also add database-specific timezone aware types. For example, for PostgreSQL:
  #
  # ```
  # ActiveRecord::Base.time_zone_aware_types += [:tsrange, :tstzrange]
  # ```
  #
  # Finally, you can indicate specific attributes of a model for which time zone
  # conversion should not applied, for instance by setting:
  #
  # ```
  # class Topic < ActiveRecord::Base
  #   self.skip_time_zone_conversion_for_attributes = [:written_on]
  # end
  # ```
  module Timestamp
    extend ActiveSupport::Concern

    included do
      class_attribute :record_timestamps, default: true
    end

    def initialize_dup(other) # :nodoc:
      super
      clear_timestamp_attributes
    end

    module ClassMethods # :nodoc:
      def touch_attributes_with_time(*names, time: nil)
        names = names.map(&:to_s)
        names = names.map { |name| attribute_aliases[name] || name }
        attribute_names = timestamp_attributes_for_update_in_model
        attribute_names |= names
        attribute_names.index_with(time || current_time_from_proper_timezone)
      end

      def touch_attributes_for_option(touch)
        return {} unless touch

        names = touch == true ? [] : Array.wrap(touch).dup
        options = names.extract_options!
        touch_attributes_with_time(*names, **options)
      end

      def timestamp_attributes_for_create_in_model
        mapped_table.timestamp_attributes_for_create_in_model
      end

      def timestamp_attributes_for_update_in_model
        mapped_table.timestamp_attributes_for_update_in_model
      end

      def all_timestamp_attributes_in_model
        mapped_table.all_timestamp_attributes_in_model
      end

      def current_time_from_proper_timezone
        with_connection { |c| c.default_timezone == :utc ? Time.now.utc : Time.now }
      end

      def timestamp_attributes_for_create
        ["created_at", "created_on"].map! { |name| attribute_aliases[name] || name }
      end

      def timestamp_attributes_for_update
        ["updated_at", "updated_on"].map! { |name| attribute_aliases[name] || name }
      end
    end

  private
    def init_internals
      super
      @_touch_record = nil
    end

    def _create_record
      if record_timestamps
        current_time = current_time_from_proper_timezone

        all_timestamp_attributes_in_model.each do |column|
          _write_attribute(column, current_time) unless _read_attribute(column)
        end
      end

      super
    end

    def _update_record
      record_update_timestamps

      super
    end

    def create_or_update(touch: true, **)
      @_touch_record = touch
      super
    end

    def record_update_timestamps
      if @_touch_record && should_record_timestamps?
        current_time = nil

        timestamp_attributes_for_update_in_model.each do |column|
          next if will_save_change_to_attribute?(column)
          current_time ||= current_time_from_proper_timezone
          _write_attribute(column, current_time)
        end
      end

      yield if block_given?
    end

    def should_record_timestamps?
      record_timestamps && (!partial_updates? || has_changes_to_save?)
    end

    def timestamp_attributes_for_create_in_model
      self.class.timestamp_attributes_for_create_in_model
    end

    def timestamp_attributes_for_update_in_model
      self.class.timestamp_attributes_for_update_in_model
    end

    def all_timestamp_attributes_in_model
      self.class.all_timestamp_attributes_in_model
    end

    def current_time_from_proper_timezone
      self.class.current_time_from_proper_timezone
    end

    def max_updated_column_timestamp
      timestamp_attributes_for_update_in_model
        .filter_map { |attr| (v = self[attr]) && (v.is_a?(::Time) ? v : v.to_time) }
        .max
    end

    # Clear attributes and changed_attributes
    def clear_timestamp_attributes
      all_timestamp_attributes_in_model.each do |attribute_name|
        if self[attribute_name]
          self[attribute_name] = nil
          clear_attribute_change(attribute_name)
        end
      end
    end
  end
end
