# frozen_string_literal: true

module ActiveRecord
  # Active Record Touch Later
  # =========================
  module TouchLater # :nodoc:
    def initialize_dup(other) # :nodoc:
      super
      @_deferred_touch = nil
    end

    def before_committed!
      deferred_touch = pending_deferred_touch
      if deferred_touch&.originals.present? && persisted?
        apply_deferred_touch(deferred_touch)
      end
      super
    end

    def committed!(**) # :nodoc:
      @_deferred_touch = nil
      super
    end

    def rolledback!(**) # :nodoc:
      restore_touched_attributes
      super
    ensure
      # A record still frozen is restored later, along with its deletion.
      forget_rolledback_touches unless frozen?
    end

    def touch_later(*names) # :nodoc:
      _raise_record_not_touched_error unless persisted?

      attributes = pending_deferred_touch&.originals.presence&.keys || timestamp_attributes_for_update_in_model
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
      if (attributes = pending_deferred_touch&.originals&.keys).present?
        result = super(*(names | attributes), time: time)
        # The immediate touch can be rolled back while an earlier deferred touch still applies.
        self.class.with_connection do |connection|
          record_deferred_touch(connection.current_transaction.state, [], nil)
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
        @_applying_deferred_touch = false
      end

      def record_deferred_touch(state, attr_names, time)
        originals = attr_names.index_with { |attr_name| @attributes[attr_name] }
        @_deferred_touch = DeferredTouch.new(state, originals, time, @_deferred_touch)
      end

      def pending_deferred_touch
        # Not restored yet if a rollback callback of another record touches this one.
        restore_touched_attributes
        forget_rolledback_touches
        @_deferred_touch
      end

      def restore_touched_attributes
        @_deferred_touch&.restore(@attributes) unless frozen?
      end

      def forget_rolledback_touches
        @_deferred_touch = @_deferred_touch.previous while @_deferred_touch&.rolledback?
      end

      def apply_deferred_touch(deferred_touch)
        @_skip_dirty_tracking = true
        @_applying_deferred_touch = true
        touch(time: deferred_touch.time)
      ensure
        @_applying_deferred_touch = false
      end

      # `touch_later` has already touched the associations.
      def applying_deferred_touch?
        @_applying_deferred_touch
      end

      def surreptitiously_touch(attr_names, time)
        attr_names.each do |attr_name|
          _write_attribute(attr_name, time)
          clear_attribute_change(attr_name)
        end
      end
  end

  # `originals` are the attributes that writing `time` replaced, by name.
  # An entry without them marks the earlier touches as applied.
  DeferredTouch = Data.define(:state, :originals, :time, :previous) do # :nodoc:
    def rolledback?
      # Released savepoints can still be rolled back by an enclosing transaction.
      state&.rolledback?
    end

    def restore(attributes)
      deferred_touch = self
      while deferred_touch&.rolledback?
        deferred_touch.restore_originals(attributes)
        deferred_touch = deferred_touch.previous
      end
    end

    def restore_originals(attributes)
      originals.each do |name, original|
        attribute = attributes[name]
        # Leave an attribute that has been saved or reloaded since the touch.
        next unless original.with_value_from_user(time).value == attribute.original_value

        attributes[name] = attribute.changed? ? original.with_value_from_user(attribute.value) : original
      end
    end
  end
end
