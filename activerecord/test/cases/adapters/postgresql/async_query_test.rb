# frozen_string_literal: true

require "cases/helper"

module ActiveRecord
  class PostgreSQLAsyncQueryTest < ActiveRecord::PostgreSQLTestCase
    include ActiveRecord::TestCase::WaitForTestHelper

    self.use_transactional_tests = false

    def setup
      @connection = ActiveRecord::Base.lease_connection
      skip unless @connection.async_enabled?

      @connection.create_enum("async_mood", ["sad", "happy"])
      @connection.create_table("async_moods") { |t| t.column :mood, :async_mood }
      @connection.execute("INSERT INTO async_moods (mood) VALUES ('happy')")
    end

    def teardown
      @connection.drop_table("async_moods", if_exists: true)
      @connection.drop_enum("async_mood", if_exists: true)
    end

    def test_async_result_with_an_unknown_type_is_cast_before_its_connection_is_released
      pool = new_pool(max_connections: 2, reaping_frequency: nil)

      # The executor runs the query on the pool's second connection, whose
      # type map doesn't know async_mood yet.
      future_result = pool.lease_connection.select_all("SELECT mood FROM async_moods", async: true)
      wait_for(message: "the async query didn't finish") { !future_result.pending? }

      # Another thread checks out that connection and runs a long query on it.
      checked_out = Queue.new
      other = Thread.new do
        pool.with_connection do |connection|
          checked_out << connection
          connection.select_value("SELECT 1 FROM pg_sleep(0.5)")
        end
      end
      busy_connection = checked_out.pop
      wait_for(message: "the other thread's query didn't start") { busy_connection.query_in_progress? }

      assert_equal [["happy"]], future_result.result.rows
      assert_nothing_raised { other.value }
    ensure
      other&.join
      pool&.disconnect!
    end

    private
      def new_pool(**options)
        db_config = ActiveRecord::Base.connection_pool.db_config
        config = db_config.configuration_hash.merge(options)
        hash_config = ActiveRecord::DatabaseConfigurations::HashConfig.new(db_config.env_name, db_config.name, config)
        pool_config = ActiveRecord::ConnectionAdapters::PoolConfig.new(ActiveRecord::Base, hash_config, :writing, :default)
        ActiveRecord::ConnectionAdapters::ConnectionPool.new(pool_config)
      end
  end
end
