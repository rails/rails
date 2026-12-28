# frozen_string_literal: true

require "cases/helper"
require "support/schema_dumping_helper"
require "active_support/core_ext/object/with"

class UnloggedTablesTest < ActiveRecord::PostgreSQLTestCase
  include SchemaDumpingHelper

  TABLE_NAME = "things"
  LOGGED_FIELD = "relpersistence"
  LOGGED_QUERY = "SELECT #{LOGGED_FIELD} FROM pg_class WHERE relname = '#{TABLE_NAME}'".freeze
  LOGGED = "p"
  UNLOGGED = "u"
  TEMPORARY = "t"

  class Thing < ActiveRecord::Base
    self.table_name = TABLE_NAME
  end

  def setup
    @previous_unlogged_tables = ActiveRecord::ConnectionAdapters::PostgreSQLAdapter.create_unlogged_tables
    @connection = ActiveRecord::Base.lease_connection
    set_create_unlogged_tables(false)
  end

  teardown do
    @connection.drop_table TABLE_NAME, if_exists: true
    set_create_unlogged_tables(@previous_unlogged_tables)
  end

  def test_setting_create_unlogged_tables_to_true_is_deprecated
    message = /create_unlogged_tables` is deprecated and will be removed in Rails 8\.3\. .*`unlogged: true`.*`synchronous_commit: "off"`.*Use it only for the test database/
    assert_deprecated(message, ActiveRecord.deprecator) do
      ActiveRecord::ConnectionAdapters::PostgreSQLAdapter.create_unlogged_tables = true
    end
  end

  def test_setting_create_unlogged_tables_to_nil_is_deprecated
    assert_deprecated(/create_unlogged_tables` is deprecated/, ActiveRecord.deprecator) do
      ActiveRecord::ConnectionAdapters::PostgreSQLAdapter.create_unlogged_tables = nil
    end
  end

  def test_reading_create_unlogged_tables_is_not_deprecated
    assert_not_deprecated(ActiveRecord.deprecator) do
      ActiveRecord::ConnectionAdapters::PostgreSQLAdapter.create_unlogged_tables
    end
  end

  def test_setting_create_unlogged_tables_to_false_is_deprecated
    assert_deprecated(/create_unlogged_tables` is deprecated/, ActiveRecord.deprecator) do
      ActiveRecord::ConnectionAdapters::PostgreSQLAdapter.create_unlogged_tables = false
    end
  end

  def test_with_create_unlogged_tables_true_is_deprecated
    assert_deprecated(/create_unlogged_tables` is deprecated/, ActiveRecord.deprecator) do
      ActiveRecord::ConnectionAdapters::PostgreSQLAdapter.with(create_unlogged_tables: true) { }
    end
  end

  def test_logged_by_default
    @connection.create_table(TABLE_NAME) do |t|
    end
    assert_equal @connection.execute(LOGGED_QUERY).first[LOGGED_FIELD], LOGGED
  end

  def test_unlogged_in_test_environment_when_unlogged_setting_enabled
    set_create_unlogged_tables(true)

    @connection.create_table(TABLE_NAME) do |t|
    end
    assert_equal @connection.execute(LOGGED_QUERY).first[LOGGED_FIELD], UNLOGGED
  end

  def test_not_included_in_schema_dump
    set_create_unlogged_tables(true)

    @connection.create_table(TABLE_NAME) do |t|
    end
    assert_no_match(/unlogged/i, dump_table_schema(TABLE_NAME))
  end

  def test_unlogged_option_creates_unlogged_table
    @connection.create_table(TABLE_NAME, unlogged: true) do |t|
    end
    assert_equal UNLOGGED, @connection.execute(LOGGED_QUERY).first[LOGGED_FIELD]
  end

  def test_unlogged_option_false_does_not_override_unlogged_setting
    with_create_unlogged_tables(true) do
      @connection.create_table(TABLE_NAME, unlogged: false) do |t|
      end
    end
    assert_equal UNLOGGED, @connection.execute(LOGGED_QUERY).first[LOGGED_FIELD]
  end

  def test_temporary_and_unlogged_options_are_rejected_by_postgresql
    error = assert_raises(ActiveRecord::StatementInvalid) do
      @connection.transaction(requires_new: true) do
        @connection.create_table(TABLE_NAME, temporary: true, unlogged: true) do |t|
        end
      end
    end
    assert_kind_of PG::SyntaxError, error.cause
    assert_includes error.sql, "CREATE TEMPORARY UNLOGGED TABLE"
  end

  def test_unlogged_option_with_as
    @connection.create_table(TABLE_NAME, unlogged: true, as: "SELECT 1 AS one")
    assert_equal UNLOGGED, @connection.execute(LOGGED_QUERY).first[LOGGED_FIELD]
  end

  def test_unlogged_option_included_in_schema_dump
    @connection.create_table(TABLE_NAME, unlogged: true) do |t|
    end
    assert_match(/create_table "#{TABLE_NAME}", unlogged: true, force: :cascade/, dump_table_schema(TABLE_NAME))
  end

  def test_logged_table_not_dumped_as_unlogged
    @connection.create_table(TABLE_NAME) do |t|
    end
    assert_no_match(/unlogged/i, dump_table_schema(TABLE_NAME))
  end

  def test_unlogged_table_round_trips_through_schema_dump
    @connection.create_table(TABLE_NAME, unlogged: true) do |t|
      t.string :name
    end
    schema = dump_table_schema(TABLE_NAME)
    @connection.drop_table TABLE_NAME

    ActiveRecord::Migration.suppress_messages { eval(schema) }

    assert_equal UNLOGGED, @connection.execute(LOGGED_QUERY).first[LOGGED_FIELD]
  end

  def test_logged_table_not_dumped_as_logged_when_unlogged_setting_enabled
    @connection.create_table(TABLE_NAME) do |t|
    end
    with_create_unlogged_tables(true) do
      assert_no_match(/unlogged/i, dump_table_schema(TABLE_NAME))
    end
  end

  def test_not_changed_in_change_table
    @connection.create_table(TABLE_NAME) do |t|
    end

    set_create_unlogged_tables(true)

    @connection.change_table(TABLE_NAME) do |t|
      t.column :name, :string
    end
    assert_equal @connection.execute(LOGGED_QUERY).first[LOGGED_FIELD], LOGGED
  end

  def test_gracefully_handles_temporary_tables
    set_create_unlogged_tables(true)

    @connection.create_table(TABLE_NAME, temporary: true) do |t|
    end

    # Temporary tables are already unlogged, though this query results in a
    # different result ("t" vs. "u"). This test is really just checking that we
    # didn't try to run `CREATE TEMPORARY UNLOGGED TABLE`, which would result in
    # a PostgreSQL error.
    assert_equal @connection.execute(LOGGED_QUERY).first[LOGGED_FIELD], TEMPORARY
  end

  private
    def set_create_unlogged_tables(value)
      ActiveRecord.deprecator.silence do
        ActiveRecord::ConnectionAdapters::PostgreSQLAdapter.create_unlogged_tables = value
      end
    end

    def with_create_unlogged_tables(value, &block)
      ActiveRecord.deprecator.silence do
        ActiveRecord::ConnectionAdapters::PostgreSQLAdapter.with(create_unlogged_tables: value, &block)
      end
    end
end
