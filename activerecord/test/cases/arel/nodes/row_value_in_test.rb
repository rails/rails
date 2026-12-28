# frozen_string_literal: true

require_relative "../helper"

class Arel::Nodes::RowValueInTest < Arel::Test
  setup do
    @table = Arel::Table.new(name: :users)
  end

  test "to_sql uses OR unless the visitor supports a list of rows" do
    assert_like %{
      ("users"."shop_id" = 1 AND "users"."id" = 2 OR "users"."shop_id" = 3 AND "users"."id" = 4)
    }, row_value_in([1, 2], [3, 4]).to_sql
  end

  test "to_sql stays preparable when it uses OR" do
    [Arel::Visitors::ToSql, Arel::Visitors::PostgreSQL].each do |visitor|
      collector = Arel::Collectors::SQLString.new
      collector.preparable = true
      sql = visitor.new(Arel::Table.engine.lease_connection).accept(row_value_in([1, 2], [3, 4]), collector).value

      assert_like %{
        ("users"."shop_id" = 1 AND "users"."id" = 2 OR "users"."shop_id" = 3 AND "users"."id" = 4)
      }, sql
      assert_equal true, collector.preparable
    end
  end

  test "not" do
    assert_like %{
      NOT (("users"."shop_id" = 1 AND "users"."id" = 2 OR "users"."shop_id" = 3 AND "users"."id" = 4))
    }, row_value_in([1, 2], [3, 4]).not.to_sql
  end

  test "to_dot" do
    assert_match "RowValueIn", Arel::Visitors::Dot.new.accept(row_value_in([1, 2]), Arel::Collectors::PlainString.new).value
  end

  test "equality" do
    assert_equal row_value_in([1, 2]), row_value_in([1, 2])
    assert_equal row_value_in([1, 2]).hash, row_value_in([1, 2]).hash
    assert_not_equal row_value_in([1, 2]), row_value_in([2, 1])
  end

  test "fetch_attribute yields every attribute" do
    fetched = []
    row_value_in([1, 2]).fetch_attribute { |attribute| fetched << attribute }

    assert_equal [@table[:shop_id], @table[:id]], fetched
  end

  private
    def row_value_in(*rows)
      conditions = rows.map do |shop_id, id|
        Arel::Nodes::And.new([@table[:shop_id].eq(shop_id), @table[:id].eq(id)])
      end
      Arel::Nodes::RowValueIn.new(Arel::Nodes::Or.new(conditions))
    end
end
