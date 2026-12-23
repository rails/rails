# frozen_string_literal: true

require "cases/helper"

class SQLite3StatementPoolTest < ActiveRecord::SQLite3TestCase
  Statement = Struct.new(:closed) do
    alias closed? closed

    def close
      self.closed = true
    end
  end

  def test_in_lists_only_get_a_share_of_the_pool
    pool = ActiveRecord::ConnectionAdapters::SQLite3Adapter::StatementPool.new(8)
    pool["SELECT 1"] = Statement.new
    in_lists = (2..4).to_h { |length| ["SELECT 1 WHERE 1 IN (#{(["?"] * length).join(", ")})", Statement.new] }
    in_lists.each { |sql, statement| pool[sql] = statement }

    assert_equal ["SELECT 1", *in_lists.keys.last(2)], pool.map(&:first)
    assert_equal [true, nil, nil], in_lists.values.map(&:closed)
  end

  def test_a_new_in_list_is_never_the_one_dropped
    pool = ActiveRecord::ConnectionAdapters::SQLite3Adapter::StatementPool.new(1)
    in_list = "SELECT 1 WHERE 1 IN (?, ?)"

    [in_list, "SELECT 1", in_list].each { |sql| pool[sql] = Statement.new }

    assert_equal [in_list], pool.map(&:first)
    assert_not_predicate pool[in_list], :closed?
  end

  if Process.respond_to?(:fork)
    def test_cache_is_per_pid
      cache = ActiveRecord::ConnectionAdapters::SQLite3Adapter::StatementPool.new(10)
      cache["foo"] = "bar"
      assert_equal "bar", cache["foo"]

      pid = fork {
        lookup = cache["foo"]
        exit!(!lookup)
      }

      Process.waitpid pid
      assert_predicate $?, :success?, "process should exit successfully"
    end
  end
end
