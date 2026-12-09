# frozen_string_literal: true

require "cases/helper"

module ActiveRecord
  class ShardsKeysTest < ActiveRecord::TestCase
    class UnshardedBase < ActiveRecord::Base
      self.abstract_class = true
    end

    class UnshardedModel < UnshardedBase
    end

    class ShardedBase < ActiveRecord::Base
      self.abstract_class = true
    end

    class ShardedModel < ShardedBase
    end

    def setup
      ActiveRecord::Base.instance_variable_set(:@shard_keys, nil)
      @previous_env, ENV["RAILS_ENV"] = ENV["RAILS_ENV"], "default_env"

      config = {
        "default_env" => {
          "primary" => {
            adapter: "sqlite3",
            database: ":memory:"
          },
          "shard_one" => {
            adapter: "sqlite3",
            database: ":memory:"
          },
          "shard_one_reading" => {
            adapter: "sqlite3",
            database: ":memory:"
          },
          "shard_two" => {
            adapter: "sqlite3",
            database: ":memory:"
          },
          "shard_two_reading" => {
            adapter: "sqlite3",
            database: ":memory:"
          },
        }
      }

      @prev_configs, ActiveRecord::Base.configurations = ActiveRecord::Base.configurations, config

      UnshardedBase.connects_to database: { writing: :primary }

      ShardedBase.connects_to shards: {
        shard_one: { writing: :shard_one, reading: :shard_one_reading },
        shard_two: { writing: :shard_two, reading: :shard_two_reading },
      }
    end

    def teardown
      clean_up_connection_handler
      ActiveRecord::Base.configurations = @prev_configs
      ActiveRecord::Base.establish_connection(:arunit)
      ENV["RAILS_ENV"] = @previous_env
    end

    def test_connects_to_sets_shard_keys
      assert_empty(ActiveRecord::Base.shard_keys)
      assert_equal([:shard_one, :shard_two], ShardedBase.shard_keys)
    end

    def test_connects_to_sets_shard_keys_for_descendents
      assert_equal(ShardedBase.shard_keys, ShardedModel.shard_keys)
    end

    def test_sharded?
      assert_not ActiveRecord::Base.sharded?
      assert_not UnshardedBase.sharded?
      assert_not UnshardedModel.sharded?

      assert_predicate ShardedBase, :sharded?
      assert_predicate ShardedModel, :sharded?
    end

    def test_connected_to_all_shards
      sharded_results = ShardedBase.connected_to_all_shards do
        ShardedBase.connection_pool.db_config.name
      end

      assert_equal(["shard_one", "shard_two"], sharded_results)
    end

    def test_connected_to_all_shards_raises_when_not_sharded
      error = assert_raises ArgumentError do
        UnshardedBase.connected_to_all_shards { }
      end

      assert_equal "`connected_to_all_shards` cannot be called on a model that is not connected to any shards.", error.message
    end

    def test_connected_to_all_shards_can_switch_each_to_reading_role
      # We teardown the shared connection pool and call .connects_to again
      # because .setup_shared_connection_pool overwrites our reading configs
      # with the writing role configs.
      teardown_shared_connection_pool
      ShardedBase.connects_to shards: {
        shard_one: { writing: :shard_one, reading: :shard_one_reading },
        shard_two: { writing: :shard_two, reading: :shard_two_reading },
      }

      results = ShardedBase.connected_to_all_shards(role: :reading) do
        ShardedBase.connection_pool.db_config.name
      end

      assert_equal(["shard_one_reading", "shard_two_reading"], results)
    end

    def test_connected_to_all_shards_without_a_role_keeps_preventing_writes
      results = ActiveRecord::Base.while_preventing_writes do
        ShardedBase.connected_to_all_shards do
          ShardedBase.current_preventing_writes
        end
      end

      assert_equal([true, true], results)
    end

    def test_connected_to_all_shards_respects_preventing_writes
      assert_not ShardedBase.current_preventing_writes

      results = ShardedBase.connected_to_all_shards(role: :writing, prevent_writes: true) do
        ShardedBase.current_preventing_writes
      end

      assert_equal([true, true], results)
    end

    def test_connected_to_all_shards_sets_prevent_writes_if_role_is_reading
      assert_not ShardedBase.current_preventing_writes

      ShardedBase.connected_to_all_shards(role: :reading) do
        assert ShardedBase.current_preventing_writes
      end
    end

    def test_connected_to_all_shards_cannot_be_called_with_the_reading_role_and_prevent_writes_false
      error = assert_raises ArgumentError do
        ShardedBase.connected_to_all_shards(role: :reading, prevent_writes: false) { }
      end

      assert_equal "cannot set `prevent_writes` to false when `role` is `reading`.", error.message
    end
  end
end
