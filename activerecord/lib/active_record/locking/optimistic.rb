# frozen_string_literal: true

module ActiveRecord
  module Locking
    # What is \Optimistic \Locking
    # ----------------------------
    #
    # Optimistic locking allows multiple users to access the same record for edits, and assumes a minimum of
    # conflicts with the data. It does this by checking whether another process has made changes to a record since
    # it was opened, an ActiveRecord::StaleObjectError exception is thrown if that has occurred
    # and the update is ignored.
    #
    # Check out ActiveRecord::Locking::Pessimistic for an alternative.
    #
    # Usage
    # -----
    #
    # Active Record supports optimistic locking if the `lock_version` field is present. Each update to the
    # record increments the integer column `lock_version` and the locking facilities ensure that records instantiated twice
    # will let the last one saved raise a `StaleObjectError` if the first was also updated. Example:
    #
    # ```
    # p1 = Person.find(1)
    # p2 = Person.find(1)
    #
    # p1.first_name = "Michael"
    # p1.save
    #
    # p2.first_name = "should fail"
    # p2.save # Raises an ActiveRecord::StaleObjectError
    # ```
    #
    # Optimistic locking will also check for stale data when objects are destroyed. Example:
    #
    # ```
    # p1 = Person.find(1)
    # p2 = Person.find(1)
    #
    # p1.first_name = "Michael"
    # p1.save
    #
    # p2.destroy # Raises an ActiveRecord::StaleObjectError
    # ```
    #
    # You're then responsible for dealing with the conflict by rescuing the exception and either rolling back, merging,
    # or otherwise apply the business logic needed to resolve the conflict.
    #
    # This locking mechanism will function inside a single Ruby process. To make it work across all
    # web requests, the recommended approach is to add `lock_version` as a hidden field to your form.
    #
    # This behavior can be turned off by setting `ActiveRecord::Base.lock_optimistically = false`.
    # To override the name of the `lock_version` column, set the `locking_column` class attribute:
    #
    # ```
    # class Person < ActiveRecord::Base
    #   self.locking_column = :lock_person
    # end
    # ```
    #
    module Optimistic
      extend ActiveSupport::Concern

      # Captures the `preserve_lock_version_on_touch` intent on the record at
      # `touch_later` time, since the actual touch is deferred until the
      # transaction commits — by which point the surrounding block has already
      # exited.
      module DeferredTouch # :nodoc:
        def touch_later(*)
          if Optimistic.preserving_lock_version_on_touch? && !_deferred_touch_preserves_lock_version?
            @_lock_version_preserved_in = self.class.with_connection(&:current_transaction).state
          end
          super
        end
      end

      included do
        class_attribute :lock_optimistically, instance_writer: false, default: true
        prepend DeferredTouch
      end

      def self.preserve_lock_version_on_touch # :nodoc:
        prior = ActiveSupport::IsolatedExecutionState[:active_record_preserve_lock_version_on_touch]
        ActiveSupport::IsolatedExecutionState[:active_record_preserve_lock_version_on_touch] = true
        yield
      ensure
        ActiveSupport::IsolatedExecutionState[:active_record_preserve_lock_version_on_touch] = prior
      end

      def self.preserving_lock_version_on_touch? # :nodoc:
        ActiveSupport::IsolatedExecutionState[:active_record_preserve_lock_version_on_touch]
      end

      def locking_enabled? # :nodoc:
        self.class.locking_enabled?
      end

      def initialize_dup(other) # :nodoc:
        super
        _clear_locking_column if locking_enabled?
      end

      private
        def initialize_copy(other)
          super
          @_lock_history = nil if @_lock_history
        end

        def _create_record(attribute_names = self.attribute_names)
          if locking_enabled?
            # We always want to persist the locking version, even if we don't detect
            # a change from the default, since the database might have no default
            attribute_names |= [self.class.locking_column]
          end
          super
        end

        def _increment_row(counters)
          affected_rows = super

          # Only advance the in-memory lock version when the row was actually
          # updated, otherwise it would drift from the database value.
          if affected_rows > 0 && locking_enabled?
            locking_column = self.class.locking_column
            lock_attribute_was = @attributes[locking_column]
            self[locking_column] += 1
            clear_attribute_change(locking_column)
            remember_lock_attribute(lock_attribute_was)
          end

          affected_rows
        end

        def remember_lock_attribute(attribute)
          self.class.with_connection do |connection|
            transaction = connection.current_transaction
            if transaction.open?
              @_lock_history ||= LockHistory.new(self)
              @_lock_history.remember(transaction, attribute)
            end
          end
        end

        def _touch_row(attribute_names, time)
          if locking_enabled? && !_skip_locking_column_on_touch?
            @_touch_attr_names << self.class.locking_column
          end
          super
        ensure
          @_lock_version_preserved_in = nil
        end

        def _update_row(attribute_names, attempted_action = "update")
          return super unless locking_enabled?
          return super if attempted_action == "touch" && _skip_locking_column_on_touch?

          begin
            locking_column = self.class.locking_column
            lock_attribute_was = @attributes[locking_column]

            update_constraints = _query_constraints_hash

            attribute_names = attribute_names.dup if attribute_names.frozen?
            attribute_names << locking_column

            if self[locking_column].nil?
              raise(<<-MSG.squish)
                For optimistic locking, locking_column ('#{locking_column}') can't be nil.
                Are you missing a default value or validation on '#{locking_column}'?
              MSG
            end

            self[locking_column] += 1

            affected_rows = _update_row_with_constraints(attribute_names, update_constraints)

            if affected_rows != 1
              raise ActiveRecord::StaleObjectError.new(self, attempted_action)
            end

            remember_lock_attribute(lock_attribute_was)

            affected_rows

          # If something went wrong, revert the locking_column value.
          rescue Exception
            @attributes[locking_column] = lock_attribute_was
            raise
          end
        end

        def _skip_locking_column_on_touch?
          _deferred_touch_preserves_lock_version? || Optimistic.preserving_lock_version_on_touch?
        end

        def _deferred_touch_preserves_lock_version?
          @_lock_version_preserved_in && !@_lock_version_preserved_in.rolledback?
        end

        def destroy_row
          affected_rows = super

          if locking_enabled? && affected_rows != 1
            raise ActiveRecord::StaleObjectError.new(self, "destroy")
          end

          affected_rows
        end

        def _lock_value_for_database(locking_column)
          if will_save_change_to_attribute?(locking_column)
            @attributes[locking_column].value_for_database
          else
            @attributes[locking_column].original_value_for_database
          end
        end

        def _clear_locking_column
          self[self.class.locking_column] = nil
          clear_attribute_change(self.class.locking_column)
        end

        def _query_constraints_hash
          return super unless locking_enabled?

          locking_column = self.class.locking_column
          super.merge(locking_column => _lock_value_for_database(locking_column))
        end

        module ClassMethods
          DEFAULT_LOCKING_COLUMN = "lock_version"

          # Returns true if the `lock_optimistically` flag is set to true
          # (which it is, by default) and the table includes the
          # `locking_column` column (defaults to `lock_version`).
          def locking_enabled?
            lock_optimistically && columns_hash[locking_column]
          end

          # Set the column to use for optimistic locking. Defaults to `lock_version`.
          #
          #: (String | Symbol) -> void
          def locking_column=(value)
            reload_schema_from_cache
            @locking_column = value.to_s
          end

          # The version column used for optimistic locking. Defaults to `lock_version`.
          attr_reader :locking_column #: String

          # Reset the column used for optimistic locking back to the `lock_version` default.
          #
          #: () -> void
          def reset_locking_column
            self.locking_column = DEFAULT_LOCKING_COLUMN
          end

          # Make sure the lock version column gets updated when counters are
          # updated.
          def update_counters(id, counters)
            counters = counters.merge(locking_column => 1) if locking_enabled?
            super
          end

          private
            def hook_attribute_type(name, cast_type)
              if lock_optimistically && name == locking_column
                cast_type = LockingType.new(cast_type)
              end

              super
            end

            def inherited(base)
              super
              base.class_eval do
                @locking_column = DEFAULT_LOCKING_COLUMN
              end
            end
        end
    end

    # In de/serialize we change `nil` to 0, so that we can allow passing
    # `nil` values to `lock_version`, and not result in `ActiveRecord::StaleObjectError`
    # during update record.
    class LockingType < ActiveSupport::Delegation::DelegateClass(Type::Value) # :nodoc:
      include Type::QueryPredicates::Decorator

      def self.new(subtype)
        self === subtype ? subtype : super
      end

      def subtype
        __getobj__
      end

      def deserialize(value)
        super.to_i
      end

      def serialize(value)
        super.to_i
      end

      def init_with(coder)
        __setobj__(coder["subtype"])
      end

      def encode_with(coder)
        coder["subtype"] = __getobj__
      end
    end

    # Added to the transaction instead of the record, which would also run its
    # callbacks and restore the rest of its state.
    class LockHistory # :nodoc:
      def initialize(record)
        @record = record
        @lock_attributes = []
      end

      def remember(transaction, attribute)
        return if @lock_attributes.last&.first.equal?(transaction.state)

        @lock_attributes << [transaction.state, attribute]
        transaction.add_record(self, false)
      end

      def restore(attributes)
        locking_column = @record.class.locking_column

        if index = @lock_attributes.index { |transaction_state, _| transaction_state.rolledback? }
          attributes[locking_column] = @lock_attributes.slice!(index..).first.last
        else
          attributes[locking_column] = record_attributes[locking_column]
        end
      end

      def before_committed!; end

      def committed!(**)
        @lock_attributes.clear
      end

      def rolledback!(**)
        # A record destroyed inside a savepoint is still frozen and has no next save.
        restore(record_attributes) unless @record.frozen?
      end

      def trigger_transactional_callbacks?
        false
      end

      private
        def record_attributes
          @record.instance_variable_get(:@attributes)
        end
    end
  end
end
