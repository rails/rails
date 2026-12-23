# frozen_string_literal: true

require "cases/helper"

class SQLite3TransactionTest < ActiveRecord::SQLite3TestCase
  test "shared_cached? is true when cache-mode is enabled" do
    with_connection(flags: shared_cache_flags) do |conn|
      assert_predicate(conn, :shared_cache?)
    end
  end

  test "shared_cached? is false when cache-mode is disabled" do
    flags = ::SQLite3::Constants::Open::READWRITE | SQLite3::Constants::Open::CREATE

    with_connection(flags: flags) do |conn|
      assert_not_predicate(conn, :shared_cache?)
    end
  end

  test "raises when trying to open a transaction in an isolation level other than `read_uncommitted`" do
    with_connection do |conn|
      assert_raises(ActiveRecord::TransactionIsolationError) do
        conn.transaction(requires_new: true, isolation: :something) do
          conn.transaction_manager.materialize_transactions
        end
      end
    end
  end

  test "raises when trying to open a read_uncommitted transaction but shared-cache mode is turned off" do
    with_connection do |conn|
      error = assert_raises(StandardError) do
        conn.transaction(requires_new: true, isolation: :read_uncommitted) do
          conn.transaction_manager.materialize_transactions
        end
      end

      assert_match("You need to enable the shared-cache mode", error.message)
    end
  end

  test "opens a `read_uncommitted` transaction" do
    with_connection(flags: shared_cache_flags) do |conn1|
      conn1.create_table(:zines) { |t| t.column(:title, :string) } if in_memory_db?
      conn1.transaction do
        conn1.transaction_manager.materialize_transactions
        conn1.execute("INSERT INTO zines (title) VALUES ('foo')")

        with_connection(flags: shared_cache_flags) do |conn2|
          conn2.transaction(joinable: false, isolation: :read_uncommitted) do
            assert_not_empty(conn2.execute("SELECT * FROM zines WHERE title = 'foo'"))
          end
        end

        raise ActiveRecord::Rollback
      end
    end
  end

  test "an isolation hint directly inside a non-joinable transaction begins it with that isolation" do
    with_connection(flags: shared_cache_flags) do |conn|
      conn.transaction(joinable: false) do
        conn.transaction(isolation: :read_uncommitted) do
          conn.execute("SELECT 1")
          assert read_uncommitted?(conn)
        end
      end
    end
  end

  test "reset the read_uncommitted PRAGMA when a transaction is rolled back" do
    with_connection(flags: shared_cache_flags) do |conn|
      conn.connect!
      conn.transaction(joinable: false, isolation: :read_uncommitted) do
        assert_not(read_uncommitted?(conn))
        conn.transaction_manager.materialize_transactions
        assert(read_uncommitted?(conn))

        raise ActiveRecord::Rollback
      end

      assert_not(read_uncommitted?(conn))
    end
  end

  test "a read_uncommitted transaction rolled back past the deadline preserves the original error" do
    with_connection(flags: shared_cache_flags) do |conn|
      conn.connect!
      deadline = ActiveSupport::Deadline.new(60)

      ActiveSupport.stub(:deadline, deadline) do
        error = assert_raises(RuntimeError) do
          conn.transaction(joinable: false, isolation: :read_uncommitted) do
            conn.transaction_manager.materialize_transactions
            deadline.close
            raise "original error"
          end
        end
        assert_equal "original error", error.message
      end

      assert_not_predicate conn, :transaction_open?
    end
  end

  test "a read_uncommitted transaction committed as the deadline expires is not rolled back" do
    with_connection(flags: shared_cache_flags) do |conn|
      conn.connect!
      deadline = ActiveSupport::Deadline.new(60)
      conn.define_singleton_method(:commit_db_transaction) do
        super()
        deadline.close
      end

      transaction = nil
      ActiveSupport.with_deadline(deadline) do
        assert_raises(ActiveRecord::DeadlineExceededError) do
          conn.transaction(joinable: false, isolation: :read_uncommitted) do
            conn.transaction_manager.materialize_transactions
            transaction = conn.current_transaction
          end
        end
      end

      assert_predicate transaction.state, :committed?
      assert_not_predicate conn, :connected?
    end
  end

  test "reset the read_uncommitted PRAGMA when a transaction is committed" do
    with_connection(flags: shared_cache_flags) do |conn|
      conn.connect!
      conn.transaction(joinable: false, isolation: :read_uncommitted) do
        assert_not(read_uncommitted?(conn))
        conn.transaction_manager.materialize_transactions
        assert(read_uncommitted?(conn))
      end

      assert_not(read_uncommitted?(conn))
    end
  end

  test "set the read_uncommitted PRAGMA to its previous value" do
    with_connection(flags: shared_cache_flags) do |conn|
      conn.connect!
      conn.transaction(joinable: false, isolation: :read_uncommitted) do
        conn.instance_variable_get(:@raw_connection).read_uncommitted = true
        assert(read_uncommitted?(conn))
        conn.transaction_manager.materialize_transactions
        assert(read_uncommitted?(conn))
      end

      assert(read_uncommitted?(conn))
    end
  end

  test "the statements of transactions are only kept with prepared statements" do
    { true => 2, false => 0 }.each do |prepared_statements, count|
      with_connection(prepared_statements: prepared_statements) do |conn|
        2.times { conn.transaction { conn.materialize_transactions } }

        assert_equal count, conn.instance_variable_get(:@statements).length
      end
    end
  end

  private
    def read_uncommitted?(conn)
      conn.instance_variable_get(:@raw_connection).get_first_value("PRAGMA read_uncommitted") != 0
    end

    def shared_cache_flags
      ::SQLite3::Constants::Open::READWRITE | SQLite3::Constants::Open::CREATE | ::SQLite3::Constants::Open::SHAREDCACHE
    end

    def with_connection(options = {})
      options = options.dup
      if in_memory_db?
        options[:database] ||= "file::memory:"
        options[:flags] = options[:flags].to_i | ::SQLite3::Constants::Open::URI | ::SQLite3::Constants::Open::READWRITE
      else
        db_config = ActiveRecord::Base.configurations.configs_for(env_name: "arunit", name: "primary")
        options[:database] ||= db_config.database
      end
      conn = ActiveRecord::ConnectionAdapters::SQLite3Adapter.new(options)

      yield(conn)
    ensure
      conn.disconnect! if conn
    end
