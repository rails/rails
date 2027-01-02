# frozen_string_literal: true

require_relative "../helper"
require "active_record"
require "arel/collectors/bind"
require "arel/collectors/composite"

module Arel
  module Visitors
    class SqliteTest < Arel::Test
      setup do
        @visitor = SQLite.new Table.engine.lease_connection
      end

      test "names the columns of a table of values in a subquery" do
        rows = [ [ 1, 2 ], [ 3, 4 ] ].map { |row| row.map { |value| Nodes::BindParam.new(value) } }
        node = Nodes::ValuesTable.new("owners", [ "id", "author_id" ], rows)

        assert_like %{
          (SELECT column1 AS "id", column2 AS "author_id" FROM (VALUES (?, ?), (?, ?))) AS "owners"
        }, compile(node)
      end

      test "defaults limit to -1" do
        stmt = Nodes::SelectStatement.new
        stmt.offset = Nodes::Offset.new(1)
        sql = @visitor.accept(stmt, Collectors::SQLString.new).value
        assert_like "SELECT LIMIT -1 OFFSET 1", sql
      end

      test "does not support locking" do
        node = Nodes::Lock.new(Arel.sql("FOR UPDATE"))
        assert_equal "", @visitor.accept(node, Collectors::SQLString.new).value
      end

      test "ignores lock strength symbols like every other lock" do
        node = Nodes::Lock.new(:no_key_update)
        assert_equal "", @visitor.accept(node, Collectors::SQLString.new).value
      end

      test "Nodes::Or should group long lists of conditions" do
        id = Table.new(name: :users)[:id]
        conditions = Array.new(250) { |i| id.eq(i) }
        groups = conditions.each_slice(100).map { |nodes| "(#{nodes.map { |node| compile(node) }.join(" OR ")})" }

        assert_equal groups.first.delete("()"), compile(Nodes::Or.new(conditions.first(100)))
        assert_equal groups.join(" OR "), compile(Nodes::Or.new(conditions))
      end

      test "Nodes::IsNotDistinctFrom should construct a valid generic SQL statement" do
        test = Table.new(name: :users)[:name].is_not_distinct_from "Aaron Patterson"
        assert_like %{
          "users"."name" IS 'Aaron Patterson'
        }, compile(test)
      end

      test "Nodes::IsNotDistinctFrom should handle column names on both sides" do
        test = Table.new(name: :users)[:first_name].is_not_distinct_from Table.new(name: :users)[:last_name]
        assert_like %{
          "users"."first_name" IS "users"."last_name"
        }, compile(test)
      end

      test "Nodes::IsNotDistinctFrom should handle nil" do
        @table = Table.new(name: :users)
        val = Nodes.build_quoted(nil, @table[:active])
        sql = compile Nodes::IsNotDistinctFrom.new(@table[:name], val)
        assert_like %{ "users"."name" IS NULL }, sql
      end

      test "Nodes::IsDistinctFrom should handle column names on both sides" do
        test = Table.new(name: :users)[:first_name].is_distinct_from Table.new(name: :users)[:last_name]
        assert_like %{
          "users"."first_name" IS NOT "users"."last_name"
        }, compile(test)
      end

      test "Nodes::IsDistinctFrom should handle nil" do
        @table = Table.new(name: :users)
        val = Nodes.build_quoted(nil, @table[:active])
        sql = compile Nodes::IsDistinctFrom.new(@table[:name], val)
        assert_like %{ "users"."name" IS NOT NULL }, sql
      end

      test "Nodes::RowValueIn compares with a list of rows" do
        assert_like %{
          (("users"."shop_id", "users"."id") IN ((?, ?), (?, ?)))
        }, compile(row_value_in([1, 2], [3, 4]))
      end

      test "Nodes::RowValueIn is not preparable and keeps the binds in order" do
        collector = Collectors::Composite.new(Collectors::SQLString.new, Collectors::Bind.new)
        collector.preparable = true
        sql, binds = @visitor.accept(row_value_in([1, 2], [3, nil], [5, 6]), collector).value

        assert_like %{
          (("users"."shop_id", "users"."id") IN ((?, ?), (?, ?)) OR "users"."shop_id" = ? AND "users"."id" IS NULL)
        }, sql
        assert_equal [1, 2, 5, 6, 3], binds.map(&:value_for_database)
        assert_equal false, collector.preparable
      end

      private
        def row_value_in(*rows)
          table = Table.new(name: :users)
          conditions = rows.map do |row|
            Nodes::And.new([:shop_id, :id].zip(row).map { |name, value|
              table[name].eq(ActiveRecord::Relation::QueryAttribute.new(name.to_s, value, ActiveModel::Type::Integer.new))
            })
          end
          Nodes::RowValueIn.new(Nodes::Or.new(conditions))
        end

        def compile(node)
          @visitor.accept(node, Collectors::SQLString.new).value
        end
    end
  end
end
