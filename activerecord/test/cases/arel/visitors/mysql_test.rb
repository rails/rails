# frozen_string_literal: true

require_relative "../helper"
require "active_record"
require "arel/collectors/bind"
require "arel/collectors/composite"

module Arel
  module Visitors
    class MysqlTest < Arel::Test
      setup do
        @visitor = MySQL.new Table.engine.lease_connection
      end

      ###
      # :'(
      # To retrieve all rows from a certain offset up to the end of the result set,
      # you can use some large number for the second parameter.
      # https://dev.mysql.com/doc/refman/en/select.html
      test "defaults limit to 18446744073709551615" do
        stmt = Nodes::SelectStatement.new
        stmt.offset = Nodes::Offset.new(1)
        sql = compile(stmt)
        assert_like "SELECT FROM DUAL LIMIT 18446744073709551615 OFFSET 1", sql
      end

      test "nests an IN subquery with a limit in a derived table" do
        table = Table.new(name: :users)
        limited = table.project(table[:id]).take(1)

        assert_like <<~SQL, compile(table[:id].in(limited))
          "users"."id" IN (SELECT * FROM (SELECT "users"."id" FROM "users" LIMIT 1) AS limited_records)
        SQL
        assert_like <<~SQL, compile(table[:id].not_in(limited))
          "users"."id" NOT IN (SELECT * FROM (SELECT "users"."id" FROM "users" LIMIT 1) AS limited_records)
        SQL
      end

      test "selects every column of a composite key in the subselect of a DELETE" do
        table = Table.new(name: :users)
        manager = Arel::DeleteManager.new(table)
        manager.key = [table[:shop_id], table[:id]]
        manager.take(1)
        manager.offset(1)

        assert_like <<~SQL, compile(manager.ast)
          DELETE FROM "users" WHERE ("users"."shop_id", "users"."id") IN (SELECT "shop_id", "id" FROM (SELECT "users"."shop_id", "users"."id" FROM "users" LIMIT 1 OFFSET 1) AS __active_record_temp)
        SQL
      end

      test "does not nest an IN subquery without a limit" do
        table = Table.new(name: :users)

        assert_like <<~SQL, compile(table[:id].in(table.project(table[:id])))
          "users"."id" IN (SELECT "users"."id" FROM "users")
        SQL
      end

      test "should escape LIMIT" do
        sc = Arel::Nodes::UpdateStatement.new
        sc.relation = Table.new(name: :users)
        sc.limit = Nodes::Limit.new(Nodes.build_quoted("omg"))
        assert_equal "UPDATE \"users\" LIMIT 'omg'", compile(sc)
      end

      test "uses DUAL for empty from" do
        stmt = Nodes::SelectStatement.new
        sql = compile(stmt)
        assert_like "SELECT FROM DUAL", sql
      end

      test "shares one frozen, retryable DUAL literal" do
        stmt = Nodes::SelectStatement.new
        compile(stmt)
        dual = stmt.cores.last.froms

        assert_same MySQL::DUAL, dual
        assert_predicate dual, :frozen?
        assert_predicate dual, :retryable
      end

      test "locking defaults to FOR UPDATE when locking" do
        node = Nodes::Lock.new(Arel.sql("FOR UPDATE"))
        assert_like "FOR UPDATE", compile(node)
      end

      test "locking allows a custom string to be used as a lock" do
        node = Nodes::Lock.new(Arel.sql("LOCK IN SHARE MODE"))
        assert_like "LOCK IN SHARE MODE", compile(node)
      end

      test "locking resolves lock strength symbols" do
        assert_like "FOR UPDATE", compile(Nodes::Lock.new(:update))
        assert_like "LOCK IN SHARE MODE", compile(Nodes::Lock.new(:share))
      end

      test "locking raises for a lock strength the database does not support" do
        error = assert_raises(ArgumentError) { compile(Nodes::Lock.new(:no_key_update)) }
        assert_match(/Unknown lock strength :no_key_update/, error.message)
        assert_match(/:share/, error.message)
      end

      test "concat concats columns" do
        table = Table.new(name: :users)
        query = table[:name].concat(table[:name])
        assert_like %{
          CONCAT("users"."name", "users"."name")
        }, compile(query)
      end

      test "concat concats a string" do
        table = Table.new(name: :users)
        query = table[:name].concat(Nodes.build_quoted("abc"))
        assert_like %{
          CONCAT("users"."name", 'abc')
        }, compile(query)
      end

      test "Nodes::IsNotDistinctFrom should construct a valid generic SQL statement" do
        node = Table.new(name: :users)[:name].is_not_distinct_from "Aaron Patterson"
        assert_like %{
          "users"."name" <=> 'Aaron Patterson'
        }, compile(node)
      end

      test "Nodes::IsNotDistinctFrom should handle column names on both sides" do
        node = Table.new(name: :users)[:first_name].is_not_distinct_from Table.new(name: :users)[:last_name]
        assert_like %{
          "users"."first_name" <=> "users"."last_name"
        }, compile(node)
      end

      test "Nodes::IsNotDistinctFrom should handle nil" do
        table = Table.new(name: :users)
        value = Nodes.build_quoted(nil, table[:active])
        sql = compile Nodes::IsNotDistinctFrom.new(table[:name], value)
        assert_like %{ "users"."name" <=> NULL }, sql
      end

      test "Nodes::IsDistinctFrom should handle column names on both sides" do
        node = Table.new(name: :users)[:first_name].is_distinct_from Table.new(name: :users)[:last_name]
        assert_like %{
          NOT "users"."first_name" <=> "users"."last_name"
        }, compile(node)
      end

      test "Nodes::IsDistinctFrom should handle nil" do
        table = Table.new(name: :users)
        value = Nodes.build_quoted(nil, table[:active])
        sql = compile Nodes::IsDistinctFrom.new(table[:name], value)
        assert_like %{ NOT "users"."name" <=> NULL }, sql
      end

      test "Nodes::Regexp should know how to visit" do
        table = Table.new(name: :users)
        node = table[:name].matches_regexp("foo.*")
        assert_kind_of Nodes::Regexp, node
        assert_like %{
          "users"."name" REGEXP 'foo.*'
        }, compile(node)
      end

      test "Nodes::Regexp can handle subqueries" do
        table = Table.new(name: :users)
        attr = table[:id]
        subquery = table.project(:id).where(table[:name].matches_regexp("foo.*"))
        node = attr.in subquery
        assert_like %{
          "users"."id" IN (SELECT id FROM "users" WHERE "users"."name" REGEXP 'foo.*')
        }, compile(node)
      end

      test "Nodes::NotRegexp should know how to visit" do
        table = Table.new(name: :users)
        node = table[:name].does_not_match_regexp("foo.*")
        assert_kind_of Nodes::NotRegexp, node
        assert_like %{
          "users"."name" NOT REGEXP 'foo.*'
        }, compile(node)
      end

      test "Nodes::NotRegexp can handle subqueries" do
        table = Table.new(name: :users)
        attr = table[:id]
        subquery = table.project(:id).where(table[:name].does_not_match_regexp("foo.*"))
        node = attr.in subquery
        assert_like %{
          "users"."id" IN (SELECT id FROM "users" WHERE "users"."name" NOT REGEXP 'foo.*')
        }, compile(node)
      end

      test "Nodes::Ordering should handle nulls first" do
        node = Table.new(name: :users)[:first_name].asc.nulls_first
        assert_like %{
          "users"."first_name" IS NOT NULL, "users"."first_name" ASC
        }, compile(node)
      end

      test "Nodes::Ordering should handle nulls last" do
        node = Table.new(name: :users)[:first_name].asc.nulls_last
        assert_like %{
          "users"."first_name" IS NULL, "users"."first_name" ASC
        }, compile(node)
      end

      test "Nodes::Ordering should handle nulls first reversed" do
        node = Table.new(name: :users)[:first_name].asc.nulls_first.reverse
        assert_like %{
          "users"."first_name" IS NULL, "users"."first_name" DESC
        }, compile(node)
      end

      test "Nodes::Ordering should handle nulls last reversed" do
        node = Table.new(name: :users)[:first_name].asc.nulls_last.reverse
        assert_like %{
          "users"."first_name" IS NOT NULL, "users"."first_name" DESC
        }, compile(node)
      end

      test "Nodes::Cte ignores MATERIALIZED modifiers" do
        cte = Nodes::Cte.new("foo", Table.new(name: :bar).project(Arel.star), materialized: true)

        assert_like %{
          "foo" AS (SELECT * FROM "bar")
        }, compile(cte)
      end

      test "Nodes::Cte ignores NOT MATERIALIZED modifiers" do
        cte = Nodes::Cte.new("foo", Table.new(name: :bar).project(Arel.star), materialized: false)

        assert_like %{
          "foo" AS (SELECT * FROM "bar")
        }, compile(cte)
      end

      test "Nodes::RowValueIn compares with a list of rows" do
        assert_like %{
          (("users"."shop_id", "users"."id") IN ((?, ?), (?, ?)) AND "users"."id" IN (?, ?))
        }, compile(row_value_in([1, 2], [3, 4]))
      end

      test "Nodes::RowValueIn is not preparable and keeps the binds in order" do
        collector = Collectors::Composite.new(Collectors::SQLString.new, Collectors::Bind.new)
        collector.preparable = true
        sql, binds = @visitor.accept(row_value_in([1, 2], [3, nil], [5, 6]), collector).value

        assert_like %{
          (("users"."shop_id", "users"."id") IN ((?, ?), (?, ?)) AND "users"."id" IN (?, ?) OR "users"."shop_id" = ? AND "users"."id" IS NULL)
        }, sql
        assert_equal [1, 2, 5, 6, 2, 6, 3], binds.map(&:value_for_database)
        assert_equal false, collector.preparable
      end

      test "Nodes::RowValueIn uses OR for a time column" do
        table = Table.new(name: :users)
        conditions = [1, 2].map do |value|
          Nodes::And.new([[:id, ActiveModel::Type::Integer.new], [:wakes_at, ActiveRecord::Type::Time.new]].map { |name, type|
            table[name].eq(ActiveRecord::Relation::QueryAttribute.new(name.to_s, value, type))
          })
        end

        collector = Collectors::Composite.new(Collectors::SQLString.new, Collectors::Bind.new)
        sql, _ = @visitor.accept(Nodes::RowValueIn.new(Nodes::Or.new(conditions)), collector).value
        assert_like %{
          ("users"."id" = ? AND "users"."wakes_at" = ? OR "users"."id" = ? AND "users"."wakes_at" = ?)
        }, sql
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
