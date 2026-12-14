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
  end
end
