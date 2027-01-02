# frozen_string_literal: true

require "cases/helper"
require "models/author"
require "models/categorization"
require "models/post"
require "models/book"
require "models/cpk"

class FieldOrderedValuesTest < ActiveRecord::TestCase
  fixtures :posts, :authors, :author_addresses

  FormatValue = Struct.new(:value)

  class FormatType < ActiveModel::Type::Value
    def cast(value)
      value.is_a?(FormatValue) ? value : FormatValue[value]
    end

    def serialize(value)
      cast(value)&.value
    end
  end

  def test_in_order_of
    order = [3, 4, 1]
    posts = Post.in_order_of(:id, order)

    assert_equal(order, posts.map(&:id))
  end

  def test_in_order_of_with_duplicate_values_uses_first_position
    assert_equal([1, 2], Post.in_order_of(:id, [1, 2, 1]).map(&:id))
    assert_equal([1, 2], Post.in_order_of(Arel.sql("id"), [1, 2, 1]).map(&:id))
  end

  def test_in_order_of_empty
    posts = Post.in_order_of(:id, [])

    assert_empty(posts)
  end

  def test_in_order_of_empty_with_filter_false
    posts = Post.order(:title).in_order_of(:id, [], filter: false)

    assert_equal(Post.order(:title).ids, posts.ids)
  end

  def test_in_order_of_does_not_modify_receiver
    relation = Post.joins(:author).load
    order = [2, 1]
    posts = relation.in_order_of("authors.id", order)

    assert_empty relation.references_values
    assert_equal ["authors"], posts.references_values
    assert_equal order, posts.map(&:author_id).uniq
  end

  def test_in_order_of_with_enums_values
    Book.destroy_all
    Book.create!(status: :proposed)
    Book.create!(status: :written)
    Book.create!(status: :published)

    order = %w[written published proposed]
    books = Book.in_order_of(:status, order)
    assert_equal(order, books.map(&:status))

    books = Book.in_order_of("status", order)
    assert_equal(order, books.map(&:status))
  end

  def test_in_order_of_with_enums_keys
    Book.destroy_all
    Book.create!(status: :proposed)
    Book.create!(status: :written)
    Book.create!(status: :published)

    order = [Book.statuses[:written], Book.statuses[:published], Book.statuses[:proposed]]
    books = Book.in_order_of(:status, order)

    assert_equal(order, books.map { |book| Book.statuses[book.status] })
  end

  def test_in_order_of_expression
    order = [3, 4, 1]
    posts = Post.in_order_of(Arel.sql("id * 2"), order.map { |id| id * 2 })

    assert_equal(order, posts.map(&:id))
  end

  def test_in_order_of_with_string_column
    Book.destroy_all
    Book.create!(format: "paperback")
    Book.create!(format: "ebook")
    Book.create!(format: "hardcover")

    order = %w[hardcover paperback ebook]
    books = Book.in_order_of(:format, order)
    assert_equal(order, books.map(&:format))

    books = Book.in_order_of("format", order)
    assert_equal(order, books.map(&:format))
  end

  def test_in_order_of_expression_with_string_values
    Book.destroy_all
    Book.create!(format: "paperback")
    Book.create!(format: "ebook")
    Book.create!(format: "hardcover")

    order = %w[hardcover paperback ebook]
    books = Book.in_order_of(Arel.sql("format"), order)

    assert_equal(order, books.map(&:format))
  end

  def test_in_order_of_with_datetime_column
    Post.where(id: 1).update_all(deleted_at: Time.utc(2020, 1, 1, 10))
    Post.where(id: 2).update_all(deleted_at: Time.utc(2020, 1, 2, 10))

    posts = Post.in_order_of(:deleted_at, [Time.utc(2020, 1, 2, 10), Time.utc(2020, 1, 1, 10)]).order(:id)

    assert_equal([2, 1], posts.map(&:id))
  end

  def test_in_order_of_after_regular_order
    order = [3, 4, 1]
    posts = Post.where(type: "Post").order(:type).in_order_of(:id, order)
    assert_equal(order, posts.map(&:id))

    posts = Post.where(type: "Post").order(:type).in_order_of("id", order)
    assert_equal(order, posts.map(&:id))
  end

  def test_in_order_of_with_nil
    Book.destroy_all
    Book.create!(format: "paperback")
    Book.create!(format: "ebook")
    Book.create!(format: nil)

    order = ["ebook", nil, "paperback"]
    books = Book.in_order_of(:format, order)
    assert_equal(order, books.map(&:format))

    books = Book.in_order_of("format", order)
    assert_equal(order, books.map(&:format))
  end

  def test_in_order_of_with_associations
    Author.destroy_all
    Book.destroy_all
    john = Author.create(name: "John")
    bob = Author.create(name: "Bob")
    anna = Author.create(name: "Anna")

    john.books.create
    bob.books.create
    anna.books.create

    order = ["Bob", "Anna", "John"]
    books = Book.joins(:author).in_order_of("authors.name", order)
    assert_equal(order, books.map { |book| book.author.name })

    books = Book.joins(:author).in_order_of(:"authors.name", order)
    assert_equal(order, books.map { |book| book.author.name })
  end

  def test_in_order_of_with_filter_false
    order = [3, 4, 1]
    posts = Post.in_order_of(:id, order, filter: false)

    assert_equal(order, posts.limit(3).map(&:id))
    assert_equal(11, posts.count)
  end

  def test_in_order_of_with_out_of_bound_integer
    max_integer = Post.type_for_attribute(:id).send(:max_value)
    order = [max_integer, 1]
    posts = Post.where(type: "Post").order(:type).in_order_of(:id, order)

    assert_equal([1], posts.map(&:id))
  end

  def test_in_order_of_with_out_of_bound_integer_does_not_match_nulls
    Book.destroy_all
    in_range = Book.create!(format_record_id: 5)
    Book.create!(format_record_id: nil)
    max_integer = Book.type_for_attribute(:format_record_id).send(:max_value)

    books = Book.in_order_of(:format_record_id, [max_integer + 1, 5])

    # The out-of-range value is ignored, not turned into an IS NULL match that
    # would return the row with a nil format_record_id.
    assert_equal([in_range.id], books.ids)
  end

  def test_in_order_of_with_unknown_enum_key_does_not_match_nulls
    Book.destroy_all
    single = Book.create!(nullable_status: :single)
    married = Book.create!(nullable_status: :married)
    Book.create!(nullable_status: nil)

    books = Book.in_order_of(:nullable_status, [:married, :bogus, :single])

    # The unknown enum key is ignored, not turned into an IS NULL match that
    # would return the nil-status row.
    assert_equal([married.id, single.id], books.ids)
  end

  def test_in_order_of_with_only_unrepresentable_values_does_not_build_empty_case
    Book.destroy_all
    single = Book.create!(nullable_status: :single)
    unset = Book.create!(nullable_status: nil)

    assert_equal([single.id, unset.id].sort, Book.in_order_of(:nullable_status, [:bogus], filter: false).ids.sort)
    assert_empty(Book.in_order_of(:nullable_status, [:bogus]).ids)
  end

  def test_in_order_of_serializes_values_once
    model = Class.new(Book) do
      def self.name = "BookWithSerializedFormat"

      serialize :format, coder: JSON
    end
    model.destroy_all
    paperback = model.create!(format: { "type" => "paperback" })
    ebook = model.create!(format: { "type" => "ebook" })

    books = model.in_order_of(:format, [{ "type" => "ebook" }, { "type" => "paperback" }])

    assert_equal([ebook.id, paperback.id], books.ids)
  end

  def test_in_order_of_with_array_values
    order = [3, [5, 2], [4, 7], 1]
    posts = Post.in_order_of(:id, order).order(id: :asc)

    assert_equal([3, 2, 5, 4, 7, 1], posts.map(&:id))
  end

  def test_in_order_of_with_array_values_with_nil
    Book.destroy_all
    Book.create!(format: "paperback")
    Book.create!(format: "ebook")
    Book.create!(format: nil)
    Book.create!(format: "letter")
    Book.create!(format: "digital")

    order = ["ebook", ["paperback", nil, "digital"], "letter"]
    books = Book.in_order_of(:format, order).order(Book.arel_table[:format].desc.nulls_last)
    assert_equal(["ebook", "paperback", "digital", nil, "letter"], books.map(&:format))
  end

  def test_in_order_of_with_composite_key
    Cpk::Order.delete_all
    ids = [[2, 1], [1, 2], [1, 3]]
    ids.each { |id| Cpk::Order.create!(id: id) }
    Cpk::Order.create!(id: [2, 4])

    assert_equal(ids, Cpk::Order.in_order_of(Cpk::Order.primary_key, ids).map(&:id))
    assert_equal(ids.reverse, Cpk::Order.in_order_of([:shop_id, :id], ids.reverse).map(&:id))
    assert_equal([[1, 2], [2, 1]], Cpk::Order.in_order_of([:shop_id, :id], [[1, 2], [2, 1], [1, 2]]).map(&:id))
    assert_equal([[1, 2]], Cpk::Order.in_order_of([:shop_id, :id], [[1, 2]]).map(&:id))
    assert_equal([*ids, [2, 4]], Cpk::Order.in_order_of([:shop_id, :id], ids, filter: false).map(&:id))
  end

  def test_in_order_of_with_composite_key_groups_values_together
    Cpk::Order.delete_all
    [[2, 1], [1, 2], [1, 3]].each { |id| Cpk::Order.create!(id: id) }
    orders = Cpk::Order.in_order_of([:shop_id, :id], [[1, 2], [[2, 1], [1, 3]]])

    assert_equal([[1, 2], [1, 3], [2, 1]], orders.order(:shop_id).map(&:id))
    assert_equal([[1, 2], [2, 1], [1, 3]], orders.order(shop_id: :desc).map(&:id))
  end

  def test_in_order_of_with_composite_key_filters_by_a_list_of_rows
    sql = Cpk::Order.in_order_of([:shop_id, :id], [[1, 2], [1, 1]]).to_sql
    where_sql = Cpk::Order.where([:shop_id, :id] => [[1, 2], [1, 1]]).to_sql

    assert_operator(sql, :start_with?, where_sql)
  end

  def test_in_order_of_with_several_columns_and_nil
    Cpk::Book.delete_all
    keys = [[1, nil], [nil, nil], [1, 2], [nil, 2]]
    keys.each.with_index(1) { |(shop_id, order_id), id| Cpk::Book.create!(id: [1, id], shop_id: shop_id, order_id: order_id) }

    [keys, keys.reverse].each do |order|
      assert_equal(order, Cpk::Book.in_order_of([:shop_id, :order_id], order).pluck(:shop_id, :order_id))
    end
    assert_equal([[1, nil]], Cpk::Book.in_order_of([:shop_id, :order_id], [[1, nil]]).pluck(:shop_id, :order_id))
  end

  def test_in_order_of_with_several_columns_ignores_unrepresentable_values
    Book.destroy_all
    books = [["ebook", :single], ["ebook", nil], ["paperback", :single]].map do |format, status|
      Book.create!(format: format, nullable_status: status)
    end
    max_integer = Book.type_for_attribute(:id).send(:max_value)

    assert_equal([books[2].id, books[0].id], Book.in_order_of([:format, :nullable_status], [["paperback", :single], ["ebook", :bogus], ["ebook", :single]]).ids)
    assert_equal([books[1].id], Book.in_order_of([:id, :format], [[max_integer, "ebook"], [books[1].id, "ebook"]]).ids)
    assert_empty(Book.in_order_of([:format, :nullable_status], [["ebook", :bogus]]))
    assert_equal(3, Book.in_order_of([:format, :nullable_status], [["ebook", :bogus]], filter: false).count)
  end

  def test_in_order_of_with_columns_of_associations_and_expressions
    Author.destroy_all
    Book.destroy_all
    john, bob = Author.create!(name: "John"), Author.create!(name: "Bob")
    books = [[john, "ebook"], [bob, "paperback"], [john, "paperback"]].map { |author, format| author.books.create!(format: format) }
    order = [["John", "paperback"], ["Bob", "paperback"], ["John", "ebook"]]

    assert_equal(books.reverse, Book.joins(:author).in_order_of(["authors.name", :format], order).to_a)
    assert_equal(books.reverse, Book.includes(:author).in_order_of(["authors.name", :format], order).to_a)
    assert_equal(books.reverse, Book.joins(:author).in_order_of([Arel.sql("LOWER(authors.name)"), :format], order.map { |name, format| [name.downcase, format] }).to_a)
  end

  def test_in_order_of_with_composite_key_and_invalid_arguments
    assert_empty(Cpk::Order.in_order_of([:shop_id, :id], []))
    assert_raises(ArgumentError) { Cpk::Order.in_order_of([], [[1, 2]]) }
    assert_raises(ArgumentError) { Cpk::Order.in_order_of([:shop_id, Arel.sql("id")], [[1]]) }
    [1, [1], [1, 2, 3], [[1, 2], [1]]].each do |value|
      assert_raises(ArgumentError) { Cpk::Order.in_order_of([:shop_id, :id], [[1, 2], value]) }
    end
    assert_raises(ActiveRecord::UnknownAttributeReference) { Cpk::Order.in_order_of([:shop_id, "id; DELETE"], [[1, 2]]) }
  end

  if current_adapter?(:Mysql2Adapter, :TrilogyAdapter)
    def test_in_order_of_uses_field
      sql = Post.in_order_of(:id, [3, 4, 1]).to_sql

      assert_match(/ORDER BY FIELD\(.+?, 1, 4, 3\) DESC/, sql)
    end

    def test_in_order_of_uses_case_for_nil_nested_non_integer_and_expression_values
      nil_sql = Book.in_order_of(:format, ["ebook", nil, "paperback"]).to_sql
      nested_sql = Post.in_order_of(:id, [3, [4, 1]]).to_sql
      string_sql = Book.in_order_of(:format, ["ebook", "paperback"]).to_sql
      expression_sql = Post.in_order_of(Arel.sql("id"), [3, 4, 1]).to_sql

      assert_match(/ORDER BY CASE/, nil_sql)
      assert_match(/ORDER BY CASE/, nested_sql)
      assert_match(/ORDER BY CASE/, string_sql)
      assert_match(/ORDER BY CASE/, expression_sql)
    end
  end

  if ActiveRecord::Base.lease_connection.supports_common_table_expressions?
    def test_in_order_of_with_column_from_cte
      Book.destroy_all
      Book.create!(format: "paperback")
      Book.create!(format: "ebook")
      Book.create!(format: "hardcover")

      cte = Book.select(:id, format: :book_format)
      order = ["hardcover", "paperback", "ebook"]

      books = Book
        .with(cte_books: cte)
        .from("cte_books")
        .select(:id, :book_format)
        .in_order_of(:book_format, order)

      assert_equal(order, books.map(&:book_format))
    end

    def test_in_order_of_with_column_from_cte_and_out_of_bound_integer
      Book.destroy_all
      Book.create!(id: 1, format: "paperback")

      max_integer = Book.type_for_attribute(:id).send(:max_value)
      order = [max_integer, 1]

      cte = Book.select(:id, :format)

      books = Book
        .with(cte_books: cte)
        .from("cte_books")
        .select(:id, :format)
        .in_order_of(:id, order)

      assert_equal([1], books.map(&:id))
    end

    def test_in_order_of_with_column_from_cte_serializes_custom_attribute_values
      model = Class.new(Book) do
        def self.name = "BookWithSerializedFormat"

        attribute :format, FormatType.new
      end

      model.destroy_all
      model.create!(format: "paperback")
      model.create!(format: "ebook")
      model.create!(format: "hardcover")

      order = [FormatValue["hardcover"], FormatValue["paperback"], FormatValue["ebook"]]

      books = model
        .with(cte_books: model.select(:id, :format))
        .from("cte_books")
        .select(:id, :format)
        .in_order_of(:format, order)

      assert_equal(order, books.map(&:format))
    end
  end
end
