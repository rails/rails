# frozen_string_literal: true

require "cases/helper"

module ActiveRecord
  class ResultTest < ActiveRecord::TestCase
    def result
      Result.new(["col_1", "col_2"], [
        ["row 1 col 1", "row 1 col 2"],
        ["row 2 col 1", "row 2 col 2"],
        ["row 3 col 1", "row 3 col 2"],
      ], affected_rows: 3)
    end

    test "includes_column?" do
      assert_true result.includes_column?("col_1")
      assert_false result.includes_column?("foo")
    end

    test "length" do
      assert_equal 3, result.length
    end

    test "to_a returns row_hashes" do
      assert_equal [
        { "col_1" => "row 1 col 1", "col_2" => "row 1 col 2" },
        { "col_1" => "row 2 col 1", "col_2" => "row 2 col 2" },
        { "col_1" => "row 3 col 1", "col_2" => "row 3 col 2" },
      ], result.to_a
    end

    test "first returns first row as a hash" do
      assert_equal(
        { "col_1" => "row 1 col 1", "col_2" => "row 1 col 2" }, result.first)
      assert_equal [
        { "col_1" => "row 1 col 1", "col_2" => "row 1 col 2" },
      ], result.first(1)
      assert_equal [
        { "col_1" => "row 1 col 1", "col_2" => "row 1 col 2" },
        { "col_1" => "row 2 col 1", "col_2" => "row 2 col 2" },
      ], result.first(2)
      assert_equal [
        { "col_1" => "row 1 col 1", "col_2" => "row 1 col 2" },
        { "col_1" => "row 2 col 1", "col_2" => "row 2 col 2" },
        { "col_1" => "row 3 col 1", "col_2" => "row 3 col 2" },
      ], result.first(3)
    end

    test "last returns last row as a hash" do
      assert_equal(
        { "col_1" => "row 3 col 1", "col_2" => "row 3 col 2" }, result.last)
      assert_equal [
        { "col_1" => "row 3 col 1", "col_2" => "row 3 col 2" },
      ], result.last(1)
      assert_equal [
        { "col_1" => "row 2 col 1", "col_2" => "row 2 col 2" },
        { "col_1" => "row 3 col 1", "col_2" => "row 3 col 2" },
      ], result.last(2)
      assert_equal [
        { "col_1" => "row 1 col 1", "col_2" => "row 1 col 2" },
        { "col_1" => "row 2 col 1", "col_2" => "row 2 col 2" },
        { "col_1" => "row 3 col 1", "col_2" => "row 3 col 2" },
      ], result.last(3)
    end

    test "each with block returns row hashes" do
      result.each do |row|
        assert_equal ["col_1", "col_2"], row.keys
      end
    end

    test "each without block returns an enumerator" do
      result.each.with_index do |row, index|
        assert_equal ["col_1", "col_2"], row.keys
        assert_kind_of Integer, index
      end
    end

    test "each without block returns a sized enumerator" do
      assert_equal 3, result.each.size
    end

    test "cast_values returns rows after type casting" do
      values = [["1.1", "2.2"], ["3.3", "4.4"]]
      columns = ["col1", "col2"]
      types = [Type::Integer.new, Type::Float.new]
      result = Result.new(columns, values, types)

      assert_equal [[1, 2.2], [3, 4.4]], result.cast_values
    end

    test "cast_values uses identity type for unknown types" do
      values = [["1.1", "2.2"], ["3.3", "4.4"]]
      columns = ["col1", "col2"]
      types = [Type::Integer.new]
      result = Result.new(columns, values, types)

      assert_equal [[1, "2.2"], [3, "4.4"]], result.cast_values
    end

    test "cast_values returns single dimensional array if single column" do
      values = [["1.1"], ["3.3"]]
      columns = ["col1"]
      types = [Type::Integer.new]
      result = Result.new(columns, values, types)

      assert_equal [1, 3], result.cast_values
    end

    test "cast_values can receive types to use instead" do
      values = [["1.1", "2.2"], ["3.3", "4.4"]]
      columns = ["col1", "col2"]
      types = [Type::Integer.new, Type::Float.new]
      result = Result.new(columns, values, types)

      assert_equal [[1.1, 2.2], [3.3, 4.4]], result.cast_values("col1" => Type::Float.new)
    end

    test "each when two columns have the same name" do
      result = Result.new(["foo", "foo"], [
        ["col 1", "col 2"],
        ["col 1", "col 2"],
        ["col 1", "col 2"],
      ])

      assert_equal 2, result.columns.size
      result.each do |row|
        assert_equal 1, row.size
        assert_equal "col 2", row["foo"]
      end
    end

    test "dup preserve all attributes" do
      a = result
      b = a.dup

      assert_equal a.column_types, b.column_types
      assert_equal a.columns, b.columns
      assert_equal a.rows, b.rows
      assert_equal a.column_indexes, b.column_indexes
      assert_equal a.affected_rows, b.affected_rows

      # Second round in case of mutation
      b = b.dup

      assert_equal a.column_types, b.column_types
      assert_equal a.columns, b.columns
      assert_equal a.rows, b.rows
      assert_equal a.column_indexes, b.column_indexes
      assert_equal a.affected_rows, b.affected_rows
    end

    test "column_types handles nil types in the column_types array" do
      values = [["1.1", "2.2"], ["3.3", "4.4"]]
      columns = ["col1", "col2"]
      types = [Type::Integer.new, nil]  # Deliberately nil type for col2
      result = Result.new(columns, values, types)

      assert_not_nil result.column_types["col1"]
      assert_not_nil result.column_types["col2"]

      assert_instance_of ActiveRecord::Type::Value, result.column_types["col2"]

      assert_nothing_raised do
        result.column_types["col2"].deserialize("test value")
      end
    end

    test "column_types_except returns the types of the other columns by name" do
      integer = Type::Integer.new
      float = Type::Float.new
      result = Result.new(["id", "score", "rank"], [[1, 2.5, 3]], [integer, float, nil])

      types = result.column_types_except("id" => integer)

      assert_equal ["score", "rank"], types.keys
      assert_same float, types["score"]
      assert_same Type.default_value, types["rank"]
    end

    test "column_types_except keeps the type of the last column with a name" do
      integer = Type::Integer.new
      float = Type::Float.new
      result = Result.new(["id", "id"], [[1, 2.5]], [integer, float])

      assert_equal({ "id" => float }, result.column_types_except({}))
    end

    test "column_types_except is empty when every column is known or there are no types" do
      types = { "col1" => Type::Integer.new }

      assert_empty Result.new(["col1"], [[1]], [Type::Integer.new]).column_types_except(types)
      assert_empty Result.new(["col1", "col2"], [[1, 2]]).column_types_except(types)
    end

    test "map_rows yields the original rows when the columns are in slot order" do
      result = Result.new(["id", "title"], [[1, "first"], [2, "second"]])

      rows = result.map_rows({ "id" => 0, "title" => 1, "body" => 2 }) { |row, _| row }

      assert_equal 2, rows.size
      rows.zip(result.rows) { |row, original| assert_same original, row }
    end

    test "map_rows lays out reordered columns by slot" do
      column_map = { "id" => 0, "title" => 1, "body" => 2 }
      result = Result.new(["body", "id", "title"], [["one", 1, "first"], [nil, 2, "second"]])

      rows = result.map_rows(column_map) do |row, indexes|
        assert_same column_map, indexes
        assert_predicate row, :frozen?
        row
      end

      assert_equal [[1, "first", "one"], [2, "second", nil]], rows
    end

    test "map_rows does not modify the original rows" do
      original = [["first", 1].freeze, ["second", 2].freeze].freeze
      result = Result.new(["title", "id"], original)

      rows = result.map_rows({ "id" => 0, "title" => 1 }) { |row, _| row }

      assert_equal [[1, "first"], [2, "second"]], rows
      assert_equal [["first", 1], ["second", 2]], result.rows
    end

    test "map_rows uses the last column with a name when it is repeated" do
      result = Result.new(["title", "id", "title"], [["first", 1, "last"]])

      rows = result.map_rows({ "id" => 0, "title" => 1 }) { |row, _| row }

      assert_equal [[1, "last"]], rows
    end

    test "map_rows leaves the slots of columns that were not selected unset" do
      result = Result.new(["body", "id"], [["one", 1]])

      rows = result.map_rows({ "id" => 0, "title" => 1, "body" => 2 }) do |row, indexes|
        ActiveModel::IndexedRow.new(indexes, row)
      end

      assert_equal [{ "id" => 1, "body" => "one" }], rows.map(&:to_h)
      assert_not rows.first.key?("title")
    end

    test "map_rows adds columns missing from the column map after its last slot" do
      column_map = { "id" => 0, "title" => 1 }.freeze
      result = Result.new(["comments_count", "title", "id"], [[3, "first", 1]])

      rows = result.map_rows(column_map) do |row, indexes|
        assert_equal 2, indexes["comments_count"]
        row
      end

      assert_equal [[1, "first", 3]], rows
    end

    test "shuffle_rows returns a copy with the rows reordered" do
      rows = 10.times.map { |i| ["row #{i}"] }
      result = ActiveRecord::Result.new(["col_1"], rows.map(&:dup))

      shuffled = with_shuffle { 10.times.map { result.shuffle_rows(unordered_arel).rows }.uniq }

      assert_operator shuffled.size, :>, 1
      shuffled.each { |r| assert_equal rows.sort, r.sort }
    end

    test "shuffle_rows leaves the receiver untouched" do
      rows = 10.times.map { |i| ["row #{i}"] }
      result = ActiveRecord::Result.new(["col_1"], rows)
      original = result.rows.dup

      with_shuffle { 5.times { result.shuffle_rows(unordered_arel) } }

      assert_equal original, result.rows
      assert_equal original, rows, "the array handed to the constructor must not be mutated"
    end

    test "shuffle_rows returns the receiver when there is nothing to reorder" do
      one_row = ActiveRecord::Result.new(["col_1"], [["a"]])

      with_shuffle do
        assert_same one_row, one_row.shuffle_rows(unordered_arel)
        empty = ActiveRecord::Result.empty
        assert_same empty, empty.shuffle_rows(unordered_arel)
      end
    end

    test "shuffle_rows returns the receiver for an ordered query" do
      result = ActiveRecord::Result.new(["col_1"], [["a"], ["b"], ["c"]])

      with_shuffle { assert_same result, result.shuffle_rows(ordered_arel) }
    end

    test "shuffle_rows returns the receiver for raw SQL" do
      result = ActiveRecord::Result.new(["col_1"], [["a"], ["b"], ["c"]])

      with_shuffle { assert_same result, result.shuffle_rows("SELECT * FROM posts") }
    end

    test "shuffle_rows returns the receiver when the option is disabled" do
      result = ActiveRecord::Result.new(["col_1"], [["a"], ["b"], ["c"]])

      with_shuffle(false) { assert_same result, result.shuffle_rows(unordered_arel) }
    end

    test "shuffle_rows works on a frozen result whose caches are already warm" do
      result = ActiveRecord::Result.new(["col_1"], [["a"], ["b"], ["c"]]).freeze

      shuffled = with_shuffle { result.shuffle_rows(unordered_arel) }

      assert_not_predicate shuffled, :frozen?
      assert_equal [["a"], ["b"], ["c"]], shuffled.rows.sort
      assert_equal shuffled.rows.map(&:first), shuffled.indexed_rows.map { |row| row["col_1"] }
      assert_equal [["a"], ["b"], ["c"]], result.rows
    end

    test "shuffle! reorders in place and returns self" do
      rows = 10.times.map { |i| ["row #{i}"] }
      result = ActiveRecord::Result.new(["col_1"], rows.map(&:dup))

      assert_same result, result.shuffle!
      assert_equal rows.sort, result.rows.sort
    end

    test "extract_columns returns the result without the columns, and their values by row" do
      rest, values = result.extract_columns(["col_2"])

      assert_equal ["col_1"], rest.columns
      assert_equal [["row 1 col 1"], ["row 2 col 1"], ["row 3 col 1"]], rest.rows
      assert_equal [["row 1 col 2"], ["row 2 col 2"], ["row 3 col 2"]], values
    end

    test "extract_columns reads the values in the order it is given" do
      result = Result.new(["col_1", "col_2", "col_3"], [[1, 2, 3], [4, 5, 6]])

      rest, values = result.extract_columns(["col_3", "col_2"])
      assert_equal ["col_1"], rest.columns
      assert_equal [[1], [4]], rest.rows
      assert_equal [[3, 2], [6, 5]], values

      assert_equal [[2, 3], [5, 6]], result.extract_columns(["col_2", "col_3"]).last
      assert_equal [[2], [5]], result.extract_columns(["col_2"]).last
    end

    test "extract_columns keeps the types of the columns it leaves" do
      types = [Type::Integer.new, Type::Float.new]
      rest, _ = Result.new(["col_1", "col_2"], [[1, 2.2]], types).extract_columns(["col_1"])

      assert_equal ["col_2"], rest.columns
      assert_equal types.last, rest.column_types["col_2"]
    end

private
  def unordered_arel
    Arel::SelectManager.new(Arel::Table.new(name: :posts)).project(Arel.star)
  end

  def ordered_arel
    table = Arel::Table.new(name: :posts)
    Arel::SelectManager.new(table).project(Arel.star).order(table[:id])
  end

  def with_shuffle(value = true, &block)
    ActiveRecord.with(shuffle_unordered_selects: value, &block)
  end
  end
end
