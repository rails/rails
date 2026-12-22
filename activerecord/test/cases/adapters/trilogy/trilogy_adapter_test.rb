# frozen_string_literal: true

require "cases/helper"
require "support/ddl_helper"
require "models/book"
require "models/post"
require "timeout"

class TrilogyAdapterTest < ActiveRecord::TrilogyTestCase
  uses_transaction :test_timeout_in_transaction_doesnt_query_closed_connection,
    :test_timeout_in_fixture_set_insertion_doesnt_query_closed_connection,
    :test_timeout_without_referential_integrity_doesnt_query_closed_connection

  setup do
    @conn = ActiveRecord::Base.lease_connection
  end

  test "connection_error" do
    error = assert_raises ActiveRecord::ConnectionNotEstablished do
      ActiveRecord::ConnectionAdapters::TrilogyAdapter.new(host: "invalid", port: 12345).connect!
    end
    assert_kind_of ActiveRecord::ConnectionAdapters::NullPool, error.connection_pool
  end

  test "timeout in transaction doesnt query closed connection" do
    assert_timeout_and_remove_connection do
      @conn.transaction do
        @conn.execute("SELECT SLEEP(1)")
      end
    end
  end

  test "timeout in fixture set insertion doesnt query closed connection" do
    fixtures = [
      ["traffic_lights", [
        { "location" => "US", "state" => ["NY"], "long_state" => ["a"] },
      ]]
    ] * 2000

    assert_timeout_and_remove_connection do
      @conn.insert_fixtures_set(fixtures)
    end
  end

  test "timeout without referential integrity doesnt query closed connection" do
    assert_timeout_and_remove_connection do
      @conn.disable_referential_integrity do
        @conn.execute("SELECT SLEEP(1)")
      end
    end
  end

  test "#explain for one query" do
    explain = @conn.explain("select * from posts")
    assert_match %r(posts), explain
  end

  test "#adapter_name answers name" do
    assert_equal "Trilogy", @conn.adapter_name
  end

  test "#supports_json answers true without Maria DB" do
    @conn.stub(:mariadb?, false) do
      assert_true @conn.supports_json?
    end
  end

  test "#supports_json answers false with Maria DB" do
    @conn.stub(:mariadb?, true) do
      assert_false @conn.supports_json?
    end
  end

  test "#supports_comments? answers true" do
    assert_true @conn.supports_comments?
  end

  test "#supports_comments_in_create? answers true" do
    assert_true @conn.supports_comments_in_create?
  end

  test "#supports_savepoints? answers true" do
    assert_true @conn.supports_savepoints?
  end

  test "#requires_reloading? answers false" do
    assert_false @conn.requires_reloading?
  end

  test "#native_database_types answers known types" do
    assert_equal ActiveRecord::ConnectionAdapters::TrilogyAdapter::NATIVE_DATABASE_TYPES, @conn.native_database_types
  end

  test "#quote_column_name answers quoted string when not quoted" do
    assert_equal "`test`", @conn.quote_column_name("test")
  end

  test "#quote_column_name answers triple quoted string when quoted" do
    assert_equal "```test```", @conn.quote_column_name("`test`")
  end

  test "#quote_column_name answers quoted string for integer" do
    assert_equal "`1`", @conn.quote_column_name(1)
  end

  test "#quote_string answers string with connection" do
    assert_equal "\\\"test\\\"", @conn.quote_string(%("test"))
  end

  test "#quoted_true answers TRUE" do
    assert_equal "TRUE", @conn.quoted_true
  end

  test "#quoted_false answers FALSE" do
    assert_equal "FALSE", @conn.quoted_false
  end

  test "#active? answers true with connection" do
    assert_predicate @conn, :active?
  end

  test "#active? answers false with connection and exception" do
    @conn.instance_variable_get(:@raw_connection).stub(:ping, -> { raise ::Trilogy::BaseError.new }) do
      assert_false @conn.active?
    end
  end

  test "#reconnect answers new connection with existing connection" do
    old_connection = @conn.instance_variable_get(:@raw_connection)
    @conn.reconnect!
    connection = @conn.instance_variable_get(:@raw_connection)

    assert_instance_of Trilogy, connection
    assert_not_equal old_connection, connection
  end

  test "#reset answers new connection with existing connection" do
    old_connection = @conn.instance_variable_get(:@raw_connection)
    @conn.reset!
    connection = @conn.instance_variable_get(:@raw_connection)

    assert_instance_of Trilogy, connection
    assert_not_equal old_connection, connection
  end

  test "#disconnect makes adapter inactive with connection" do
    @conn.disconnect!
    assert_false @conn.active?
  end

  test "#disconnect answers nil with connection" do
    assert_nil @conn.disconnect!
  end

  test "#discard answers nil with connection" do
    assert_nil @conn.discard!
  end

  test "#discard makes adapter inactive with connection" do
    @conn.discard!
    assert_false @conn.active?
  end

  test "#exec_query fails with invalid query" do
    error = assert_raises ActiveRecord::StatementInvalid, match: /'#{Regexp.escape(@conn.current_database)}\.bogus' doesn't exist/ do
      @conn.exec_query "SELECT * FROM bogus;"
    end
    assert_equal @conn.pool, error.connection_pool
  end

  test "#execute answers results for valid query" do
    result = @conn.execute "SELECT id, author_id, title, body FROM posts;"
    assert_equal %w[id author_id title body], result.fields
  end

  test "#execute fails with invalid query" do
    error = assert_raises ActiveRecord::StatementInvalid, match: /Table '#{Regexp.escape(@conn.current_database)}\.bogus' doesn't exist/ do
      @conn.execute "SELECT * FROM bogus;"
    end
    assert_equal @conn.pool, error.connection_pool
  end

  test "#execute fails with invalid SQL" do
    error = assert_raises(ActiveRecord::StatementInvalid) do
      @conn.execute "SELECT bogus FROM posts;"
    end

    assert_equal @conn.pool, error.connection_pool
  end

  test "#select_all when query cache is enabled fires the same notification payload for uncached and cached queries" do
    @conn.cache do
      notification = assert_notification("sql.active_record", name: "uncached query") do
        @conn.select_all "SELECT * FROM posts", "uncached query"
      end
      payload = notification.payload

      # First, we test keys that are defined by default by the AbstractAdapter
      assert_includes payload, :sql
      assert_equal "SELECT * FROM posts", payload[:sql]

      assert_includes payload, :connection
      assert_equal @conn, payload[:connection]

      assert_includes payload, :binds
      assert_equal [], payload[:binds]

      assert_includes payload, :type_casted_binds
      assert_equal [], payload[:type_casted_binds]

      assert_nil payload[:statement_name]

      assert_not_includes payload, :cached

      notification = assert_notification("sql.active_record", name: "cached query") do
        @conn.select_all "SELECT * FROM posts", "cached query"
      end
      payload = notification.payload

      # First, we test keys that are defined by default by the AbstractAdapter
      assert_includes payload, :sql
      assert_equal "SELECT * FROM posts", payload[:sql]

      assert_includes payload, :connection
      assert_equal @conn, payload[:connection]

      assert_includes payload, :binds
      assert_equal [], payload[:binds]

      assert_includes payload, :type_casted_binds
      assert_equal [], payload[:type_casted_binds].is_a?(Proc) ? payload[:type_casted_binds].call : payload[:type_casted_binds]

      # Rails does not include :statement_name for cached queries 🤷‍♂️
      assert_not_includes payload, :statement_name

      assert_includes payload, :cached
      assert_true payload[:cached]
    end
  end

  test "#execute answers result with valid SQL" do
    result = @conn.execute "SELECT id, author_id, title FROM posts;"

    assert_equal %w[id author_id title], result.fields
  end

  test "#execute emits a query notification" do
    assert_notification("sql.active_record") do
      @conn.execute "SELECT * FROM posts;"
    end
  end

  test "#indexes answers indexes with existing indexes" do
    proof = [{
      table: "posts",
      name: "index_posts_on_author_id",
      unique: false,
      columns: ["author_id"],
      lengths: {},
      orders: {},
      where: nil,
      type: nil,
      using: :btree,
      comment: nil
    }]

    indexes = @conn.indexes("posts").map do |index|
      {
        table: index.table,
        name: index.name,
        unique: index.unique,
        columns: index.columns,
        lengths: index.lengths,
        orders: index.orders,
        where: index.where,
        type: index.type,
        using: index.using,
        comment: index.comment
      }
    end

    assert_equal proof, indexes
  end

  test "#indexes answers empty array with no indexes" do
    assert_equal [], @conn.indexes("users")
  end

  test "#begin_db_transaction raises error" do
    error = Class.new(Exception)
    assert_raises error do
      @conn.stub(:perform_query, -> (*) { raise error }) do
        @conn.begin_db_transaction
      end
    end

    # rollback transaction so it doesn't bleed into other tests
    @conn.rollback_db_transaction
  ensure
    @conn.singleton_class.send(:remove_method, :perform_query)
  end

  test "#commit_db_transaction raises error" do
    error = Class.new(Exception)
    assert_raises error do
      @conn.stub(:perform_query, -> (*) { raise error }) do
        @conn.commit_db_transaction
      end
    end
  ensure
    @conn.singleton_class.send(:remove_method, :perform_query)
  end

  test "#rollback_db_transaction raises error" do
    error = Class.new(Exception)
    assert_raises error do
      @conn.stub(:perform_query, -> (*) { raise error }) do
        @conn.rollback_db_transaction
      end
    end
  ensure
    @conn.singleton_class.send(:remove_method, :perform_query)
  end

  test "#select_value returns a single value" do
    assert_equal 123, @conn.select_value("SELECT 123")
  end

  test "#error_number answers number for exception" do
    exception = Minitest::Mock.new
    exception.expect :error_code, 123

    assert_equal 123, @conn.send(:error_number, exception)
  end

  test "read timeout raises ActiveRecord::AdapterTimeout" do
    db_config = ActiveRecord::Base.configurations.configs_for(env_name: "arunit", name: "primary")

    ActiveRecord::Base.establish_connection(
      db_config.configuration_hash.merge("read_timeout" => 1)
    )
    connection = ActiveRecord::Base.lease_connection

    error = assert_raises(ActiveRecord::AdapterTimeout) do
      connection.execute("SELECT SLEEP(2)")
    end
    assert_kind_of ActiveRecord::QueryAborted, error
    assert_equal Trilogy::TimeoutError, driver_error_class(error)
    assert_equal connection.pool, error.connection_pool
  ensure
    ActiveRecord::Base.establish_connection :arunit
  end

  test "socket has precedence over host" do
    error = assert_raises ActiveRecord::ConnectionNotEstablished do
      ActiveRecord::ConnectionAdapters::TrilogyAdapter.new(host: "invalid", port: 12345, socket: "/var/invalid.sock").connect!
    end
    assert_includes error.message, "/var/invalid.sock"
  end

  test "EPIPE raises ActiveRecord::ConnectionFailed" do
    assert_raises(ActiveRecord::ConnectionFailed) do
      @conn.raw_connection.stub(:query, -> (*) { raise Trilogy::SyscallError::EPIPE }) do
        @conn.execute("SELECT 1")
      end
    end
  end

  test "ETIMEDOUT raises ActiveRecord::ConnectionFailed" do
    assert_raises(ActiveRecord::ConnectionFailed) do
      @conn.raw_connection.stub(:query, -> (*) { raise Trilogy::SyscallError::ETIMEDOUT }) do
        @conn.execute("SELECT 1")
      end
    end
  end

  test "ECONNREFUSED raises ActiveRecord::ConnectionFailed" do
    assert_raises(ActiveRecord::ConnectionFailed) do
      @conn.raw_connection.stub(:query, -> (*) { raise Trilogy::SyscallError::ECONNREFUSED }) do
        @conn.execute("SELECT 1")
      end
    end
  end

  test "ECONNRESET raises ActiveRecord::ConnectionFailed" do
    assert_raises(ActiveRecord::ConnectionFailed) do
      @conn.raw_connection.stub(:query, -> (*) { raise Trilogy::SyscallError::ECONNRESET }) do
        @conn.execute("SELECT 1")
      end
    end
  end

  test "zero read and write timeouts are clamped to the deadline" do
    adapter = trilogy_adapter(read_timeout: 0, write_timeout: 0)

    timeouts = query_timeouts(adapter, ActiveSupport::Deadline.new(60))
    timeouts.each do |timeout|
      assert_operator timeout, :>, 0
      assert_operator timeout, :<=, 60
    end
    assert_equal [0.0, 0.0], [adapter.raw_connection.read_timeout, adapter.raw_connection.write_timeout]
  ensure
    adapter&.disconnect!
  end

  test "zero read and write timeouts are left alone without a deadline" do
    adapter = trilogy_adapter(read_timeout: 0, write_timeout: 0)

    assert_equal [0.0, 0.0], query_timeouts(adapter, ActiveSupport::Deadline::Null)
  ensure
    adapter&.disconnect!
  end

  test "zero connect timeout is clamped to the deadline" do
    connect_timeout = timeouts_passed_to_client(ActiveSupport::Deadline.new(60), connect_timeout: 0)[:connect_timeout]

    assert_operator connect_timeout, :>, 0
    assert_operator connect_timeout, :<=, 60
  end

  test "zero connect timeout is left alone without a deadline" do
    assert_equal 0, timeouts_passed_to_client(ActiveSupport::Deadline::Null, connect_timeout: 0)[:connect_timeout]
  end

  test "the handshake timeouts are clamped to the deadline and the configured ones restored once connected" do
    adapter = trilogy_adapter(read_timeout: 30, write_timeout: nil)
    timeouts = timeouts_passed_to_client(ActiveSupport::Deadline.new(10), adapter: adapter) do
      assert_equal [30.0, 0.0], [adapter.raw_connection.read_timeout, adapter.raw_connection.write_timeout]
    end

    assert_operator timeouts[:read_timeout], :<=, 10
    assert_operator timeouts[:write_timeout], :<=, 10
  end

  test "read timeout caused by the deadline raises ActiveRecord::DeadlineExceededError" do
    adapter = trilogy_adapter(read_timeout: 10)
    adapter.connect!

    error = ActiveSupport.stub(:deadline, ActiveSupport::Deadline.new(0.2)) do
      assert_raises(ActiveRecord::DeadlineExceededError) do
        adapter.execute("SELECT SLEEP(2)")
      end
    end
    assert_kind_of Trilogy::TimeoutError, error.cause
  ensure
    adapter&.disconnect!
  end

  test "active? past the deadline discards the connection" do
    @conn.connect!

    ActiveSupport.stub(:deadline, ActiveSupport::Deadline.new(-1)) do
      assert_not_predicate @conn, :active?
    end
    assert_not_predicate @conn, :connected?
  end

  test "verify! past the deadline inside a transaction raises DeadlineExceededError" do
    adapter = trilogy_adapter

    assert_raises(ActiveRecord::DeadlineExceededError) do
      adapter.transaction do
        adapter.materialize_transactions

        ActiveSupport.stub(:deadline, ActiveSupport::Deadline.new(-1)) do
          assert_raises(ActiveRecord::DeadlineExceededError) { adapter.verify! }
        end
        assert_not_predicate adapter, :connected?
      end
    end
  ensure
    adapter&.disconnect!
  end

  test "disable_referential_integrity past the deadline does not leave foreign key checks disabled" do
    adapter = trilogy_adapter
    adapter.connect!
    deadline = ActiveSupport::Deadline.new(60)

    ActiveSupport.stub(:deadline, deadline) do
      adapter.disable_referential_integrity { deadline.close }
    end
    assert_equal 1, adapter.select_value("SELECT @@FOREIGN_KEY_CHECKS")
  ensure
    adapter&.disconnect!
  end

  test "warnings are collected with timeouts clamped to the deadline" do
    @original_db_warnings_action = :ignore
    adapter = trilogy_adapter(read_timeout: 0, write_timeout: 0)
    adapter.connect!
    raw_connection = adapter.raw_connection
    original_query = raw_connection.method(:query)
    timeouts = nil
    query = ->(sql) do
      timeouts = [raw_connection.read_timeout, raw_connection.write_timeout] if sql == "SHOW WARNINGS"
      original_query.call(sql)
    end

    with_db_warnings_action(->(_warning) { }) do
      ActiveSupport.stub(:deadline, ActiveSupport::Deadline.new(60)) do
        raw_connection.stub(:query, query) do
          adapter.execute('SELECT 1 + "foo"')
        end
      end
    end

    assert_not_nil timeouts
    timeouts.each do |timeout|
      assert_operator timeout, :>, 0
      assert_operator timeout, :<=, 60
    end
  ensure
    adapter&.disconnect!
  end

  test "a query completing as the deadline expires is not reported as failed" do
    @conn.connect!
    deadline = ActiveSupport::Deadline.new(60)
    original_query = @conn.raw_connection.method(:query)
    query = ->(sql) { original_query.call(sql).tap { deadline.close } }

    ActiveSupport.stub(:deadline, deadline) do
      @conn.raw_connection.stub(:query, query) do
        assert_equal 1, @conn.select_value("SELECT 1")
      end
    end
  end

  test "a batch completing as the deadline expires is not reported as failed" do
    adapter = trilogy_adapter(multi_statement: false)
    adapter.connect!
    deadline = ActiveSupport::Deadline.new(60)
    original_query = adapter.raw_connection.method(:query)
    query = ->(sql) { original_query.call(sql).tap { deadline.close if sql.include?("SELECT 2") } }

    ActiveSupport.stub(:deadline, deadline) do
      adapter.raw_connection.stub(:query, query) do
        adapter.execute_batch(["SELECT 1", "SELECT 2"])
      end
    end
    assert_not_predicate adapter, :connected?
  ensure
    adapter&.disconnect!
  end

  test "setting prepared_statements to true raises" do
    assert_raises ArgumentError do
      ActiveRecord::ConnectionAdapters::TrilogyAdapter.new(prepared_statements: true).connect!
    end
  end

  private
    def trilogy_adapter(**config)
      db_config = ActiveRecord::Base.configurations.configs_for(env_name: "arunit", name: "primary")
      ActiveRecord::ConnectionAdapters::TrilogyAdapter.new(db_config.configuration_hash.merge(config))
    end

    def query_timeouts(adapter, deadline)
      raw_connection = adapter.raw_connection
      original_query = raw_connection.method(:query)
      timeouts = nil
      query = ->(sql) do
        timeouts ||= [raw_connection.read_timeout, raw_connection.write_timeout]
        original_query.call(sql)
      end

      ActiveSupport.stub(:deadline, deadline) do
        raw_connection.stub(:query, query) do
          adapter.select_value("SELECT 1")
        end
      end
      timeouts
    end

    def timeouts_passed_to_client(deadline, adapter: nil, **config)
      adapter ||= trilogy_adapter(**config)
      original_new_client = ActiveRecord::ConnectionAdapters::TrilogyAdapter.method(:new_client)
      timeouts = nil
      new_client = ->(client_config) do
        timeouts = client_config.slice(:connect_timeout, :read_timeout, :write_timeout)
        original_new_client.call(client_config)
      end

      ActiveRecord::ConnectionAdapters::TrilogyAdapter.stub(:new_client, new_client) do
        ActiveSupport.stub(:deadline, deadline) do
          adapter.connect!
        end
      end
      yield if block_given?
      timeouts
    ensure
      adapter&.disconnect!
    end

    def assert_timeout_and_remove_connection(&block)
      assert_raises(Timeout::Error) do
        Timeout.timeout(0.1, &block)
      end
    ensure
      ActiveRecord::Base.connection_pool.remove(@conn) if @conn
      @conn = nil
    end
end
