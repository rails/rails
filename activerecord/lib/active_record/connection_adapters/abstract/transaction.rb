# frozen_string_literal: true

require "active_support/core_ext/digest"

module ActiveRecord
  module ConnectionAdapters
    # Active Record Connection Adapters Transaction State
    # ===================================================
    class TransactionState
      def initialize(state = nil)
        @state = state
        @children = nil
      end

      def add_child(state)
        @children ||= []
        @children << state
      end

      def finalized?
        @state
      end

      #: () -> bool
      def committed?
        @state == :committed || @state == :fully_committed
      end

      #: () -> bool
      def fully_committed?
        @state == :fully_committed
      end

      #: () -> bool
      def rolledback?
        @state == :rolledback || @state == :fully_rolledback
      end

      #: () -> bool
      def fully_rolledback?
        @state == :fully_rolledback
      end

      #: () -> bool
      def invalidated?
        @state == :invalidated
      end

      #: () -> bool
      def fully_completed?
        completed?
      end

      #: () -> bool
      def completed?
        committed? || rolledback?
      end

      def rollback!
        @children&.each { |c| c.rollback! }
        @state = :rolledback
      end

      def full_rollback!
        @children&.each { |c| c.rollback! }
        @state = :fully_rolledback
      end

      def invalidate!
        @children&.each { |c| c.invalidate! unless c.rolledback? }
        @state = :invalidated
      end

      def commit!
        @state = :committed
      end

      def full_commit!
        @state = :fully_committed
      end

      def nullify!
        @state = nil
      end

      deprecate :fully_committed?, :fully_rolledback?, :nullify!,
        fully_completed?: :completed?, deprecator: ActiveRecord.deprecator
    end

    class TransactionInstrumenter
      #: (?Hash[Symbol, top]) -> void
      def initialize(payload = {})
        @handle = nil
        @started = false
        @payload = nil
        @base_payload = payload
      end

      class InstrumentationNotStartedError < ActiveRecordError; end
      class InstrumentationAlreadyStartedError < ActiveRecordError; end

      def started?
        @started
      end

      def start
        raise InstrumentationAlreadyStartedError.new("Called start on an already started transaction") if @started

        ActiveSupport::Notifications.instrument("start_transaction.active_record", @base_payload)

        @payload = @base_payload.dup # We dup because the payload for a given event is mutated later to add the outcome.
        @handle = ActiveSupport::Notifications.instrumenter.build_handle("transaction.active_record", @payload)
        @handle.start
        @started = true
      end

      def finish(outcome)
        raise InstrumentationNotStartedError.new("Called finish on a transaction that hasn't started") unless @started
        @started = false

        @payload[:outcome] = outcome
        @handle.finish
      end
    end

    module NullTransactionInstrumenter # :nodoc:
      def self.started?; false; end
      def self.start; end
      def self.finish(_outcome); end
    end

    class NullTransaction # :nodoc:
      def state; end
      def closed?; true; end
      def open?; false; end
      def joinable?; false; end
      def isolation; nil; end
      def add_record(record, _ = true); end
      def restartable?; false; end
      def dirty?; false; end
      def dirty!; end
      def invalidated?; false; end
      def aborted?; false; end
      def invalidate!; end
      def materialized?; false; end
      def before_commit; yield; end
      def after_commit; yield; end
      def after_rollback; end
      def user_transaction; ActiveRecord::Transaction::NULL_TRANSACTION; end
      def isolation=(_); end
    end

    class Transaction # :nodoc:
      class Callback # :nodoc:
        def initialize(event, callback)
          @event = event
          @callback = callback
        end

        def before_commit
          @callback.call if @event == :before_commit
        end

        def after_commit
          @callback.call if @event == :after_commit
        end

        def after_rollback
          @callback.call if @event == :after_rollback
        end
      end

      attr_reader :connection, :state, :savepoint_name, :isolation_level, :user_transaction, :invalidated_by

      def invalidated?
        @state.invalidated?
      end

      def invalidate!(error = nil)
        @invalidated_by = error
        @state.invalidate!
      end

      # Returns the isolation level if it was explicitly set, nil otherwise
      def isolation
        @isolation_level
      end

      def isolation=(isolation) # :nodoc:
        @isolation_level = isolation
      end

      def initialize(connection, isolation: nil, joinable: true, run_commit_callbacks: false, instrument: true)
        super()
        @connection = connection
        @state = TransactionState.new
        @callbacks = nil
        @records = nil
        @isolation_level = isolation
        @materialized = false
        @restoring = false
        @joinable = joinable
        @run_commit_callbacks = run_commit_callbacks
        @lazy_enrollment_records = nil
        @dirty = false
        @user_transaction = joinable ? ActiveRecord::Transaction.new(self) : ActiveRecord::Transaction::NULL_TRANSACTION
        @instrument = instrument
        @instrumenter =
          if connection.proxied? || !instrument
            NullTransactionInstrumenter
          else
            TransactionInstrumenter.new(connection: connection, transaction: @user_transaction)
          end
      end

      def dirty!
        @dirty = true
      end

      def dirty?
        @dirty
      end

      def open?
        !closed?
      end

      def aborted?
        @connection.transaction_manager.aborted?
      end

      def closed?
        @state.finalized?
      end

      def add_record(record, ensure_finalize = true)
        @records ||= []
        if ensure_finalize
          @records << record
        else
          @lazy_enrollment_records ||= ObjectSpace::WeakMap.new
          @lazy_enrollment_records[record] = record
        end
      end

      def before_commit(&block)
        if @state.finalized?
          raise ActiveRecordError, "Cannot register callbacks on a finalized transaction"
        end

        (@callbacks ||= []) << Callback.new(:before_commit, block)
      end

      def after_commit(&block)
        if @state.finalized?
          raise ActiveRecordError, "Cannot register callbacks on a finalized transaction"
        end

        (@callbacks ||= []) << Callback.new(:after_commit, block)
      end

      def after_rollback(&block)
        if @state.finalized?
          raise ActiveRecordError, "Cannot register callbacks on a finalized transaction"
        end

        (@callbacks ||= []) << Callback.new(:after_rollback, block)
      end

      def records
        if @lazy_enrollment_records
          @records.concat @lazy_enrollment_records.values
          @lazy_enrollment_records = nil
        end
        @records
      end

      # Can this transaction's current state be recreated by
      # rollback+begin ?
      def restartable?
        joinable? && !dirty?
      end

      def incomplete!
        @instrumenter.finish(:incomplete) if materialized? && @instrumenter.started?
      end

      def finish_rollback
      end

      def materialize!
        @materialized = true
        @instrumenter.start
      end

      def materialized?
        @materialized
      end

      def restoring? # :nodoc:
        @restoring
      end

      def restore!
        if materialized?
          incomplete!
          @materialized = false
          @restoring = true
        end

        # A restore whose BEGIN failed is resumed by the next one, as
        # reconnect! retries.
        if @restoring
          materialize!
          @restoring = false
        end
      end

      def rollback_records
        if records
          begin
            ite = unique_records

            instances_to_run_callbacks_on = prepare_instances_to_run_callbacks_on(ite)

            run_action_on_records(ite, instances_to_run_callbacks_on) do |record, should_run_callbacks|
              record.rolledback!(force_restore_state: full_rollback?, should_run_callbacks: should_run_callbacks)
            end
          ensure
            ite&.each do |i|
              i.rolledback!(force_restore_state: full_rollback?, should_run_callbacks: false)
            end
          end
        end

        @callbacks&.each(&:after_rollback)
      end

      def before_commit_records
        if @run_commit_callbacks
          if records
            ite = unique_records

            if ite.one?
              ite.first.before_committed!
            elsif ActiveRecord.before_committed_on_all_records
              ite.sort_by!(&DeadlockPreventionOrder)

              instances_to_run_callbacks_on = records.each_with_object({}) do |record, candidates|
                candidates[record] = record
              end

              run_action_on_records(ite, instances_to_run_callbacks_on) do |record, should_run_callbacks|
                record.before_committed! if should_run_callbacks
              end
            else
              records.uniq.sort_by(&DeadlockPreventionOrder).each(&:before_committed!)
            end
          end

          @callbacks&.each(&:before_commit)
        end
        # Note: When @run_commit_callbacks is false #commit_records takes care of appending
        # remaining callbacks to the parent transaction
      end

      def commit_records
        if records
          begin
            ite = unique_records

            if @run_commit_callbacks && ite.one?
              record = ite.shift
              record.committed!(should_run_callbacks: record.trigger_transactional_callbacks?)
            elsif @run_commit_callbacks
              instances_to_run_callbacks_on = prepare_instances_to_run_callbacks_on(ite)

              run_action_on_records(ite, instances_to_run_callbacks_on) do |record, should_run_callbacks|
                record.committed!(should_run_callbacks: should_run_callbacks)
              end
            else
              while record = ite.shift
                # if not running callbacks, only adds the record to the parent transaction
                connection.add_transaction_record(record)
              end
            end
          ensure
            ite&.each { |i| i.committed!(should_run_callbacks: false) }
          end
        end

        if @run_commit_callbacks
          @callbacks&.each(&:after_commit)
        elsif @callbacks
          connection.current_transaction.append_callbacks(@callbacks)
        end
      end

      def full_rollback?; true; end
      def joinable?; @joinable; end
      def instrumented?; @instrument; end

      protected
        def append_callbacks(callbacks) # :nodoc:
          (@callbacks ||= []).concat(callbacks)
        end

      private
        # A transaction begun with `instrument: false` sends its own
        # statements without `sql.active_record` events.
        def with_sql_notifications(&block)
          @instrument ? yield : connection.without_sql_notifications(&block)
        end

        def unique_records
          records.uniq(&:__id__)
        end

        def run_action_on_records(records, instances_to_run_callbacks_on)
          while record = records.shift
            should_run_callbacks = record.__id__ == instances_to_run_callbacks_on[record].__id__

            yield record, should_run_callbacks
          end
        end

        def prepare_instances_to_run_callbacks_on(records)
          records.each_with_object({}) do |record, candidates|
            next unless record.trigger_transactional_callbacks?

            earlier_saved_candidate = candidates[record]

            next if earlier_saved_candidate && record.class.run_commit_callbacks_on_first_saved_instances_in_transaction

            # If the candidate instance destroyed itself in the database, then
            # instances which were added to the transaction afterwards, and which
            # think they updated themselves, are wrong. They should not replace
            # our candidate as an instance to run callbacks on
            next if earlier_saved_candidate&.destroyed? && !record.destroyed?

            # If the candidate instance was created inside of this transaction,
            # then instances which were subsequently loaded from the database
            # and updated need that state transferred to them so that
            # the after_create_commit callbacks are run
            record._new_record_before_last_commit = true if earlier_saved_candidate&._new_record_before_last_commit

            # The last instance to save itself is likeliest to have internal
            # state that matches what's committed to the database
            candidates[record] = record
          end
        end
    end

    # Active Record Restart Parent \Transaction
    # =========================================
    class RestartParentTransaction < Transaction
      def initialize(connection, parent_transaction, **options)
        super(connection, **options)

        @parent = parent_transaction

        if isolation_level
          raise ActiveRecord::TransactionIsolationError, "cannot set transaction isolation in a nested transaction"
        end

        @parent.state.add_child(@state)
      end

      delegate :materialize!, :materialized?, :restart, :finish_restart, :isolation, to: :@parent

      def restore!
        # It has no BEGIN of its own to restore: its parent restores it.
      end

      def incomplete!
        # It shares its parent's instrumentation.
      end

      def rollback
        @state.rollback!
        @restarted_parent = !@parent.invalidated? && @parent.restart
      end

      def finish_rollback
        @parent.finish_restart if @restarted_parent
      end

      def commit
        @state.commit!
      end

      def full_rollback?; false; end
    end

    # Active Record Savepoint \Transaction
    # ====================================
    class SavepointTransaction < Transaction
      def initialize(connection, savepoint_name, parent_transaction, **options)
        super(connection, **options)

        @parent_transaction = parent_transaction
        parent_transaction.state.add_child(@state)

        if isolation_level
          raise ActiveRecord::TransactionIsolationError, "cannot set transaction isolation in a nested transaction"
        end

        @savepoint_name = savepoint_name
      end

      # Delegates to parent transaction's isolation level
      def isolation
        @parent_transaction.isolation
      end

      def isolation=(isolation) # :nodoc:
        @parent_transaction.isolation = isolation
      end

      def materialize!
        with_sql_notifications { connection.begin_savepoint_transaction(savepoint_name) }
        super
      end

      def restart
        return false unless materialized?

        with_sql_notifications { connection.rollback_to_savepoint(savepoint_name) }
        true
      end

      def finish_restart
        # As RealTransaction#finish_restart: after the ROLLBACK TO SAVEPOINT and
        # after the RestartParentTransaction is off the stack.
        @instrumenter.finish(:restart)
      ensure
        @instrumenter.start
      end

      def rollback
        unless @state.invalidated?
          with_sql_notifications { connection.rollback_savepoint_transaction(savepoint_name) } if materialized?
        end
        @state.rollback!
        @instrumenter.finish(:rollback) if materialized? && @instrumenter.started?
      end

      def commit
        with_sql_notifications { connection.commit_savepoint_transaction(savepoint_name) } if materialized?
        @state.commit!
        @instrumenter.finish(:commit) if materialized?
      end

      def full_rollback?; false; end
    end

    # Active Record Real \Transaction
    # ===============================
    class RealTransaction < Transaction
      def materialize!
        begin_transaction_on_connection
        super
      end

      def restart
        return false unless materialized?

        if connection.supports_restart_db_transaction?
          with_sql_notifications { connection.restart_db_transaction }
        else
          with_sql_notifications { connection.rollback_db_transaction }
          # The ROLLBACK reconnected and its restore failed: the next query
          # resumes the restore, which sends the BEGIN.
          return false if restoring?

          @materialized = false
          begin
            begin_transaction_on_connection
          rescue Exception => error
            invalidate!(error)
            @instrumenter.finish(:incomplete) if @instrumenter.started?
            raise
          end
          @materialized = true
        end

        true
      end

      def finish_restart
        # Finish the event after the restart and after the RestartParentTransaction
        # is off the stack, so queries from subscribers run against the restarted
        # parent transaction.
        @instrumenter.finish(:restart)
      ensure
        @instrumenter.start
      end

      def rollback
        if materialized? || @begin_sent
          unless @state.invalidated?
            with_sql_notifications do
              connection.rollback_db_transaction
              connection.reset_isolation_level if isolation_level && materialized?
            end
          end
        end
        @state.full_rollback!
        @instrumenter.finish(:rollback) if materialized? && @instrumenter.started?
      end

      def commit
        with_sql_notifications { connection.commit_db_transaction } if materialized? || @begin_sent
        @state.full_commit!
        @instrumenter.finish(:commit) if materialized?
        # Once committed, so that its failure cannot get the transaction rolled back.
        with_sql_notifications { connection.reset_isolation_level } if isolation_level && materialized?
      end

      private
        def begin_transaction_on_connection
          # An interrupt can arrive after the server got the BEGIN and before
          # we mark the transaction materialized: roll it back all the same.
          @begin_sent = true
          begin
            with_sql_notifications do
              if joinable?
                if isolation_level
                  connection.begin_isolated_db_transaction(isolation_level)
                else
                  connection.begin_db_transaction
                end
              else
                connection.begin_deferred_transaction(isolation_level)
              end
            end
          rescue
            # The BEGIN failed, so the server has no transaction.
            @begin_sent = false
            raise
          end
        end
    end

    class TransactionManager # :nodoc:
      def initialize(connection)
        @stack = []
        @connection = connection
        @has_unmaterialized_transactions = false
        @materializing_transactions = false
        @lazy_transactions_enabled = true
      end

      def begin_transaction(isolation: nil, joinable: true, _lazy: true, _instrument: true)
        @connection.lock.synchronize do
          run_commit_callbacks = !current_transaction.joinable?
          transaction =
            if @stack.empty?
              RealTransaction.new(
                @connection,
                isolation: isolation,
                joinable: joinable,
                run_commit_callbacks: run_commit_callbacks,
                instrument: _instrument
              )
            elsif @connection.restart_parent_transactions? && current_transaction.restartable?
              RestartParentTransaction.new(
                @connection,
                current_transaction,
                isolation: isolation,
                joinable: joinable,
                run_commit_callbacks: run_commit_callbacks,
                instrument: _instrument
              )
            else
              SavepointTransaction.new(
                @connection,
                "active_record_#{@stack.size}",
                current_transaction,
                isolation: isolation,
                joinable: joinable,
                run_commit_callbacks: run_commit_callbacks,
                instrument: _instrument
              )
            end

          unless transaction.materialized?
            if @connection.supports_lazy_transactions? && lazy_transactions_enabled? && _lazy
              @has_unmaterialized_transactions = true
              @stack.push(transaction)
            else
              materialize_transactions
              @stack.push(transaction)
              unless transaction.materialized?
                begin
                  @materializing_transactions = true
                  transaction.materialize!
                rescue Exception
                  @materializing_transactions = false
                  if transaction.materialized?
                    rollback_transaction(transaction)
                  else
                    @stack.pop if @stack.last == transaction
                  end
                  raise
                ensure
                  @materializing_transactions = false
                end
              end
            end
          else
            @stack.push(transaction)
          end
          transaction
        end
      end

      def disable_lazy_transactions!
        materialize_transactions
        @lazy_transactions_enabled = false
      end

      def enable_lazy_transactions!
        @lazy_transactions_enabled = true
      end

      def lazy_transactions_enabled?
        @lazy_transactions_enabled
      end

      def dirty_current_transaction
        current_transaction.dirty!
      end

      def restore_transactions
        return false unless restorable?

        # Each restore! sends its own BEGIN or SAVEPOINT, in order. Keep
        # begin_savepoint_transaction from materializing the rest of the stack in the
        # middle of it, and put back the guard we found: a restore can run inside
        # materialize_transactions.
        materializing = @materializing_transactions
        @materializing_transactions = true
        begin
          @stack.each(&:restore!)
        ensure
          @materializing_transactions = materializing
        end

        true
      end

      def restorable?
        # The database already rolled back an aborted transaction: a restore
        # would send a BEGIN that nothing commits or rolls back.
        !@committing_dirty && !aborted? && @stack.none? { |transaction| transaction.dirty? }
      end

      def abandon!(error)
        @stack.first&.invalidate!(error)
      end

      def abort!(error)
        # When only RestartParentTransactions sit below the first transaction
        # that ran queries, rolling it back restarts the database transaction,
        # so nothing outside it is lost.
        index = @stack.index(&:dirty?) || @stack.size - 1

        if index > 0 && @stack[1..index].all?(RestartParentTransaction)
          @stack[index].invalidate!(error)
        else
          @stack.first&.invalidate!(error)
        end
      end

      def aborted?
        # A block is faster than Symbol#to_proc, and every query checks this
        # several times.
        @stack.any? { |transaction| transaction.invalidated? }
      end

      def materialize_transactions
        raise_if_aborted

        if @has_unmaterialized_transactions
          @connection.lock.synchronize do
            return if @materializing_transactions
            raise_if_aborted
            # A reconnect that failed inside its restore left a transaction
            # that is neither materialized nor restored. Its BEGIN belongs to
            # the restore: reconnect first, or it would be sent twice.
            @connection.verify! if @stack.any?(&:restoring?)

            begin
              @materializing_transactions = true
              @stack.each { |t| t.materialize! unless t.materialized? }
            ensure
              @materializing_transactions = false
            end
            @has_unmaterialized_transactions = false

            # A start_transaction.active_record subscriber can rescue an error
            # that rolled the transaction back.
            raise_if_aborted
          end
        end
      end

      def commit_transaction
        raise_if_aborted

        @connection.lock.synchronize do
          transaction = @stack.last

          begin
            # Once the transaction is popped, a reconnect restores the stack
            # without it, and its COMMIT or RELEASE SAVEPOINT would go to a
            # connection that never got its BEGIN or SAVEPOINT. Reconnect, if
            # needed, while it can still be restored. Not while a query is in
            # flight: that COMMIT has to wait for it. A transaction that
            # restarts its parent sends nothing.
            if transaction.materialized? && !transaction.is_a?(RestartParentTransaction) && !@connection.query_in_progress?
              @connection.verify
              # A start_transaction.active_record subscriber of the restore
              # can rescue an error that rolled the transaction back.
              raise_if_aborted
            end

            transaction.before_commit_records
          ensure
            @stack.pop
          end

          dirty_current_transaction if transaction.dirty?

          begin
            # A COMMIT of a transaction that sent queries must not reconnect:
            # the new connection has nothing to commit. An interrupt can
            # abandon a query before the transaction is marked dirty.
            @committing_dirty = transaction.dirty? ||
              (transaction.materialized? && @connection.query_in_progress?)
            transaction.commit
          rescue ActiveRecord::TransactionRollbackError
            # A failed COMMIT has already ended the transaction, so the caller
            # should skip the ROLLBACK it would otherwise issue.
            transaction.invalidate! unless transaction.state.completed?
            raise
          ensure
            @committing_dirty = false
          end

          transaction.commit_records
        end
      end

      def rollback_transaction(transaction = nil)
        @connection.lock.synchronize do
          transaction ||= @stack.last
          begin
            begin
              transaction.rollback
            rescue DeadlineExceededError => error
              transaction.invalidate!(error)
              @connection.abandon_connection(error)
              transaction.rollback
            end
          ensure
            @stack.pop if @stack.last == transaction
          end
          begin
            transaction.finish_rollback
          ensure
            transaction.rollback_records
          end
        end
      end

      def within_new_transaction(isolation: nil, joinable: true)
        raise_if_aborted

        isolation ||= @connection.pool.pool_transaction_isolation_level
        @connection.lock.synchronize do
          transaction = begin_transaction(isolation: isolation, joinable: joinable)
          begin
            yield transaction.user_transaction
          rescue Exception => error
            rollback_transaction
            after_failure_actions(transaction, error)

            raise
          ensure
            unless error
              if Thread.current.status == "aborting"
                rollback_transaction
              else
                begin
                  commit_transaction
                rescue ActiveRecord::ConnectionFailed
                  transaction.invalidate! unless transaction.state.completed?
                  raise
                rescue Exception
                  rollback_transaction(transaction) unless transaction.state.completed?
                  raise
                end
              end
            end
            completed = transaction.state.completed?
          end
        ensure
          # First thing, so that an interrupt cannot keep throw_away! from running:
          # reading a local variable is no point where one can arrive.
          unless completed
            Thread.handle_interrupt(Object => :never) do
              unless transaction&.state&.completed?
                @connection.throw_away!
                transaction&.incomplete!

                # An interrupt can leave the block before it popped its
                # transaction: the block around it must not take it for its own.
                if transaction && (index = @stack.index(transaction))
                  @stack.slice!(index..)
                end
              end
            end
          end
        end
      end

      def open_transactions
        @stack.size
      end

      def current_transaction
        @stack.last || NULL_TRANSACTION
      end

      def raise_if_aborted # :nodoc:
        return unless aborted?

        cause = @stack.find(&:invalidated?).invalidated_by
        if cause.is_a?(DeadlineExceededError)
          raise DeadlineExceededError, "The database already rolled back this transaction", cause: cause
        end

        raise ActiveRecord::TransactionAborted.new(
          "The database already rolled back this transaction", connection_pool: @connection.pool
        ), cause: cause
      end

      private
        NULL_TRANSACTION = NullTransaction.new.freeze

        # Deallocate invalidated prepared statements outside of the transaction
        def after_failure_actions(transaction, error)
          return unless transaction.is_a?(RealTransaction)
          return unless error.is_a?(ActiveRecord::PreparedStatementCacheExpired)
          @connection.clear_cache!
        end
    end

    class DeadlockPreventionOrder # :nodoc:
      include Comparable

      def self.to_proc
        method(:new).to_proc
      end

      # Each Ractor keeps its own cache: a class-level map would not be
      # readable from the others.
      def self.association_depth(model, stack: [])
        cache = ActiveSupport::Ractors.store_if_absent(:active_record_association_depths) { ObjectSpace::WeakKeyMap.new }
        cache[model] ||= begin
          depths = model.reflect_on_all_associations(:belongs_to).filter_map do |belonging|
            next unless belonging.options[:touch]

            if belonging.polymorphic?
              1
            elsif stack.include?(belonging.klass) || belonging.table_name == model.table_name
              0
            else
              association_depth(belonging.klass, stack: [model].concat(stack)) + 1
            end
          end

          depths.max || 0
        end
      end

      delegate :association_depth, to: :class

      attr_reader :object

      def initialize(record)
        @object = record
      end

      def <=>(other)
        if model? && other.model?
          by_depth(other) || by_table(other) || by_id(other)
        else
          (model? ? 0 : 1) <=> (other.model? ? 0 : 1)
        end
      end

      protected
        def model?
          ActiveRecord::Base === object
        end

        # A record is compared with several others while sorting: each of
        # these is read once, when first compared.
        def depth
          @depth ||= association_depth(object.class)
        end

        def table_name
          @table_name ||= object.class.table_name
        end

        def id
          defined?(@id) ? @id : (@id = object.id)
        end

      private
        def by_depth(other)
          (other.depth <=> depth).nonzero?
        end

        def by_table(other)
          (table_name <=> other.table_name).nonzero?
        end

        def by_id(other)
          (id <=> other.id) || 0
        end
    end
  end
end
