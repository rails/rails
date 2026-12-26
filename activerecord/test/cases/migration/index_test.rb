# frozen_string_literal: true

require "cases/helper"

module ActiveRecord
  class Migration
    class IndexTest < ActiveRecord::TestCase
      skip_under_ractor_proxy

      attr_reader :connection, :table_name

      def setup
        super
        @connection = ActiveRecord::Base.lease_connection
        @table_name = :testings

        connection.create_table table_name do |t|
          t.column :foo, :string, limit: 100
          t.column :bar, :string, limit: 100

          t.string :first_name
          t.string :last_name, limit: 100
          t.string :key,       limit: 100
          t.boolean :administrator
        end
      end

      teardown do
        connection.drop_table :testings rescue nil
        ActiveRecord::Base.primary_key_prefix_type = nil
      end

      def test_rename_index
        # keep the names short to make Oracle and similar behave
        connection.add_index(table_name, [:foo], name: "old_idx")
        connection.rename_index(table_name, "old_idx", "new_idx")

        assert_not connection.index_name_exists?(table_name, "old_idx")
        assert connection.index_name_exists?(table_name, "new_idx")
      end

      def test_adapter_specific_attributes_are_readable_on_every_adapter
        connection.add_index(table_name, [:foo, :bar], name: "shared_idx")
        index = connection.indexes(table_name).find { |i| i.name == "shared_idx" }

        assert_equal({}, index.lengths) unless current_adapter?(:Mysql2Adapter, :TrilogyAdapter)
        assert_equal({}, index.opclasses)
        assert_nil index.type
        assert_nil index.include
        assert_not index.nulls_not_distinct
      end

      def test_rename_index_with_symbol
        # keep the names short to make Oracle and similar behave
        connection.add_index(table_name, [:foo], name: :old_idx)
        connection.rename_index(table_name, :old_idx, :new_idx)

        assert_not connection.index_name_exists?(table_name, "old_idx")
        assert connection.index_name_exists?(table_name, "new_idx")
      end

      def test_rename_index_preserves_where_clause
        skip unless connection.supports_partial_index?

        # keep the names short to make Oracle and similar behave
        connection.add_index(table_name, [:foo], name: "old_idx", where: "administrator")
        old_where = connection.indexes(table_name).find { |i| i.name == "old_idx" }.where

        connection.rename_index(table_name, "old_idx", "new_idx")

        new_index = connection.indexes(table_name).find { |i| i.name == "new_idx" }
        assert_not_nil new_index
        assert_equal old_where, new_index.where
      end

      def test_rename_index_too_long
        too_long_index_name = good_index_name + "x"
        # keep the names short to make Oracle and similar behave
        connection.add_index(table_name, [:foo], name: "old_idx")
        e = assert_raises(ArgumentError) {
          connection.rename_index(table_name, "old_idx", too_long_index_name)
        }
        assert_match(/too long \(#{too_long_index_name.length} characters\); the limit is #{connection.index_name_length} characters/, e.message)

        assert connection.index_name_exists?(table_name, "old_idx")
      end

      def test_remove_nonexistent_index
        assert_raise(ArgumentError) { connection.remove_index(table_name, "no_such_index") }
      end

      def test_add_index_works_with_long_index_names
        connection.add_index(table_name, "foo", name: good_index_name)

        assert connection.index_name_exists?(table_name, good_index_name)
        connection.remove_index(table_name, name: good_index_name)
      end

      def test_add_index_does_not_accept_too_long_index_names
        too_long_index_name = good_index_name + "x"

        e = assert_raises(ArgumentError) {
          connection.add_index(table_name, "foo", name: too_long_index_name)
        }
        assert_match(/too long \(#{too_long_index_name.length} characters\); the limit is #{connection.index_name_length} characters/, e.message)

        assert_not connection.index_name_exists?(table_name, too_long_index_name)
        connection.add_index(table_name, "foo", name: good_index_name)
      end

      def test_add_index_which_already_exists_does_not_raise_error_with_option
        connection.add_index(table_name, "foo")

        assert_nothing_raised do
          connection.add_index(table_name, "foo", if_not_exists: true)
        end

        assert connection.index_name_exists?(table_name, "index_testings_on_foo")
      end

      def test_add_index_with_if_not_exists_matches_exact_index
        connection.add_index(table_name, [:foo, :bar], unique: false, name: "index_testings_on_foo_bar")

        assert connection.index_name_exists?(table_name, "index_testings_on_foo_bar")

        assert_nothing_raised do
          connection.add_index(table_name, [:foo, :bar], unique: true, if_not_exists: true)
        end

        assert connection.index_name_exists?(table_name, "index_testings_on_foo_and_bar")
      end

      def test_add_index_fallback_to_short_name
        connection.add_index(table_name, [:foo, :bar, :first_name, :last_name, :administrator])
        assert connection.index_name_exists?(table_name, "idx_on_foo_bar_first_name_last_name_administrator_5939248142")
      end

      def test_remove_index_which_does_not_exist_doesnt_raise_with_option
        connection.add_index(table_name, "foo")

        connection.remove_index(table_name, "foo")

        assert_raises ArgumentError do
          connection.remove_index(table_name, "foo")
        end

        assert_nothing_raised do
          connection.remove_index(table_name, "foo", if_exists: true)
        end
      end

      def test_remove_index_with_name_which_does_not_exist_doesnt_raise_with_option
        connection.add_index(table_name, [:foo], name: "foo")

        assert_true connection.index_exists?(table_name, :foo, name: "foo")

        connection.remove_index(table_name, nil, name: "foo", if_exists: true)

        assert_false connection.index_exists?(table_name, :foo, name: "foo")
      end

      def test_remove_index_with_column_array_which_does_not_exist_doesnt_raise_with_option
        connection.add_index(table_name, [:foo], name: "foo")

        assert_true connection.index_exists?(table_name, :foo, name: "foo")

        assert_nothing_raised do
          connection.remove_index(table_name, column: [:foo, :bar], if_exists: true)
        end

        assert_true connection.index_exists?(table_name, :foo, name: "foo")
        assert_false connection.index_exists?(table_name, nil, column: [:foo, :bar], name: "foo")
      end

      def test_internal_index_with_name_matching_database_limit
        good_index_name = "x" * connection.index_name_length
        connection.add_index(table_name, "foo", name: good_index_name, internal: true)

        assert connection.index_name_exists?(table_name, good_index_name)
        connection.remove_index(table_name, name: good_index_name)
      end

      def test_index_symbol_names
        connection.add_index table_name, :foo, name: :symbol_index_name
        assert_true connection.index_exists?(table_name, :foo, name: :symbol_index_name)

        connection.remove_index table_name, name: :symbol_index_name
        assert_false connection.index_exists?(table_name, :foo, name: :symbol_index_name)
      end

      def test_index_exists
        connection.add_index :testings, :foo

        assert_true connection.index_exists?(:testings, :foo)
        assert_false connection.index_exists?(:testings, :bar)
      end

      def test_index_exists_on_multiple_columns
        connection.add_index :testings, [:foo, :bar]

        assert_true connection.index_exists?(:testings, [:foo, :bar])
      end

      def test_index_exists_with_custom_name_checks_columns
        connection.add_index :testings, [:foo, :bar], name: "my_index"
        assert_true connection.index_exists?(:testings, [:foo, :bar], name: "my_index")
        assert_true connection.index_exists?(:testings, [], name: "my_index")
        assert_true connection.index_exists?(:testings, name: "my_index")
        assert_false connection.index_exists?(:testings, [:foo], name: "my_index")
      end

      def test_valid_index_options
        assert_raise ArgumentError do
          connection.add_index :testings, :foo, unqiue: true
        end
      end

      def test_unique_index_exists
        connection.add_index :testings, :foo, unique: true

        assert_true connection.index_exists?(:testings, :foo, unique: true)
      end

      def test_named_index_exists
        connection.add_index :testings, :foo, name: "custom_index_name"

        assert_true connection.index_exists?(:testings, :foo)
        assert_true connection.index_exists?(:testings, :foo, name: "custom_index_name")
        assert_false connection.index_exists?(:testings, :foo, name: "other_index_name")
      end

      def test_remove_named_index
        connection.add_index :testings, :foo, name: "index_testings_on_custom_index_name"

        assert_true connection.index_exists?(:testings, :foo)

        assert_raise(ArgumentError) { connection.remove_index(:testings, "custom_index_name") }

        connection.remove_index :testings, :foo
        assert_false connection.index_exists?(:testings, :foo)
      end

      def test_add_index_attribute_length_limit
        connection.add_index :testings, [:foo, :bar], length: { foo: 10, bar: nil }

        assert_true connection.index_exists?(:testings, [:foo, :bar])
      end

      def test_add_index
        connection.add_index("testings", "last_name")
        assert_true connection.index_exists?("testings", "last_name")
        connection.remove_index("testings", "last_name")
        assert_false connection.index_exists?("testings", "last_name")

        connection.add_index("testings", ["last_name", "first_name"])
        connection.remove_index("testings", column: ["last_name", "first_name"])

        connection.add_index("testings", ["last_name", "first_name"])
        connection.remove_index("testings", name: :index_testings_on_last_name_and_first_name)
        connection.add_index("testings", ["last_name", "first_name"])
        connection.remove_index("testings", "last_name_and_first_name")

        connection.add_index("testings", ["last_name", "first_name"])
        connection.remove_index("testings", ["last_name", "first_name"])

        connection.add_index("testings", ["last_name"], length: 10)
        connection.remove_index("testings", "last_name")

        connection.add_index("testings", ["last_name"], length: { last_name: 10 })
        connection.remove_index("testings", ["last_name"])

        connection.add_index("testings", ["last_name", "first_name"], length: 10)
        connection.remove_index("testings", ["last_name", "first_name"])

        connection.add_index("testings", ["last_name", "first_name"], length: { last_name: 10, first_name: 20 })
        connection.remove_index("testings", ["last_name", "first_name"])

        connection.add_index("testings", "key", unique: true)
        connection.remove_index("testings", "key", unique: true)

        connection.add_index("testings", ["key"], name: "key_idx", unique: true)
        connection.remove_index("testings", name: "key_idx", unique: true)

        connection.add_index("testings", %w(last_name first_name administrator), name: "named_admin")
        connection.remove_index("testings", name: "named_admin")

        connection.add_index("testings", ["last_name"], order: { last_name: :desc })
        connection.remove_index("testings", ["last_name"])
        connection.add_index("testings", ["last_name", "first_name"], order: { last_name: :desc })
        connection.remove_index("testings", ["last_name", "first_name"])
        connection.add_index("testings", ["last_name", "first_name"], order: { last_name: :desc, first_name: :asc })
        connection.remove_index("testings", ["last_name", "first_name"])
        connection.add_index("testings", ["last_name", "first_name"], order: :desc)
        connection.remove_index("testings", ["last_name", "first_name"])
      end

      def test_add_partial_index
        skip("current adapter doesn't support partial indexes") unless supports_partial_index?

        connection.add_index("testings", "last_name", where: "first_name = 'john doe'")
        assert_true connection.index_exists?("testings", "last_name")

        connection.remove_index("testings", "last_name")
        assert_false connection.index_exists?("testings", "last_name")
      end

      def test_add_index_with_included_column
        skip("current adapter doesn't support include indexes") unless supports_index_include?

        connection.add_index("testings", "last_name", include: :foo)
        assert_true connection.index_exists?("testings", "last_name", include: :foo)

        connection.remove_index("testings", "last_name")
        assert_false connection.index_exists?("testings", "last_name")
      end

      def test_add_index_with_multiple_included_columns
        skip("current adapter doesn't support include indexes") unless supports_index_include?

        connection.add_index("testings", "last_name", include: [:foo, :bar])
        assert_true connection.index_exists?("testings", "last_name", include: [:foo, :bar])

        connection.remove_index("testings", "last_name")
        assert_false connection.index_exists?("testings", "last_name")
      end

      def test_add_index_with_included_column_and_where_clause
        skip("current adapter doesn't support include indexes") unless supports_index_include?

        connection.add_index("testings", "last_name", include: :foo, where: "first_name = 'john doe'")
        assert_true connection.index_exists?("testings", "last_name", include: :foo, where: "first_name = 'john doe'")

        connection.remove_index("testings", "last_name")
        assert_false connection.index_exists?("testings", "last_name", include: :foo, where: "first_name = 'john doe'")
      end

      def test_add_index_with_nulls_not_distinct_assert_exists_with_same_values
        skip("current adapter doesn't support nulls not distinct") unless supports_nulls_not_distinct?

        connection.add_index("testings", "last_name", nulls_not_distinct: true)
        assert_true connection.index_exists?("testings", "last_name", nulls_not_distinct: true)
      end

      def test_add_index_with_nulls_not_distinct_assert_exists_with_different_values
        skip("current adapter doesn't support nulls not distinct") unless supports_nulls_not_distinct?

        connection.add_index("testings", "last_name", nulls_not_distinct: false)
        assert_false connection.index_exists?("testings", "last_name", nulls_not_distinct: true)
      end

      def test_add_index_with_expression
        skip("current adapter does not support expression indexes") unless supports_expression_index?
        name = "testings_index_with_expression"

        connection.add_index("testings", "(lower(last_name))", name:)
        assert_true connection.index_exists?("testings", name:)
        connection.remove_index("testings", name:)
        assert_false connection.index_exists?("testings", name:)
      end

      def test_add_index_with_expression_using_array_syntax
        skip("current adapter does not support expression indexes") unless supports_expression_index?
        name = "testings_index_with_expression_using_array_syntax"

        connection.add_index("testings", ["(lower(last_name))"], name:)
        assert_true connection.index_exists?("testings", name:)
        connection.remove_index("testings", name:)
        assert_false connection.index_exists?("testings", name:)

        connection.add_index("testings", ["(lower(last_name))", "first_name"], name:)
        assert_true connection.index_exists?("testings", name:)
        connection.remove_index("testings", name:)
        assert_false connection.index_exists?("testings", name:)

        connection.add_index("testings", [:first_name, "(lower(last_name))"], name:)
        assert_true connection.index_exists?("testings", name:)
        connection.remove_index("testings", name:)
        assert_false connection.index_exists?("testings", name:)

        connection.add_index("testings", ["(lower(last_name))", "(upper(first_name))"], name:)
        assert_true connection.index_exists?("testings", name:)
        connection.remove_index("testings", name:)
        assert_false connection.index_exists?("testings", name:)
      end

      def test_add_index_with_expression_and_column_names_that_need_quoting
        skip("current adapter does not support expression indexes") unless supports_expression_index?
        name = "testings_index_with_expression_and_quoted_columns"
        connection.add_column("testings", "full name", :string, limit: 100)

        connection.add_index("testings", ["(lower(last_name))", "full name", :key], name:)
        assert_true connection.index_exists?("testings", name:)
      end

      def test_add_index_with_column_names_that_need_quoting
        ["full name", "zip-code", "price (usd)"].each do |column_name|
          connection.add_column("testings", column_name, :string, limit: 100)

          connection.add_index("testings", [column_name, "last_name"])
          assert_true connection.index_exists?("testings", [column_name, "last_name"])
          connection.remove_index("testings", [column_name, "last_name"])
          assert_false connection.index_exists?("testings", [column_name, "last_name"])
        end
      end

      def test_create_table_with_index_on_column_name_that_needs_quoting
        connection.create_table("more_testings") do |t|
          t.string "full name", limit: 100
          t.index ["full name"], name: "index_more_testings_on_full_name"
        end

        assert_true connection.index_exists?("more_testings", ["full name"])
      ensure
        connection.drop_table("more_testings", if_exists: true)
      end

      if ActiveRecord::Base.lease_connection.supports_disabling_indexes?
        def test_index_visibility_through_add_index
          connection.add_index(:testings, :foo, enabled: false)

          assert_true connection.index_exists?(:testings, :foo, enabled: false)
        end

        def test_index_disabling_through_disable_index
          connection.add_index(:testings, :foo)
          connection.disable_index(:testings, "index_testings_on_foo")

          assert_true connection.index_exists?(:testings, :foo, enabled: false)
        end

        def test_disable_and_enable_index_with_reserved_word_name
          connection.add_index(:testings, :foo, name: "order")

          connection.disable_index(:testings, "order")
          assert_true connection.index_exists?(:testings, :foo, name: "order", enabled: false)

          connection.enable_index(:testings, "order")
          assert_false connection.index_exists?(:testings, :foo, name: "order", enabled: false)
        end
      end

      private
        def good_index_name
          "x" * connection.index_name_length
        end
    end
  end
end
