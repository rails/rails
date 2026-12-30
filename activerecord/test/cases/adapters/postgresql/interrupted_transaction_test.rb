# frozen_string_literal: true

require "cases/helper"
require "timeout"

module ActiveRecord
  class PostgreSQLInterruptedTransactionTest < ActiveRecord::PostgreSQLTestCase
    include ActiveRecord::TestCase::WaitForTestHelper

    # Stands in for Timeout::ExitException, or a fiber scheduler's cancel.
    class Interrupted < Exception; end

    self.use_transactional_tests = false

    setup do
      @connection = ActiveRecord::Base.lease_connection
      @connection.create_table(:interrupted_rows, force: true, id: false) do |t|
        t.integer :id
      end
    end

    teardown do
      @pool&.disconnect!
      @connection.drop_table :interrupted_rows, if_exists: true
    end

    def test_savepoint_block_that_timed_out_is_rolled_back
      pool.with_connection do |connection|
        connection.transaction do
          connection.execute("INSERT INTO interrupted_rows VALUES (1)")
          begin
            Timeout.timeout(0.5) do
              connection.transaction(requires_new: true) do
                connection.execute("INSERT INTO interrupted_rows VALUES (2)")
                connection.execute("INSERT INTO interrupted_rows SELECT 3 FROM pg_sleep(1.5)")
              end
            end
          rescue Timeout::Error
          end
          connection.execute("INSERT INTO interrupted_rows VALUES (4)")
        end
      end

      assert_equal [1, 4], ids
    end

    def test_transaction_that_returns_after_a_rescued_timeout_is_committed
      pool.with_connection do |connection|
        connection.transaction do
          connection.execute("INSERT INTO interrupted_rows VALUES (1)")
          begin
            Timeout.timeout(0.5) { connection.execute("SELECT pg_sleep(1.5)") }
          rescue Timeout::Error
          end
        end
      end

      assert_equal [1], ids
    end

    def test_verify_after_a_rescued_timeout_keeps_the_transaction
      pool.with_connection do |connection|
        connection.transaction do
          connection.execute("INSERT INTO interrupted_rows VALUES (1)")
          begin
            Timeout.timeout(0.5) { connection.execute("SELECT pg_sleep(1.5)") }
          rescue Timeout::Error
          end
          connection.verify!
          connection.execute("INSERT INTO interrupted_rows VALUES (2)")
        end
      end

      assert_equal [1, 2], ids
    end

    def test_checkout_of_a_pinned_connection_after_a_rescued_timeout_keeps_the_transaction
      # As transactional tests use it: each request checks out the pinned connection.
      pool.pin_connection!(true)
      pool.with_connection { |connection| connection.execute("INSERT INTO interrupted_rows VALUES (1)") }
      begin
        Timeout.timeout(0.5) { pool.with_connection { |connection| connection.execute("SELECT pg_sleep(1.5)") } }
      rescue Timeout::Error
      end

      Thread.new do
        pool.with_connection do |connection|
          connection.execute("INSERT INTO interrupted_rows VALUES (2)")
          assert_equal [1, 2], connection.select_values("SELECT id FROM interrupted_rows ORDER BY id")
        end
      end.join

      assert pool.unpin_connection!, "the transaction was lost"
      assert_empty ids
    end

    def test_transaction_that_returns_after_two_interrupts_is_committed
      interrupted = Class.new(Exception)

      pool.with_connection do |connection|
        # A second interrupt arrives while the first one is being handled,
        # before the abandoned query marks the transaction dirty.
        armed = true
        connection.singleton_class.prepend(Module.new do
          define_method(:dirty_current_transaction) do
            if armed && query_in_progress?
              armed = false
              raise interrupted
            end
            super()
          end
        end)

        connection.transaction do
          Timeout.timeout(0.5) { connection.execute("INSERT INTO interrupted_rows SELECT 1 FROM pg_sleep(1.5)") }
        rescue interrupted
        end

        assert_not armed, "the second interrupt never arrived"
      end

      assert_equal [1], ids
    end

    def test_transaction_whose_connection_was_lost_does_not_return_as_if_committed
      reached_commit = false

      assert_raises(ActiveRecord::ConnectionNotEstablished) do
        pool.with_connection do |connection|
          connection.transaction do
            connection.execute("INSERT INTO interrupted_rows VALUES (1)")
            terminate(connection.select_value("SELECT pg_backend_pid()"))
            begin
              connection.execute("INSERT INTO interrupted_rows VALUES (2)")
            rescue ActiveRecord::ConnectionFailed
            end
            reached_commit = true
          end
        end
      end

      assert reached_commit
      assert_empty ids
    end

    def test_block_that_rescues_a_failed_connect_stays_in_its_transaction
      failures = 1
      pool(connection_retries: 0).with_connection do |connection|
        fail_configure_connection(connection) do
          (failures -= 1; raise ActiveRecord::ConnectionFailed, "the server closed the connection") if failures > 0
        end

        connection.transaction do
          begin
            connection.execute("INSERT INTO interrupted_rows VALUES (1)")
          rescue ActiveRecord::ConnectionFailed
          end
          connection.execute("INSERT INTO interrupted_rows VALUES (2)")
          raise ActiveRecord::Rollback
        end
      rescue ActiveRecord::ActiveRecordError
      end

      assert_equal 0, failures
      assert_empty ids
    end

    def test_block_that_rescues_an_interrupted_connect_stays_in_its_transaction
      interrupt = true
      pool.with_connection do |connection|
        fail_configure_connection(connection) do
          (interrupt = false; raise Interrupted) if interrupt
        end

        connection.transaction do
          begin
            connection.execute("INSERT INTO interrupted_rows VALUES (1)")
          rescue Interrupted
          end
          connection.execute("INSERT INTO interrupted_rows VALUES (2)")
          raise ActiveRecord::Rollback
        end
      rescue ActiveRecord::ActiveRecordError
      end

      assert_not interrupt
      assert_empty ids
    end

    def test_restoring_reconnect_keeps_the_callers_interrupt_mask
      connection = pool.checkout
      connection.define_singleton_method(:reconnect) do
        target = Thread.current
        Thread.new { target.raise(Interrupted) }.join
        super()
      end
      manager = connection.transaction_manager

      assert_mask_preserved { connection.reconnect!(restore_transactions: true) }
      assert_same manager, connection.transaction_manager
      assert_predicate connection, :connected?
    end

    def test_interrupted_restoring_reconnect_puts_the_transactions_back
      connection = pool.checkout
      manager = connection.transaction_manager
      configured = false
      connection.define_singleton_method(:configure_connection) do
        target = Thread.current
        Thread.new { target.raise(Interrupted) }.join
        configured = true
      end

      assert_raises(Interrupted) { connection.reconnect!(restore_transactions: true) }
      assert_not configured, "configure_connection was not interrupted"
      assert_same manager, connection.transaction_manager
      assert_not_predicate connection, :connected?
    end

    def test_connection_thrown_away_by_an_interrupted_savepoint_rollback_is_not_connected_again
      connection = nil

      assert_raises(Interrupted) do
        pool.with_connection do |conn|
          connection = conn
          conn.transaction do
            conn.execute("INSERT INTO interrupted_rows VALUES (1)")
            conn.transaction(requires_new: true) do
              conn.execute("INSERT INTO interrupted_rows VALUES (2)")
              conn.define_singleton_method(:exec_rollback_to_savepoint) { |*| raise Interrupted }
              raise "the block fails"
            end
          end
        end
      end

      assert_not_includes pool.connections, connection
      assert_not_predicate connection, :connected?, "the pool no longer has the connection, but it is connected"
      assert_empty ids
    end

    def test_two_interrupts_after_the_block_leave_no_transaction_open
      # The first arrives once the block returned, before commit_transaction,
      # and the second as the ensure calls throw_away!.
      interrupt_at([:c_call, :status], [:call, :throw_away!]) do |connection, trace|
        connection.transaction do
          connection.execute("INSERT INTO interrupted_rows VALUES (1)")
          trace.enable(target_thread: Thread.current)
        end
      end

      pool.with_connection { |connection| connection.execute("INSERT INTO interrupted_rows VALUES (2)") }
      assert_equal [2], ids
    end

    def test_three_interrupts_leave_no_transaction_open
      # The first arrives once the server has the BEGIN, the second in the
      # rollback, and the third as the ensure calls throw_away!.
      interrupt_at([:return, :begin_db_transaction], [:call, :rollback_db_transaction], [:call, :throw_away!]) do |connection, trace|
        trace.enable(target_thread: Thread.current)
        connection.transaction { connection.execute("INSERT INTO interrupted_rows VALUES (1)") }
      end

      pool.with_connection { |connection| connection.execute("INSERT INTO interrupted_rows VALUES (2)") }
      assert_equal [2], ids
    end

    def test_block_around_an_interrupted_savepoint_block_does_not_return_as_if_committed
      # The interrupt arrives once the inner block returned, before its
      # commit_transaction, and the application rescues it around that block.
      interrupt_at([:c_call, :status], raises: ActiveRecord::ConnectionNotEstablished) do |connection, trace|
        connection.transaction do
          connection.execute("INSERT INTO interrupted_rows VALUES (1)")
          begin
            connection.transaction(requires_new: true) { trace.enable(target_thread: Thread.current) }
          rescue Interrupted
          end
        end
      end

      assert_empty ids
    end

    private
      def pool(**options)
        @pool ||= begin
          db_config = ActiveRecord::Base.connection_pool.db_config
          config = db_config.configuration_hash.merge(max_connections: 1, checkout_timeout: 2, reaping_frequency: nil, **options)
          hash_config = ActiveRecord::DatabaseConfigurations::HashConfig.new(db_config.env_name, db_config.name, config)
          pool_config = ActiveRecord::ConnectionAdapters::PoolConfig.new(ActiveRecord::Base, hash_config, :writing, :default)
          ActiveRecord::ConnectionAdapters::ConnectionPool.new(pool_config)
        end
      end

      # Runs the block after each configure_connection of +connection+, as if
      # the new connection failed at its end.
      def fail_configure_connection(connection, &block)
        connection.singleton_class.prepend(Module.new do
          define_method(:configure_connection) do
            super()
            block.call
          end
        end)
      end

      # Raises Interrupted in the thread that runs the block, with Thread#raise
      # as Timeout does, at each of +points+ in turn: a TracePoint event and
      # method, once the block enables the trace. The thread must end with
      # +raises+.
      def interrupt_at(*points, raises: Interrupted)
        trace = TracePoint.new(:call, :return, :c_call) do |tp|
          if points.first == [tp.event, tp.method_id] && (tp.event != :c_call || Thread === tp.self)
            points.shift
            Thread.current.raise(Interrupted)
          end
        end

        thread = Thread.new do
          Thread.current.report_on_exception = false
          pool.with_connection do |connection|
            connection.select_value("SELECT 1")
            yield connection, trace
          ensure
            trace.disable
          end
        end

        assert_raises(raises) { thread.join }
        assert_empty points, "an interrupt never arrived"
      end

      def assert_mask_preserved
        returned = false
        assert_raises(Interrupted) do
          Thread.handle_interrupt(Object => :never) do
            yield
            returned = true
          end
        end
        assert returned, "interrupted before leaving the caller's mask"
      end

      def ids
        @connection.select_values("SELECT id FROM interrupted_rows ORDER BY id")
      end

      def terminate(pid)
        @connection.execute("SELECT pg_terminate_backend(#{pid.to_i})")
        wait_for(message: "the backend never ended") do
          @connection.select_value("SELECT pg_stat_clear_snapshot()")
          @connection.select_value("SELECT COUNT(*) FROM pg_stat_activity WHERE pid = #{pid.to_i}") == 0
        end
      end
  end
end