end

class SQLite3AutoRollbackTest < ActiveRecord::SQLite3TestCase
  self.use_transactional_tests = false

  class MemoryRecord < ActiveRecord::Base
    self.abstract_class = true
  end

  class FullItem < MemoryRecord
    self.table_name = "full_items"
    attr_accessor :rolled_back
    after_rollback { self.rolled_back = true }
  end

  setup do
    MemoryRecord.establish_connection(adapter: "sqlite3", database: ":memory:")
    @conn = FullItem.lease_connection
    main_ractor_connection(@conn).create_table(:full_items) { |t| t.text :body }
    @conn.execute("PRAGMA max_page_count = #{@conn.select_value("PRAGMA page_count") + 2}")
  end

  teardown do
    MemoryRecord.remove_connection
  end

  test "a transaction SQLite rolled back on its own raises the original error and rolls back records" do
    record = nil
    error = nil
    assert_no_queries_match(/ROLLBACK/) do
      error = assert_raises(ActiveRecord::StatementInvalid) do
        FullItem.transaction do
          record = FullItem.create!(body: "x")
          50.times { FullItem.create!(body: "y" * 20_000) }
        end
      end
    end

    assert_equal ::SQLite3::FullException, driver_error_class(error)
    assert_false @conn.transaction_open?
    assert_not_predicate record, :persisted?
    assert record.rolled_back
    assert_equal 0, FullItem.count
  end

  test "a nested transaction SQLite rolled back on its own raises the original error and rolls back records" do
    outer = inner = nil
    error = nil
    assert_no_queries_match(/ROLLBACK/) do
      error = assert_raises(ActiveRecord::StatementInvalid) do
        FullItem.transaction do
          outer = FullItem.create!(body: "x")
          FullItem.transaction(requires_new: true) do
            inner = FullItem.create!(body: "x")
            50.times { FullItem.create!(body: "y" * 20_000) }
          end
        end
      end
    end

    assert_equal ::SQLite3::FullException, driver_error_class(error)
    assert_false @conn.transaction_open?
    assert_not_predicate outer, :persisted?
    assert_not_predicate inner, :persisted?
    assert outer.rolled_back
    assert inner.rolled_back
    assert_equal 0, FullItem.count
  end
end
