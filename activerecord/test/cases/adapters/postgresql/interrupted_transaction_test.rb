# frozen_string_literal: true

require "cases/helper"
require "timeout"

module ActiveRecord
  class PostgreSQLInterruptedTransactionTest < ActiveRecord::PostgreSQLTestCase
    include ActiveRecord::TestCase::WaitForTestHelper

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

    private
      def pool
        @pool ||= begin
          db_config = ActiveRecord::Base.connection_pool.db_config
          config = db_config.configuration_hash.merge(max_connections: 1, checkout_timeout: 2, reaping_frequency: nil)
          hash_config = ActiveRecord::DatabaseConfigurations::HashConfig.new(db_config.env_name, db_config.name, config)
          pool_config = ActiveRecord::ConnectionAdapters::PoolConfig.new(ActiveRecord::Base, hash_config, :writing, :default)
          ActiveRecord::ConnectionAdapters::ConnectionPool.new(pool_config)
        end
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
