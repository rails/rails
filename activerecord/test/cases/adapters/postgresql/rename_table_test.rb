# frozen_string_literal: true

require "cases/helper"
require "support/pg_schema_helper"

class PostgresqlRenameTableTest < ActiveRecord::PostgreSQLTestCase
  include PGSchemaHelper

  def setup
    @connection = ActiveRecord::Base.lease_connection
  end

  def teardown
    @connection.drop_table "before_rename", if_exists: true
    @connection.drop_table "after_rename", if_exists: true
    @connection.drop_table "other_table", if_exists: true
  end

  test "renaming a table also renames the primary key sequence" do
    @connection.create_table :before_rename, force: true

    @connection.rename_table :before_rename, :after_rename

    pk, seq = @connection.pk_and_sequence_for("after_rename")
    assert_equal "after_rename_#{pk}_seq", seq.identifier
  end

  test "renaming a table also renames the primary key index" do
    @connection.create_table :before_rename, force: true

    assert_renames_index("before_rename_pkey", "after_rename_pkey") do
      @connection.rename_table :before_rename, :after_rename
    end
  end

  test "renaming a table with uuid primary key and uuid_generate_v4() default also renames the primary key index" do
    @connection.create_table :before_rename, force: true, id: :uuid, default: -> { "uuid_generate_v4()" }

    assert_renames_index("before_rename_pkey", "after_rename_pkey") do
      @connection.rename_table :before_rename, :after_rename
    end
  end

  test "renaming a table with uuid primary key and gen_random_uuid() default also renames the primary key index" do
    @connection.create_table :before_rename, force: true, id: :uuid, default: -> { "gen_random_uuid()" }

    assert_renames_index("before_rename_pkey", "after_rename_pkey") do
      @connection.rename_table :before_rename, :after_rename
    end
  end

  test "renaming a table with a primary key that has no default also renames the primary key index" do
    @connection.create_table :before_rename, force: true, id: :string

    assert_renames_index("before_rename_pkey", "after_rename_pkey") do
      @connection.rename_table :before_rename, :after_rename
    end
  end

  test "renaming a table with a composite primary key also renames the primary key index" do
    @connection.create_table :before_rename, force: true, primary_key: [:tenant_id, :id] do |t|
      t.bigint :tenant_id
      t.bigint :id
    end

    assert_renames_index("before_rename_pkey", "after_rename_pkey") do
      @connection.rename_table :before_rename, :after_rename
    end
  end

  test "renaming a table does not rename another table's index that has the old primary key index name" do
    @connection.create_table :other_table, force: true
    @connection.rename_index :other_table, :other_table_pkey, :before_rename_pkey
    @connection.create_table :before_rename, force: true

    @connection.rename_table :before_rename, :after_rename

    assert_true @connection.index_name_exists?(:other_table, "before_rename_pkey")
  end

  test "renaming a table in another schema renames its own primary key index" do
    @connection.create_schema "rename_table_schema"
    @connection.create_table "rename_table_schema.before_rename"
    @connection.create_table :after_rename, force: true
    @connection.rename_index :after_rename, :after_rename_pkey, :before_rename_pkey

    @connection.rename_table "rename_table_schema.before_rename", :after_rename

    assert_true @connection.index_name_exists?("rename_table_schema.after_rename", "after_rename_pkey")
    assert_true @connection.index_name_exists?(:after_rename, "before_rename_pkey")
  ensure
    @connection.drop_schema "rename_table_schema", if_exists: true
  end

  test "renaming a table to the name of a table earlier on the schema search path renames its own primary key index" do
    @connection.create_schema "rename_table_schema"
    @connection.create_table "rename_table_schema.after_rename"
    @connection.rename_index "rename_table_schema.after_rename", :after_rename_pkey, :before_rename_pkey
    @connection.create_table :before_rename, force: true

    with_schema_search_path("rename_table_schema, public") do
      @connection.rename_table :before_rename, :after_rename
    end

    assert_true @connection.index_name_exists?("public.after_rename", "after_rename_pkey")
    assert_true @connection.index_name_exists?("rename_table_schema.after_rename", "before_rename_pkey")
  ensure
    @connection.drop_schema "rename_table_schema", if_exists: true
  end

  test "renaming a table to the name of a table earlier on the schema search path renames its own primary key sequence" do
    @connection.create_schema "rename_table_schema"
    @connection.create_table "rename_table_schema.after_rename"
    @connection.execute "ALTER SEQUENCE rename_table_schema.after_rename_id_seq RENAME TO before_rename_id_seq"
    @connection.create_table :before_rename, force: true

    with_schema_search_path("rename_table_schema, public") do
      @connection.rename_table :before_rename, :after_rename
    end

    assert_equal "after_rename_id_seq", @connection.pk_and_sequence_for("public.after_rename").last.identifier
    assert_equal "before_rename_id_seq", @connection.pk_and_sequence_for("rename_table_schema.after_rename").last.identifier
  ensure
    @connection.drop_schema "rename_table_schema", if_exists: true
  end

  test "renaming a table that does not exist inside a transaction raises PG::UndefinedTable" do
    error = assert_raises(ActiveRecord::StatementInvalid) do
      @connection.transaction(requires_new: true) do
        @connection.create_table :other_table
        @connection.rename_table :before_rename, :after_rename
      end
    end

    assert_kind_of PG::UndefinedTable, error.cause
  end

  test "renaming a table does not rename a custom-named primary key index" do
    @connection.create_table :before_rename, force: true
    @connection.rename_index :before_rename, :before_rename_pkey, :custom_pkey

    @connection.rename_table :before_rename, :after_rename

    assert_true @connection.index_name_exists?(:after_rename, "custom_pkey")
  end

  test "renaming a temporary table also renames the primary key index" do
    @connection.create_table :before_rename, temporary: true

    assert_renames_index("before_rename_pkey", "after_rename_pkey") do
      @connection.rename_table :before_rename, :after_rename
    end
  end

  test "renaming a table between long names that truncate to the same primary key index and sequence names keeps both" do
    old_name, new_name = "#{"x" * 60}_a", "#{"x" * 60}_b"
    @connection.create_table old_name

    @connection.rename_table old_name, new_name

    assert_true @connection.index_name_exists?(new_name, "#{"x" * 58}_pkey")
    assert_equal "#{"x" * 56}_id_seq", @connection.pk_and_sequence_for(new_name).last.identifier
  end

  private
    def assert_renames_index(from, to, &block)
      assert_changes(-> { num_indices_named(from) }, from: 1, to: 0) do
        assert_changes(-> { num_indices_named(to) }, from: 0, to: 1, &block)
      end
    end

    def num_indices_named(name)
      @connection.execute(<<~SQL).values.length
        SELECT 1 FROM "pg_index"
          JOIN "pg_class" ON "pg_index"."indexrelid" = "pg_class"."oid"
          WHERE "pg_class"."relname" = '#{name}'
      SQL
    end
end
