# frozen_string_literal: true

require "cases/helper"
require "support/schema_dumping_helper"
require "active_support/core_ext/object/with"

class PostgresqlSchemaDumperHooksTest < ActiveRecord::PostgreSQLTestCase
  include SchemaDumpingHelper

  self.use_transactional_tests = false

  def setup
    @connection = ActiveRecord::Base.lease_connection
    @connection.create_schema("hooks_schema")
    @connection.create_table("hooks_schema.widgets")
  end

  def teardown
    @connection.drop_schema("hooks_schema", if_exists: true)
  end

  def test_hooks_run_once_when_dumping_multiple_schemas
    before = ->(_connection, stream) { stream.puts "  # before tables" }
    after = ->(_connection, stream) { stream.puts "  # after tables" }

    output = ActiveRecord.with(dump_schemas: :all) do
      ActiveRecord::SchemaDumper.with(before_tables_hooks: [before], after_tables_hooks: [after]) do
        dump_all_table_schema
      end
    end

    assert_includes output, 'create_schema "hooks_schema"'
    assert_includes output, 'create_table "hooks_schema.widgets"'
    assert_equal 1, output.scan("# before tables").size
    assert_equal 1, output.scan("# after tables").size
    assert_operator output.index("# before tables"), :<, output.index("create_table")
    assert_operator output.index("# after tables"), :>, output.rindex("create_table")
  end
end
