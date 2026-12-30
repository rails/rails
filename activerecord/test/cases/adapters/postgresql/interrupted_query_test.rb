# frozen_string_literal: true

require "cases/helper"

module ActiveRecord
  class PostgreSQLInterruptedQueryTest < ActiveRecord::PostgreSQLTestCase
    include ActiveRecord::TestCase::WaitForTestHelper

    def test_active_returns_false_without_waiting_for_an_in_flight_query
      pool = new_pool(reaping_frequency: nil)
      connection = pool.checkout
      connection.execute("SELECT 1")
      connection.raw_connection.send_query("SELECT pg_sleep(5)")

      started_at = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      assert_not_predicate connection, :active?
      elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started_at

      assert_operator elapsed, :<, 1, "active? waited for the in-flight query"
    ensure
      pool&.disconnect!
    end

    def test_next_query_does_not_wait_for_a_query_abandoned_by_a_non_standard_error
      pool = new_pool(max_connections: 5, checkout_timeout: 2, reaping_frequency: nil)
      abandoned_pid = abandon_query(pool)

      started_at = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      new_pid = pool.with_connection { |connection| connection.select_value("SELECT pg_backend_pid()") }
      elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started_at

      assert_operator elapsed, :<, 1, "the next query waited for the abandoned query to finish"
      assert_not_equal abandoned_pid, new_pid
    ensure
      pool&.disconnect!
    end

    def test_reap_closes_the_connection_of_a_dead_thread_that_was_running_a_query
      pool = new_pool(reaping_frequency: nil)
      backend_pid = Queue.new
      thread = Thread.new do
        connection = pool.checkout
        backend_pid << connection.select_value("SELECT pg_backend_pid()")
        connection.execute("SELECT pg_sleep(5)")
      end
      pid = backend_pid.pop
      wait_for(message: "the query never started") { query_running?(pid, "pg_sleep(5)") }
      thread.kill.join
      connection = pool.connections.first

      started_at = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      pool.reap
      elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started_at

      assert_operator elapsed, :<, 1, "reap waited for the abandoned query"
      assert_not_includes pool.connections, connection
      assert_not_predicate connection, :connected?
    ensure
      pool&.disconnect!
    end

    def test_reap_does_not_wait_for_the_query_of_a_dead_thread_in_a_transaction
      pool = new_pool(reaping_frequency: nil)
      backend_pid = Queue.new
      thread = Thread.new do
        connection = pool.checkout
        connection.begin_transaction
        backend_pid << connection.select_value("SELECT pg_backend_pid()")
        connection.execute("SELECT pg_sleep(5)")
      end
      pid = backend_pid.pop
      wait_for(message: "the query never started") { query_running?(pid, "pg_sleep(5)") }
      thread.kill.join

      started_at = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      pool.reap
      elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started_at

      assert_operator elapsed, :<, 1, "reap waited for the abandoned query"
      assert_empty pool.connections
    ensure
      pool&.disconnect!
    end

    def test_query_after_using_the_raw_connection_keeps_the_connection
      pool = new_pool(reaping_frequency: nil)
      pool.with_connection do |connection|
        pid = connection.select_value("SELECT pg_backend_pid()")
        connection.raw_connection.send_query("SELECT pg_sleep(0.1)")

        assert_equal pid, connection.select_value("SELECT pg_backend_pid()")
      end
    ensure
      pool&.disconnect!
    end

    def test_retryable_query_does_not_wait_for_a_query_abandoned_by_a_non_standard_error
      pool = new_pool(max_connections: 5, checkout_timeout: 2, reaping_frequency: nil)
      abandoned_pid = abandon_query(pool)

      started_at = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      new_pid = pool.with_connection do |connection|
        connection.select_all("SELECT pg_backend_pid()", "SQL", [], allow_retry: true).rows.first.first
      end
      elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started_at

      assert_operator elapsed, :<, 1, "a retryable query waited for the abandoned query to finish"
      assert_not_equal abandoned_pid, new_pid
    ensure
      pool&.disconnect!
    end

    def test_preconnect_of_an_abandoned_query_does_not_starve_checkout
      pool = new_pool(max_connections: 5, checkout_timeout: 1, reaping_frequency: nil)
      abandon_query(pool)

      maintenance = Thread.new { pool.preconnect }
      wait_for(message: "preconnect never started") { pool.stat[:busy] == 1 || !maintenance.alive? }

      assert_operator pool.connections.size, :<, pool.size

      conn = nil
      started_at = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      assert_nothing_raised { conn = pool.checkout }
      assert_equal 1, conn.select_value("SELECT 1")
      elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started_at
      assert_operator elapsed, :<, 1, "checkout waited on preconnect of the abandoned query"
    ensure
      pool.checkin(conn) if pool && conn
      if maintenance
        maintenance.join(2)
        if maintenance.alive?
          maintenance.kill
          maintenance.join(1)
        end
      end
      pool&.disconnect!
    end

    private
      def query_running?(pid, query = nil)
        connection = ActiveRecord::Base.lease_connection
        # pg_stat_activity is a snapshot taken once per transaction: clear it
        # to see the current state from inside the test transaction.
        connection.select_value("SELECT pg_stat_clear_snapshot()")
        connection.select_value(<<~SQL) == 1
          SELECT COUNT(*) FROM pg_stat_activity
          WHERE pid = #{pid.to_i}
            AND state = 'active'
            #{"AND query LIKE #{connection.quote("%#{query}%")}" if query}
        SQL
      end

      def new_pool(**options)
        db_config = ActiveRecord::Base.connection_pool.db_config
        config = db_config.configuration_hash.merge(options)
        hash_config = ActiveRecord::DatabaseConfigurations::HashConfig.new(db_config.env_name, db_config.name, config)
        pool_config = ActiveRecord::ConnectionAdapters::PoolConfig.new(ActiveRecord::Base, hash_config, :writing, :default)
        ActiveRecord::ConnectionAdapters::ConnectionPool.new(pool_config)
      end

      # Runs pg_sleep on a connection from +pool+ and interrupts it with a
      # non-StandardError once the server has started executing it.
      def abandon_query(pool, sleep_seconds: 5)
        interrupt = Class.new(Exception)
        backend_pid = Queue.new
        sql = "SELECT pg_sleep(#{sleep_seconds.to_i})"

        thread = Thread.new do
          pool.with_connection do |connection|
            backend_pid << connection.select_value("SELECT pg_backend_pid()")
            connection.execute(sql)
          end
        rescue interrupt
          :interrupted
        end

        pid = backend_pid.pop
        wait_for(message: "the query never started") { query_running?(pid, sql) }

        thread.raise(interrupt)
        assert_equal :interrupted, thread.value
        pid
      end
  end
end
