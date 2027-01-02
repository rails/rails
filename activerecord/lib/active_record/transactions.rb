# frozen_string_literal: true

module ActiveRecord
  # See ActiveRecord::Transactions::ClassMethods for documentation.
  module Transactions
    extend ActiveSupport::Concern
    ACTIONS = [:create, :destroy, :update].freeze # :nodoc:

    included do
      define_callbacks :commit, :rollback,
                       :before_commit,
                       scope: [:kind, :name]
    end

    attr_accessor :_new_record_before_last_commit, :_last_transaction_return_status # :nodoc:

    # Active Record \Transactions
    # ===========================
    #
    # \Transactions are protective blocks where SQL statements are only permanent
    # if they can all succeed as one atomic action. The classic example is a
    # transfer between two accounts where you can only have a deposit if the
    # withdrawal succeeded and vice versa. \Transactions enforce the integrity of
    # the database and guard the data against program errors or database
    # break-downs. So basically you should use transaction blocks whenever you
    # have a number of statements that must be executed together or not at all.
    #
    # For example:
    #
    # ```
    # ActiveRecord::Base.transaction do
    #   david.withdrawal(100)
    #   mary.deposit(100)
    # end
    # ```
    #
    # This example will only take money from David and give it to Mary if neither
    # `withdrawal` nor `deposit` raise an exception. Exceptions will force a
    # ROLLBACK that returns the database to the state before the transaction
    # began. Be aware, though, that the objects will *not* have their instance
    # data returned to their pre-transactional state.
    #
    # Different Active Record classes in a single transaction
    # -------------------------------------------------------
    #
    # Though the #transaction class method is called on some Active Record class,
    # the objects within the transaction block need not all be instances of
    # that class. This is because transactions are per-database connection, not
    # per-model.
    #
    # In this example a `balance` record is transactionally saved even
    # though #transaction is called on the `Account` class:
    #
    # ```
    # Account.transaction do
    #   balance.save!
    #   account.save!
    # end
    # ```
    #
    # The #transaction method is also available as a model instance method.
    # For example, you can also do this:
    #
    # ```
    # balance.transaction do
    #   balance.save!
    #   account.save!
    # end
    # ```
    #
    # Transactions are not distributed across database connections
    # ------------------------------------------------------------
    #
    # A transaction acts on a single database connection. If you have
    # multiple class-specific databases, the transaction will not protect
    # interaction among them. One workaround is to begin a transaction
    # on each class whose models you alter:
    #
    # ```
    # Student.transaction do
    #   Course.transaction do
    #     course.enroll(student)
    #     student.units += course.units
    #   end
    # end
    # ```
    #
    # This is a poor solution, but fully distributed transactions are beyond
    # the scope of Active Record.
    #
    # `save` and `destroy` are automatically wrapped in a transaction
    # ---------------------------------------------------------------
    #
    # Both [#save](rdoc-ref:Persistence#save) and
    # [#destroy](rdoc-ref:Persistence#destroy) come wrapped in a transaction that ensures
    # that whatever you do in validations or callbacks will happen under its
    # protected cover. So you can use validations to check for values that
    # the transaction depends on or you can raise exceptions in the callbacks
    # to rollback, including `after_*` callbacks.
    #
    # As a consequence changes to the database are not seen outside your connection
    # until the operation is complete. For example, if you try to update the index
    # of a search engine in `after_save` the indexer won't see the updated record.
    # The #after_commit callback is the only one that is triggered once the update
    # is committed. See below.
    #
    # Exception handling and rolling back
    # -----------------------------------
    #
    # Also have in mind that exceptions thrown within a transaction block will
    # be propagated (after triggering the ROLLBACK), so you should be ready to
    # catch those in your application code.
    #
    # One exception is the ActiveRecord::Rollback exception, which will trigger
    # a ROLLBACK when raised, but not be re-raised by the transaction block. Any
    # other exception will be re-raised.
    #
    # **Warning**: one should not catch ActiveRecord::StatementInvalid exceptions
    # inside a transaction block. ActiveRecord::StatementInvalid exceptions indicate that an
    # error occurred at the database level, for example when a unique constraint
    # is violated. On some database systems, such as PostgreSQL, database errors
    # inside a transaction cause the entire transaction to become unusable
    # until it's restarted from the beginning. Here is an example which
    # demonstrates the problem:
    #
    # ```
    # # Suppose that we have a Number model with a unique column called 'i'.
    # Number.transaction do
    #   Number.create(i: 0)
    #   begin
    #     # This will raise a unique constraint error...
    #     Number.create(i: 0)
    #   rescue ActiveRecord::StatementInvalid
    #     # ...which we ignore.
    #   end
    #
    #   # On PostgreSQL, the transaction is now unusable. The following
    #   # statement will cause a PostgreSQL error, even though the unique
    #   # constraint is no longer violated:
    #   Number.create(i: 1)
    #   # => "PG::Error: ERROR:  current transaction is aborted, commands
    #   #     ignored until end of transaction block"
    # end
    # ```
    #
    # One should restart the entire transaction if an
    # ActiveRecord::StatementInvalid occurred.
    #
    # Nested transactions
    # -------------------
    #
    # #transaction calls can be nested. By default, this makes all database
    # statements in the nested transaction block become part of the parent
    # transaction. For example, the following behavior may be surprising:
    #
    # ```
    # User.transaction do
    #   User.create(username: 'Kotori')
    #   User.transaction do
    #     User.create(username: 'Nemu')
    #     raise ActiveRecord::Rollback
    #   end
    # end
    # ```
    #
    # creates both "Kotori" and "Nemu". Reason is the ActiveRecord::Rollback
    # exception in the nested block does not issue a ROLLBACK. Since these exceptions
    # are captured in transaction blocks, the parent block does not see it and the
    # real transaction is committed.
    #
    # In order to get a ROLLBACK for the nested transaction you may ask for a real
    # sub-transaction by passing `requires_new: true`. If anything goes wrong,
    # the database rolls back to the beginning of the sub-transaction without rolling
    # back the parent transaction. If we add it to the previous example:
    #
    # ```
    # User.transaction do
    #   User.create(username: 'Kotori')
    #   User.transaction(requires_new: true) do
    #     User.create(username: 'Nemu')
    #     raise ActiveRecord::Rollback
    #   end
    # end
    # ```
    #
    # only "Kotori" is created.
    #
    # Most databases don't support true nested transactions. At the time of
    # writing, the only database that we're aware of that supports true nested
    # transactions, is MS-SQL. Because of this, Active Record emulates nested
    # transactions by using savepoints. See
    # https://dev.mysql.com/doc/refman/en/savepoint.html
    # for more information about savepoints.
    #
    # ### \Callbacks
    #
    # There are two types of callbacks associated with committing and rolling back transactions: #after_commit
    # and #after_rollback.
    #
    # #after_commit callbacks are called on every record saved or destroyed within a
    # transaction immediately after the transaction is committed. #after_rollback callbacks
    # are called on every record saved or destroyed within a transaction immediately after the
    # transaction or savepoint is rolled back.
    #
    # These callbacks are useful for interacting with other systems since you will be guaranteed
    # that the callback is only executed when the database is in a permanent state. For example, #after_commit
    # is a good spot to put in a hook to clearing a cache since clearing it from
    # within a transaction could trigger the cache to be regenerated before the database is updated.
    #
    # #### NOTE: Callbacks are deduplicated per callback by filter.
    #
    # Trying to define multiple callbacks with the same filter will result in a single callback being run.
    #
    # For example:
    #
    # ```
    # after_commit :do_something
    # after_commit :do_something # only the last one will be called
    # ```
    #
    # This applies to all variations of `after_*_commit` callbacks as well.
    #
    # ```
    # after_commit :do_something
    # after_create_commit :do_something
    # after_save_commit :do_something
    # ```
    #
    # It is recommended to use the `on:` option to specify when the callback should be run.
    #
    # ```
    # after_commit :do_something, on: [:create, :update]
    # ```
    #
    # This is equivalent to using `after_create_commit` and `after_update_commit`, but will not be deduplicated.
    #
    # ### Caveats
    #
    # If you're on MySQL, then do not use Data Definition Language (DDL) operations in nested
    # transactions blocks that are emulated with savepoints. That is, do not execute statements
    # like 'CREATE TABLE' inside such blocks. This is because MySQL automatically
    # releases all savepoints upon executing a DDL operation. When `transaction`
    # is finished and tries to release the savepoint it created earlier, a
    # database error will occur because the savepoint has already been
    # automatically released. The following example demonstrates the problem:
    #
    # ```
    # Model.transaction do                           # BEGIN
    #   Model.transaction(requires_new: true) do     # CREATE SAVEPOINT active_record_1
    #     Model.lease_connection.create_table(...)   # active_record_1 now automatically released
    #   end                                          # RELEASE SAVEPOINT active_record_1
    # end                                            # ^^^^ BOOM! database error!
    # ```
    #
    # Note that "TRUNCATE" is also a MySQL DDL statement!
    module ClassMethods
      # See the ConnectionAdapters::DatabaseStatements#transaction API docs.
      def transaction(**options, &block)
        with_connection do |connection|
          connection.pool.with_pool_transaction_isolation_level(ActiveRecord.default_transaction_isolation_level, connection.transaction_open?) do
            connection.transaction(**options, &block)
          end
        end
      end

      # Makes all transactions the current pool use the isolation level initiated within the block.
      def with_pool_transaction_isolation_level(isolation_level, &block)
        if current_transaction.open?
          raise ActiveRecord::TransactionIsolationError, "cannot set default isolation level while transaction is open"
        end

        old_level = connection_pool.pool_transaction_isolation_level

        begin
          connection_pool.pool_transaction_isolation_level = isolation_level
          yield
        ensure
          connection_pool.pool_transaction_isolation_level = old_level
        end
      end

      # Returns the default isolation level for the connection pool, set earlier by #with_pool_transaction_isolation_level.
      #
      #: () -> Symbol?
      def pool_transaction_isolation_level
        connection_pool.pool_transaction_isolation_level
      end

      # Returns a representation of the current transaction state,
      # which can be a top level transaction, a savepoint, or the absence of a transaction.
      #
      # An object is always returned, whether or not a transaction is currently active.
      # To check if a transaction was opened, use `current_transaction.open?`.
      #
      # See the ActiveRecord::Transaction documentation for detailed behavior.
      #
      #: () -> ActiveRecord::Transaction
      def current_transaction
        connection_pool.active_connection&.current_transaction&.user_transaction || Transaction::NULL_TRANSACTION
      end

      def before_commit(*args, &block) # :nodoc:
        set_options_for_callbacks!(:before, args)
        set_callback(:before_commit, :before, *args, &block)
      end

      # This callback is called after a record has been created, updated, or destroyed.
      #
      # You can specify that the callback should only be fired by a certain action with
      # the `:on` option:
      #
      # ```
      # after_commit :do_foo, on: :create
      # after_commit :do_bar, on: :update
      # after_commit :do_baz, on: :destroy
      #
      # after_commit :do_foo_bar, on: [:create, :update]
      # after_commit :do_bar_baz, on: [:update, :destroy]
      # ```
      #
      def after_commit(*args, &block)
        set_options_for_callbacks!(:after, args)
        set_callback(:commit, :after, *args, &block)
      end

      # Shortcut for `after_commit :hook, on: [ :create, :update ]`.
      def after_save_commit(*args, &block)
        set_options_for_callbacks!(:after, args, on: [ :create, :update ])
        set_callback(:commit, :after, *args, &block)
      end

      # Shortcut for `after_commit :hook, on: :create`.
      def after_create_commit(*args, &block)
        set_options_for_callbacks!(:after, args, on: :create)
        set_callback(:commit, :after, *args, &block)
      end

      # Shortcut for `after_commit :hook, on: :update`.
      def after_update_commit(*args, &block)
        set_options_for_callbacks!(:after, args, on: :update)
        set_callback(:commit, :after, *args, &block)
      end

      # Shortcut for `after_commit :hook, on: :destroy`.
      def after_destroy_commit(*args, &block)
        set_options_for_callbacks!(:after, args, on: :destroy)
        set_callback(:commit, :after, *args, &block)
      end

      # This callback is called after a create, update, or destroy are rolled back.
      #
      # Please check the documentation of #after_commit for options.
      def after_rollback(*args, &block)
        set_options_for_callbacks!(:after, args)
        set_callback(:rollback, :after, *args, &block)
      end

      # Similar to ActiveSupport::Callbacks::ClassMethods#set_callback, but with
      # support for options available on #after_commit and #after_rollback callbacks.
      def set_callback(name, *filter_list, &block)
        options = filter_list.extract_options!
        filter_list << options

        if name.in?([:commit, :rollback]) && options[:on]
          fire_on = Array(options[:on]).freeze
          assert_valid_transaction_action(fire_on)
          options[:if] = [
            if name == :rollback
              -> { rolledback_transaction_include_any_action?(fire_on) }
            else
              -> { transaction_include_any_action?(fire_on) }
            end,
            *options[:if]
          ]
        end

        super(name, *filter_list, &block)
      end

      private
        def set_options_for_callbacks!(position, args, enforced_options = {})
          options = args.extract_options!
          enforced_options.merge!(enforced_prepend_option(position, options))
          options.merge!(enforced_options)

          args << options

          # `set_callback` does this for the others.
          if options[:on] && position == :before
            fire_on = Array(options[:on]).freeze
            assert_valid_transaction_action(fire_on)
            options[:if] = [
              -> { transaction_include_any_action?(fire_on) },
              *options[:if]
            ]
          end
        end

        def enforced_prepend_option(position, options)
          if position == :after && ActiveRecord.run_after_transaction_callbacks_in_order_defined
            { prepend: !options[:prepend] }
          else
            {}
          end
        end

        def assert_valid_transaction_action(actions)
          if (actions - ACTIONS).any?
            raise ArgumentError, ":on conditions for after_commit and after_rollback callbacks have to be one of #{ACTIONS}"
          end
        end
    end

    # See ActiveRecord::Transactions::ClassMethods for detailed documentation.
    def transaction(**options, &block)
      self.class.transaction(**options, &block)
    end

    def destroy # :nodoc:
      with_transaction_returning_status { super }
    end

    def save(**) # :nodoc:
      with_transaction_returning_status { super }
    end

    def save!(**) # :nodoc:
      with_transaction_returning_status { super }
    end

    def touch(*, **) # :nodoc:
      with_transaction_returning_status { super }
    end

    def before_committed! # :nodoc:
      _run_before_commit_callbacks
    end

    # Call the #after_commit callbacks.
    #
    # Ensure that it is not called if the object was never persisted (failed create),
    # but call it after the commit of a destroyed object.
    def committed!(should_run_callbacks: true) # :nodoc:
      @_write_log&.committed!
      if should_run_callbacks
        _run_commit_callbacks
      end
    ensure
      @_trigger_update_callback = @_trigger_destroy_callback = false
    end

    # Call the #after_rollback callbacks.
    def rolledback!(should_run_callbacks: true, **) # :nodoc:
      if should_run_callbacks
        _run_rollback_callbacks
      end
    ensure
      # After the callbacks, which see the record as it was saved.
      @_write_log&.undo_rolledback
    end

    # Executes a block within a transaction and captures its return value as a
    # status flag. If the status is true, the transaction is committed,
    # otherwise a ROLLBACK is issued. In any case, the status flag is returned.
    #
    # This method is available within the context of an ActiveRecord::Base
    # instance.
    def with_transaction_returning_status # :nodoc:
      self.class.with_connection do |connection|
        connection.pool.with_pool_transaction_isolation_level(ActiveRecord.default_transaction_isolation_level, connection.transaction_open?) do
          status = nil
          transaction = nil
          ensure_finalize = !connection.transaction_open?

          implicit_persistence_transaction(connection) do
            transaction = connection.current_transaction
            add_to_transaction(ensure_finalize || has_transactional_callbacks?)
            _log_write(enrolled: true)

            status = yield
            raise ActiveRecord::Rollback unless status
          end
          status = nil if status && transaction.state&.rolledback?
          @_last_transaction_return_status = status
          status
        end
      end
    end

    def trigger_transactional_callbacks? # :nodoc:
      (@_new_record_before_last_commit || _trigger_update_callback) && persisted? ||
        _trigger_destroy_callback && destroyed?
    end

    def _transaction_actions # :nodoc:
      ACTIONS.select do |action|
        case action
        when :create
          persisted? && @_new_record_before_last_commit
        when :update
          !(@_new_record_before_last_commit || destroyed?) && _trigger_update_callback
        when :destroy
          _trigger_destroy_callback
        end
      end
    end

    private
      attr_reader :_trigger_update_callback, :_trigger_destroy_callback

      def init_internals
        super
        @_last_transaction_return_status = nil
        @_new_record_before_last_commit = nil
      end

      def initialize_copy(other)
        super
        @_write_log = @_write_log&.copy_for(self)
      end

      def _mark_as_destroyed
        _log_write.destroyed unless destroyed?
        super
      end

      def _delete_row
        _log_write
        super
      end

      def _increment_row(*)
        _log_write
        super
      end

      # Returns the entry for what the current transaction writes to the record.
      def _log_write(enrolled: false)
        @_write_log ||= WriteLog.new(self)
        self.class.with_connection do |connection|
          @_write_log.write(connection.current_transaction, enrolled: enrolled)
        end
      end

      # Called before the attributes are written.
      def log_written_attributes(names)
        _log_write
        @_write_log.replace_attributes(names)
      end

      # Called after `_increment_row`.
      def log_incremented_attribute(name)
        @_write_log.replace_attributes([name]) unless @_write_log.rolledback_attribute?(name)
      end

      # Called with a block that writes the attributes, and returns whether the row was updated.
      def log_updated_columns(names)
        attributes_were = names.filter_map { |name| @attributes[name] if _has_attribute?(name) }
        updated = yield
      ensure
        @_write_log.updated_columns(attributes_were, updated)
      end

      # Called before the record gets what is in the row.
      def log_reloaded_attributes(attributes)
        @_write_log&.reloaded_attributes(attributes)
      end

      def _identity_query_constraints_hash
        constraints = super
        @_write_log ? @_write_log.constraints_in_row(constraints) : constraints
      end

      # Determine if a transaction included an action for :create, :update, or :destroy. Used in filtering callbacks.
      def transaction_include_any_action?(actions)
        actions.intersect?(_transaction_actions)
      end

      # The record may have been saved since the transaction rolled back.
      def rolledback_transaction_include_any_action?(actions)
        actions.intersect?(@_write_log&.rolledback_actions || _transaction_actions)
      end

      # Add the record to the current transaction so that the #after_rollback and #after_commit
      # callbacks can be called.
      def add_to_transaction(ensure_finalize = true)
        self.class.with_connection do |connection|
          connection.add_transaction_record(self, ensure_finalize)
        end
      end

      def has_transactional_callbacks?
        !_rollback_callbacks.empty? || !_commit_callbacks.empty? || !_before_commit_callbacks.empty?
      end

      # Method called to execute persistence method operations (`save`, `destroy`, `touch`),
      # creating a transaction on the provided `connection`.
      #
      # Override this method to customize transaction behavior, for example to set a specific
      # isolation level.
      #
      # The `connection` parameter provides access to the current database
      # connection, allowing conditional logic based on connection state
      # (e.g., whether a transaction is already open).
      # The `block` parameter contains the persistence operation to be executed.
      #
      # Example skipping transaction creation if one is already open:
      #
      # ```
      # class Account < ApplicationRecord
      #   private
      #     def implicit_persistence_transaction(connection, &block)
      #       if connection.transaction_open?
      #         yield
      #       else
      #         super
      #       end
      #     end
      # end
      # ```
      #
      def implicit_persistence_transaction(connection, &block)
        connection.transaction(&block)
      end
  end

  # What was written to the row of a record in transactions that can still roll back. There is
  # one entry for each open transaction, which has the values it replaced in the record.
  #
  # Undoing an entry puts them back. If a later entry replaced the same value again, its write
  # is still in the row, and only what it replaced changes. So what `after_rollback` callbacks
  # write is kept without treating it differently.
  #
  # It is added to the transaction instead of the record for writes that don't run callbacks.
  class WriteLog # :nodoc:
    class Write # :nodoc:
      FLAGS = %i[@_trigger_update_callback @_trigger_destroy_callback @_new_record_before_last_commit].freeze

      # `replaced` has instance variables by symbol, and attributes by string. The `early_keys`
      # among them are put back before an `after_rollback` callback writes the record.
      attr_reader :replaced, :early_keys, :nullified, :frozen
      attr_accessor :enrolled, :rolledback_actions

      def initialize(record, transaction_state)
        @record = record
        @transaction_state = transaction_state
        @frozen = record.frozen?
        @replaced = {}
        @early_keys = FLAGS.dup
        @nullified = []
        @id_attributes = record.class.primary_key_definition.columns.index_with { |name| attributes[name] }
      end

      def rolledback?
        @transaction_state&.rolledback?
      end

      def committed!
        @transaction_state = nil unless rolledback?
      end

      # Or written outside of a transaction.
      def committed?
        @transaction_state.nil?
      end

      # Writes of the same group are undone together: the ones in a transaction and its released
      # savepoints, and the ones that rolled back at once.
      def group
        if rolledback_actions
          self
        elsif rolledback?
          :rolledback
        else
          @transaction_state&.unreleased
        end
      end

      def inserted?
        @replaced.key?(:@new_record)
      end

      def destroyed?
        @replaced.key?(:@destroyed)
      end

      # An id assigned by the database or a callback, and the lock version, aren't unsaved changes.
      # Neither is a key that removing the record from an association set to `nil`.
      def exact?(name)
        @id_attributes.key?(name) || @early_keys.include?(name) ||
          (@nullified.include?(name) && attributes[name].value.nil?)
      end

      def saving(first:)
        # They are still set from the last commit.
        @record._new_record_before_last_commit = false if first
        replace(:@mutations_before_last_save, (@record.instance_variable_get(:@mutations_before_last_save) unless first))
        replace_variables(*FLAGS, :@previously_new_record)
        replace_variables(:@new_record) if @record.new_record?
      end

      def destroyed
        replace_variables(:@attributes, :@mutations_from_database, :@previously_new_record, :@destroyed)
        replace(:@destroyed_by_association, nil)
      end

      def replace_attributes(names)
        names.each { |name| replace_attribute(attributes[name]) }
      end

      def replace_attribute(attribute)
        replace(attribute.name, @id_attributes.fetch(attribute.name, attribute))
      end

      def replace_lock_attribute(name, attribute)
        @early_keys |= [name]
        replace(name, attribute)
      end

      def replace_nullified_attribute(name)
        @nullified |= [name]
        replace_attribute(attributes[name])
      end

      def merge(write)
        @replaced = write.replaced.merge(@replaced)
        @early_keys |= write.early_keys
        @nullified |= write.nullified
        @enrolled ||= write.enrolled
      end

      def copy_for(record)
        copy = dup
        copy.record = record
        copy.replaced = @replaced.dup
        copy
      end

      protected
        attr_writer :record, :replaced

      private
        def attributes
          @record.instance_variable_get(:@attributes)
        end

        def replace(key, value)
          @replaced[key] = value unless @replaced.key?(key)
        end

        def replace_variables(*names)
          names.each { |name| replace(name, @record.instance_variable_get(name)) }
        end
    end

    def initialize(record)
      @record = record
      @writes = []
    end

    # A clone is restored to the same state if it is saved in the same transaction.
    def copy_for(record)
      copy = WriteLog.new(record)
      @writes.each { |write| copy.writes << write.copy_for(record) }
      copy
    end

    def write(transaction, enrolled: false)
      if write = rolledback_write
        suspend(write)
      else
        @writes.reject!(&:committed?)
      end

      if @writes.empty? || @writes.last.group != transaction.state&.unreleased
        @writes << Write.new(@record, transaction.state)
        transaction.add_record(self, false) unless enrolled
      end

      write = @writes.last
      if enrolled
        write.saving(first: @writes.none?(&:enrolled))
        write.enrolled = true
        @record._new_record_before_last_commit ||= @record.new_record?
      end
      write
    end

    def replace_attributes(names)
      write_to_undo&.replace_attributes(names)
    end

    # If an `after_rollback` callback didn't update the row, the change is still unsaved.
    def updated_columns(attributes_were, updated)
      if !updated && write = rolledback_write
        attributes_were.each { |attribute| undo_attribute(attributes, attribute, write.exact?(attribute.name)) }
      elsif write = write_to_undo
        attributes_were.each { |attribute| write.replace_attribute(attribute) }
      end
    end

    # There is nothing left to undo for the writes that rolled back. What another instance wrote
    # in a transaction that is still open can roll back with it.
    def reloaded_attributes(reloaded)
      @writes.reverse_each do |write|
        undo(write, write.replaced.keys.grep(String)) if write.rolledback?
      end

      if write = write_to_undo
        changed = attributes.keys.select do |name|
          reloaded.key?(name) && changed_in_row?(attributes[name], reloaded[name])
        end
        write.replace_attributes(changed)
      end
    end

    # The value that rolled back is still in the record, and not in the row.
    def rolledback_attribute?(name)
      rolledback_writes_of(name).any?
    end

    # An `after_rollback` callback sees the `id` that rolled back, but the row has the one from
    # before that.
    def constraints_in_row(constraints)
      return constraints unless rolledback_write

      constraints.to_h do |name, value|
        write = rolledback_writes_of(name).last
        [name, write && !write.inserted? ? write.replaced[name].original_value : value]
      end
    end

    # The actions that rolled back, if the record was written again since then.
    def rolledback_actions
      rolledback_write&.rolledback_actions
    end

    def undo_rolledback
      return unless write = rolledback_write

      thaw_attributes if write.enrolled && !write.frozen && @record.frozen? && !@record.destroyed?

      # Nothing could be written to a row that doesn't exist anymore.
      writes = write.inserted? ? @writes[@writes.index(write)..] : [write]
      writes.reverse_each do |write|
        undo(write, write.replaced.keys)
        @writes.delete(write)
      end
      @record.send(:restore_touched_attributes)
      forget_committed
    end

    def before_committed!; end

    def committed!(**)
      @writes.each(&:committed!)
      forget_committed
    end

    def rolledback!(**)
      # The callbacks of the record have to run before that.
      undo_rolledback unless rolledback_write&.enrolled
    end

    def trigger_transactional_callbacks?
      false
    end

    protected
      attr_reader :writes

    private
      def attributes
        @record.instance_variable_get(:@attributes)
      end

      # Doesn't read the values, as an attribute that was read can be changed in place. Most are
      # the same in the row, and don't have to be cast.
      def changed_in_row?(attribute_was, attribute)
        attribute_was.original_value_for_database != attribute.original_value_for_database &&
          attribute_was.original_value != attribute.original_value
      end

      # The latest first, and none if the attribute was written again since then.
      def rolledback_writes_of(name)
        @writes.reverse_each.select { |write| write.replaced.key?(name) }.take_while(&:rolledback?)
      end

      # `increment!` and `update_columns` aren't undone on their own, so that they can be retried.
      # They are if they follow a save, or if they are called in an `after_rollback` callback.
      def write_to_undo
        if rolledback_write
          @writes.reverse_each.find { |write| !write.rolledback? }
        else
          @writes.reverse_each.find(&:enrolled)
        end
      end

      # The last one if several did, as the others are waiting for an `after_rollback` callback
      # that it happened in.
      def rolledback_write
        while @writes.size > 1 && @writes[-2].group == @writes[-1].group
          write = @writes.pop
          @writes.last.merge(write)
        end
        @writes.reverse_each.find(&:rolledback?)
      end

      # The writes of an `after_rollback` callback are needed until the record is restored.
      def forget_committed
        @writes.reject!(&:committed?) unless rolledback_write
      end

      # The record is written before it was restored. The next write has its own actions, and
      # needs the lock version that is in the row.
      def suspend(write)
        return if write.rolledback_actions

        write.rolledback_actions = @record._transaction_actions
        undo(write, write.early_keys)
      end

      # The record was frozen after it was saved.
      def thaw_attributes
        @record.instance_variable_set(:@attributes, attributes.map(&:itself))
        @record.instance_variable_set(:@mutations_from_database, nil)
      end

      def undo(write, keys)
        writes = @writes[@writes.index(write)..]

        # The record was reloaded after it was destroyed.
        keys -= [:@attributes, :@mutations_from_database] if !@record.frozen? || writes.drop(1).any?(&:destroyed?)

        keys.each do |key|
          next unless write.replaced.key?(key)
          value = write.replaced.delete(key)

          if later_write = writes.find { |later| later.replaced.key?(key) }
            later_write.replaced[key] = value
          elsif key.is_a?(Symbol)
            @record.instance_variable_set(key, value)
          else
            # A destroyed record is frozen, and gets the attributes from before that back.
            attribute_sets = writes.filter_map { |later| later.replaced[:@attributes] }
            attribute_sets << attributes
            attribute_sets.reject(&:frozen?).each { |set| undo_attribute(set, value, write.exact?(key)) }
          end
        end
      end

      def undo_attribute(attribute_set, attribute, exact)
        value = attribute_set.fetch_value(attribute.name)
        attribute = attribute.with_value_from_user(value) unless exact || attribute.value == value
        attribute_set[attribute.name] = attribute
      end
  end
end
