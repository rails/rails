# frozen_string_literal: true

module ActiveRecord
  module ConnectionAdapters
    class QueryIntent # :nodoc:
      # Raised when attempting to deliver to or reset a finalized intent.
      class FinalizedError < ActiveRecordError # :nodoc:
      end

      # Buffers instrumentation events during background execution for later publishing
      class EventBuffer
        #: (ActiveRecord::ConnectionAdapters::QueryIntent, ActiveSupport::Notifications::Instrumenter) -> void
        def initialize(intent, instrumenter)
          @intent = intent
          @instrumenter = instrumenter
          @events = []
        end

        def instrument(name, payload = {}, &block)
          event = @instrumenter.new_event(name, payload)
          begin
            event.record(&block)
          ensure
            @events << event
          end
        end

        def build_handle(name, payload)
          DeferredHandle.new(self, @instrumenter, name, payload)
        end

        def add_event(event)
          @events << event
        end

        def flush
          events, @events = @events, []
          events.each do |event|
            event.payload[:lock_wait] = @intent.lock_wait
            ActiveSupport::Notifications.publish_event(event)
          end
        end

        class DeferredHandle
          def initialize(buffer, instrumenter, name, payload)
            @buffer = buffer
            @event = instrumenter.new_event(name, payload)
            # The adapter keeps filling in the payload after the query has started.
            @event.payload = payload
          end

          def start
            @event.start!
          end

          def finish
            @event.finish!
            @buffer.add_event(@event)
          end

          def payload
            @event.payload
          end
        end
      end

      attr_reader :arel, :name, :prepare, :allow_retry, :allow_async, :deadline,
                  :materialize_transactions, :batch, :pool, :session, :lock_wait,
                  :event_buffer, :error, :finalized
      alias_method :finalized?, :finalized
      attr_writer :raw_sql, :session
      attr_accessor :adapter, :binds, :ran_async, :notification_payload, :log_handle,
                    :retry_budget
      attr_reader :retry_error

      def initialize(adapter:, arel: nil, raw_sql: nil, processed_sql: nil, name: "SQL", binds: [], prepare: false, allow_async: false,
                     allow_retry: false, materialize_transactions: true, batch: false, deadline: nil)
        if arel.nil? && raw_sql.nil? && processed_sql.nil?
          raise ArgumentError, "One of arel, raw_sql, or processed_sql must be provided"
        end

        @adapter = adapter
        @deadline = deadline || ActiveSupport.deadline
        @arel = arel
        @raw_sql = raw_sql
        @name = name
        @binds = binds
        @prepare = prepare
        @allow_async = allow_async
        @ran_async = nil
        @allow_retry = allow_retry
        @materialize_transactions = materialize_transactions
        @batch = batch
        @processed_sql = processed_sql
        @type_casted_binds = nil
        @notification_payload = nil
        @raw_result = nil
        @raw_result_available = false
        @warnings = nil
        @outcome_handled = false
        @warning_error = nil
        @executed = false
        @write_query = nil
        @cast_before_release = false
        @cast_error = nil

        # Deferred execution state
        @pool = adapter.pool
        @session = nil
        @mutex = ActiveSupport::Concurrency::NullLock
        @error = nil
        @lock_wait = nil
        @event_buffer = nil
        @log_handle = nil
        @finalized = false

        @retry_budget = nil
        @retry_error = nil
      end

      def self.unordered_select?(arel)
        ast = arel.respond_to?(:ast) ? arel.ast : arel

        Arel::Nodes::SelectStatement === ast && ast.orders.empty?
      end

      def self.shuffle_rows?(arel)
        ActiveRecord.shuffle_unordered_selects && unordered_select?(arel)
      end

      # Returns a hash representation of the QueryIntent for debugging/introspection
      def to_h
        {
          arel: arel,
          raw_sql: raw_sql,
          processed_sql: processed_sql,
          name: name,
          binds: binds,
          prepare: prepare,
          allow_async: allow_async,
          allow_retry: allow_retry,
          materialize_transactions: materialize_transactions,
          batch: batch,
          type_casted_binds: type_casted_binds,
          notification_payload: notification_payload
        }
      end

      # Returns a string representation showing key attributes
      def inspect
        "#<#{self.class.name} name=#{name.inspect} allow_retry=#{allow_retry} materialize_transactions=#{materialize_transactions}>"
      end

      # Called by background thread to execute if not already done
      def execute_or_skip
        return unless pending?

        ActiveSupport.with_deadline(@deadline) do
          @session.synchronize do
            return unless pending?

            @pool.with_connection do |connection|
              # The lock of a pinned connection is a real one, and a thread that holds
              # it may be waiting for the mutex: take it first, and never wait for the
              # mutex while holding it.
              connection.lock.synchronize do
                return unless @mutex.try_lock
                previous_instrumenter = ActiveSupport::IsolatedExecutionState[:active_record_instrumenter]
                begin
                  if pending?
                    if connection.sql_notifications?
                      @event_buffer = EventBuffer.new(self, ActiveSupport::Notifications.instrumenter)
                      ActiveSupport::IsolatedExecutionState[:active_record_instrumenter] = @event_buffer
                    end

                    @adapter = connection
                    @ran_async = true
                    run_query!
                    pump_retries
                    cast_before_release
                    # Finish the log of a failure here, with the mutex and on the thread
                    # that holds the connection, rather than in its checkin.
                    finish_log(exception: @error) if @error
                  end
                rescue => error
                  # execute_intent may have finalized the intent already: nobody can
                  # deliver to it any more, so nobody may run it again.
                  @error = error
                  @raw_result_available = true
                  finish_log(exception: error) if @adapter
                ensure
                  ActiveSupport::IsolatedExecutionState[:active_record_instrumenter] = previous_instrumenter
                  @mutex.unlock
                end
              end
            end
          end
        end
      end

      # Is this intent still pending (result not yet available)?
      def pending?
        !@raw_result_available && @session&.active?
      end

      # Was this intent canceled?
      def canceled?
        @session && !@session.active?
      end

      def cancel
        return unless pending?
        # Whoever holds the mutex is running the query: too late to cancel it.
        return unless @mutex.try_lock

        begin
          if pending?
            @error = FutureResult::Canceled.new
            @finalized = true
            @raw_result_available = true
          end
        ensure
          @mutex.unlock
        end
      end

      # Returns raw SQL, compiling from arel if needed, memoized
      def raw_sql
        @raw_sql ||
          begin
            compile_arel!
            @raw_sql
          end
      end

      # Returns preprocessed SQL, memoized
      def processed_sql
        @processed_sql ||= preprocess_query
      end

      def type_casted_binds
        @type_casted_binds ||=
          begin
            compile_arel!
            adapter.type_casted_binds(binds)
          end
      end

      def has_binds?
        compile_arel!
        binds && !binds.empty?
      end

      def execute!
        if can_run_async?
          async_schedule!(ActiveRecord::Base.asynchronous_queries_session)
        else
          @ran_async = false
          run_query!
        end
      ensure
        @executed = true
      end

      def future_result
        # A scheduled intent can still be waiting for an adapter when its
        # session ends. Let the future report the cancellation.
        if @session
          FutureResult.new(self)
        else
          FutureResult.wrap(cast_result)
        end
      end

      def finish
        # Just to consume/close the result, unless it was cast already
        @cast_before_release ? cast_result : affected_rows
        nil
      end

      def deliver_result(value, warnings: nil)
        raise FinalizedError, "delivering result to a finalized intent" if @finalized

        adapter.lock.synchronize do
          @raw_result = value
          @warnings = warnings
          @error = nil

          mark_transaction_dirty

          @raw_result_available = true
        end

        finish_log
      end

      def deliver_failure(exception, warnings: nil)
        raise FinalizedError, "delivering failure to a finalized intent" if @finalized

        adapter.lock.synchronize do
          @error = exception
          @warnings = warnings

          adapter.downgrade_connection_after_error(exception)
          retryable = adapter.retryable_failure?(exception, @retry_budget)
          mark_transaction_dirty unless retryable

          @raw_result_available = !retryable
        end
      end

      def reset_for_retry
        raise FinalizedError, "resetting a finalized intent" if @finalized

        @raw_result = nil
        @raw_result_available = false
        @warnings = nil
        @outcome_handled = false
        @warning_error = nil
        @error = nil
      end

      def abandon_retry # :nodoc:
        # Settle the failure that led to the current retry, without re-sending the query.
        @error = @retry_error
        settle_failure
      end

      # Check if result has been populated yet (without blocking)
      def raw_result_available?
        @raw_result_available
      end

      # Access the raw result, ensuring it's available first
      def raw_result
        ensure_result
        @raw_result
      end

      # Ensure the result is available, blocking if necessary
      def ensure_result
        if @outcome_handled
          raise @error if @error
          raise @warning_error if @warning_error
          return
        end

        if @session
          # Async was scheduled: wait for result (sets lock_wait)
          execute_or_wait
        end

        @event_buffer&.flush
        pump_retries
        @event_buffer&.flush

        if @error
          begin
            adapter.handle_warnings(self, @warnings) if adapter
          rescue
            # The query failed, so we need to swallow this exception
            # from handle_warnings to avoid masking the original.
          end
          finish_log(exception: @error)
          @outcome_handled = true
          @event_buffer&.flush
          raise @error
        end

        begin
          adapter.handle_warnings(self, @warnings)
        rescue => warning_error
          @warning_error = warning_error
          @outcome_handled = true
          @event_buffer&.flush
          raise
        end

        @outcome_handled = true
        @event_buffer&.flush
      end

      def cast_result
        raise "Cannot call cast_result before query has executed" unless @executed
        raise "Cannot call cast_result after affected_rows has been called" if defined?(@affected_rows)

        ensure_result
        raise @cast_error if @cast_error
        @cast_result ||= cast_raw_result
      end

      def affected_rows
        raise "Cannot call affected_rows before query has executed" unless @executed
        raise "Cannot call affected_rows after cast_result has been called" if defined?(@cast_result)

        ensure_result
        @affected_rows ||= adapter.send(:affected_rows, @raw_result)
      end

      def finish_log(exception: nil) # :nodoc:
        return if @finalized

        settle_failure if exception
        @finalized = true
        adapter.finish_intent_log(self, exception: exception)
      end

      private
        # Retry a delivered failure while the adapter remains available. Scoped
        # connection owners call this before releasing their connection; otherwise
        # result observation takes responsibility for pumping retries.
        def pump_retries
          while !@finalized && @error && adapter.attempt_retry(@error, @retry_budget)
            @retry_error = @error
            reset_for_retry
            run_query!
          end

          settle_failure
        end

        def settle_failure
          return unless @error && !@raw_result_available

          adapter.lock.synchronize do
            mark_transaction_dirty
            @raw_result_available = true
          end
        end

        # Casting can use the connection that ran the query: on PostgreSQL an
        # unknown type OID loads its type with another query. Once that
        # connection is back in the pool another thread may own it, so a
        # scheduled intent casts its result before releasing it.
        def cast_before_release
          return if @error || !@raw_result_available || defined?(@cast_result)

          @cast_before_release = true
          @cast_result = cast_raw_result
        rescue => error
          @cast_error = error
        end

        def cast_raw_result
          adapter.send(:cast_result, @raw_result).shuffle_rows(@arel)
        end

        def mark_transaction_dirty
          adapter.send(:dirty_current_transaction) if @materialize_transactions
        end

        def async_schedule!(session)
          if adapter.current_transaction.joinable?
            raise AsynchronousQueryInsideTransactionError, "Asynchronous queries are not allowed inside transactions"
          end

          # Upgrade to real mutex now that we'll have concurrent access
          @mutex = Mutex.new
          @session = session

          # Force preprocessing on original thread before queuing
          processed_sql

          # Detach from original adapter while in queue
          @adapter = nil

          # Schedule on the pool's async queue
          @pool.schedule_query(self)
        end

        # Heuristically guesses whether this is a write query by examining the outermost
        # SQL operation. Subqueries, function calls, etc are not considered.
        def write_query?
          return @write_query unless @write_query.nil?

          @write_query =
            case arel
            when Arel::SelectManager
              false
            when Arel::InsertManager, Arel::UpdateManager, Arel::DeleteManager
              true
            else
              adapter.write_query?(raw_sql)
            end
        end

        def preprocess_query
          if adapter.preventing_writes? && write_query?
            raise ActiveRecord::ReadOnlyError, "Write query attempted while in readonly mode: #{raw_sql}"
          end

          sql = raw_sql

          # We call transformers after the write checks so we don't need to parse the
          # transformed result (which probably just adds comments we'd need to ignore).
          # This means we assume no transformer will change a read into a write.
          ActiveRecord.query_transformers&.each do |transformer|
            sql = transformer.call(sql, adapter)
          end

          sql
        end

        def compile_arel!
          return if @raw_sql || !@arel
          @raw_sql, @binds, @prepare, @allow_retry = adapter.to_sql_and_binds(@arel, @binds, @prepare, @allow_retry)
          nil
        end

        # Block until result is available, or execute as foreground fallback
        def execute_or_wait
          # The executor holds the mutex until it has cast the result.
          return (@lock_wait = 0.0) if @raw_result_available && !@mutex.locked?

          start = Process.clock_gettime(Process::CLOCK_MONOTONIC, :float_millisecond)
          @mutex.synchronize do
            if pending?
              # The caller is the one waiting for the result, so its deadline prevails over the captured one.
              @deadline = ActiveSupport.deadline
              @pool.with_connection do |connection|
                @adapter = connection
                @ran_async = false  # Foreground fallback, not actually async
                run_query!
                pump_retries
                cast_before_release
              end
            elsif @raw_result_available || @adapter
              # Result was computed by background thread while we waited for mutex
              @lock_wait = Process.clock_gettime(Process::CLOCK_MONOTONIC, :float_millisecond) - start
            else
              # The session ended before anybody ran the query, and nobody will.
              raise FutureResult::Canceled
            end
          rescue => error
            @error = error
            @raw_result_available = true
            @finalized = true unless @adapter
          end
        end

        def can_run_async?
          @allow_async && adapter.async_enabled?
        end

        def run_query!
          adapter.execute_intent(self)
        rescue ::RangeError
          raise if write_query?
          @cast_result = ActiveRecord::Result.empty
          @raw_result_available = true
        end
    end
  end
end
