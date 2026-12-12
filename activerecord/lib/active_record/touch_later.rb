# frozen_string_literal: true

module ActiveRecord
  # Active Record Touch Later
  # =========================
  module TouchLater # :nodoc:
    DeferredTouch = Data.define(:state, :attributes, :time, :previous)
    private_constant :DeferredTouch

    def before_committed!
      deferred_touch = pending_deferred_touch
      if deferred_touch&.attributes.present? && persisted?
        @_skip_dirty_tracking = true
        touch(time: deferred_touch.time)
      end
      super
    end

    def touch_later(*names) # :nodoc:
      _raise_record_not_touched_error unless persisted?

      attributes = pending_deferred_touch&.attributes || timestamp_attributes_for_update_in_model
      attributes |= names.map! { |name| resolve_alias(name.to_s) } unless names.empty?
      time = current_time_from_proper_timezone

      self.class.with_connection do |connection|
        record_deferred_touch(connection.current_transaction.state, attributes, time)
        surreptitiously_touch(attributes, time)
        connection.add_transaction_record(self)
      end
      @_new_record_before_last_commit ||= false

      # touch the parents as we are not calling the after_save callbacks
      self.class.reflect_on_all_associations.each do |r|
        if touch = r.options[:touch]
          if r.macro == :belongs_to
            ActiveRecord::Associations::Builder::BelongsTo.touch_record(self, :attribute_change_to_be_saved, r.name, touch)
          elsif r.macro == :has_one
            ActiveRecord::Associations::Builder::HasOne.touch_record(self, r.name, touch)
          end
        end
      end
    end

    def touch(*names, time: nil) # :nodoc:
      if (attributes = pending_deferred_touch&.attributes).present?
        result = super(*(names | attributes), time: time)
        self.class.with_connection do |connection|
          if connection.open_transactions > 1
            # The immediate touch can be rolled back while an earlier deferred touch still applies.
            record_deferred_touch(connection.current_transaction.state, nil, nil)
          else
            @_deferred_touch = nil
          end
        end
        result
      else
        super
      end
    end

    private
      def init_internals
        super
        @_deferred_touch = nil
      end

      def record_deferred_touch(state, attributes, time)
        previous = @_deferred_touch
        previous = previous.previous if previous && previous.state == state
        @_deferred_touch = if attributes || previous
          DeferredTouch.new(state, attributes, time, previous)
        end
      end

      def pending_deferred_touch
        # Released savepoints can still be rolled back by an enclosing transaction.
        while @_deferred_touch&.state&.rolledback?
          @_deferred_touch = @_deferred_touch.previous
        end
        @_deferred_touch
      end

      def surreptitiously_touch(attr_names, time)
        attr_names.each do |attr_name|
          _write_attribute(attr_name, time)
          clear_attribute_change(attr_name)
        end
      end
  end
end
