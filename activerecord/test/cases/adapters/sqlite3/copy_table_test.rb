# frozen_string_literal: true

require "cases/helper"

class CopyTableTest < ActiveRecord::SQLite3TestCase
  skip_under_ractor_proxy

  fixtures :customers

  def setup
    @connection = ActiveRecord::Base.lease_connection
  end

  def test_copy_table(from = "customers", to = "customers2", options = {})
    assert_nothing_raised { copy_table(from, to, options) }
    assert_equal row_count(from), row_count(to)

    if block_given?
      yield from, to, options
    else
      assert_equal column_names(from), column_names(to)
    end

    @connection.drop_table(to) rescue nil
  end

  def test_copy_table_with_column_with_default
    test_copy_table("comments", "comments_with_default") do
      @connection.add_column("comments_with_default", "options", "json", default: {})
      test_copy_table("comments_with_default", "comments_with_default2") do
        column = @connection.columns("comments_with_default2").find { |col| col.name == "options" }
        assert_equal "{}", column.default
      end
    end
  end

  def test_copy_table_allows_to_pass_options_to_create_table
    @connection.create_table("blocker_table")
    test_copy_table("customers", "blocker_table", force: true)
  end

  def test_copy_table_with_index
    test_copy_table("comments", "comments_with_index") do
      @connection.add_index("comments_with_index", ["post_id", "type"])
      test_copy_table("comments_with_index", "comments_with_index2") do
        assert_nil table_indexes_without_name("comments_with_index")
        assert_nil table_indexes_without_name("comments_with_index2")
      end
    end
  end

  def test_copy_table_without_primary_key
    test_copy_table("developers_projects", "programmers_projects") do
      assert_nil @connection.primary_key("programmers_projects")
    end
  end

  def test_copy_table_with_id_col_that_is_not_primary_key
    test_copy_table("goofy_string_id", "goofy_string_id2") do
      original_id = @connection.columns("goofy_string_id").detect { |col| col.name == "id" }
      copied_id = @connection.columns("goofy_string_id2").detect { |col| col.name == "id" }
      assert_equal original_id.type, copied_id.type
      assert_equal original_id.sql_type, copied_id.sql_type
      assert_nil original_id.limit
      assert_nil copied_id.limit
    end
  end

  def test_copy_table_with_unconventional_primary_key
    test_copy_table("owners", "owners_unconventional") do
      original_pk = @connection.primary_key("owners")
      copied_pk = @connection.primary_key("owners_unconventional")
      assert_equal original_pk, copied_pk
    end
  end

  def test_copy_table_with_binary_column
    test_copy_table "binaries", "binaries2"
  end

  def test_copy_table_with_virtual_column
    @connection.create_table :virtual_columns, force: true do |t|
      t.string  :name
      t.virtual :upper_name, type: :string, as: "UPPER(name)", stored: true
    end

    test_copy_table("virtual_columns", "virtual_columns2") do
      column = @connection.columns("virtual_columns2").find { |col| col.name == "upper_name" }
      assert_predicate column, :virtual_stored?
      assert_equal :string, column.type
      assert_equal "UPPER(name)", column.default_function
    end
  end

  def test_alter_table_keeps_generated_columns_written_in_any_sqlite_syntax
    {
      "total INTEGER GENERATED ALWAYS AS (qty * 2) STORED" => true,
      "total INTEGER GENERATED ALWAYS AS (qty * 2) VIRTUAL" => false,
      '"total" INTEGER AS (coalesce(qty, 0) * 2) STORED' => true,
      '"total" INTEGER GENERATED ALWAYS AS (qty * 2)' => false,
      "[total] INTEGER AS (qty * 2)" => false,
    }.each do |definition, stored|
      @connection.drop_table :generated_items, if_exists: true
      @connection.execute("CREATE TABLE generated_items (id INTEGER PRIMARY KEY, qty INTEGER NOT NULL, note TEXT, #{definition})")
      @connection.execute("INSERT INTO generated_items (qty, note) VALUES (5, 'a, b')")

      @connection.change_column_null(:generated_items, :note, false)

      column = @connection.columns(:generated_items).find { |col| col.name == "total" }
      assert_predicate column, stored ? :virtual_stored? : :virtual?, definition
      assert_equal [10], @connection.select_values("SELECT total FROM generated_items"), definition
      assert_equal ["a, b"], @connection.select_values("SELECT note FROM generated_items"), definition
    end
  ensure
    @connection.drop_table :generated_items, if_exists: true
  end

private
  def copy_table(from, to, options = {})
    @connection.send(:copy_table, from, to, { temporary: true }.merge(options))
  end

  def column_names(table)
    @connection.send(:table_structure, table).map { |column| column["name"] }
  end

  def table_indexes_without_name(table)
    @connection.indexes(table).delete(:name)
  end

  def row_count(table)
    @connection.select_one("SELECT COUNT(*) AS count FROM #{table}")["count"]
  end
end
