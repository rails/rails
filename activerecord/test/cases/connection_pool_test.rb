# frozen_string_literal: true

require "cases/helper"
require "active_support/error_reporter/test_helper"
require "active_support/execution_context/test_helper"
require "concurrent/atomic/count_down_latch"

module ActiveRecord
  module ConnectionAdapters
    module ConnectionPoolTests
      include ActiveRecord::TestCase::WaitForTestHelper
      include ActiveSupport::ExecutionContext::TestHelper

      def self.included(test)
        super
        test.use_transactional_tests = false
      end

      attr_reader :pool

      def setup
        # Keep a duplicate pool so we do not bother others
        config = ActiveRecord::Base.connection_pool.db_config
        @db_config = ActiveRecord::DatabaseConfigurations::HashConfig.new(
          config.env_name,
          config.name,
          config.configuration_hash.merge(
            checkout_timeout: 0.2, # Reduce checkout_timeout to speedup tests
          )
        )

        @pool_config = ActiveRecord::ConnectionAdapters::PoolConfig.new(ActiveRecord::Base, @db_config, :writing, :default)
        @pool = ConnectionPool.new(@pool_config)

        @pools = [@pool]

        if in_memory_db?
          # Separate connections to an in-memory database create an entirely new database,
          # with an empty schema etc, so we just stub out this schema on the fly.
          @pool.with_connection do |connection|
            connection.create_table :posts do |t|
              t.integer :cololumn
            end
          end
        end
      end

      def teardown
        super
        @pools&.each(&:disconnect!)
      end

      def test_disconnect_terminates_existing_leases
        lease = @pool.send(:connection_lease)
        assert_not_predicate lease, :terminated?

        @pool.disconnect

        assert_predicate lease, :terminated?
        replacement = @pool.send(:connection_lease)
        assert_not_same lease, replacement
        assert_not_predicate replacement, :terminated?
      end

      def test_checkout_after_close
        connection = pool.lease_connection
        assert_predicate connection, :in_use?

        connection.close
        assert_not_predicate connection, :in_use?

        assert_predicate pool.lease_connection, :in_use?
      end

      def test_released_connection_moves_between_threads
        thread_conn = nil

        new_thread {
          pool.with_connection do |conn|
            thread_conn = conn
          end
        }.join

        assert thread_conn

        new_thread {
          pool.with_connection do |conn|
            assert_equal thread_conn, conn
          end
        }.join
      end

      def test_with_connection
        assert_equal 0, active_connections(pool).size

        main_thread = pool.lease_connection
        assert_equal 1, active_connections(pool).size

        new_thread {
          pool.with_connection do |conn|
            assert conn
            assert_equal 2, active_connections(pool).size
          end
          assert_equal 1, active_connections(pool).size

          pool.with_connection do |conn|
            assert conn
            assert_equal 2, active_connections(pool).size
            pool.lease_connection
          end

          assert_equal 2, active_connections(pool).size
          pool.release_connection
          assert_equal 1, active_connections(pool).size
        }.join

        main_thread.close
        assert_equal 0, active_connections(pool).size
      end

      def test_checkin_finalizes_unfinished_intent_logs_before_callbacks
        pool.with_connection { }
        intent = nil
        finalized_before_checkin_callbacks = nil
        adapter_class = ActiveRecord::ConnectionAdapters::AbstractAdapter
        checkin_callback = -> { finalized_before_checkin_callbacks = intent&.finalized? }
        adapter_class.set_callback(:checkin, :before, checkin_callback)

        events = capture_notifications("sql.active_record") do
          pool.with_connection do |connection|
            intent = QueryIntent.new(
              adapter: connection,
              raw_sql: "SELECT 1",
              name: "SQL",
              materialize_transactions: false
            )
            connection.start_intent_log(intent)

            assert_not_predicate intent, :finalized?
          end
        end

        event = events.find { |notification| notification.payload[:sql] == "SELECT 1" }
        assert_predicate intent, :finalized?
        assert finalized_before_checkin_callbacks
        assert_not_nil event
      ensure
        adapter_class&.skip_callback(:checkin, :before, checkin_callback) if checkin_callback
      end

      def test_new_connection_no_query
        skip("Can't test with in-memory dbs") if in_memory_db?
        assert_equal 0, pool.connections.size
        pool.with_connection { |_conn| } # warm the schema cache
        pool.flush(0)
        assert_equal 0, pool.connections.size

        assert_no_queries do
          pool.with_connection { |_conn| }
        end
      end

      def test_active_connection_in_use
        assert_not_predicate pool, :active_connection?
        main_thread = pool.lease_connection

        assert_predicate pool, :active_connection?

        main_thread.close

        assert_not_predicate pool, :active_connection?
      end

      def test_full_pool_exception
        @pool.checkout_timeout = 0.001 # no need to delay test suite by waiting the whole full default timeout
        @pool.size.times { assert @pool.checkout }

        error = assert_raises(ConnectionTimeoutError) do
          @pool.checkout
        end
        assert_equal @pool, error.connection_pool
        assert_nil error.cause
        assert_includes error.message, "could not obtain a connection from the pool"
        assert_includes error.message, "size=#{@pool.size}, connections=#{@pool.size}, busy=#{@pool.size}, dead=0, idle=0, waiting=1, checkout_timeout=0.001"
        assert_not_includes error.message, "connection:"
        assert_not_includes error.message, "config:"
        assert_not_includes error.message, "role:"
        assert_not_includes error.message, "shard:"
      end

      def test_checkout_timeout_error_includes_non_default_role
        reading_config = ActiveRecord::ConnectionAdapters::PoolConfig.new(
          ActiveRecord::Base, @db_config, :reading, :default
        )
        reading_pool = ConnectionPool.new(reading_config)
        @pools << reading_pool

        reading_pool.checkout_timeout = 0.001
        reading_pool.size.times { assert reading_pool.checkout }

        error = assert_raises(ConnectionTimeoutError) { reading_pool.checkout }
        assert_includes error.message, "role: reading"
        assert_not_includes error.message, "shard:"
      end

      def test_checkout_timeout_error_includes_non_default_shard_without_default_role
        shard_config = ActiveRecord::ConnectionAdapters::PoolConfig.new(
          ActiveRecord::Base, @db_config, ActiveRecord::Base.default_role, :shard_one
        )
        shard_pool = ConnectionPool.new(shard_config)
        @pools << shard_pool

        shard_pool.checkout_timeout = 0.001
        shard_pool.size.times { assert shard_pool.checkout }

        error = assert_raises(ConnectionTimeoutError) { shard_pool.checkout }
        assert_includes error.message, "shard: shard_one"
        assert_not_includes error.message, "role:"
      end

      def test_checkout_timeout_error_includes_named_connection
        model = Class.new(ActiveRecord::Base) do
          def self.name; "PoolErrorContextModel"; end
        end
        named_config = ActiveRecord::ConnectionAdapters::PoolConfig.new(
          model, @db_config, ActiveRecord::Base.default_role, :default
        )
        named_pool = ConnectionPool.new(named_config)
        @pools << named_pool

        named_pool.checkout_timeout = 0.001
        named_pool.size.times { assert named_pool.checkout }

        error = assert_raises(ConnectionTimeoutError) { named_pool.checkout }
        assert_includes error.message, "connection: PoolErrorContextModel"
        assert_not_includes error.message, "role:"
      end

      def test_checkout_timeout_error_includes_non_primary_database_config
        db_config = ActiveRecord::DatabaseConfigurations::HashConfig.new(
          @db_config.env_name, "animals", @db_config.configuration_hash
        )
        pool_config = ActiveRecord::ConnectionAdapters::PoolConfig.new(
          ActiveRecord::Base, db_config, ActiveRecord::Base.default_role, :default
        )
        animals_pool = ConnectionPool.new(pool_config)
        @pools << animals_pool

        animals_pool.checkout_timeout = 0.001
        animals_pool.size.times { assert animals_pool.checkout }

        error = assert_raises(ConnectionTimeoutError) { animals_pool.checkout }
        assert_includes error.message, "config: animals"
      end

      def test_checkout_timeout_error_preserves_original_when_stat_fails
        @pool.checkout_timeout = 0.001
        @pool.size.times { assert @pool.checkout }

        @pool.stub(:stat, -> { raise "stat failed" }) do
          error = assert_raises(ConnectionTimeoutError) { @pool.checkout }
          assert_includes error.message, "could not obtain a connection from the pool"
          assert_not_includes error.message, "busy="
          assert_not_includes error.message, "stat failed"
          assert_equal @pool, error.connection_pool
        end
      end

      def test_full_pool_exception_reports_override_checkout_timeout
        @pool.checkout_timeout = 5
        @pool.size.times { assert @pool.checkout }

        error = assert_raises(ConnectionTimeoutError) { @pool.checkout(0.001) }
        assert_includes error.message, "within 0.001 seconds"
        assert_includes error.message, "checkout_timeout=0.001"
        assert_not_includes error.message, "checkout_timeout=5.000"
      end

      def test_reap_and_active
        @pool.checkout
        @pool.checkout
        @pool.checkout

        connections = @pool.connections.dup

        @pool.reap

        assert_equal connections.length, @pool.connections.length
      end

      def test_reap_inactive
        ready = Concurrent::CountDownLatch.new
        @pool.checkout
        child = new_thread do
          @pool.checkout
          @pool.checkout
          ready.count_down
          stop_thread
        end
        pass_to(child) until ready.wait(0)

        assert_equal 3, active_connections(@pool).size

        child.terminate
        child.join
        @pool.reap

        assert_equal 1, active_connections(@pool).size
      ensure
        @pool.connections.each { |conn| conn.close if conn.in_use? }
      end

      def test_reap_removes_connection_when_reset_fails
        ready = Concurrent::CountDownLatch.new
        child = new_thread do
          2.times { @pool.checkout.connect! }
          ready.count_down
          stop_thread
        end
        pass_to(child) until ready.wait(0)

        child.terminate
        child.join

        failing, other = active_connections(@pool)
        failing.define_singleton_method(:reset!) { raise ActiveRecord::StatementInvalid, "reset failed" }

        assert_error_reported(ActiveRecord::StatementInvalid) do
          @pool.reap
        end

        assert_not_includes @pool.connections, failing
        assert_not_predicate failing, :active?
        assert_includes @pool.connections, other
        assert_empty active_connections(@pool)
      end

      def test_reap_continues_when_disconnecting_a_connection_whose_reset_failed_raises
        ready = Concurrent::CountDownLatch.new
        child = new_thread do
          2.times { @pool.checkout.connect! }
          ready.count_down
          stop_thread
        end
        pass_to(child) until ready.wait(0)

        child.terminate
        child.join

        failing, other = active_connections(@pool)
        failing.define_singleton_method(:reset!) { raise ActiveRecord::StatementInvalid, "reset failed" }
        failing.define_singleton_method(:disconnect!) { raise ActiveRecord::ConnectionNotEstablished, "disconnect failed" }

        assert_error_reported(ActiveRecord::ConnectionNotEstablished) do
          @pool.reap
        end

        assert_not_includes @pool.connections, failing
        assert_includes @pool.connections, other
        assert_empty active_connections(@pool)
      end

      def test_bulk_connection_creation_reports_connection_errors
        @pool.define_singleton_method(:try_to_checkout_new_connection) do
          raise ActiveRecord::ConnectionNotEstablished, "replacement failed"
        end

        assert_error_reported(ActiveRecord::ConnectionNotEstablished) do
          @pool.send(:bulk_make_new_connections, 1)
        end
      end

      def test_inactive_are_returned_from_dead_thread
        ready = Concurrent::CountDownLatch.new
        @pool.instance_variable_set(:@max_connections, 1)

        child = new_thread do
          @pool.checkout
          ready.count_down
          stop_thread
        end

        pass_to(child) until ready.wait(0)

        assert_equal 1, active_connections(@pool).size

        child.terminate
        child.join

        @pool.checkout

        assert_equal 1, active_connections(@pool).size
      ensure
        @pool.connections.each { |conn| conn.close if conn.in_use? }
      end

      def test_idle_timeout_configuration
        @pool.disconnect!

        @pool = new_pool_with_options(idle_timeout: "200")
        idle_conn = @pool.checkout
        @pool.checkin(idle_conn)

        idle_conn.instance_variable_set(
          :@idle_since,
          Process.clock_gettime(Process::CLOCK_MONOTONIC) - 199
        )

        @pool.flush
        assert_equal 1, @pool.connections.length

        idle_conn.instance_variable_set(
          :@idle_since,
          Process.clock_gettime(Process::CLOCK_MONOTONIC) - 201
        )

        @pool.flush
        assert_equal 0, @pool.connections.length
      end

      def test_min_connections_configuration
        @pool.disconnect!

        @pool = new_pool_with_options(min_connections: 1)

        @pool.activate
        @pool.prepopulate
        assert_equal 1, @pool.connections.length
      end

      def test_idle_timeout_configuration_with_min_connections
        @pool.disconnect!

        @pool = new_pool_with_options(idle_timeout: "200", min_connections: 1)
        connections = 2.times.map { @pool.checkout }
        connections.each { |conn| @pool.checkin(conn) }

        connections.each do |conn|
          conn.instance_variable_set(
            :@idle_since,
            Process.clock_gettime(Process::CLOCK_MONOTONIC) - 199
          )
        end

        @pool.flush
        assert_equal 2, @pool.connections.length

        connections.each do |conn|
          conn.instance_variable_set(
            :@idle_since,
            Process.clock_gettime(Process::CLOCK_MONOTONIC) - 201
          )
        end

        @pool.flush
        assert_equal 1, @pool.connections.length
      end

      def test_disable_flush
        @pool.disconnect!

        @pool = new_pool_with_options(idle_timeout: -5)
        idle_conn = @pool.checkout
        @pool.checkin(idle_conn)

        idle_conn.instance_variable_set(
          :@idle_since,
          Process.clock_gettime(Process::CLOCK_MONOTONIC) - 1
        )

        @pool.flush
        assert_equal 1, @pool.connections.length
      end

      def test_flush
        idle_conn = @pool.checkout
        recent_conn = @pool.checkout
        active_conn = @pool.checkout

        @pool.checkin idle_conn
        @pool.checkin recent_conn

        assert_equal 3, @pool.connections.length

        idle_conn.instance_variable_set(
          :@idle_since,
          Process.clock_gettime(Process::CLOCK_MONOTONIC) - 1000
        )

        @pool.flush(30)

        assert_equal 2, @pool.connections.length

        assert_equal [recent_conn, active_conn].sort_by(&:__id__), @pool.connections.sort_by(&:__id__)
      ensure
        @pool.checkin active_conn
      end

      def test_flush_bang
        idle_conn = @pool.checkout
        recent_conn = @pool.checkout
        active_conn = @pool.checkout
        _dead_conn = new_thread { @pool.checkout }.join

        @pool.checkin idle_conn
        @pool.checkin recent_conn

        assert_equal 4, @pool.connections.length

        def idle_conn.seconds_idle
          1000
        end

        @pool.flush!

        assert_equal 1, @pool.connections.length

        assert_equal [active_conn].sort_by(&:__id__), @pool.connections.sort_by(&:__id__)
      ensure
        @pool.checkin active_conn
      end

      def test_flush_continues_when_connection_disconnect_fails
        failing = @pool.checkout
        other = @pool.checkout
        other.connect!
        @pool.checkin failing
        @pool.checkin other

        def failing.seconds_idle
          1000
        end
        failing.define_singleton_method(:disconnect!) { raise ActiveRecord::ConnectionNotEstablished, "disconnect failed" }

        assert_error_reported(ActiveRecord::ConnectionNotEstablished) do
          @pool.flush(0)
        end

        assert_empty @pool.connections
        assert_not_predicate other, :connected?
      end

      def test_automatic_activation
        assert_not_predicate @pool, :activated?

        # Checkout on root thread does not activate the pool
        own_conn = @pool.checkout

        assert_not_predicate @pool, :activated?

        new_thread do
          # Checkout on new thread activates the pool
          conn = @pool.checkout

          assert_predicate @pool, :activated?
          @pool.checkin conn
        end.join

        @pool.checkin own_conn

        # Pool remains activated
        assert_predicate @pool, :activated?

        # flush! deactivates the pool
        @pool.flush!

        assert_not_predicate @pool, :activated?

        new_thread do
          @pool.checkin(@pool.checkout)
        end.join

        # Off-thread checkout re-activates
        assert_predicate @pool, :activated?
      end

      def test_prepopulate
        pool = new_pool_with_options(min_connections: 3, max_connections: 3, async: false)

        assert_equal 0, pool.connections.length
        assert_not_predicate pool, :activated?

        # Pool is not activated, so prepopulate is a no-op
        pool.prepopulate

        assert_equal 0, pool.connections.length
        pool.activate

        assert_predicate pool, :activated?
        pool.prepopulate

        assert_equal 3, pool.connections.length
      end

      def test_preconnect
        pool = new_pool_with_options(min_connections: 3, max_connections: 3, async: false)
        pool.activate
        pool.prepopulate

        assert_equal 3, pool.connections.length
        pool.connections.each do |conn|
          assert_false conn.connected?
        end

        pool.preconnect

        assert_equal 3, pool.connections.length
        pool.connections.each do |conn|
          assert_true conn.connected?
        end
      end

      def test_prepopulated_connections_have_allow_preconnect_true
        pool = new_pool_with_options(min_connections: 2, max_connections: 5, async: false)
        pool.activate
        pool.prepopulate

        assert_equal 2, pool.connections.length
        pool.connections.each do |conn|
          assert_true conn.allow_preconnect
        end
      end

      def test_normal_checkout_connections_have_allow_preconnect_false
        pool = new_pool_with_options(min_connections: 0, max_connections: 5, async: false)
        pool.activate

        conn = pool.checkout
        assert_false conn.allow_preconnect
      ensure
        pool.checkin(conn) if conn
      end

      def test_preconnect_only_connects_allow_preconnect_connections
        pool = new_pool_with_options(min_connections: 2, max_connections: 5, async: false)
        pool.activate
        pool.prepopulate

        # Prepopulated connections should have allow_preconnect = true
        assert_equal 2, pool.connections.length

        # Checkout all prepopulated connections to force creation of a new one
        conn1 = pool.checkout
        conn2 = pool.checkout

        # Now checkout will create a new connection (allow_preconnect = false)
        conn3 = pool.checkout
        assert_false conn3.allow_preconnect

        # Return them all
        pool.checkin(conn1)
        pool.checkin(conn2)
        pool.checkin(conn3)

        # Verify we have 3 total connections now
        assert_equal 3, pool.connections.length

        # None should be connected yet
        pool.connections.each do |c|
          assert_false c.connected?
        end

        # Run preconnect
        pool.preconnect

        # Only the 2 prepopulated connections (with allow_preconnect = true) should be connected
        connected_count = pool.connections.count(&:connected?)
        assert_equal 2, connected_count

        # The normal checkout connection should still not be connected
        assert_false conn3.connected?
      end

      def test_max_age
        pool = new_pool_with_options(max_age: 10, pool_jitter: 0, async: false)

        conn = pool.checkout

        assert_false conn.connected?
        assert_nil conn.connection_age

        conn.connect!

        assert_true conn.connected?
        assert_operator conn.connection_age, :>=, 0
        assert_operator conn.connection_age, :<, 1

        conn.instance_variable_set(:@connected_since, Process.clock_gettime(Process::CLOCK_MONOTONIC) - 11)

        assert_operator conn.connection_age, :>, 10

        pool.checkin conn
        pool.retire_old_connections

        assert_false conn.connected?
      end

      def test_max_age_with_jitter
        pool = new_pool_with_options(max_age: 20, pool_jitter: 0, async: false)

        conn = pool.checkout
        conn.instance_variable_set(:@pool_jitter, 0.5)

        assert_false conn.connected?
        assert_nil conn.connection_age

        conn.connect!

        assert_true conn.connected?
        assert_operator conn.connection_age, :>=, 0
        assert_operator conn.connection_age, :<, 1

        conn.instance_variable_set(:@connected_since, Process.clock_gettime(Process::CLOCK_MONOTONIC) - 11)

        assert_operator conn.connection_age, :>, 10

        pool.checkin conn
        pool.retire_old_connections

        assert_false conn.connected?
      end

      def test_jitter_calculated_on_new_connections
        pool = new_pool_with_options(max_age: 10, pool_jitter: 0.5, async: false)

        conns = 4.times.map { pool.checkout }

        observed_jitters = conns.map { |conn| conn.instance_variable_get(:@pool_jitter) }

        assert_operator observed_jitters.min, :>=, 0.0
        assert_operator observed_jitters.max, :>, 0.0 # statistically impossible to get all zeros
        assert_operator observed_jitters.max, :<=, 0.5
      end

      def test_jitter_evaluation
        pool = new_pool_with_options(max_age: 10, pool_jitter: 0.5, async: false)
        conn = pool.checkout

        conn.instance_variable_set(:@pool_jitter, 0.25)

        assert_equal 75, conn.pool_jitter(100)
      end

      def test_explicit_retirement
        pool = new_pool_with_options(max_age: nil, async: false)

        conn = pool.checkout

        assert_false conn.connected?
        assert_nil conn.connection_age

        conn.connect!

        assert_true conn.connected?
        assert_operator conn.connection_age, :>=, 0
        assert_operator conn.connection_age, :<, 1

        pool.recycle!

        assert_equal Float::INFINITY, conn.connection_age

        pool.checkin conn
        pool.retire_old_connections

        assert_false conn.connected?
      end

      def test_keepalive
        pool = new_pool_with_options(keepalive: 100, pool_jitter: 0, async: false)
        conn = pool.checkout
        conn.connect!
        pool.checkin conn

        assert_operator conn.seconds_since_last_activity, :<, 5

        conn.instance_variable_set(:@last_activity, Process.clock_gettime(Process::CLOCK_MONOTONIC) - 50)

        assert_in_epsilon 50, conn.seconds_since_last_activity, 10

        # we're currently below the threshold, so this is a no-op
        pool.keep_alive

        # still about the same age
        assert_in_epsilon 50, conn.seconds_since_last_activity, 10

        conn.instance_variable_set(:@last_activity, Process.clock_gettime(Process::CLOCK_MONOTONIC) - 150)

        pool.keep_alive

        # keep-alive query occurred, so our activity time has reset
        assert_operator conn.seconds_since_last_activity, :<, 5
      end

      def test_keepalive_with_jitter
        pool = new_pool_with_options(keepalive: 200, pool_jitter: 0, async: false)
        conn = pool.checkout
        conn.instance_variable_set(:@pool_jitter, 0.5)
        conn.connect!
        pool.checkin conn

        assert_operator conn.seconds_since_last_activity, :<, 5

        conn.instance_variable_set(:@last_activity, Process.clock_gettime(Process::CLOCK_MONOTONIC) - 50)

        assert_in_epsilon 50, conn.seconds_since_last_activity, 10

        # we're currently below the threshold, so this is a no-op
        pool.keep_alive

        # still about the same age
        assert_in_epsilon 50, conn.seconds_since_last_activity, 10

        conn.instance_variable_set(:@last_activity, Process.clock_gettime(Process::CLOCK_MONOTONIC) - 150)

        pool.keep_alive

        # keep-alive query occurred, so our activity time has reset
        assert_operator conn.seconds_since_last_activity, :<, 5
      end

      def test_keepalive_notices_problems
        pool = new_pool_with_options(keepalive: 100, pool_jitter: 0, async: false)
        conn = pool.checkout
        conn.connect!
        pool.checkin conn

        original_broken_connection = conn.instance_variable_get(:@raw_connection)

        assert_true conn.connected?

        # This is a definite API violation -- several nearby tests overstep by
        # poking around unowned connections' bookkeeping, but actually querying
        # (as #remote_disconnect does) without owning the connection is extreme.
        # In practice, though, it should be fine: the pool belongs to this test,
        # so the only other thread we could be competing with is the pool's
        # reaper.
        remote_disconnect conn

        assert_same original_broken_connection, conn.instance_variable_get(:@raw_connection)

        # we're below the threshold; no keep-alive occurs
        pool.keep_alive

        # connection is still [unknowingly] broken
        assert_same original_broken_connection, conn.instance_variable_get(:@raw_connection)
        assert_true conn.connected?
        assert_not_predicate conn, :active?

        conn.instance_variable_set(:@last_activity, Process.clock_gettime(Process::CLOCK_MONOTONIC) - 200)
        pool.keep_alive

        # keep-alive noticed the problem and disconnected
        assert_false conn.connected?

        # .. so now preconnect can repair the connection
        pool.preconnect

        assert_not_same original_broken_connection, conn.instance_variable_get(:@raw_connection)
        assert_true conn.connected?
        assert_predicate conn, :active?
      end

      def test_idle_through_keepalive
        monotonic_time = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        real_clock_gettime = Process.method(:clock_gettime)

        Process.stub(:clock_gettime, ->(clock_id, *args) {
          if clock_id == Process::CLOCK_MONOTONIC
            monotonic_time
          else
            real_clock_gettime.call(clock_id, *args)
          end
        }) do
          pool = new_pool_with_options(keepalive: 0.1, pool_jitter: 0, idle_timeout: 0.5, async: false, reaping_frequency: nil)
          conn = pool.checkout
          conn.connect!
          pool.checkin conn

          assert_true conn.connected?
          assert_operator conn.seconds_since_last_activity, :<, 0.1
          assert_operator conn.seconds_idle, :<, 0.1

          monotonic_time += 0.2

          assert_operator conn.seconds_since_last_activity, :>, 0.1
          assert_operator conn.seconds_idle, :>, 0.1
          assert_operator conn.seconds_idle, :<, 0.5

          pool.keep_alive # sends a keep-alive query
          pool.flush # no-op

          assert_true conn.connected?
          assert_operator conn.seconds_since_last_activity, :<, 0.1
          assert_operator conn.seconds_idle, :>, 0.1
          assert_operator conn.seconds_idle, :<, 0.5

          monotonic_time += 0.4

          assert_true conn.connected?
          assert_operator conn.seconds_since_last_activity, :>, 0.1
          assert_operator conn.seconds_idle, :>, 0.5

          pool.keep_alive # sends another query, though it doesn't matter
          pool.flush # drops the idle connection

          assert_false conn.connected?
        end
      end

      def test_disconnect_during_keepalive_does_not_leave_checkouts_waiting_for_maintenance
        pool = new_pool_with_options(max_connections: 2, reaping_frequency: nil, async: false)
        conn = pool.checkout
        pool.checkin conn

        pinging, resume = Concurrent::Event.new, Concurrent::Event.new
        conn.define_singleton_method(:active?) do
          pinging.set
          raise "the ping was not resumed" unless resume.wait(5)
          true
        end

        # A real thread, so the stuck ping does not block disconnect!
        maintenance = Thread.new do
          pool.keep_alive(-1)
          nil
        rescue ActiveRecordError => error
          error
        end
        assert pinging.wait(5), "keep_alive did not ping the connection"

        # Gives up waiting for the connection under maintenance and takes it
        pool.disconnect!
        resume.set
        assert maintenance.join(5), "keep_alive did not return"
        assert_equal "Cannot expire connection, it is not currently leased.", maintenance.value&.message

        new_conn = pool.checkout
        assert_not_same conn, new_conn
        pool.checkin new_conn
      ensure
        resume&.set
        maintenance&.join(5)
      end

      def test_remove_connection
        conn = @pool.checkout
        assert_predicate conn, :in_use?

        length = @pool.connections.length
        @pool.remove conn
        assert_predicate conn, :in_use?
        assert_equal(length - 1, @pool.connections.length)
      ensure
        conn.close
      end

      def test_remove_connection_for_thread
        conn = @pool.lease_connection
        @pool.remove conn
        assert_not_equal(conn, @pool.lease_connection)
      ensure
        conn.close if conn
      end

      def test_connection_thrown_away_by_an_inner_transaction_is_not_connected_again
        connection = nil
        assert_raises(ActiveRecord::ConnectionNotEstablished) do
          @pool.with_connection do |conn|
            connection = conn
            conn.transaction do
              conn.select_value("SELECT 1")
              conn.transaction(requires_new: true) do
                conn.select_value("SELECT 2")
                # The inner block's rollback fails, so the transaction throws
                # the connection away. The outer rollback must not reconnect it.
                def conn.exec_rollback_to_savepoint(*)
                  raise ActiveRecord::ConnectionNotEstablished
                end
                raise "the block fails"
              end
            end
          end
        end

        assert_not_includes @pool.connections, connection
        assert_false connection.connected?, "the pool no longer has the connection, but it is connected"
      end

      def test_active_connection?
        assert_not_predicate @pool, :active_connection?
        assert @pool.lease_connection
        assert_predicate @pool, :active_connection?
        @pool.release_connection
        assert_not_predicate @pool, :active_connection?
      end

      def test_checkout_behavior
        pool = ConnectionPool.new(@pool_config)
        main_connection = pool.lease_connection
        assert_not_nil main_connection
        threads = []
        4.times do |i|
          threads << new_thread(i) do
            thread_connection = pool.lease_connection
            assert_not_nil thread_connection
            thread_connection.close
          end
        end

        threads.each(&:join)

        new_thread do
          assert pool.lease_connection
          pool.lease_connection.close
        end.join
      ensure
        pool&.disconnect!
      end

      def test_checkout_order_is_lifo
        conn1 = @pool.checkout
        conn2 = @pool.checkout
        @pool.checkin conn1
        @pool.checkin conn2
        assert_equal [conn2, conn1], 2.times.map { @pool.checkout }
      end

      def test_automatic_reconnect_restores_after_disconnect
        pool = ConnectionPool.new(@pool_config)
        assert pool.automatic_reconnect
        assert pool.lease_connection

        pool.disconnect!
        assert pool.lease_connection
      ensure
        pool&.disconnect!
      end

      def test_automatic_reconnect_can_be_disabled
        pool = ConnectionPool.new(@pool_config)
        pool.disconnect!
        pool.automatic_reconnect = false

        assert_raises(ConnectionNotEstablished) do
          pool.lease_connection
        end

        assert_raises(ConnectionNotEstablished) do
          pool.with_connection
        end
      ensure
        pool&.disconnect!
      end

      def test_disconnect_closes_in_use_connections_when_checkin_fails
        connection = @pool.lease_connection
        connection.connect!

        checkin_error = StandardError.new("error during checkin")
        proc_to_raise = -> { raise checkin_error }
        subscriber = ActiveSupport::ErrorReporter::TestHelper::ErrorSubscriber.new
        ActiveSupport.error_reporter.subscribe(subscriber)
        ActiveRecord::ConnectionAdapters::AbstractAdapter.set_callback(:checkin, :before, proc_to_raise)

        assert_nothing_raised do
          @pool.disconnect!
        end

        assert_false connection.connected?
        assert_empty @pool.connections
        assert_equal [[checkin_error, true, :warning, "active_record.connection_pool", {}]], subscriber.events
      ensure
        ActiveRecord::ConnectionAdapters::AbstractAdapter.skip_callback(:checkin, :before, proc_to_raise) if proc_to_raise
        ActiveSupport.error_reporter.unsubscribe(subscriber) if subscriber
        connection&.disconnect! rescue nil
      end

      def test_disconnect_continues_when_connection_disconnect_fails
        first_connection = @pool.checkout
        second_connection = @pool.checkout
        disconnect_error = StandardError.new("error during disconnect")
        disconnected = []
        subscriber = ActiveSupport::ErrorReporter::TestHelper::ErrorSubscriber.new
        ActiveSupport.error_reporter.subscribe(subscriber)

        first_connection.define_singleton_method(:disconnect!) do
          disconnected << self
          raise disconnect_error
        end
        second_connection.define_singleton_method(:disconnect!) do
          disconnected << self
        end

        assert_nothing_raised do
          @pool.disconnect!
        end

        assert_equal [first_connection, second_connection], disconnected
        assert_empty @pool.connections
        assert_equal [[disconnect_error, true, :warning, "active_record.connection_pool", {}]], subscriber.events
      ensure
        ActiveSupport.error_reporter.unsubscribe(subscriber) if subscriber
        first_connection&.singleton_class&.remove_method(:disconnect!) rescue nil
        second_connection&.singleton_class&.remove_method(:disconnect!) rescue nil
        first_connection&.disconnect! rescue nil
        second_connection&.disconnect! rescue nil
      end

      def test_pool_sets_connection_visitor
        assert @pool.lease_connection.visitor.is_a?(Arel::Visitors::ToSql)
      end

      #--
      # This is testing a private method... but testing its public
      # callers would be much more complicated, as well as needing
      # duplicate coverage.
      def test_sequential_maintenance_loop_is_incremental
        work_queue = []
        work_collector = Object.new
        work_collector.define_singleton_method(:post) do |&block|
          work_queue << block
        end

        completion_list = []
        selection_list = []

        @pool.instance_variable_set(:@max_connections, 3)
        @pool.instance_variable_set(:@async_executor, work_collector)

        3.times.map { @pool.checkout }.each do |conn|
          @pool.checkin conn
        end

        selector = lambda do |conn|
          assert_not_predicate conn, :in_use?
          assert_equal 3, @pool.num_available_in_queue

          selection_list << conn
          true
        end

        pool.send(:sequential_maintenance, selector) do |conn|
          assert_predicate conn, :in_use?
          assert_equal 2, @pool.num_available_in_queue

          completion_list << conn
        end

        # final iteration determines there's no more work to do
        4.times do
          assert_equal 1, work_queue.size
          work_queue.shift.call
          assert_equal 3, @pool.num_available_in_queue
        end
        assert_equal 0, work_queue.size

        assert_equal 3, completion_list.size
        assert_equal 3 * 4, selection_list.size
      end

      def test_sequential_maintenance_can_run_inline
        completion_list = []
        selection_list = []

        @pool.instance_variable_set(:@max_connections, 3)
        @pool.instance_variable_set(:@async_executor, nil)

        3.times.map { @pool.checkout }.each do |conn|
          @pool.checkin conn
        end

        selector = lambda do |conn|
          assert_not_predicate conn, :in_use?
          assert_equal 3, @pool.num_available_in_queue

          selection_list << conn
          true
        end

        pool.send(:sequential_maintenance, selector) do |conn|
          assert_predicate conn, :in_use?
          assert_equal 2, @pool.num_available_in_queue

          completion_list << conn
        end

        assert_equal 3, @pool.num_available_in_queue

        assert_equal 3, completion_list.size

        # final iteration determines there's no more work to do
        assert_equal 3 * 4, selection_list.size
      end

      # make sure exceptions are thrown when establish_connection
      # is called with an anonymous class
      def test_anonymous_class_exception
        anonymous = Class.new(ActiveRecord::Base)

        assert_raises(RuntimeError) do
          anonymous.establish_connection
        end
      end

      def test_connection_notification_is_called
        events = capture_notifications("!connection.active_record") do
          @connection_test_model_class.establish_connection :arunit
        end

        payload = events.first.payload
        assert_equal [:config, :connection_name, :role, :shard], payload.keys.sort
        assert_equal @connection_test_model_class.name, payload[:connection_name]
        assert_equal ActiveRecord::Base.default_shard, payload[:shard]
        assert_equal :writing, payload[:role]
      ensure
        @connection_test_model_class.remove_connection
      end

      def test_connection_notification_is_called_for_shard
        events = capture_notifications("!connection.active_record") do
          @connection_test_model_class.connects_to shards: { default: { writing: :arunit } }
        end

        payload = events.first.payload
        assert_equal [:config, :connection_name, :role, :shard], payload.keys.sort
        assert_equal @connection_test_model_class.name, payload[:connection_name]
        assert_equal :default, payload[:shard]
        assert_equal :writing, payload[:role]
      ensure
        @connection_test_model_class.remove_connection
      end

      def test_sets_pool_schema_reflection
        pool.schema_cache.add(:posts)
        assert pool.schema_cache.cached?(:posts)

        pool.schema_reflection = SchemaReflection.new("does-not-exist")
        assert_not pool.schema_cache.cached?(:posts)

        pool.schema_cache.add(:posts)
        assert pool.schema_cache.cached?(:posts)
      end

      def test_pool_sets_connection_schema_cache
        pool.schema_cache.add(:posts)
        connection = pool.checkout

        pool.with_connection do |conn|
          # We've retrieved a second, distinct, connection from the pool
          assert_not_same connection, conn

          # But the new connection can already see the schema cache
          # entry we added above
          assert_equal connection.schema_cache.size, conn.schema_cache.size
          assert_same connection.schema_cache.columns(:posts), conn.schema_cache.columns(:posts)
        end

        pool.checkin connection
      end

      def test_non_bang_disconnect_and_clear_reloadable_connections_throw_exception_if_threads_dont_return_their_conns
        Thread.report_on_exception, original_report_on_exception = false, Thread.report_on_exception
        @pool.checkout_timeout = 0.001 # no need to delay test suite by waiting the whole full default timeout
        [:disconnect, :clear_reloadable_connections].each do |group_action_method|
          @pool.with_connection do |connection|
            error = assert_raises(ExclusiveConnectionTimeoutError) do
              new_thread { @pool.public_send(group_action_method) }.join
            end
            assert_equal @pool, error.connection_pool
            assert_instance_of ConnectionTimeoutError, error.cause
            assert_includes error.cause.message, "busy="
            assert_nil error.cause.cause
          end
        end
      ensure
        Thread.report_on_exception = original_report_on_exception
      end

      def test_bang_versions_of_disconnect_and_clear_reloadable_connections_if_unable_to_acquire_all_connections_proceed_anyway
        @pool.checkout_timeout = 0.001 # no need to delay test suite by waiting the whole full default timeout

        @pool.with_connection do |connection|
          new_thread { @pool.disconnect! }.join
          # assert connection has been forcefully taken away from us
          assert_not_predicate @pool, :active_connection?

          # make a new connection for with_connection to clean up
          @pool.lease_connection
        end
        @pool.release_connection

        @pool.with_connection do |connection|
          new_thread { @pool.clear_reloadable_connections! }.join
          # assert connection has been forcefully taken away from us
          assert_not_predicate @pool, :active_connection?

          # make a new connection for with_connection to clean up
          @pool.lease_connection
        end
      end

      def test_connection_pool_stat
        Thread.report_on_exception, original_report_on_exception = false, Thread.report_on_exception
        with_single_connection_pool(reaping_frequency: nil) do |pool|
          pool.with_connection do |connection|
            stats = pool.stat
            assert_equal({ size: 1, connections: 1, busy: 1, dead: 0, idle: 0, waiting: 0, checkout_timeout: 0.2 }, stats)
          end

          stats = pool.stat
          assert_equal({ size: 1, connections: 1, busy: 0, dead: 0, idle: 1, waiting: 0, checkout_timeout: 0.2 }, stats)

          assert_raise(ThreadError) do
            new_thread do
              pool.checkout
              raise ThreadError
            end.join
          end

          stats = pool.stat
          assert_equal({ size: 1, connections: 1, busy: 0, dead: 1, idle: 0, waiting: 0, checkout_timeout: 0.2 }, stats)
        ensure
          Thread.report_on_exception = original_report_on_exception
        end
      end

      def test_public_connections_access_threadsafe
        _conn1 = @pool.checkout
        conn2 = @pool.checkout

        connections = @pool.connections
        found_conn = nil

        # Without assuming too much about implementation
        # details make sure that a concurrent change to
        # the pool is thread-safe.
        connections.each_index do |idx|
          if connections[idx] == conn2
            new_thread do
              @pool.remove(conn2)
            end.join
          end
          found_conn = connections[idx]
        end

        assert_not_nil found_conn
      end

      def test_role_and_shard_is_returned
        assert_equal :writing, @pool_config.role
        assert_equal :writing, @pool.role
        assert_equal :writing, @pool.lease_connection.role

        assert_equal :default, @pool_config.shard
        assert_equal :default, @pool.shard
        assert_equal :default, @pool.lease_connection.shard

        db_config = ActiveRecord::Base.connection_pool.db_config
        pool_config = ActiveRecord::ConnectionAdapters::PoolConfig.new(ActiveRecord::Base, db_config, :reading, :shard_one)
        pool = ConnectionPool.new(pool_config)

        assert_equal :reading, pool_config.role
        assert_equal :reading, pool.role
        assert_equal :reading, pool.lease_connection.role

        assert_equal :shard_one, pool_config.shard
        assert_equal :shard_one, pool.shard
        assert_equal :shard_one, pool.lease_connection.shard
      ensure
        pool&.disconnect!
      end

      def test_pin_connection_always_returns_the_same_connection
        assert_not_predicate @pool, :active_connection?
        @pool.pin_connection!(true)
        pinned_connection = @pool.checkout

        assert_not_predicate @pool, :active_connection?
        assert_same pinned_connection, @pool.lease_connection
        assert_predicate @pool, :active_connection?

        assert_same pinned_connection, @pool.checkout

        @pool.release_connection
        assert_not_predicate @pool, :active_connection?
        assert_same pinned_connection, @pool.checkout
      end

      def test_pin_connection_connected?
        skip("Can't test with in-memory dbs") if in_memory_db?

        assert_false @pool.connected?
        @pool.pin_connection!(true)
        # Pinning only fixes the connection identity; nothing connects until
        # the pinned connection is actually checked out and verified.
        assert_false @pool.connected?

        pin_connection = @pool.checkout
        assert_true @pool.connected?

        @pool.disconnect
        assert_false @pool.connected?
        assert_same pin_connection, @pool.checkout
        assert_true @pool.connected?
      end

      def test_pin_connection_synchronize_the_connection
        assert_instance_of AbstractAdapter::ConcurrentUseCheck, @pool.lease_connection.lock
        @pool.pin_connection!(true)
        assert_monitor @pool.lease_connection.lock
        @pool.unpin_connection!
        assert_instance_of AbstractAdapter::ConcurrentUseCheck, @pool.lease_connection.lock

        @pool.pin_connection!(false)
        assert_equal ActiveSupport::Concurrency::NullLock, @pool.lease_connection.lock
      end

      def test_pin_connection_does_not_open_a_transaction
        @pool.pin_connection!(true)
        assert_instance_of NullTransaction, @pool.lease_connection.current_transaction
        @pool.unpin_connection!
      end

      def test_pin_connection_nesting
        @pool.pin_connection!(true)
        pinned_connection = @pool.checkout
        @pool.pin_connection!(true)
        assert_same pinned_connection, @pool.checkout

        @pool.unpin_connection!
        # The outer pin still holds the connection.
        assert_same pinned_connection, @pool.checkout

        @pool.unpin_connection!

        assert_raises(RuntimeError, match: /There isn't a pinned connection/) do
          @pool.unpin_connection!
        end
      end

      def test_pin_connection_nesting_lock
        assert_instance_of AbstractAdapter::ConcurrentUseCheck, @pool.lease_connection.lock

        @pool.pin_connection!(true)
        actual_lock = @pool.lease_connection.lock
        assert_monitor actual_lock

        @pool.pin_connection!(false)
        assert_same actual_lock, @pool.lease_connection.lock

        @pool.unpin_connection!
        assert_same actual_lock, @pool.lease_connection.lock

        @pool.unpin_connection!
        assert_instance_of AbstractAdapter::ConcurrentUseCheck, @pool.lease_connection.lock
      end

      def test_pin_connection_nesting_lock_inverse
        assert_instance_of AbstractAdapter::ConcurrentUseCheck, @pool.lease_connection.lock

        @pool.pin_connection!(false)
        assert_equal ActiveSupport::Concurrency::NullLock, @pool.lease_connection.lock

        @pool.pin_connection!(true)
        actual_lock = @pool.lease_connection.lock
        assert_monitor actual_lock

        @pool.unpin_connection!
        assert_same actual_lock, @pool.lease_connection.lock # The lock persist until full unpin

        @pool.unpin_connection!
        assert_instance_of AbstractAdapter::ConcurrentUseCheck, @pool.lease_connection.lock
      end

      def test_pin_connection_nesting_keeps_lock
        assert_instance_of AbstractAdapter::ConcurrentUseCheck, @pool.lease_connection.lock

        @pool.pin_connection!(true)
        actual_lock = @pool.lease_connection.lock
        assert_monitor actual_lock

        @pool.pin_connection!(true)
        assert_same actual_lock, @pool.lease_connection.lock

        @pool.unpin_connection!
        assert_same actual_lock, @pool.lease_connection.lock

        @pool.unpin_connection!
        assert_instance_of AbstractAdapter::ConcurrentUseCheck, @pool.lease_connection.lock
      end

      def test_pin_connection_installs_the_lock_before_another_thread_can_check_the_connection_out
        connection = @pool.lease_connection
        pool = @pool
        checked_out = nil

        # Another thread checks out a connection while the pin is installing
        # the lock, as a background thread may during a test's setup.
        connection.singleton_class.prepend(Module.new do
          define_method(:lock_thread=) do |context|
            if context && checked_out.nil?
              Thread.new { pool.with_connection { |conn| checked_out = conn } }.join
            end
            super(context)
          end
        end)

        @pool.pin_connection!(true)

        assert_not_same connection, checked_out
      ensure
        @pool.unpin_connection!
      end

      def test_disconnect_with_a_pinned_connection_waits_for_connections_other_threads_hold
        @pool.checkout_timeout = 0.05
        held = nil
        child = new_thread do
          held = @pool.checkout
          stop_thread
        end
        pass_to_until(child, "the other thread did not check out a connection") { held }
        @pool.pin_connection!(true)
        pinned = true

        assert_raises(ExclusiveConnectionTimeoutError) { @pool.disconnect }
        assert_predicate held, :in_use?
        assert_includes @pool.connections, held
      ensure
        child&.terminate
        child&.join(5)
        @pool.unpin_connection! if pinned
      end

      def test_disconnect_with_a_pinned_connection_times_out_while_another_thread_connects
        @pool.checkout_timeout = 0.05
        @pool.lease_connection

        connecting = false
        test = self
        @pool.singleton_class.class_eval do
          define_method(:new_connection) do
            unless connecting
              connecting = true
              test.send(:stop_thread)
            end
            super()
          end
        end
        child = new_thread { @pool.checkout }
        pass_to_until(child, "the other thread did not start connecting") { connecting }
        @pool.pin_connection!(true)
        pinned = true

        assert_raises(ExclusiveConnectionTimeoutError) do
          Timeout.timeout(5) { @pool.disconnect }
        end
      ensure
        child&.terminate
        child&.join(5)
        @pool.unpin_connection! if pinned
      end

      def test_clear_reloadable_connections_keeps_the_pinned_connection_in_the_pool
        with_single_connection_pool(checkout_timeout: 0.1, reaping_frequency: nil) do |pool|
          pinned_connection = pool.lease_connection
          def pinned_connection.requires_reloading?
            true
          end
          pool.pin_connection!(true)
          pinned = true

          pool.clear_reloadable_connections
          pool.unpin_connection!
          pinned = false

          assert_equal [pinned_connection], pool.connections
          assert_same pinned_connection, pool.checkout
          assert_raises(ConnectionTimeoutError) { pool.checkout }
        ensure
          pool.unpin_connection! if pinned
        end
      end

      def test_reap_leaves_the_pinned_connection_of_an_ended_thread_alone
        @pool.pin_connection!(true)
        pinned = true
        connection = @pool.checkout
        def connection.requires_reloading?; false; end
        connection.begin_transaction(joinable: false, _lazy: false)

        # A group action steals the pinned connection, and checking it in leaves
        # it with its thief.
        child = new_thread { @pool.clear_reloadable_connections }
        child.join(5)
        assert_not_predicate child, :alive?
        owner = connection.owner
        assert_same child, owner

        @pool.reap

        assert_same owner, connection.owner
        assert_true connection.transaction_open?
        assert_same connection, @pool.checkout
      ensure
        child&.terminate
        child&.join(5)
        connection&.rollback_transaction if connection&.transaction_open?
        @pool.unpin_connection! if pinned
      end

      def test_inspect_does_not_show_secrets
        assert_match(/#<ActiveRecord::ConnectionAdapters::ConnectionPool env_name="\w+" role=:writing>/, @pool.inspect)

        db_config = ActiveRecord::Base.connection_pool.db_config
        pool_config = ActiveRecord::ConnectionAdapters::PoolConfig.new(ActiveRecord::Base, db_config, :reading, :shard_one)
        pool = ConnectionPool.new(pool_config)

        assert_match(/#<ActiveRecord::ConnectionAdapters::ConnectionPool env_name="\w+" role=:reading shard=:shard_one>/, pool.inspect)
      ensure
        pool&.disconnect!
      end

      def test_checkout_callback_error_does_not_affect_permanent_lease_and_active_connection_state
        checkout_error = StandardError.new("error during checkout")
        proc_to_raise = -> { raise checkout_error }
        ActiveRecord::ConnectionAdapters::AbstractAdapter.set_callback(:checkout, :after, proc_to_raise)

        assert_predicate @pool, :permanent_lease?
        assert_not_predicate @pool, :active_connection?

        error = assert_raises StandardError do
          @pool.lease_connection
        end
        assert_same checkout_error, error

        assert_predicate @pool, :permanent_lease?
        assert_not_predicate @pool, :active_connection?
      ensure
        ActiveRecord::ConnectionAdapters::AbstractAdapter.skip_callback(:checkout, :after, proc_to_raise)
      end

      def test_unlimited_connections_with_nil
        pool = new_pool_with_options(max_connections: nil)

        assert_nil pool.max_connections
        assert_nil pool.size

        # Should be able to create many connections without hitting a limit
        connections = []
        10.times do
          connections << pool.checkout
        end

        assert_equal 10, connections.size
        connections.each { |conn| pool.checkin(conn) }
      ensure
        pool&.disconnect!
      end

      def test_unlimited_connections_with_negative_one
        pool = new_pool_with_options(max_connections: -1)

        assert_nil pool.max_connections
        assert_nil pool.size

        # Should be able to create many connections without hitting a limit
        connections = []
        10.times do
          connections << pool.checkout
        end

        assert_equal 10, connections.size
        connections.each { |conn| pool.checkin(conn) }
      ensure
        pool&.disconnect!
      end

      def test_zero_connections_means_zero_limit
        pool = new_pool_with_options(max_connections: 0)

        assert_equal 0, pool.max_connections
        assert_equal 0, pool.size

        # Should not be able to create any connections
        error = assert_raises(ActiveRecord::ConnectionTimeoutError) do
          pool.checkout
        end
        assert_match(/could not obtain a connection from the pool/, error.message)
      ensure
        pool&.disconnect!
      end

      def test_unlimited_connections_stat_reports_nil_size
        pool = new_pool_with_options(max_connections: nil)

        stat = pool.stat
        assert_nil stat[:size]
        assert_equal 0, stat[:connections]
        assert_equal 0, stat[:busy]
        assert_equal 0, stat[:idle]
      ensure
        pool&.disconnect!
      end

      private
        def address(context)
          context.inspect[/\A#<[\w:]+:0x\h+/]
        end

        def assert_monitor(lock)
          assert_includes [ActiveSupport::Concurrency::ThreadMonitor, ::Monitor], lock.class
        end

        def active_connections(pool)
          pool.connections.find_all(&:in_use?)
        end

        def pass_to_until(thread, message)
          deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 5
          until yield
            flunk message if !thread.alive? || Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
            pass_to(thread)
          end
        end

        def wait_until(message)
          deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 5
          until yield
            flunk message if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
            Thread.pass
          end
        end

        # Starts a thread whose checkout establishes a connection, which counts as
        # a connection of the pool until +fail_connect+ is set and it raises.
        def start_failing_connect(pool)
          connecting = Concurrent::Event.new
          fail_connect = Concurrent::Event.new
          pool.define_singleton_method(:new_connection) do
            connecting.set
            fail_connect.wait(5)
            raise ActiveRecord::ConnectionNotEstablished, "the database is down"
          end

          connecter = Thread.new do
            pool.checkout
          rescue ActiveRecord::ConnectionNotEstablished => error
            error
          end
          assert connecting.wait(5), "the connect did not start"

          [connecting, fail_connect, connecter]
        end

        # Real threads, so that under fiber isolation too both can block at once
        def assert_checkout_waiting_behind_a_failed_connect_establishes_its_own_connection
          with_single_connection_pool(checkout_timeout: 5.0) do |pool|
            _, fail_connect, connecter = start_failing_connect(pool)

            waiter = Thread.new do
              pool.checkout
            rescue ActiveRecord::ConnectionTimeoutError => error
              error
            end
            wait_until("the checkout did not wait") { pool.num_waiting_in_queue == 1 }

            # The connect fails: the pool is empty and has room, and no connection
            # is checked in for the waiting thread
            pool.singleton_class.remove_method(:new_connection)
            fail_connect.set
            assert connecter.join(5), "the connect did not end"
            assert_kind_of ActiveRecord::ConnectionNotEstablished, connecter.value

            assert waiter.join(2), "the checkout waited for its timeout on an empty pool"
            assert_predicate waiter.value, :in_use?
          ensure
            fail_connect&.set
            connecter&.kill&.join(5)
            waiter&.kill&.join(5)
          end
        end

        def with_single_connection_pool(**options)
          config = @db_config.configuration_hash.merge(max_connections: 1, **options)
          db_config = ActiveRecord::DatabaseConfigurations::HashConfig.new("arunit", "primary", config)
          pool_config = ActiveRecord::ConnectionAdapters::PoolConfig.new(ActiveRecord::Base, db_config, :writing, :default)

          yield(pool = ConnectionPool.new(pool_config))
        ensure
          pool.disconnect! if pool
        end

        def new_pool_with_options(async: true, **options)
          config = @db_config.configuration_hash.merge(options)
          db_config = ActiveRecord::DatabaseConfigurations::HashConfig.new(@db_config.env_name, @db_config.name, config)
          pool_config = ActiveRecord::ConnectionAdapters::PoolConfig.new(ActiveRecord::Base, db_config, :writing, :default)
          pool = ConnectionPool.new(pool_config)
          pool.instance_variable_set(:@async_executor, nil) unless async
          @pools << pool
          pool
        end
    end

    class ConnectionPoolThreadTest < ActiveRecord::TestCase
      include ConnectionPoolTests

      class ThreadConnectionTestModel < ActiveRecord::Base
        self.abstract_class = true
      end

      def setup
        @previous_isolation_level = ActiveSupport::IsolatedExecutionState.isolation_level

        ActiveSupport::IsolatedExecutionState.isolation_level = :thread
        @connection_test_model_class = ThreadConnectionTestModel

        super
      end

      def teardown
        super
        ActiveSupport::IsolatedExecutionState.isolation_level = @previous_isolation_level
      end

      def test_reap_continues_when_creating_a_replacement_connection_fails
        ready = Concurrent::CountDownLatch.new
        @pool.instance_variable_set(:@max_connections, 2)
        child = new_thread do
          2.times { @pool.checkout.connect! }
          ready.count_down
          stop_thread
        end
        pass_to(child) until ready.wait(0)

        waiter = new_thread { @pool.with_connection { } }
        pass_to(waiter) until @pool.num_waiting_in_queue == 1

        child.terminate
        child.join
        failing, other = active_connections(@pool)
        failing.define_singleton_method(:reset!) { raise ActiveRecord::StatementInvalid, "reset failed" }
        @pool.define_singleton_method(:try_to_checkout_new_connection) do
          raise ActiveRecord::ConnectionNotEstablished, "replacement failed"
        end

        assert_error_reported(ActiveRecord::ConnectionNotEstablished) do
          @pool.reap
        end

        assert waiter.join(2), "waiter was stranded after replacement failed"
        assert_not_includes @pool.connections, failing
        assert_not_predicate failing, :active?
        assert_includes @pool.connections, other
        assert_empty active_connections(@pool)
      ensure
        waiter&.kill
        child&.kill
      end

      def test_another_thread_using_a_connection_while_its_owner_does_raises
        connection = @pool.checkout
        owner = ActiveSupport::IsolatedExecutionState.context
        error = nil

        connection.transaction do
          other = new_thread do
            connection.select_value("SELECT 1")
          rescue ActiveRecord::ActiveRecordError => error
          end
          other.join

          assert_equal 1, connection.select_value("SELECT 1")
          assert_instance_of ActiveRecord::ActiveRecordError, error
          assert_includes error.message, "#{address(other)} "
          assert_includes error.message, " while #{address(owner)} "
          assert_includes error.message, "which has it checked out, was using it"
        end
      ensure
        @pool.checkin(connection) if connection
      end

      def test_another_thread_reconnecting_a_connection_mid_transaction_raises_instead_of_ending_the_transaction
        connection = @pool.checkout
        connection.create_table(:concurrent_use_rows, force: true) { |t| t.integer :n }
        error = nil

        connection.transaction do
          connection.insert("INSERT INTO concurrent_use_rows (n) VALUES (1)")
          new_thread do
            connection.reconnect!
          rescue ActiveRecord::ActiveRecordError => error
          end.join
          connection.insert("INSERT INTO concurrent_use_rows (n) VALUES (2)")
          raise ActiveRecord::Rollback
        end

        assert_equal [], connection.select_values("SELECT n FROM concurrent_use_rows")
        assert_instance_of ActiveRecord::ActiveRecordError, error
      ensure
        connection&.drop_table(:concurrent_use_rows, if_exists: true)
        @pool.checkin(connection) if connection
      end

      def test_the_next_owner_can_use_a_connection_while_the_previous_one_finishes_its_checkin
        checked_in, done = Concurrent::Event.new, Concurrent::Event.new
        connection = nil

        previous = Thread.new do
          connection = @pool.checkout
          # The tail of #checkin: the connection is available again, and the
          # thread that checked it in is still inside it.
          connection.lock.synchronize do
            @pool.checkin(connection)
            checked_in.set
            done.wait(5)
          end
        end
        assert checked_in.wait(5)

        @pool.with_connection do |next_connection|
          assert_same connection, next_connection
          assert_equal 1, next_connection.select_value("SELECT 1")
        end
      ensure
        done&.set
        previous&.join(5)
      end

      def test_a_forced_disconnect_closes_a_connection_its_owner_is_using
        @pool.checkout_timeout = 0.05
        connection = nil
        inside, release = Concurrent::Event.new, Concurrent::Event.new

        owner = Thread.new do
          connection = @pool.checkout
          connection.transaction do
            inside.set
            release.wait(5)
          end
        rescue ActiveRecord::ActiveRecordError
          # Its transaction was closed under it.
        end
        assert inside.wait(5)

        assert_no_error_reported { @pool.disconnect! }
        assert_false connection.connected?
      ensure
        release&.set
        owner&.join(5)
      end

      def test_borrowers_of_a_connection_pinned_with_a_lock_wait_for_it
        @pool.pin_connection!(true)
        connection = @pool.lease_connection
        borrower = nil

        connection.transaction do
          borrower = Thread.new { @pool.with_connection { |conn| conn.select_value("SELECT 1") } }
          assert_nil borrower.join(0.1), "the borrower did not wait for the pinned connection's lock"
          assert_equal 1, connection.select_value("SELECT 1")
        end
        assert_equal 1, borrower.value
      ensure
        borrower&.join(5)
        @pool.unpin_connection!
      end

      def test_a_connection_pinned_without_a_lock_can_be_shared
        @pool.pin_connection!(false)
        connection = @pool.lease_connection

        connection.transaction do
          assert_equal 1, Thread.new { @pool.with_connection { |conn| conn.select_value("SELECT 1") } }.value
        end
      ensure
        @pool.unpin_connection!
      end

      def test_unpinning_restores_the_check_for_concurrent_use
        @pool.pin_connection!(false)
        @pool.unpin_connection!
        connection = @pool.checkout
        error = nil

        connection.transaction do
          Thread.new do
            connection.select_value("SELECT 1")
          rescue ActiveRecord::ActiveRecordError => error
          end.join
        end

        assert_instance_of ActiveRecord::ActiveRecordError, error
      ensure
        @pool.checkin(connection) if connection
      end

      def test_discard_does_not_raise_while_the_owner_is_inside_the_connection
        connection = nil
        inside, release = Concurrent::Event.new, Concurrent::Event.new

        # In a forked child, a fiber of the parent that was inside the
        # connection is still alive.
        owner = Thread.new do
          connection = @pool.checkout
          connection.lock.synchronize do
            inside.set
            release.wait(5)
          end
        end
        assert inside.wait(5)

        # Mysql2 and Trilogy discard under the connection's lock.
        connection.singleton_class.prepend(Module.new do
          def discard!
            @lock.synchronize { super }
          end
        end)
        @pool.discard!
        assert_predicate @pool, :discarded?
      ensure
        release&.set
        owner&.join(5)
      end

      def test_throw_away_completes_disconnect_when_interrupted
        removing, sent = Concurrent::Event.new, Concurrent::Event.new
        connection = nil
        caught = nil

        @pool.define_singleton_method(:remove) do |conn|
          super(conn)
          removing.set
          sent.wait(5)
        end

        worker = Thread.new do
          connection = @pool.checkout
          connection.connect!
          assert_true connection.connected?
          connection.throw_away!
        rescue RuntimeError => error
          caught = error
        end

        assert removing.wait(5)
        worker.raise(RuntimeError, "interrupt")
        sent.set
        assert worker.join(5)

        assert_equal "interrupt", caught&.message
        assert_false connection.connected?
      ensure
        sent&.set
        worker&.join(5)
        connection&.disconnect!
      end

      def test_throw_away_of_pinned_connection_completes_disconnect_when_interrupted
        removing, sent = Concurrent::Event.new, Concurrent::Event.new
        connection = nil
        caught = nil

        @pool.define_singleton_method(:remove) do |conn|
          super(conn)
          removing.set
          sent.wait(5)
        end

        worker = Thread.new do
          connection = @pool.checkout
          connection.lock_thread = Thread.current
          connection.connect!
          assert_true connection.connected?
          connection.throw_away!
        rescue RuntimeError => error
          caught = error
        end

        assert removing.wait(5)
        worker.raise(RuntimeError, "interrupt")
        sent.set
        assert worker.join(5)

        assert_equal "interrupt", caught&.message
        assert_false connection.connected?
      ensure
        sent&.set
        worker&.join(5)
        connection&.disconnect!
      end

      def test_concurrent_use_check_clears_inside_when_interrupted_during_cleanup
        connection = @pool.checkout
        interrupted = false
        trace = TracePoint.new(:c_call) do |tp|
          if !interrupted && tp.method_id == :equal? && tp.self.equal?(connection.owner)
            interrupted = true
            tp.disable
            Thread.current.raise(RuntimeError, "cleanup interrupt")
          end
        end

        error = assert_raises(RuntimeError) do
          connection.lock.synchronize do
            trace.enable
            :ok
          end
        end

        assert_equal "cleanup interrupt", error.message
        assert interrupted
        assert_equal 1, Thread.new { connection.select_value("SELECT 1") }.value
      ensure
        trace&.disable
        @pool.checkin(connection) if connection
      end

      def test_lock_thread_allow_fiber_reentrency
        connection = @pool.checkout
        connection.lock_thread = ActiveSupport::IsolatedExecutionState.context
        connection.transaction do
          enumerator = Enumerator.new do |yielder|
            connection.transaction do
              yielder.yield 1
            end
          end
          assert_equal 1, enumerator.next
        end
      end

      # Fibers of one thread cannot wait for each other's lock, so the races
      # with the pinned connection's lock need threads.
      def test_disconnect_with_a_pinned_connection_waits_for_a_checkout_holding_its_lock
        @pool.pin_connection!(true)
        pinned = true
        connection = @pool.checkout
        lock = connection.lock

        has_lock, go, release = Concurrent::Event.new, Concurrent::Event.new, Concurrent::Event.new
        checked_out = Concurrent::Promises.resolvable_future
        borrower = Thread.new do
          # #checkout takes the pinned connection's lock, then the monitor.
          lock.synchronize do
            has_lock.set
            raise "the borrower was not let go" unless go.wait(5)
            checked_out.fulfill(@pool.checkout)
            raise "the borrower was not released" unless release.wait(5)
          end
        end
        assert has_lock.wait(5), "the borrower did not take the lock"

        disconnecter = thread_blocked_on(lock, "disconnect did not wait for the lock") { @pool.disconnect }

        go.set
        assert_same connection, checked_out.value(5), "the checkout did not finish"
        assert_predicate disconnecter, :alive?, "disconnect did not wait for the lock"

        release.set
        assert borrower.join(5), "the borrower did not finish"
        assert disconnecter.join(5), "disconnect did not finish"
      ensure
        go&.set
        release&.set
        borrower&.kill&.join(5)
        disconnecter&.kill&.join(5)
        @pool.unpin_connection! if pinned
      end

      def test_clear_reloadable_connections_with_a_pinned_connection_does_not_wait_for_its_lock
        @pool.pin_connection!(true)
        pinned = true
        connection = @pool.checkout
        def connection.requires_reloading?; false; end

        # Another thread holds the lock, e.g. inside a transaction; it may itself
        # wait for the group action's locks next.
        clearer = nil
        connection.lock.synchronize do
          clearer = Thread.new { @pool.clear_reloadable_connections }
          assert clearer.join(5), "clear_reloadable_connections waited for the pinned connection's lock"
        end
      ensure
        clearer&.kill&.join(5)
        @pool.unpin_connection! if pinned
      end

      def test_clear_reloadable_connections_does_not_reap_the_pinned_connection_of_an_ended_thread
        @pool.pin_connection!(true)
        pinned = true
        connection = @pool.checkout
        def connection.requires_reloading?; false; end

        # A group action in a thread that has ended leaves that thread as the
        # pinned connection's owner.
        thief = Thread.new { @pool.clear_reloadable_connections }
        assert thief.join(5), "clear_reloadable_connections did not finish"
        assert_same thief, connection.owner

        clearer = nil
        connection.lock.synchronize do
          clearer = Thread.new { @pool.clear_reloadable_connections }
          assert clearer.join(5), "clear_reloadable_connections reaped the pinned connection under its lock"
        end
      ensure
        thief&.kill&.join(5)
        clearer&.kill&.join(5)
        @pool.unpin_connection! if pinned
      end

      def test_group_action_inside_the_pinned_connections_lock_does_not_deadlock_with_a_disconnect
        @pool.pin_connection!(true)
        pinned = true
        connection = @pool.checkout
        lock = connection.lock

        has_lock, go = Concurrent::Event.new, Concurrent::Event.new
        holder = Thread.new do
          # A transaction on the pinned connection holds its lock around its block.
          lock.synchronize do
            has_lock.set
            raise "the holder was not let go" unless go.wait(5)
            @pool.clear_reloadable_connections
          end
        end
        assert has_lock.wait(5), "the holder did not take the lock"

        disconnecter = thread_blocked_on(lock, "disconnect did not wait for the lock") { @pool.disconnect }

        go.set
        assert holder.join(5), "the group action inside the lock did not finish"
        assert disconnecter.join(5), "disconnect did not finish"
        assert_false connection.connected?
      ensure
        go&.set
        holder&.kill&.join(5)
        disconnecter&.kill&.join(5)
        @pool.unpin_connection! if pinned
      end

      def test_disconnect_closes_the_pinned_connection_under_its_lock
        @pool.pin_connection!(true)
        pinned = true
        connection = @pool.checkout
        raw_connection = connection.instance_variable_get(:@raw_connection)
        assert raw_connection, "the pinned connection is not connected"

        closing, resume = Concurrent::Event.new, Concurrent::Event.new
        raw_connection.define_singleton_method(:close) do
          closing.set
          raise "the close was not resumed" unless resume.wait(5)
        ensure
          super()
        end
        disconnecter = Thread.new { @pool.disconnect }
        assert closing.wait(5), "disconnect did not close the pinned connection"

        # A checkout of the pinned connection takes its lock first.
        borrower = thread_blocked_on(connection.lock, "the pinned connection was closed outside its lock") do
          connection.lock.synchronize { }
        end

        resume.set
        assert disconnecter.join(5), "disconnect did not finish"
        assert borrower.join(5), "the borrower did not get the lock"
        assert_false connection.connected?
      ensure
        resume&.set
        disconnecter&.kill&.join(5)
        borrower&.kill&.join(5)
        @pool.unpin_connection! if pinned
      end

      # A late unpin: the pinning thread unpins after a disconnect in another
      # thread acquired every connection, and before it works on them. Without
      # the monitor, the disconnect's checkin of the connection waits for the
      # lock of the pin, which unpin_connection! holds while it waits for the
      # monitor.
      def test_unpin_during_a_disconnect_does_not_deadlock
        steps, pinner, connection = start_pinner_for_late_unpin
        connection.define_singleton_method(:steal!) do
          if Thread.current.equal?(pinner)
            steps[:finish_unpin].pop(timeout: 5) || raise("the unpin was not let go")
          end
          super()
        end
        disconnecter = start_disconnect_for_late_unpin(steps)

        steps[:unpin] << true
        wait_until("the unpin did not wait") { steps[:unpin].empty? && pinner.status == "sleep" }
        steps[:work] << true
        wait_until("disconnect did not wait") { steps[:work].empty? && disconnecter.status == "sleep" }
        steps[:finish_unpin] << true

        assert disconnecter.join(5), "disconnect deadlocked with unpin_connection!"
        assert pinner.join(5), "unpin_connection! deadlocked with disconnect"
        assert_nil disconnecter.value
        assert_nil pinner.value
      ensure
        disconnecter&.kill&.join(5)
        pinner&.kill&.join(5)
      end

      # Without the monitor, the disconnect takes the connection the unpin is
      # about to check in, and the checkin finds it not leased.
      def test_unpin_during_a_disconnect_does_not_raise
        steps, pinner, _ = start_pinner_for_late_unpin
        @pool.define_singleton_method(:checkin) do |conn|
          if Thread.current.equal?(pinner)
            steps[:finish_unpin].pop(timeout: 5) || raise("the unpin was not let go")
          end
          super(conn)
        end
        disconnecter = start_disconnect_for_late_unpin(steps)

        steps[:unpin] << true
        wait_until("the unpin did not wait") { steps[:unpin].empty? && pinner.status == "sleep" }
        steps[:work] << true
        wait_until("disconnect neither finished nor waited") { steps[:work].empty? && disconnecter.status != "run" }
        steps[:finish_unpin] << true

        assert disconnecter.join(5), "disconnect did not finish"
        assert pinner.join(5), "unpin_connection! did not finish"
        assert_nil disconnecter.value
        assert_nil pinner.value, "unpin_connection! raised"
      ensure
        disconnecter&.kill&.join(5)
        pinner&.kill&.join(5)
      end

      # The disconnect reads the pinned connection under the monitor, and
      # disconnects it once it released the pool's locks. A connection unpinned
      # and checked out by another thread in between stays connected.
      def test_disconnect_does_not_close_the_connection_it_saw_pinned_once_another_thread_checked_it_out
        steps, pinner, connection = start_pinner_for_late_unpin
        disconnecter = nil
        @pool.define_singleton_method(:disconnect_pinned_connection) do |conn|
          if Thread.current.equal?(disconnecter)
            steps[:locks_released] << true
            steps[:disconnect_pinned].pop(timeout: 5) || raise("the disconnect was not let go")
          end
          super(conn)
        end
        disconnecter = start_disconnect_for_late_unpin(steps)

        steps[:work] << true
        assert steps[:locks_released].pop(timeout: 5), "disconnect did not release its locks"
        steps[:unpin] << true
        assert pinner.join(5), "unpin_connection! did not finish"
        assert_nil pinner.value, "unpin_connection! raised"
        assert_same connection, @pool.checkout
        connection.execute("SELECT 1")

        steps[:disconnect_pinned] << true
        assert disconnecter.join(5), "disconnect did not finish"
        assert_nil disconnecter.value
        assert_same Thread.current, connection.owner
        assert_true connection.connected?, "disconnect closed a connection another thread uses"
      ensure
        steps&.[](:disconnect_pinned)&.push(true)
        disconnecter&.kill&.join(5)
        pinner&.kill&.join(5)
      end

      # A checkout reads the pinned connection, and the connection is unpinned
      # and used by another thread before the checkout reads its lock: that
      # lock is the concurrent use check again, which must not judge the pool.
      def test_checkout_does_not_raise_when_the_connection_it_saw_pinned_is_unpinned_and_used
        @pool.pin_connection!(true)
        pinned = true
        connection = @pool.lease_connection
        reader = nil
        read, go = Queue.new, Queue.new
        connection.define_singleton_method(:lock) do
          if Thread.current.equal?(reader) && read.empty? && !go.closed?
            read << true
            go.pop(timeout: 5) || raise("the checkout was not let go")
            go.close
          end
          super()
        end

        ready = Queue.new
        reader = Thread.new do
          ready.pop
          checked_out = @pool.checkout
          @pool.checkin(checked_out)
          checked_out
        rescue ActiveRecord::ActiveRecordError => error
          error
        end
        ready << true
        assert read.pop(timeout: 5), "the checkout did not read the pinned connection"

        @pool.unpin_connection!
        pinned = false
        inside, release = Concurrent::Event.new, Concurrent::Event.new
        user = Thread.new do
          @pool.with_connection do |conn|
            conn.lock.synchronize do
              inside.set
              release.wait(5)
            end
            conn
          end
        end
        assert inside.wait(5), "another thread did not use the connection"
        go << true

        assert reader.join(5), "the checkout did not finish"
        assert_kind_of AbstractAdapter, reader.value
        assert_not_same connection, reader.value
        release.set
        assert_same connection, user.value
      ensure
        go&.close
        release&.set
        reader&.kill&.join(5)
        user&.kill&.join(5)
        @pool.unpin_connection! if pinned
      end

      # A disconnect reads the pinned connection, and the connection is unpinned
      # and used by another thread before the disconnect gets to it: its lock is
      # the concurrent use check again, which must not judge the pool.
      def test_disconnect_does_not_raise_for_the_connection_it_saw_pinned_while_another_thread_uses_it
        steps, pinner, connection = start_pinner_for_late_unpin
        disconnecter = nil
        @pool.define_singleton_method(:disconnect_pinned_connection) do |conn|
          if Thread.current.equal?(disconnecter)
            steps[:locks_released] << true
            steps[:disconnect_pinned].pop(timeout: 5) || raise("the disconnect was not let go")
          end
          super(conn)
        rescue ActiveRecord::ActiveRecordError => error
          steps[:error] << error
          raise
        end
        disconnecter = start_disconnect_for_late_unpin(steps)

        steps[:work] << true
        assert steps[:locks_released].pop(timeout: 5), "disconnect did not release its locks"
        steps[:unpin] << true
        assert pinner.join(5), "unpin_connection! did not finish"
        assert_nil pinner.value, "unpin_connection! raised"

        inside, release = Concurrent::Event.new, Concurrent::Event.new
        user = Thread.new do
          @pool.with_connection do |conn|
            conn.lock.synchronize do
              inside.set
              release.wait(5)
            end
            conn
          end
        end
        assert inside.wait(5), "another thread did not use the connection"

        steps[:disconnect_pinned] << true
        assert disconnecter.join(5), "disconnect did not finish"
        assert_nil disconnecter.value
        assert_empty steps[:error], "disconnect raised for the connection another thread uses"
        release.set
        assert_same connection, user.value
        assert_true connection.connected?, "disconnect closed a connection another thread uses"
      ensure
        release&.set
        steps&.[](:disconnect_pinned)&.push(true)
        user&.kill&.join(5)
        disconnecter&.kill&.join(5)
        pinner&.kill&.join(5)
      end

      def test_disconnect_waiting_for_a_connection_whose_thread_pins_and_unpins_it_disconnects_it
        leased, go = Concurrent::Event.new, Concurrent::Event.new
        connection = nil
        holder = Thread.new do
          connection = @pool.lease_connection
          connection.connect!
          leased.set
          raise "the holder was not let go" unless go.wait(5)
          @pool.pin_connection!(true)
          @pool.unpin_connection!
        end
        assert leased.wait(5), "the holder did not lease a connection"

        disconnecter = Thread.new { @pool.disconnect }
        wait_until("disconnect did not wait for the connection") { @pool.num_waiting_in_queue == 1 }
        go.set

        assert holder.join(5), "the pin and unpin did not finish"
        assert disconnecter.join(5), "disconnect did not finish"
        assert_false connection.connected?
      ensure
        go&.set
        holder&.kill&.join(5)
        disconnecter&.kill&.join(5)
      end

      # A pin without a lock, as a test parallelized with threads makes, has no
      # lock to hold the unpin back: the monitor does.
      def test_unpin_of_a_pin_without_a_lock_waits_for_the_disconnect_of_the_pinned_connection
        @pool.pin_connection!(false)
        pinned = true
        connection = @pool.checkout
        raw_connection = connection.instance_variable_get(:@raw_connection)
        assert raw_connection, "the pinned connection is not connected"

        closing, resume = Concurrent::Event.new, Concurrent::Event.new
        raw_connection.define_singleton_method(:close) do
          closing.set
          raise "the close was not resumed" unless resume.wait(5)
        ensure
          super()
        end
        disconnecter = Thread.new { @pool.disconnect }
        assert closing.wait(5), "disconnect did not close the pinned connection"

        pinned = false
        unpinner = thread_blocked_on(@pool, "the unpin did not wait for the disconnect") { @pool.unpin_connection! }

        resume.set
        assert disconnecter.join(5), "disconnect did not finish"
        assert unpinner.join(5), "unpin_connection! did not finish"
        assert_false connection.connected?
      ensure
        resume&.set
        disconnecter&.kill&.join(5)
        unpinner&.kill&.join(5)
        @pool.unpin_connection! if pinned
      end

      # As between two transactional tests while another thread, such as an
      # Action Cable worker, checks out: the checkout reads the pinned
      # connection's lock, the pin ends and a new pin installs a lock of its own.
      def test_checkout_across_an_unpin_and_a_pin_of_another_connection_does_not_deadlock
        checkout_across_repin(same_connection: false)
      end

      # A new pin of the same connection installs a new lock too.
      def test_checkout_across_an_unpin_and_a_new_pin_of_the_same_connection_does_not_deadlock
        checkout_across_repin(same_connection: true)
      end

      def test_disconnect_and_clear_reloadable_connections_are_able_to_preempt_other_waiting_threads
        with_single_connection_pool(checkout_timeout: 1.0) do |pool|
          [:disconnect, :disconnect!, :clear_reloadable_connections, :clear_reloadable_connections!].each do |group_action_method|
            conn               = pool.lease_connection # drain the only available connection
            second_thread_done = Concurrent::Event.new

            begin
              # create a first_thread and let it get into the FIFO queue first
              first_thread = new_thread do
                pool.with_connection { second_thread_done.wait }
              end

              # wait for first_thread to get in queue
              pass_to(first_thread) until pool.num_waiting_in_queue == 1

              # create a different, later thread, that will attempt to do a "group action",
              # but because of the group action semantics it should be able to preempt the
              # first_thread when a connection is made available
              second_thread = new_thread do
                pool.send(group_action_method)
                second_thread_done.set
              end

              # wait for second_thread to get in queue
              pass_to(second_thread) until pool.num_waiting_in_queue == 2

              # return the only available connection
              pool.checkin(conn)

              # if the second_thread is not able to preempt the first_thread,
              # they will temporarily (until either of them timeouts with ConnectionTimeoutError)
              # deadlock and a join(2) timeout will be reached
              assert second_thread.join(2), "#{group_action_method} is not able to preempt other waiting threads"

            ensure
              # post test clean up
              failed = !second_thread_done.set?

              if failed
                second_thread_done.set

                first_thread&.join(2)
                second_thread&.join(2)
              end

              first_thread.join(10) || raise("first_thread got stuck")
              second_thread.join(10) || raise("second_thread got stuck")
            end
          end
        end
      end

      def test_clear_reloadable_connections_creates_new_connections_for_waiting_threads_if_necessary
        with_single_connection_pool(checkout_timeout: 1.0) do |pool|
          conn = pool.lease_connection # drain the only available connection
          def conn.requires_reloading? # make sure it gets removed from the pool by clear_reloadable_connections
            true
          end

          stuck_thread = new_thread do
            pool.with_connection { }
          end

          # wait for stuck_thread to get in queue
          pass_to(stuck_thread) until pool.num_waiting_in_queue == 1

          pool.clear_reloadable_connections

          unless stuck_thread.join(2)
            flunk "clear_reloadable_connections must not let other connection waiting threads get stuck in queue"
          end

          assert_equal 0, pool.num_waiting_in_queue
        end
      end

      def test_connection_leased_while_waiting_for_disconnect_can_be_released
        with_single_connection_pool(checkout_timeout: 1.0) do |pool|
          pool.lease_connection # drain the only available connection
          released = nil

          waiting_thread = new_thread do
            pool.lease_connection
            released = pool.release_connection
          end

          # wait for waiting_thread to get in queue
          pass_to(waiting_thread) until pool.num_waiting_in_queue == 1

          pool.disconnect

          assert waiting_thread.join(2), "waiting_thread got stuck"
          assert released
          assert_empty active_connections(pool)
        ensure
          waiting_thread&.kill
        end
      end

      def test_with_connection_waiting_for_disconnect_keeps_its_connection
        with_single_connection_pool(checkout_timeout: 1.0) do |pool|
          pool.lease_connection # drain the only available connection
          active = nested = nil

          waiting_thread = new_thread do
            pool.with_connection do |connection|
              active = pool.active_connection?.equal?(connection)
              pool.with_connection { |nested_connection| nested = nested_connection.equal?(connection) }
            end
          end

          # wait for waiting_thread to get in queue
          pass_to(waiting_thread) until pool.num_waiting_in_queue == 1

          pool.disconnect

          assert waiting_thread.join(2), "waiting_thread got stuck"
          assert active, "the connection yielded by with_connection is not the active connection"
          assert nested, "a nested with_connection did not reuse the connection"
          assert_empty active_connections(pool)
        ensure
          waiting_thread&.kill
        end
      end

      def test_checkout_racing_a_disconnect_gets_a_connection_once_it_finishes
        with_single_connection_pool(checkout_timeout: 1.0) do |pool|
          release = Concurrent::Event.new
          holder = new_thread { pool.with_connection { release.wait } }
          pass_to(holder) until pool.stat[:busy] == 1

          # Blocks new connections, then waits for the holder's connection
          disconnecter = new_thread { pool.disconnect }
          pass_to(disconnecter) until pool.num_waiting_in_queue == 1

          # Let the disconnect finish once this checkout has found new connections
          # blocked: it must still get a connection, not wait for its timeout
          listener = Object.new
          listener.define_singleton_method(:start) do |_name, _id, _payload|
            release.set
            disconnecter.join
          end
          listener.define_singleton_method(:finish) { |_name, _id, _payload| }
          subscriber = ActiveSupport::Notifications.subscribe("checkout_wait.active_record", listener)

          assert_predicate pool.checkout, :in_use?
        ensure
          ActiveSupport::Notifications.unsubscribe(subscriber) if subscriber
          release.set
          holder&.join
          disconnecter&.join
        end
      end

      def test_flush_makes_a_connection_for_a_waiting_thread_it_took_one_from
        with_single_connection_pool(checkout_timeout: 1.0) do |pool|
          conn = pool.checkout
          waiter = new_thread { pool.checkout }
          pass_to(waiter) until pool.num_waiting_in_queue == 1

          # The checkin signals the waiting thread, and the flush takes the
          # connection before that thread runs
          pool.synchronize do
            pool.checkin(conn)
            pool.flush(0)
          end

          assert_predicate waiter.value, :in_use?
        end
      end

      def test_full_pool_blocks
        cs = @pool.size.times.map { @pool.checkout }
        t = new_thread { @pool.checkout }

        # make sure our thread is in the timeout section
        pass_to(t) until @pool.num_waiting_in_queue == 1

        connection = cs.first
        connection.close
        assert_equal connection, t.join.value
      end

      def test_checkout_timeout_error_reports_nil_size_for_unlimited_pool
        pool = new_pool_with_options(max_connections: nil, checkout_timeout: 0.001)
        held = 2.times.map { pool.checkout }
        blocked = Queue.new
        blocker = new_thread do
          pool.send(:with_new_connections_blocked) do
            blocked << true
            sleep 0.2
          end
        end
        blocked.pop

        error = assert_raises(ConnectionTimeoutError) { pool.checkout(0.001) }
        assert_includes error.message, "size=nil"
        assert_includes error.message, "connections=2, busy=2, dead=0, idle=0, waiting=1, checkout_timeout=0.001"
        assert_nil error.cause
      ensure
        held&.each(&:close)
        blocker&.join
      end

      def test_checkout_timeout_error_includes_other_waiters
        connections = @pool.size.times.map { @pool.checkout }
        waiting_checkout = new_thread { @pool.checkout(1).close }
        pass_to(waiting_checkout) until @pool.num_waiting_in_queue == 1

        error = assert_raises(ConnectionTimeoutError) { @pool.checkout(0.001) }
        assert_includes error.message, "waiting=2"
      ensure
        connections&.each(&:close)
        waiting_checkout&.join
      end

      def test_checkout_waiting_behind_a_failed_connect_establishes_its_own_connection
        assert_checkout_waiting_behind_a_failed_connect_establishes_its_own_connection
      end

      def test_failed_connect_does_not_wake_waiting_checkouts_during_a_group_action
        with_single_connection_pool(max_connections: 2, checkout_timeout: 5.0) do |pool|
          conn = pool.checkout
          _, fail_connect, connecter = start_failing_connect(pool)

          waiter = Thread.new { pool.checkout }
          wait_until("the checkout did not wait") { pool.num_waiting_in_queue == 1 }

          # Blocks new connections, then waits for the connection checked out above
          disconnecter = Thread.new { pool.disconnect }
          wait_until("disconnect did not wait") { pool.num_waiting_in_queue == 2 }

          woken = false
          pool.instance_variable_get(:@available).define_singleton_method(:wake_all) do
            woken = true
            super()
          end
          pool.singleton_class.remove_method(:new_connection)
          fail_connect.set
          assert connecter.join(5), "the connect did not end"
          assert_not woken, "the waiting threads were woken up ahead of the disconnect"

          pool.checkin(conn)
          assert disconnecter.join(5), "disconnect did not finish"
          assert_nil disconnecter.value
          assert waiter.join(5), "the checkout did not get a connection once the disconnect finished"
          assert_predicate waiter.value, :in_use?
        ensure
          fail_connect&.set
          [connecter, waiter, disconnecter].each { |thread| thread&.kill&.join(5) }
        end
      end

      def test_checkout_wait_is_instrumented_when_the_pool_is_full
        events = []
        subscriber = ActiveSupport::Notifications.subscribe("checkout_wait.active_record") { |event| events << event }

        cs = @pool.size.times.map { @pool.checkout }
        assert_empty events

        t = new_thread { @pool.checkout }
        pass_to(t) until @pool.num_waiting_in_queue == 1
        cs.first.close
        t.join

        assert_equal 1, events.size
        assert_same @pool, events.first.payload[:connection_pool]
        assert_equal @pool.checkout_timeout, events.first.payload[:checkout_timeout]
      ensure
        ActiveSupport::Notifications.unsubscribe(subscriber)
      end

      def test_checkout_wait_is_instrumented_when_the_checkout_times_out
        events = []
        subscriber = ActiveSupport::Notifications.subscribe("checkout_wait.active_record") { |event| events << event }

        @pool.checkout_timeout = 0.001
        @pool.size.times { @pool.checkout }
        error = assert_raises(ConnectionTimeoutError) { @pool.checkout }

        assert_equal 1, events.size
        assert_equal ConnectionTimeoutError.name, events.first.payload[:exception].first
        assert_equal error.message, events.first.payload[:exception].last
        assert_includes events.first.payload[:exception].last, "busy="
        assert_same error, events.first.payload[:exception_object]
      ensure
        ActiveSupport::Notifications.unsubscribe(subscriber)
      end

      def test_removing_releases_latch
        cs = @pool.size.times.map { @pool.checkout }
        t = new_thread { @pool.checkout }

        # make sure our thread is in the timeout section
        pass_to(t) until @pool.num_waiting_in_queue == 1

        connection = cs.first
        @pool.remove connection
        assert_respond_to t.join.value, :execute
        connection.close
      end

      # The connection pool is "fair" if threads waiting for
      # connections receive them in the order in which they began
      # waiting.  This ensures that we don't timeout one HTTP request
      # even while well under capacity in a multi-threaded environment
      # such as a Java servlet container.
      #
      # We don't need strict fairness: if two connections become
      # available at the same time, it's fine if two threads that were
      # waiting acquire the connections out of order.
      #
      # Thus this test prepares waiting threads and then trickles in
      # available connections slowly, ensuring the wakeup order is
      # correct in this case.
      def test_checkout_fairness
        @pool.checkout_timeout = 5
        @pool.instance_variable_set(:@max_connections, 10)
        expected = (1..@pool.size).to_a.freeze
        # check out all connections so our threads start out waiting
        conns = expected.map { @pool.checkout }
        order = Concurrent::Array.new
        errors = Concurrent::Array.new
        dispose_held_connections = Concurrent::Event.new

        threads = expected.map do |i|
          t = new_thread {
            begin
              @pool.checkout # never checked back in
              order << i

              # if the thread terminates, its connection may be
              # reclaimed by the pool, so we need to hold on to it
              # until we're done trickling in connections
              dispose_held_connections.wait
            rescue => e
              errors << e
            end
          }
          pass_to(t) until @pool.num_waiting_in_queue == i
          t
        end

        # this should wake up the waiting threads one by one in order
        conns.each.with_index(1) do |conn, checked_in|
          @pool.checkin(conn)
          wait_for(message: "no waiting thread got the connection") { order.size + errors.size == checked_in }
        end

        dispose_held_connections.set
        threads.each(&:join)

        raise errors.first if errors.any?

        assert_equal(expected, order)
      end

      def test_checkout_deadline
        ActiveSupport.stub(:deadline, ActiveSupport::Deadline.new(-1)) do
          assert_raises ActiveRecord::DeadlineExceededError, match: /Deadline exceeded/ do
            @pool.checkout
          end
        end
      end

      def test_checkout_deadline_is_not_reported_as_pool_timeout
        @pool.size.times { assert @pool.checkout }

        ActiveSupport.stub(:deadline, ActiveSupport::Deadline.new(0.05)) do
          error = assert_raises(ActiveRecord::DeadlineExceededError) do
            @pool.checkout(5)
          end
          assert_not_includes error.message, "busy="
        end
      end

      # As mentioned in #test_checkout_fairness, we don't care about
      # strict fairness.  This test creates two groups of threads:
      # group1 whose members all start waiting before any thread in
      # group2.  Enough connections are checked in to wakeup all
      # group1 threads, and the fact that only group1 and no group2
      # threads acquired a connection is enforced.
      def test_checkout_fairness_by_group
        group_wait_timeout = 5
        @pool.checkout_timeout = group_wait_timeout + 1
        @pool.instance_variable_set(:@max_connections, 10)
        # take all the connections
        conns = (1..10).map { @pool.checkout }
        successes = Concurrent::Array.new # threads that successfully got a connection
        errors = Concurrent::Array.new
        dispose_held_connections = Concurrent::Event.new

        make_thread = proc do |i|
          t = new_thread {
            begin
              @pool.checkout # never checked back in
              successes << i

              dispose_held_connections.wait
            rescue => e
              errors << e
            end
          }
          pass_to(t) until @pool.num_waiting_in_queue == i
          t
        end

        # all group1 threads start waiting before any in group2
        group1 = (1..5).map(&make_thread)
        group2 = (6..10).map(&make_thread)

        # checkin n connections back to the pool
        checkin = proc do |n|
          n.times do
            c = conns.pop
            @pool.checkin(c)
          end
        end

        checkin.call(group1.size)         # should wake up all group1

        wait_for(message: "group1 threads did not finish", timeout: group_wait_timeout, interval: 0.1) do
          (successes.size + errors.size) == group1.size
        end

        winners = successes.dup
        checkin.call(group2.size)         # should wake up everyone remaining

        dispose_held_connections.set
        group1.each(&:join)
        group2.each(&:join)

        assert_equal((1..group1.size).to_a, winners.sort)

        if errors.any?
          raise errors.first
        end
      end

      def test_concurrent_connection_establishment
        assert_operator @pool.connections.size, :<=, 1

        all_threads_in_new_connection = Concurrent::CountDownLatch.new(@pool.size - @pool.connections.size)
        all_go                        = Concurrent::CountDownLatch.new

        @pool.singleton_class.class_eval do
          define_method(:new_connection) do
            all_threads_in_new_connection.count_down
            all_go.wait
            super()
          end
        end

        connecting_threads = []
        @pool.size.times do
          connecting_threads << new_thread { @pool.checkout }
        end

        begin
          # the kernel of the whole test is here, everything else is just scaffolding,
          # this latch will not be released unless conn. pool allows for concurrent
          # connection creation
          assert all_threads_in_new_connection.wait(5),
            "pool unable to establish connections concurrently or implementation has " \
            "changed, this test then needs to patch a different :new_connection method"
        ensure
          # clean up the threads
          all_go.count_down
          connecting_threads.map(&:join)
        end
      end

      def test_checkout_queues_behind_maintenance_connections
        # Long enough that the maintenance never counts as stalled
        pool = new_pool_with_options(max_connections: 3, checkout_timeout: 5, reaping_frequency: nil, async: false)

        # Set up pool with 2 connections: one available, one checked out
        conn1 = pool.checkout
        conn2 = pool.checkout
        pool.checkin(conn1)

        maintenance_started = Concurrent::Event.new
        maintenance_continuing = Concurrent::Event.new
        checkout_complete = Concurrent::Event.new

        maintenance_thread = new_thread do
          n = 0

          pool.send(:sequential_maintenance, proc { true }) do |_|
            maintenance_started.set
            maintenance_continuing.wait

            n += 1
          end

          n
        end

        maintenance_started.wait

        checkout_thread = new_thread do
          conn = pool.checkout # blocks waiting for the in-maintenance connection

          checkout_complete.set
          pool.checkin(conn)
          conn
        end

        wait_for(message: "checkout did not wait for the connection under maintenance") { pool.num_waiting_in_queue == 1 }

        # checkout_thread is now waiting; #checkout has not returned
        assert_not checkout_complete.set?

        # Release maintenance, allowing checkout to occur
        maintenance_continuing.set

        # After checkout_thread is complete: confirm it got the connection we
        # were previously maintaining
        assert_equal conn1, checkout_thread.value

        # Correspondingly, no new third connection was created
        assert_equal 2, pool.connections.size

        # Maintenance only visited the available connection (and only once)
        assert_equal 1, maintenance_thread.value

        pool.checkin(conn2)
      end

      def test_checkout_queued_behind_maintenance_respects_checkout_timeout
        Thread.report_on_exception, original_report_on_exception = false, Thread.report_on_exception
        # Full pool, so checkout can't fall back to opening a new connection
        pool = new_pool_with_options(max_connections: 2, checkout_timeout: 0.1, reaping_frequency: nil, async: false)

        conn1 = pool.checkout
        conn2 = pool.checkout
        pool.checkin(conn1)

        maintenance_started = Concurrent::Event.new
        maintenance_continuing = Concurrent::Event.new

        maintenance_thread = new_thread do
          pool.send(:sequential_maintenance, proc { true }) do |_|
            maintenance_started.set
            maintenance_continuing.wait
          end
        end

        maintenance_started.wait

        checkout_thread = new_thread { pool.checkout }

        assert_raises(ActiveRecord::ConnectionTimeoutError) do
          # Bounded well below the buggy hardcoded 100s wait this guards against,
          # so an unfixed regression fails fast instead of hanging the suite.
          checkout_thread.join(1) or flunk "checkout blocked well beyond the pool's configured checkout_timeout of 0.1s"
        end
      ensure
        maintenance_continuing.set
        maintenance_thread&.join(2)
        pool.checkin(conn2)
        Thread.report_on_exception = original_report_on_exception
      end

      def test_checkout_behind_maintenance_that_stalls_raises_within_checkout_timeout
        pool = new_pool_with_options(max_connections: 2, checkout_timeout: 1, reaping_frequency: nil, async: false)

        conn1 = pool.checkout
        conn2 = pool.checkout
        pool.checkin(conn1)

        maintenance_started = Concurrent::Event.new
        maintenance_continuing = Concurrent::Event.new

        maintenance_thread = new_thread do
          pool.send(:sequential_maintenance, proc { true }) do |_|
            maintenance_started.set
            maintenance_continuing.wait
          end
        end

        maintenance_started.wait

        # The wait behind the maintenance and the final wait for a checkin share
        # one checkout_timeout, where each used to get a whole one
        started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        assert_raises(ActiveRecord::ConnectionTimeoutError) { pool.checkout }
        assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 1.5
      ensure
        maintenance_continuing.set
        maintenance_thread&.join(2)
        pool.checkin(conn2)
      end

      def test_checkout_does_not_queue_behind_stalled_maintenance
        pool = new_pool_with_options(max_connections: 3, checkout_timeout: 0.1, reaping_frequency: nil, async: false)

        conn1 = pool.checkout
        conn2 = pool.checkout
        pool.checkin(conn1)

        maintenance_started = Concurrent::Event.new
        maintenance_continuing = Concurrent::Event.new

        maintenance_thread = new_thread do
          pool.send(:sequential_maintenance, proc { true }) do |_|
            maintenance_started.set
            maintenance_continuing.wait
          end
        end

        maintenance_started.wait

        # Checkout waits on the maintenance at first, then, once it has run longer
        # than checkout_timeout, opens a new connection instead of timing out
        conn3 = pool.checkout
        assert_equal 3, pool.connections.size

        pool.checkin(conn3)
      ensure
        maintenance_continuing.set
        maintenance_thread&.join(2)
        pool.checkin(conn2)
      end

      def test_checkin_wakes_a_waiting_checkout_after_a_biased_wait_timed_out
        pool = new_pool_with_options(max_connections: 1, reaping_frequency: nil, async: false)
        conn = pool.checkout
        queue = pool.instance_variable_get(:@available)

        # As in a disconnect: its wait behind maintenance that stalls times out,
        # and it goes on inside the bias
        queue.with_a_bias_for(ActiveSupport::IsolatedExecutionState.context) do
          assert_raises(ActiveRecord::ConnectionTimeoutError) { queue.poll(0.01) }

          checkout_thread = new_thread { pool.checkout(5).tap { pool.release_connection } }
          wait_for(message: "checkout did not wait on the full pool") { pool.num_waiting_in_queue == 1 }

          pool.checkin(conn)

          assert checkout_thread.join(1), "a connection sat in the queue while a checkout waited for one"
        ensure
          checkout_thread&.join(5)
        end
      end

      def test_remove_wakes_a_checkout_waiting_on_a_full_pool_behind_maintenance
        pool = new_pool_with_options(max_connections: 2, checkout_timeout: 5, reaping_frequency: nil, async: false)

        conn1 = pool.checkout
        conn2 = pool.checkout

        # Hold the checkout between finding the pool full and starting to wait
        checkout_waiting = Concurrent::Event.new
        checkout_continuing = Concurrent::Event.new
        subscriber = ActiveSupport::Notifications.subscribe("checkout_wait.active_record", Class.new {
          define_method(:start) { |*| checkout_waiting.set; checkout_continuing.wait(5) }
          define_method(:finish) { |*| }
        }.new)

        checkout_thread = new_thread do
          pool.checkout
          pool.release_connection
        end
        checkout_waiting.wait(5)

        # conn1 goes straight from checkin to maintenance that never returns,
        # such as a preconnect to a server that doesn't answer
        pool.synchronize do
          pool.checkin(conn1)
          pool.send(:checkout_for_maintenance, conn1)
        end
        checkout_continuing.set
        wait_for(message: "checkout did not wait on the full pool") { pool.num_waiting_in_queue == 1 }

        # The pool has room now. remove leaves the waiting thread to the
        # maintenance, so it must wake it to establish a connection itself
        # instead of waiting out its checkout_timeout.
        pool.remove(conn2)

        assert checkout_thread.join(2.5), "the checkout waited for its timeout in a pool with room"
        assert_equal 2, pool.connections.size
      ensure
        ActiveSupport::Notifications.unsubscribe(subscriber) if subscriber
        checkout_continuing&.set
        pool&.send(:return_from_maintenance, conn1) if conn1
        conn2&.disconnect!
      end

      def test_disconnect_and_clear_reloadable_connections_attempt_to_wait_for_threads_to_return_their_conns
        @pool.checkout_timeout = 1.0 # allow extra time for our thread to get stuck
        [:disconnect, :disconnect!, :clear_reloadable_connections, :clear_reloadable_connections!].each do |group_action_method|
          thread = timed_join_result = nil
          @pool.with_connection do |connection|
            thread = new_thread { @pool.send(group_action_method) }

            # give the other `thread` some time to get stuck in `group_action_method`
            timed_join_result = thread.join(0.3)
            # thread.join # => `nil` means the other thread hasn't finished running and is still waiting for us to
            # release our connection
            assert_nil timed_join_result

            # assert that since this is within default timeout our connection hasn't been forcefully taken away from us
            assert_predicate @pool, :active_connection?
          end
        ensure
          thread.join if thread && !timed_join_result # clean up the other thread
        end
      end

      private
        # Starts a thread that leases a connection, and pins it once a disconnect
        # has started. It unpins it when told to.
        def start_pinner_for_late_unpin
          steps = Hash.new { |hash, key| hash[key] = Queue.new }
          pinner = Thread.new do
            connection = @pool.lease_connection
            connection.connect!
            steps[:leased] << connection
            steps[:pin].pop(timeout: 5) || raise("the pin was not let go")
            @pool.pin_connection!(true)
            steps[:pinned] << true
            steps[:unpin].pop(timeout: 5) || raise("the unpin was not let go")
            @pool.unpin_connection!
            nil
          rescue ActiveRecord::ActiveRecordError => error
            error
          end
          connection = steps[:leased].pop(timeout: 5)
          assert connection, "the pinner did not lease a connection"
          [steps, pinner, connection]
        end

        # Starts a disconnect, lets the pinner pin before it acquires every
        # connection, and stops it once it did, before it works on them.
        def start_disconnect_for_late_unpin(steps)
          disconnecter = nil
          started = false
          @pool.define_singleton_method(:reap) do
            if Thread.current.equal?(disconnecter) && !started
              started = true
              steps[:started] << true
              steps[:collect].pop(timeout: 5) || raise("the disconnect was not let go")
            end
            super()
          end
          @pool.define_singleton_method(:attempt_to_checkout_all_existing_connections) do |*args|
            super(*args)
            if Thread.current.equal?(disconnecter)
              steps[:collected] << true
              steps[:work].pop(timeout: 5) || raise("the disconnect was not let go")
            end
          end
          ready = Queue.new
          disconnecter = Thread.new do
            ready.pop
            @pool.disconnect
            nil
          rescue ActiveRecord::ActiveRecordError => error
            error
          end
          ready << true

          assert steps[:started].pop(timeout: 5), "disconnect did not start"
          steps[:pin] << true
          assert steps[:pinned].pop(timeout: 5), "the pinner did not pin"
          steps[:collect] << true
          assert steps[:collected].pop(timeout: 5), "disconnect did not acquire the connections"
          disconnecter
        end

        # Starts a thread and waits until it sleeps in +lock+: no concurrent-ruby
        # primitive can observe a thread blocked inside a Monitor.
        def thread_blocked_on(lock, message, &block)
          asking = Queue.new
          lock.define_singleton_method(:synchronize) do |&inner|
            asking << Thread.current
            super(&inner)
          end
          thread = Thread.new(&block)
          assert_same thread, asking.pop(timeout: 5), message
          pass_to_until(thread, message) { thread.status == "sleep" }
          thread
        end

        def checkout_across_repin(same_connection:)
          @pool.pin_connection!(true)
          pinned = true
          old = @pool.checkout

          # Pause the reader once, right after it read the first pin's lock.
          read, go = Concurrent::Event.new, Concurrent::Event.new
          old.define_singleton_method(:lock) do
            lock = super()
            if Thread.current[:pause_after_reading_lock]
              Thread.current[:pause_after_reading_lock] = false
              read.set
              raise "the reader was not let go" unless go.wait(5)
            end
            lock
          end

          reader = Thread.new do
            Thread.current[:pause_after_reading_lock] = true
            @pool.checkout
          end
          assert read.wait(5), "the reader did not read the pinned connection's lock"

          @pool.unpin_connection!
          pinned = false
          # Keep the old connection checked out, so the next pin takes another.
          assert_same old, @pool.checkout unless same_connection
          @pool.pin_connection!(true)
          pinned = true
          connection = @pool.checkout
          assert_equal same_connection, old.equal?(connection)
          # verify! reconnects inside the connection's lock.
          connection.disconnect!

          # Once the reader verifies the new pinned connection, another thread
          # checks it out. The verification goes on once that thread waits.
          verifying, resume = Concurrent::Event.new, Concurrent::Event.new
          connection.define_singleton_method(:verify) do
            if Thread.current.equal?(reader) && !verifying.set?
              verifying.set
              raise "the reader was not resumed" unless resume.wait(5)
            end
            super()
          end

          go.set
          assert verifying.wait(5), "the reader did not verify the new pinned connection"
          second = thread_blocked_on(connection.lock, "the second checkout did not wait") { @pool.checkout }
          resume.set

          # Without a retry, the reader holds the old pin's lock and the monitor
          # and waits for the new pin's lock, which the second checkout holds
          # while it waits for the monitor.
          assert reader.join(5), "the reader deadlocked with the second checkout"
          assert second.join(5), "the second checkout did not finish"
          assert_same connection, reader.value
          assert_same connection, second.value
        ensure
          go&.set
          resume&.set
          reader&.kill&.join(5)
          second&.kill&.join(5)
          @pool.unpin_connection! if pinned
        end

        def new_thread(...)
          Thread.new(...)
        end

        def stop_thread
          Thread.stop
        end

        def pass_to(_thread)
          Thread.pass
        end
    end

    class ConnectionPoolFiberTest < ActiveRecord::TestCase
      include ConnectionPoolTests

      class FiberConnectionTestModel < ActiveRecord::Base
        self.abstract_class = true
      end

      class ThreadlikeFiber < Fiber
        def join(timeout = nil)
          now = Time.now
          resume while alive? && (!timeout || Time.now - now < timeout)
        end

        def terminate
          nil
        end
      end

      def setup
        @previous_isolation_level = ActiveSupport::IsolatedExecutionState.isolation_level

        change_isolation_level(:fiber)
        @connection_test_model_class = FiberConnectionTestModel

        super
      end

      def teardown
        super
        change_isolation_level(@previous_isolation_level)
      end

      def test_disconnect_and_clear_reloadable_connections_are_able_to_preempt_other_waiting_threads_with_fiber_isolation
        with_single_connection_pool(checkout_timeout: 1.0) do |pool|
          [:disconnect, :disconnect!, :clear_reloadable_connections, :clear_reloadable_connections!].each do |group_action_method|
            conn               = pool.lease_connection # drain the only available connection
            second_thread_done = Concurrent::Event.new
            group_action_error = nil

            begin
              # Real threads, each running its own fiber, so that both can block in the queue at once
              first_thread = Thread.new do
                pool.with_connection { second_thread_done.wait }
              end

              wait_for(message: "expected 1 waiting in the queue") { pool.num_waiting_in_queue == 1 }

              second_thread = Thread.new do
                pool.send(group_action_method)
              rescue ActiveRecord::ExclusiveConnectionTimeoutError => error
                group_action_error = error
              ensure
                second_thread_done.set
              end

              wait_for(message: "expected 2 waiting in the queue") { pool.num_waiting_in_queue == 2 }

              pool.checkin(conn)

              assert second_thread.join(10), "#{group_action_method} got stuck"
              assert_nil group_action_error, "#{group_action_method} is not able to preempt other waiting threads"
            ensure
              second_thread_done.set

              raise "first_thread got stuck" if first_thread && !first_thread.join(10)
              raise "second_thread got stuck" if second_thread && !second_thread.join(10)
            end
          end
        end
      end

      def test_checkout_waiting_behind_a_failed_connect_establishes_its_own_connection_with_fiber_isolation
        assert_checkout_waiting_behind_a_failed_connect_establishes_its_own_connection
      end

      private
        def change_isolation_level(isolation_level)
          without_pool_maintenance(ConnectionPool::Reaper.pools) do
            ActiveSupport::IsolatedExecutionState.isolation_level = isolation_level
          end
        end

        def without_pool_maintenance(pools, &block)
          pool, *other_pools = pools
          return yield unless pool

          pool.reaper_lock do
            wait_for_pool_maintenance(pool)
            without_pool_maintenance(other_pools, &block)
          end
        end

        def new_thread(*args, &block)
          ThreadlikeFiber.new(*args, &block)
        end

        def stop_thread
          Fiber.yield
        end

        def pass_to(fiber)
          fiber.resume
        end
    end
  end
end
