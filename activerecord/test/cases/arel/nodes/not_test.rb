# frozen_string_literal: true

require_relative "../helper"

module Arel
  module Nodes
    class NotTest < Arel::Test
      test "#not makes a NOT node" do
        attr = Table.new(name: :users)[:id]
        expr  = attr.eq(10)
        node  = expr.not

        assert_kind_of Not, node
        assert_equal expr, node.expr
      end

      test "equality is equal with equal ivars" do
        array = [Not.new("foo"), Not.new("foo")]
        assert_equal 1, array.uniq.size
      end

      test "equality is not equal with different ivars" do
        array = [Not.new("foo"), Not.new("baz")]
        assert_equal 2, array.uniq.size
      end

      test "fetch_attribute yields the attributes of the negated node" do
        table = Table.new(name: :users)
        node = table[:id].eq(1).and(table[:name].eq("a")).not

        fetched = []
        assert node.fetch_attribute { |attribute| fetched << attribute }
        assert_equal [table[:id], table[:name]], fetched
      end

      test "fetch_attribute yields nothing for a negated SQL string" do
        assert_nil Not.new(Arel.sql("id = 1")).fetch_attribute { flunk }
        assert_nil Not.new("id = 1").fetch_attribute { flunk }
      end
    end
  end
end
