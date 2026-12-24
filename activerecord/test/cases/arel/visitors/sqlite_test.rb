# frozen_string_literal: true

require_relative "../helper"

module Arel
  module Visitors
    class SqliteTest < Arel::Spec
      before do
        @visitor = SQLite.new Table.engine.lease_connection
      end

      def compile(node)
        @visitor.accept(node, Collectors::SQLString.new).value
      end

      it "defaults limit to -1" do
        stmt = Nodes::SelectStatement.new
        stmt.offset = Nodes::Offset.new(1)
        sql = @visitor.accept(stmt, Collectors::SQLString.new).value
        _(sql).must_be_like "SELECT LIMIT -1 OFFSET 1"
      end

      it "does not support locking" do
        node = Nodes::Lock.new(Arel.sql("FOR UPDATE"))
        assert_equal "", @visitor.accept(node, Collectors::SQLString.new).value
      end

      describe "Nodes::Or" do
        it "should group long lists of conditions" do
          id = Table.new(:users)[:id]
          conditions = Array.new(250) { |i| id.eq(i) }
          groups = conditions.each_slice(100).map { |nodes| "(#{nodes.map { |node| compile(node) }.join(" OR ")})" }

          _(compile(Nodes::Or.new(conditions.first(100)))).must_equal groups.first.delete("()")
          _(compile(Nodes::Or.new(conditions))).must_equal groups.join(" OR ")
        end

        it "should handle a lazy enumerator of unknown size" do
          id = Table.new(:users)[:id]

          _(compile(id.eq_any((1..4).lazy.select(&:odd?)))).must_equal compile(id.eq_any([1, 3]))
        end

        it "should visit each condition of a lazy enumerator before building the next one" do
          name = Table.new(:users)[:name]
          io = StringIO.new("ab")
          buffer = +""

          _(compile(name.eq_any(2.times.lazy.map { io.read(1, buffer) }))).must_equal compile(name.eq_any(["a", "b"]))
        end
      end

      describe "Nodes::IsNotDistinctFrom" do
        it "should construct a valid generic SQL statement" do
          test = Table.new(:users)[:name].is_not_distinct_from "Aaron Patterson"
          _(compile(test)).must_be_like %{
            "users"."name" IS 'Aaron Patterson'
          }
        end

        it "should handle column names on both sides" do
          test = Table.new(:users)[:first_name].is_not_distinct_from Table.new(:users)[:last_name]
          _(compile(test)).must_be_like %{
            "users"."first_name" IS "users"."last_name"
          }
        end

        it "should handle nil" do
          @table = Table.new(:users)
          val = Nodes.build_quoted(nil, @table[:active])
          sql = compile Nodes::IsNotDistinctFrom.new(@table[:name], val)
          _(sql).must_be_like %{ "users"."name" IS NULL }
        end
      end

      describe "Nodes::IsDistinctFrom" do
        it "should handle column names on both sides" do
          test = Table.new(:users)[:first_name].is_distinct_from Table.new(:users)[:last_name]
          _(compile(test)).must_be_like %{
            "users"."first_name" IS NOT "users"."last_name"
          }
        end

        it "should handle nil" do
          @table = Table.new(:users)
          val = Nodes.build_quoted(nil, @table[:active])
          sql = compile Nodes::IsDistinctFrom.new(@table[:name], val)
          _(sql).must_be_like %{ "users"."name" IS NOT NULL }
        end
      end
    end
  end
end
