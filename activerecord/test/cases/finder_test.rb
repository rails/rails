# frozen_string_literal: true

require "cases/helper"
require "models/post"
require "models/author"
require "models/account"
require "models/categorization"
require "models/comment"
require "models/company"
require "models/tagging"
require "models/topic"
require "models/reply"
require "models/rating"
require "models/entrant"
require "models/project"
require "models/developer"
require "models/computer"
require "models/customer"
require "models/toy"
require "models/matey"
require "models/dog_lover"
require "models/dog"
require "models/car"
require "models/tire"
require "models/subscriber"
require "models/non_primary_key"
require "models/clothing_item"
require "models/cpk"
require "models/edge"
require "support/stubs/strong_parameters"
require "support/async_helper"

class FinderTest < ActiveRecord::TestCase
  include AsyncHelper

  fixtures :companies, :topics, :entrants, :developers, :developers_projects,
    :posts, :comments, :accounts, :authors, :author_addresses, :customers,
    :categories, :categorizations, :cars, :clothing_items, :cpk_books, :cpk_reviews

  def test_find_by_id_with_hash
    assert_nothing_raised do
      Post.find_by_id(limit: 1)
    end
  end

  def test_find_by_title_and_id_with_hash
    assert_nothing_raised do
      Post.find_by_title_and_id("foo", limit: 1)
    end
  end

  def test_find
    assert_equal(topics(:first).title, Topic.find(1).title)
  end

  def test_find_with_hash_parameter
    assert_raises(ActiveRecord::RecordNotFound) { Post.find(foo: "bar") }
    assert_raises(ActiveRecord::RecordNotFound) { Post.find(foo: "bar", bar: "baz") }
  end

  def test_find_with_custom_select_excluding_id
    # Returns ordered by ids array
    topics = Topic.select(:title).find([4, 2, 5])
    assert_equal [4, 2, 5], topics.map(&:id)

    # Custom order
    topics = Topic.select(:title).order(:id).find([4, 2, 5])
    assert_equal [2, 4, 5], topics.map(&:id)
  end

  def test_find_with_proc_parameter_and_block
    exception = assert_raises(RuntimeError) do
      Topic.all.find(-> { raise "should happen" }) { |e| e.title == "non-existing-title" }
    end
    assert_equal "should happen", exception.message

    assert_nothing_raised do
      Topic.all.find(-> { raise "should not happen" }) { |e| e.title == topics(:first).title }
    end
  end

  def test_find_with_ids_returning_ordered
    records = Topic.find([4, 2, 5])
    assert_equal "The Fourth Topic of the day", records[0].title
    assert_equal "The Second Topic of the day", records[1].title
    assert_equal "The Fifth Topic of the day", records[2].title

    records = Topic.find(4, 2, 5)
    assert_equal "The Fourth Topic of the day", records[0].title
    assert_equal "The Second Topic of the day", records[1].title
    assert_equal "The Fifth Topic of the day", records[2].title

    records = Topic.find(["4", "2", "5"])
    assert_equal "The Fourth Topic of the day", records[0].title
    assert_equal "The Second Topic of the day", records[1].title
    assert_equal "The Fifth Topic of the day", records[2].title

    records = Topic.find("4", "2", "5")
    assert_equal "The Fourth Topic of the day", records[0].title
    assert_equal "The Second Topic of the day", records[1].title
    assert_equal "The Fifth Topic of the day", records[2].title
  end

  def test_find_with_ids_and_order_clause
    # The order clause takes precedence over the informed ids
    records = Topic.order(:author_name).find([5, 3, 1])
    assert_equal "The Third Topic of the day", records[0].title
    assert_equal "The First Topic",            records[1].title
    assert_equal "The Fifth Topic of the day", records[2].title

    records = Topic.order(:id).find([5, 3, 1])
    assert_equal "The First Topic",            records[0].title
    assert_equal "The Third Topic of the day", records[1].title
    assert_equal "The Fifth Topic of the day", records[2].title
  end

  def test_find_with_ids_with_limit_and_order_clause
    # The order clause takes precedence over the informed ids
    records = Topic.limit(2).order(:id).find([5, 3, 1])
    assert_equal 2, records.size
    assert_equal "The First Topic",            records[0].title
    assert_equal "The Third Topic of the day", records[1].title
  end

  def test_find_with_ids_and_fallback_order_clause
    records = Topic.fallback_order(:author_name).find([5, 3, 1])
    assert_equal "The Third Topic of the day", records[0].title
    assert_equal "The First Topic",            records[1].title
    assert_equal "The Fifth Topic of the day", records[2].title
  end

  def test_find_with_ids_and_limit
    records = Topic.limit(3).find([3, 2, 5, 1, 4])
    assert_equal 3, records.size
    assert_equal "The Third Topic of the day",  records[0].title
    assert_equal "The Second Topic of the day", records[1].title
    assert_equal "The Fifth Topic of the day",  records[2].title
  end

  def test_find_with_ids_where_and_limit
    # Please note that Topic 1 is the only not approved so
    # if it were among the first 3 it would raise an ActiveRecord::RecordNotFound
    records = Topic.where(approved: true).limit(3).find([3, 2, 5, 1, 4])
    assert_equal 3, records.size
    assert_equal "The Third Topic of the day",  records[0].title
    assert_equal "The Second Topic of the day", records[1].title
    assert_equal "The Fifth Topic of the day",  records[2].title
  end

  def test_find_with_ids_and_offset
    records = Topic.offset(2).find([3, 2, 5, 1, 4])
    assert_equal 3, records.size
    assert_equal "The Fifth Topic of the day",  records[0].title
    assert_equal "The First Topic",             records[1].title
    assert_equal "The Fourth Topic of the day", records[2].title
  end

  def test_find_with_ids_with_no_id_passed
    exception = assert_raises(ActiveRecord::RecordNotFound) { Topic.find }
    assert_equal "Topic", exception.model
    assert_equal "id", exception.primary_key
  end

  def test_find_with_no_id_passed_on_composite_primary_key_model
    assert_raises(ActiveRecord::RecordNotFound) { Cpk::Book.find }
    assert_raises(ActiveRecord::RecordNotFound) { Cpk::Book.find(nil) }
  end

  def test_find_with_ids_with_id_out_of_range
    exception = assert_raises(ActiveRecord::RecordNotFound) do
      Topic.find("9999999999999999999999999999999")
    end

    assert_equal "Topic", exception.model
    assert_equal "id", exception.primary_key
  end

  def test_find_passing_active_record_object_is_not_permitted
    error = assert_raises(ArgumentError) do
      Topic.find(Topic.last)
    end

    assert_equal "You are passing an instance of ActiveRecord::Base to `find`. " \
    "Please pass the id of the object by calling `.id`.", error.message
  end

  def test_symbols_table_ref
    gc_disabled = GC.disable
    Post.where("author_id" => nil)  # warm up
    x = Symbol.all_symbols.count
    Post.where("title" => { "xxxqqqq" => "bar" })
    assert_equal x, Symbol.all_symbols.count
  ensure
    GC.enable if gc_disabled == false
  end

  # find should handle strings that come from URLs
  # (example: Category.find(params[:id]))
  def test_find_with_string
    assert_equal(Topic.find(1).title, Topic.find("1").title)
  end

  def test_exists
    assert_true Topic.exists?(1)
    assert_true Topic.exists?("1")
    assert_true Topic.exists?(title: "The First Topic")
    assert_true Topic.exists?(heading: "The First Topic")
    assert_true Topic.exists?(author_name: "Mary", approved: true)
    assert_true Topic.exists?(["parent_id = ?", 1])
    assert_true Topic.exists?(id: [1, 9999])

    assert_false Topic.exists?(45)
    assert_false Topic.exists?(9999999999999999999999999999999)
    assert_false Topic.exists?(Topic.new.id)

    assert_raise(ArgumentError) { Topic.exists?([1, 2]) }
  end

  def test_exists_with_scope
    davids = Author.where(name: "David")
    assert_true davids.exists?
    assert_true davids.exists?(authors(:david).id)
    assert_false davids.exists?(authors(:mary).id)
    assert_false davids.exists?("42")
    assert_false davids.exists?(42)
    assert_false davids.exists?(davids.new.id)

    fake = Author.where(name: "fake author")
    assert_false fake.exists?
    assert_false fake.exists?(authors(:david).id)
  end

  def test_exists_uses_existing_scope
    post = authors(:david).posts.first
    authors = Author.includes(:posts).where(name: "David", posts: { id: post.id })
    assert_true authors.exists?(authors(:david).id)
  end

  def test_any_with_scope_on_hash_includes
    post = authors(:david).posts.first
    categories = Categorization.includes(author: :posts).where(posts: { id: post.id })
    assert_true categories.exists?
  end

  def test_exists_with_polymorphic_relation
    post = Post.create!(title: "Post", body: "default", taggings: [Tagging.new(comment: "tagging comment")])
    relation = Post.tagged_with_comment("tagging comment")

    assert_true relation.exists?(title: ["Post"])
    assert_true relation.exists?(["title LIKE ?", "Post%"])
    assert_true relation.exists?
    assert_true relation.exists?(post.id)
    assert_true relation.exists?(post.id.to_s)

    assert_false relation.exists?(false)
  end

  def test_exists_with_string
    assert_false Subscriber.exists?("foo")
    assert_false Subscriber.exists?("   ")

    Subscriber.create!(id: "foo")
    Subscriber.create!(id: "   ")

    assert_true Subscriber.exists?("foo")
    assert_true Subscriber.exists?("   ")
  end

  def test_exists_with_strong_parameters
    assert_false Subscriber.exists?(ProtectedParams.new(nick: "foo").permit!)

    Subscriber.create!(nick: "foo")

    assert_true Subscriber.exists?(ProtectedParams.new(nick: "foo").permit!)

    assert_raises(ActiveModel::ForbiddenAttributesError) do
      Subscriber.exists?(ProtectedParams.new(nick: "foo"))
    end
  end

  def test_exists_passing_active_record_object_is_not_permitted
    error = assert_raises(ArgumentError) do
      Topic.exists?(Topic.new)
    end

    assert_equal "You are passing an instance of ActiveRecord::Base to `exists?`. " \
    "Please pass the id of the object by calling `.id`.", error.message
  end

  def test_exists_does_not_select_columns_without_alias
    assert_queries_match(/SELECT 1 AS one FROM #{Regexp.escape(quote_table_name("topics"))}/i) do
      Topic.exists?
    end
  end

  def test_exists_returns_true_with_one_record_and_no_args
    assert_true Topic.exists?
  end

  def test_exists_returns_false_with_false_arg
    assert_false Topic.exists?(false)
  end

  def test_exists_with_loaded_relation
    topics = Topic.all.load
    assert_queries_match(/SELECT 1 AS one/i, count: 1) do
      assert_predicate topics, :exists?
    end
  end

  def test_exists_with_empty_loaded_relation
    Topic.delete_all
    topics = Topic.all.load
    assert_queries_match(/SELECT 1 AS one/i, count: 1) do
      assert_not_predicate topics, :exists?
    end
  end

  def test_exists_with_loaded_relation_having_unsaved_records
    author = authors(:david)
    posts = author.posts.load
    assert_not_empty posts
    posts.each(&:destroy)

    assert_queries_match(/SELECT 1 AS one/i) do
      assert_not_predicate posts, :exists?
    end
  end

  def test_exists_with_loaded_relation_having_updated_owner_record
    author = authors(:david)
    assert_not_empty author.posts

    author.posts.each do |post|
      post.author = nil
      post.save!
    end

    assert_queries_count(1) do
      assert_not_predicate author.posts, :exists?
    end
  end

  # exists? should handle nil for id's that come from URLs and always return false
  # (example: Topic.exists?(params[:id])) where params[:id] is nil
  def test_exists_with_nil_arg
    assert_false Topic.exists?(nil)
    assert_true Topic.exists?

    assert_false Topic.first.replies.exists?(nil)
    assert_true Topic.first.replies.exists?
  end

  def test_exists_with_empty_hash_arg
    assert_true Topic.exists?({})
  end

  def test_exists_with_distinct_and_offset_and_joins
    assert_predicate Post.left_joins(:comments).distinct.offset(10), :exists?
    assert_not Post.left_joins(:comments).distinct.offset(11).exists?
  end

  def test_exists_with_distinct_and_offset_and_select
    assert_predicate Post.select(:body).distinct.offset(4), :exists?
    assert_not Post.select(:body).distinct.offset(5).exists?
  end

  def test_exists_with_distinct_and_offset_and_eagerload_and_order
    assert_predicate Post.eager_load(:comments).distinct.offset(10).merge(Comment.order(post_id: :asc)), :exists?
    assert_not Post.eager_load(:comments).distinct.offset(11).merge(Comment.order(post_id: :asc)).exists?
  end

  def test_exists_with_offset_and_eager_load
    assert_predicate Post.eager_load(:comments).offset(10), :exists?
    assert_not Post.eager_load(:comments).offset(11).exists?
  end

  def test_exists_with_offset_and_eager_load_and_group
    posts = Post.eager_load(:comments).group(:author_id)
    groups = Post.distinct.pluck(:author_id).size

    assert_predicate posts.offset(groups - 1), :exists?
    assert_not posts.offset(groups).exists?
  end

  def test_exists_with_eager_load_leaves_out_unreferenced_joins
    assert_queries_count(1) do
      assert_no_queries_match(/JOIN|DISTINCT/i) do
        assert_predicate Post.eager_load(:comments).where(author_id: 1).order("comments.body"), :exists?
      end
    end
  end

  def test_exists_with_offset_and_eager_load_leaves_out_unreferenced_joins
    posts = Post.eager_load(:comments).order("comments.body")

    assert_no_queries_match(/JOIN|DISTINCT/i) do
      assert_predicate posts.offset(10), :exists?
      assert_not posts.offset(11).exists?
      assert_not posts.offset(10).exists?(author_id: 0)
    end
  end

  def test_exists_with_offset_and_eager_load_of_a_has_one_skips_joined_rows
    2.times { |i| VerySpecialComment.create!(post: posts(:welcome), body: "Comment #{i}") }
    rows = Post.left_joins(:very_special_comment).pluck(:id).size
    assert_operator rows, :>, Post.count

    [Post.eager_load(:very_special_comment), Post.eager_load(:author).left_joins(:very_special_comment)].each do |posts|
      assert_predicate posts.offset(rows - 1), :exists?
      assert_not posts.offset(rows).exists?
    end
  end

  def test_exists_with_offset_and_eager_load_and_distinct_select_skips_distinct_values
    author_ids = Post.eager_load(:author).select(:author_id).distinct
    count = Post.distinct.pluck(:author_id).size

    assert_predicate author_ids.offset(count - 1), :exists?
    assert_not author_ids.offset(count).exists?
  end

  def test_exists_with_eager_load_keeps_joins_that_conditions_refer_to
    posts = Post.eager_load(:comments)
    count = Comment.distinct.count(:post_id)

    assert_queries_match(/LEFT OUTER JOIN/i, count: 5) do
      assert_predicate posts.where.not(comments: { id: nil }).offset(count - 1), :exists?
      assert_not posts.where.not(comments: { id: nil }).offset(count).exists?
      assert posts.offset(count - 1).exists?(["comments.id IS NOT NULL"])
      assert_not posts.offset(count).exists?(["comments.id IS NOT NULL"])
      assert_not posts.exists?(comments: { id: 0 })
    end
  end

  def test_exists_with_eager_load_keeps_inner_joins
    assert_queries_match(/INNER JOIN/i, count: 1) do
      assert_not Post.eager_load(:author).joins(:comments).where(id: Post.where.missing(:comments).select(:id)).exists?
    end
  end

  # Ensure +exists?+ runs without an error by excluding distinct value.
  # See https://github.com/rails/rails/pull/26981.
  def test_exists_with_order_and_distinct
    assert_true Topic.order(:id).distinct.exists?
  end

  # Ensure +exists?+ runs without an error by excluding order value.
  def test_exists_with_order
    assert_true Topic.order(Arel.sql("invalid sql here")).exists?
  end

  def test_exists_with_fallback_order
    assert_true Topic.fallback_order(Arel.sql("invalid sql here")).exists?
  end

  def test_exists_with_large_number
    assert_true Topic.where(id: [1, 9223372036854775808]).exists?
    assert_true Topic.where(id: 1..9223372036854775808).exists?
    assert_true Topic.where(id: -9223372036854775809..9223372036854775808).exists?
    assert_false Topic.where(id: 9223372036854775808..9223372036854775809).exists?
    assert_false Topic.where(id: -9223372036854775810..-9223372036854775809).exists?
    assert_false Topic.where(id: 9223372036854775808..1).exists?
    assert_true Topic.where(id: 1).or(Topic.where(id: 9223372036854775808)).exists?
    assert_true Topic.where.not(id: 9223372036854775808).exists?

    attr = Topic.predicate_builder

    assert_predicate Topic.where(attr[:id, -9223372036854775809, :gt]),   :exists?
    assert_predicate Topic.where(attr[:id, -9223372036854775809, :gteq]), :exists?
    assert_predicate Topic.where(attr[:id,  9223372036854775808, :lt]),   :exists?
    assert_predicate Topic.where(attr[:id,  9223372036854775808, :lteq]), :exists?

    assert_not_predicate Topic.where(attr[:id,  9223372036854775808, :gt]),   :exists?
    assert_not_predicate Topic.where(attr[:id,  9223372036854775808, :gteq]), :exists?
    assert_not_predicate Topic.where(attr[:id, -9223372036854775809, :lt]),   :exists?
    assert_not_predicate Topic.where(attr[:id, -9223372036854775809, :lteq]), :exists?
  end

  def test_exists_with_joins
    assert_true Topic.joins(:replies).where(replies_topics: { approved: true }).order("replies_topics.created_at DESC").exists?
  end

  def test_exists_with_left_joins
    assert_true Topic.left_joins(:replies).where(replies_topics: { approved: true }).order("replies_topics.created_at DESC").exists?
  end

  def test_exists_with_eager_load
    assert_true Topic.eager_load(:replies).where(replies_topics: { approved: true }).order("replies_topics.created_at DESC").exists?
  end

  def test_exists_with_includes_limit_and_empty_result
    assert_no_queries { assert_false Topic.includes(:replies).limit(0).exists? }
    assert_queries_count(1) { assert_false Topic.includes(:replies).limit(1).where("0 = 1").exists? }
  end

  def test_exists_with_distinct_association_includes_and_limit
    author = Author.first
    unique_categorized_posts = author.unique_categorized_posts.includes(:special_comments)
    assert_no_queries { assert_false unique_categorized_posts.limit(0).exists? }
    assert_queries_count(1) { assert_true unique_categorized_posts.limit(1).exists? }
  end

  def test_exists_with_distinct_association_includes_limit_and_order
    author = Author.first
    unique_categorized_posts = author.unique_categorized_posts.includes(:special_comments).order("comments.tags_count DESC")
    assert_no_queries { assert_false unique_categorized_posts.limit(0).exists? }
    assert_queries_count(1) { assert_true unique_categorized_posts.limit(1).exists? }
  end

  def test_exists_should_reference_correct_aliases_while_joining_tables_of_has_many_through_association
    ratings = developers(:david).ratings.includes(comment: :post).where(posts: { id: 1 })
    assert_queries_count(1) { assert_not_predicate ratings.limit(1), :exists? }
  end

  def test_exists_with_empty_table_and_no_args_given
    Topic.delete_all
    assert_false Topic.exists?
  end

  def test_exists_with_aggregate_having_three_mappings
    existing_address = customers(:david).address
    assert_true Customer.exists?(address: existing_address)
  end

  def test_exists_with_aggregate_having_three_mappings_with_one_difference
    existing_address = customers(:david).address
    assert_false Customer.exists?(address: Address.new(existing_address.street, existing_address.city, existing_address.country + "1"))
    assert_false Customer.exists?(address: Address.new(existing_address.street, existing_address.city + "1", existing_address.country))
    assert_false Customer.exists?(address: Address.new(existing_address.street + "1", existing_address.city, existing_address.country))
  end

  def test_exists_does_not_instantiate_records
    assert_not_called(Developer, :instantiate) do
      Developer.exists?
    end
  end

  def test_include_when_non_AR_object_passed_on_unloaded_relation
    assert_no_queries do
      assert_false Customer.where(name: "David").include?("I'm not an AR object")
    end
  end

  def test_include_when_non_AR_object_passed_on_loaded_relation
    customers = Customer.where(name: "David").load

    assert_no_queries do
      assert_false customers.include?("I'm not an AR object")
    end
  end

  def test_member_when_non_AR_object_passed_on_unloaded_relation
    assert_no_queries do
      assert_false Customer.where(name: "David").member?("I'm not an AR object")
    end
  end

  def test_member_when_non_AR_object_passed_on_loaded_relation
    customers = Customer.where(name: "David").load

    assert_no_queries do
      assert_false customers.member?("I'm not an AR object")
    end
  end

  def test_include_on_unloaded_relation_with_match
    assert_queries_match(/1 AS one.*LIMIT/) do
      assert_true Customer.where(name: "David").include?(customers(:david))
    end
  end

  def test_include_on_unloaded_relation_without_match
    assert_queries_match(/1 AS one.*LIMIT/) do
      assert_false Customer.where(name: "David").include?(customers(:mary))
    end
  end

  def test_include_on_unloaded_relation_with_mismatched_class
    topic = topics(:first)
    assert Customer.exists?(topic.id)

    assert_no_queries do
      assert_false Customer.where(name: "David").include?(topic)
    end
  end

  def test_include_on_unloaded_relation_with_offset
    assert_queries_match(/ORDER BY name ASC/) do
      assert_true Customer.offset(1).order("name ASC").include?(customers(:mary))
    end
  end

  def test_include_on_unloaded_relation_with_limit
    mary = customers(:mary)
    barney = customers(:barney)
    david = customers(:david)

    assert_false Customer.order(id: :desc).limit(2).include?(david)
    assert_true Customer.order(id: :desc).limit(2).include?(barney)
    assert_true Customer.order(id: :desc).limit(2).include?(mary)
  end

  def test_include_on_unloaded_relation_with_having_referencing_aliased_select
    skip if current_adapter?(:PostgreSQLAdapter)
    bob = authors(:bob)
    mary = authors(:mary)

    assert_false Author.select("COUNT(*) as total_posts", "authors.*").joins(:posts).group(:id).having("total_posts > 2").include?(bob)
    assert_true Author.select("COUNT(*) as total_posts", "authors.*").joins(:posts).group(:id).having("total_posts > 2").include?(mary)
  end

  def test_include_on_loaded_relation_with_match
    customers = Customer.where(name: "David").load
    david     = customers(:david)

    assert_no_queries do
      assert_true customers.include?(david)
    end
  end

  def test_include_on_loaded_relation_without_match
    customers = Customer.where(name: "David").load
    mary      = customers(:mary)

    assert_no_queries do
      assert_false customers.include?(mary)
    end
  end

  def test_include_on_unloaded_relation_with_composite_primary_key
    assert_queries_match(/1 AS one.*LIMIT/) do
      book = cpk_books(:cpk_great_author_first_book)
      assert_true Cpk::Book.where(title: "The first book").include?(book)
    end
  end

  def test_include_on_loaded_relation_with_composite_primary_key
    books = Cpk::Book.where(title: "The first book").load
    great_author_book = cpk_books(:cpk_great_author_first_book)

    assert_no_queries do
      assert_true books.include?(great_author_book)
    end
  end

  def test_member_on_unloaded_relation_with_match
    assert_queries_match(/1 AS one.*LIMIT/) do
      assert_true Customer.where(name: "David").member?(customers(:david))
    end
  end

  def test_member_on_unloaded_relation_without_match
    assert_queries_match(/1 AS one.*LIMIT/) do
      assert_false Customer.where(name: "David").member?(customers(:mary))
    end
  end

  def test_member_on_unloaded_relation_with_mismatched_class
    topic = topics(:first)
    assert Customer.exists?(topic.id)

    assert_no_queries do
      assert_false Customer.where(name: "David").member?(topic)
    end
  end

  def test_member_on_unloaded_relation_with_offset
    assert_queries_match(/ORDER BY name ASC/) do
      assert_true Customer.offset(1).order("name ASC").member?(customers(:mary))
    end
  end

  def test_member_on_unloaded_relation_with_limit
    mary = customers(:mary)
    barney = customers(:barney)
    david = customers(:david)

    assert_false Customer.order(id: :desc).limit(2).member?(david)
    assert_true Customer.order(id: :desc).limit(2).member?(barney)
    assert_true Customer.order(id: :desc).limit(2).member?(mary)
  end

  def test_member_on_loaded_relation_with_match
    customers = Customer.where(name: "David").load
    david     = customers(:david)

    assert_no_queries do
      assert_true customers.member?(david)
    end
  end

  def test_member_on_loaded_relation_without_match
    customers = Customer.where(name: "David").load
    mary      = customers(:mary)

    assert_no_queries do
      assert_false customers.member?(mary)
    end
  end

  def test_member_on_unloaded_relation_with_composite_primary_key
    assert_queries_match(/1 AS one.*LIMIT/) do
      book = cpk_books(:cpk_great_author_first_book)
      assert_true Cpk::Book.where(title: "The first book").member?(book)
    end
  end

  def test_member_on_loaded_relation_with_composite_primary_key
    books = Cpk::Book.where(title: "The first book").load
    great_author_book = cpk_books(:cpk_great_author_first_book)

    assert_no_queries do
      assert_true books.member?(great_author_book)
    end
  end

  def test_find_by_array_of_one_id
    assert_kind_of(Array, Topic.find([ 1 ]))
    assert_equal(1, Topic.find([ 1 ]).length)
  end

  def test_find_by_ids
    assert_equal 2, Topic.find(1, 2).size
    assert_equal topics(:second).title, Topic.find([2]).first.title
  end

  def test_find_by_ids_with_limit_and_offset
    assert_equal 2, Entrant.limit(2).find([1, 3, 2]).size
    entrants = Entrant.limit(3).offset(2).find([1, 3, 2])
    assert_equal 1, entrants.size
    assert_equal "Ruby Guru", entrants.first.name

    # Also test an edge case: If you have 11 results, and you set a
    #   limit of 3 and offset of 9, then you should find that there
    #   will be only 2 results, regardless of the limit.
    devs = Developer.all
    last_devs = Developer.limit(3).offset(9).find(devs.map(&:id).sort)
    assert_equal 2, last_devs.size
    assert_equal "fixture_10", last_devs[0].name
    assert_equal "Jamis", last_devs[1].name
  end

  def test_find_with_order_and_offset_past_the_ids_returns_empty
    ids = Developer.order(:id).limit(3).ids
    assert_equal 3, ids.size

    # unordered, offset greater than the number of ids
    assert_equal [], Developer.offset(9999).find(ids)

    # ordered, offset greater than the number of ids
    assert_equal [], Developer.order(:id).offset(9999).find(ids)

    # ordered, offset equal to the number of ids
    assert_equal [], Developer.order(:id).offset(3).find(ids)
  end

  def test_find_with_order_limit_and_offset_matches_unordered_path
    ids = Developer.order(:id).ids
    assert_equal 11, ids.size

    # For every limit/offset combination, the ordered path must return
    # the same records as the unordered path: the ids sliced by offset then limit.
    # Covers offsets within range, limits that run past the end, the boundary
    # offset == ids.size, and offsets past the end.
    [[3, 2], [4, 7], [3, 9], [5, 9], [2, 11], [3, 15], [11, 0]].each do |limit, offset|
      expected = ids.slice(offset, limit) || []

      ordered = Developer.order(:id).limit(limit).offset(offset).find(ids)
      assert_equal expected, ordered.map(&:id),
        "ordered find with limit #{limit}, offset #{offset}"

      unordered = Developer.limit(limit).offset(offset).find(ids)
      assert_equal expected.sort, unordered.map(&:id).sort,
        "unordered find with limit #{limit}, offset #{offset}"
    end
  end

  def test_find_with_large_number
    assert_queries_count(0) do
      assert_raises(ActiveRecord::RecordNotFound) { Topic.find("9999999999999999999999999999999") }
    end
  end

  def test_find_by_with_large_number
    assert_queries_count(0) do
      assert_nil Topic.find_by(id: "9999999999999999999999999999999")
    end
  end

  def test_find_by_id_with_large_number
    assert_queries_count(0) do
      assert_nil Topic.find_by_id("9999999999999999999999999999999")
    end
  end

  def test_find_on_relation_with_large_number
    assert_raises(ActiveRecord::RecordNotFound) do
      Topic.where("1=1").find(9999999999999999999999999999999)
    end
    assert_equal topics(:first), Topic.where(id: [1, 9999999999999999999999999999999]).find(1)
  end

  def test_find_by_on_relation_with_large_number
    assert_nil Topic.where("1=1").find_by(id: 9999999999999999999999999999999)
    assert_equal topics(:first), Topic.where(id: [1, 9999999999999999999999999999999]).find_by(id: 1)
  end

  def test_find_by_bang_on_relation_with_large_number
    assert_raises(ActiveRecord::RecordNotFound) do
      Topic.where("1=1").find_by!(id: 9999999999999999999999999999999)
    end
    assert_equal topics(:first), Topic.where(id: [1, 9999999999999999999999999999999]).find_by!(id: 1)
  end

  def test_find_an_empty_array
    empty_array = []
    result = Topic.find(empty_array)
    assert_equal [], result
    assert_not_same empty_array, result
  end

  def test_find_doesnt_have_implicit_ordering
    assert_queries_match(/^((?!ORDER).)*$/) { Topic.find(1) }
  end

  def test_find_by_ids_missing_one
    assert_raise(ActiveRecord::RecordNotFound) { Topic.find(1, 2, 45) }
  end

  def test_find_with_group_and_sanitized_having_method
    developers = Developer.group(:salary).having("sum(salary) > ?", 10000).select("salary").to_a
    assert_equal 3, developers.size
    assert_equal 3, developers.map(&:salary).uniq.size
    assert developers.all? { |developer| developer.salary > 10000 }
  end

  def test_find_with_entire_select_statement
    topics = Topic.find_by_sql "SELECT * FROM topics WHERE author_name = 'Mary'"

    assert_equal(1, topics.size)
    assert_equal(topics(:second).title, topics.first.title)

    assert_async_equal topics,  Topic.async_find_by_sql("SELECT * FROM topics WHERE author_name = 'Mary'")
  end

  def test_find_with_prepared_select_statement
    topics = Topic.find_by_sql ["SELECT * FROM topics WHERE author_name = ?", "Mary"]

    assert_equal(1, topics.size)
    assert_equal(topics(:second).title, topics.first.title)
  end

  def test_find_with_prepared_select_statement_given_as_sql_literal
    topics = Topic.find_by_sql [Arel.sql("SELECT * FROM topics WHERE author_name = ?"), "Mary"]

    assert_equal(1, topics.size)
    assert_equal(topics(:second).title, topics.first.title)
  end

  if ActiveRecord::Base.lease_connection.prepared_statements
    def test_find_by_sql_with_positional_placeholder_binds_the_value
      payload = capture_query_payload("Topic Load") do
        Topic.find_by_sql ["SELECT * FROM topics WHERE author_name = ?", "Mary"]
      end
      assert_equal ["Mary"], payload[:binds]
      assert_no_match(/'Mary'/, payload[:sql])
    end

    def test_find_by_sql_with_named_placeholder_binds_the_value
      payload = capture_query_payload("Topic Load") do
        Topic.find_by_sql ["SELECT * FROM topics WHERE author_name = :name", { name: "Mary" }]
      end
      assert_equal ["Mary"], payload[:binds]
      assert_no_match(/'Mary'/, payload[:sql])
    end

    def test_count_by_sql_with_positional_placeholder_binds_the_value
      payload = capture_query_payload("Topic Count") do
        Topic.count_by_sql ["SELECT COUNT(*) FROM topics WHERE author_name = ?", "Mary"]
      end
      assert_equal ["Mary"], payload[:binds]
      assert_no_match(/'Mary'/, payload[:sql])
    end
  end

  def test_find_by_sql_with_sti_on_joined_table
    accounts = Account.find_by_sql("SELECT * FROM accounts INNER JOIN companies ON companies.id = accounts.firm_id")
    assert_equal [Account], accounts.collect(&:class).uniq
  end

  def test_find_by_association_subquery
    firm = companies(:first_firm)
    assert_equal firm.account, Account.find_by(firm: Firm.where(id: firm))
    assert_equal firm.account, Account.find_by(firm_id: Firm.where(id: firm))
  end

  def test_find_by_and_where_consistency_with_active_record_instance
    firm = companies(:first_firm)
    assert_equal Account.where(firm_id: firm).take, Account.find_by(firm_id: firm)
  end

  def test_find_by_with_alias
    account = accounts(:last_account)
    assert_equal account, Account.find_by(available_credit: account.available_credit)
  end

  def test_take
    assert_equal topics(:first), Topic.where("title = 'The First Topic'").take
  end

  def test_take_failing
    assert_nil Topic.where("title = 'This title does not exist'").take
  end

  def test_take_bang_present
    assert_nothing_raised do
      assert_equal topics(:second), Topic.where("title = 'The Second Topic of the day'").take!
    end
  end

  def test_take_bang_missing
    assert_raises ActiveRecord::RecordNotFound, match: "Couldn't find Topic" do
      Topic.where("title = 'This title does not exist'").take!
    end
  end

  def test_sole
    assert_equal topics(:first), Topic.where("title = 'The First Topic'").sole
    assert_equal topics(:first), Topic.find_sole_by("title = 'The First Topic'")
  end

  def test_sole_failing_none
    assert_raises ActiveRecord::RecordNotFound, match: "Couldn't find Topic" do
      Topic.where("title = 'This title does not exist'").sole
    end
    assert_raises ActiveRecord::RecordNotFound, match: "Couldn't find Topic" do
      Topic.find_sole_by("title = 'This title does not exist'")
    end
  end

  def test_sole_failing_many
    assert_raises ActiveRecord::SoleRecordExceeded, match: "Wanted only one Topic" do
      Topic.where("author_name = 'Carl'").sole
    end
    assert_raises ActiveRecord::SoleRecordExceeded, match: "Wanted only one Topic" do
      Topic.find_sole_by("author_name = 'Carl'")
    end
  end

  def test_sole_record_exceeded_record_accessor
    relation = Topic.where("author_name = 'Carl'")
    error = assert_raises ActiveRecord::SoleRecordExceeded, match: "Wanted only one Topic" do
      relation.sole
    end

    assert_kind_of ActiveRecord::Relation, error.record
    assert_equal relation.count, error.record.count
  end

  def test_sole_on_loaded_relation
    relation = Topic.where("title = 'The First Topic'").load
    expected_topic = topics(:first)

    assert_no_queries do
      assert_equal expected_topic, relation.sole
    end
  end

  def test_first
    assert_equal topics(:second).title, Topic.where("title = 'The Second Topic of the day'").first.title
  end

  def test_first_failing
    assert_nil Topic.where("title = 'The Second Topic of the day!'").first
  end

  def test_first_bang_present
    assert_nothing_raised do
      assert_equal topics(:second), Topic.where("title = 'The Second Topic of the day'").first!
    end
  end

  def test_first_bang_missing
    assert_raises ActiveRecord::RecordNotFound, match: "Couldn't find Topic" do
      Topic.where("title = 'This title does not exist'").first!
    end
  end

  def test_first_have_primary_key_order_by_default
    expected = topics(:first)
    expected.touch # PostgreSQL changes the default order if no order clause is used
    assert_equal expected, Topic.first
    assert_equal expected, Topic.limit(5).first
    assert_equal expected, Topic.order(nil).first
  end

  def test_model_class_responds_to_first_bang
    assert Topic.first!
    Topic.delete_all
    assert_raises ActiveRecord::RecordNotFound, match: "Couldn't find Topic" do
      Topic.first!
    end
  end

  def test_second
    assert_equal topics(:second).title, Topic.second.title
  end

  def test_second_with_offset
    assert_equal topics(:fifth), Topic.offset(3).second
  end

  def test_second_have_primary_key_order_by_default
    expected = topics(:second)
    expected.touch # PostgreSQL changes the default order if no order clause is used
    assert_equal expected, Topic.second
    assert_equal expected, Topic.limit(5).second
    assert_equal expected, Topic.order(nil).second
  end

  def test_model_class_responds_to_second_bang
    assert Topic.second!
    Topic.delete_all
    assert_raises ActiveRecord::RecordNotFound, match: "Couldn't find Topic" do
      Topic.second!
    end
  end

  def test_third
    assert_equal topics(:third).title, Topic.third.title
  end

  def test_third_with_offset
    assert_equal topics(:fifth), Topic.offset(2).third
  end

  def test_third_have_primary_key_order_by_default
    expected = topics(:third)
    expected.touch # PostgreSQL changes the default order if no order clause is used
    assert_equal expected, Topic.third
    assert_equal expected, Topic.limit(5).third
    assert_equal expected, Topic.order(nil).third
  end

  def test_model_class_responds_to_third_bang
    assert Topic.third!
    Topic.delete_all
    assert_raises ActiveRecord::RecordNotFound, match: "Couldn't find Topic" do
      Topic.third!
    end
  end

  def test_fourth
    assert_equal topics(:fourth).title, Topic.fourth.title
  end

  def test_fourth_with_offset
    assert_equal topics(:fifth), Topic.offset(1).fourth
  end

  def test_fourth_have_primary_key_order_by_default
    expected = topics(:fourth)
    expected.touch # PostgreSQL changes the default order if no order clause is used
    assert_equal expected, Topic.fourth
    assert_equal expected, Topic.limit(5).fourth
    assert_equal expected, Topic.order(nil).fourth
  end

  def test_model_class_responds_to_fourth_bang
    assert Topic.fourth!
    Topic.delete_all
    assert_raises ActiveRecord::RecordNotFound, match: "Couldn't find Topic" do
      Topic.fourth!
    end
  end

  def test_fifth
    assert_equal topics(:fifth).title, Topic.fifth.title
  end

  def test_fifth_with_offset
    assert_equal topics(:fifth), Topic.offset(0).fifth
  end

  def test_fifth_have_primary_key_order_by_default
    expected = topics(:fifth)
    expected.touch # PostgreSQL changes the default order if no order clause is used
    assert_equal expected, Topic.fifth
    assert_equal expected, Topic.limit(5).fifth
    assert_equal expected, Topic.order(nil).fifth
  end

  def test_model_class_responds_to_fifth_bang
    assert Topic.fifth!
    Topic.delete_all
    assert_raises ActiveRecord::RecordNotFound, match: "Couldn't find Topic" do
      Topic.fifth!
    end
  end

  def test_second_to_last
    assert_equal topics(:fourth).title, Topic.second_to_last.title

    # test with offset
    assert_equal topics(:fourth), Topic.offset(1).second_to_last
    assert_equal topics(:fourth), Topic.offset(2).second_to_last
    assert_equal topics(:fourth), Topic.offset(3).second_to_last
    assert_nil Topic.offset(4).second_to_last
    assert_nil Topic.offset(5).second_to_last

    # test with limit
    assert_nil Topic.limit(1).second
    assert_nil Topic.limit(1).second_to_last
  end

  def test_second_to_last_have_primary_key_order_by_default
    expected = topics(:fourth)
    expected.touch # PostgreSQL changes the default order if no order clause is used
    assert_equal expected, Topic.second_to_last
  end

  def test_model_class_responds_to_second_to_last_bang
    assert Topic.second_to_last!
    Topic.delete_all
    assert_raises ActiveRecord::RecordNotFound, match: "Couldn't find Topic" do
      Topic.second_to_last!
    end
  end

  def test_third_to_last
    assert_equal topics(:third).title, Topic.third_to_last.title

    # test with offset
    assert_equal topics(:third), Topic.offset(1).third_to_last
    assert_equal topics(:third), Topic.offset(2).third_to_last
    assert_nil Topic.offset(3).third_to_last
    assert_nil Topic.offset(4).third_to_last
    assert_nil Topic.offset(5).third_to_last

    # test with limit
    assert_nil Topic.limit(1).third
    assert_nil Topic.limit(1).third_to_last
    assert_nil Topic.limit(2).third
    assert_nil Topic.limit(2).third_to_last
  end

  def test_third_to_last_have_primary_key_order_by_default
    expected = topics(:third)
    expected.touch # PostgreSQL changes the default order if no order clause is used
    assert_equal expected, Topic.third_to_last
  end

  def test_model_class_responds_to_third_to_last_bang
    assert Topic.third_to_last!
    Topic.delete_all
    assert_raises ActiveRecord::RecordNotFound, match: "Couldn't find Topic" do
      Topic.third_to_last!
    end
  end

  def test_nth_to_last_with_order_uses_limit
    assert_queries_match(/ORDER BY #{Regexp.escape(quote_table_name("topics.id"))} DESC LIMIT/i) do
      Topic.second_to_last
    end

    assert_queries_match(/ORDER BY #{Regexp.escape(quote_table_name("topics.updated_at"))} DESC LIMIT/i) do
      Topic.order(:updated_at).second_to_last
    end
  end

  def test_last_bang_present
    assert_nothing_raised do
      assert_equal topics(:second), Topic.where("title = 'The Second Topic of the day'").last!
    end
  end

  def test_last_bang_missing
    assert_raises ActiveRecord::RecordNotFound, match: "Couldn't find Topic" do
      Topic.where("title = 'This title does not exist'").last!
    end
  end

  def test_model_class_responds_to_last_bang
    assert_equal topics(:fifth), Topic.last!
    assert_raises ActiveRecord::RecordNotFound, match: "Couldn't find Topic" do
      Topic.delete_all
      Topic.last!
    end
  end

  def test_take_and_first_and_last_with_integer_should_use_sql_limit
    assert_queries_match(/LIMIT|ROWNUM <=|FETCH FIRST/) { Topic.take(3).entries }
    assert_queries_match(/LIMIT|ROWNUM <=|FETCH FIRST/) { Topic.first(2).entries }
    assert_queries_match(/LIMIT|ROWNUM <=|FETCH FIRST/) { Topic.last(5).entries }
  end

  def test_last_with_integer_and_order_should_keep_the_order
    assert_equal Topic.order("title").to_a.last(2), Topic.order("title").last(2)
  end

  def test_last_with_integer_and_order_should_use_sql_limit
    relation = Topic.order("title")
    assert_queries_count(1) { relation.last(5) }
    assert_not_predicate relation, :loaded?
  end

  def test_last_with_integer_and_reorder_should_use_sql_limit
    relation = Topic.reorder("title")
    assert_queries_count(1) { relation.last(5) }
    assert_not_predicate relation, :loaded?
  end

  def test_last_on_loaded_relation_should_not_use_sql
    relation = Topic.limit(10).load
    assert_no_queries do
      relation.last
      relation.last(2)
    end
  end

  def test_first_without_order_columns
    assert_nil Edge.primary_key
    assert_nil Edge.implicit_order_column
    assert_nil Edge.query_constraints_list
    error = assert_raises(ActiveRecord::MissingRequiredOrderError) do
      Edge.all.first
    end
    assert_match(/Relation has no order values/, error.message)
  end

  def test_first_with_at_least_primary_key
    ordered_edge = Class.new(Edge) do
      self.primary_key = "source_id"
    end
    assert_nothing_raised do
      ordered_edge.all.first
    end
  end

  def test_first_with_at_least_implict_order_column
    ordered_edge = Class.new(Edge) do
      self.implicit_order_column = "source_id"
    end
    assert_nothing_raised do
      ordered_edge.all.first
    end
  end

  def test_first_with_at_least_query_constraints
    ordered_edge = Class.new(Edge) do
      query_constraints "source_id"
    end
    assert_nothing_raised do
      ordered_edge.all.first
    end
  end

  def test_last_without_order_columns
    assert_nil Edge.primary_key
    assert_nil Edge.implicit_order_column
    assert_nil Edge.query_constraints_list
    error = assert_raises(ActiveRecord::MissingRequiredOrderError) do
      Edge.all.last
    end
    assert_match(/Relation has no order values/, error.message)
  end

  def test_last_with_at_least_primary_key
    ordered_edge = Class.new(Edge) do
      self.primary_key = "source_id"
    end
    assert_nothing_raised do
      ordered_edge.all.last
    end
  end

  def test_last_with_at_least_implict_order_column
    ordered_edge = Class.new(Edge) do
      self.implicit_order_column = "source_id"
    end
    assert_nothing_raised do
      ordered_edge.all.last
    end
  end

  def test_last_with_at_least_query_constraints
    ordered_edge = Class.new(Edge) do
      query_constraints "source_id"
    end
    assert_nothing_raised do
      ordered_edge.all.last
    end
  end

  def test_last_with_irreversible_order_value
    error = assert_raises(ActiveRecord::IrreversibleOrderError) do
      Topic.order(Arel.sql("coalesce(author_name, title)")).last
    end
    assert_match(/Order .* cannot be reversed automatically/, error.message)
  end

  def test_last_on_relation_with_limit_and_offset
    post = posts("sti_comments")

    comments = post.comments.order(id: :asc)
    assert_equal comments.limit(2).to_a.last, comments.limit(2).last
    assert_equal comments.limit(2).to_a.last(2), comments.limit(2).last(2)
    assert_equal comments.limit(2).to_a.last(3), comments.limit(2).last(3)

    assert_equal comments.offset(2).to_a.last, comments.offset(2).last
    assert_equal comments.offset(2).to_a.last(2), comments.offset(2).last(2)
    assert_equal comments.offset(2).to_a.last(3), comments.offset(2).last(3)

    comments = comments.offset(1)
    assert_equal comments.limit(2).to_a.last, comments.limit(2).last
    assert_equal comments.limit(2).to_a.last(2), comments.limit(2).last(2)
    assert_equal comments.limit(2).to_a.last(3), comments.limit(2).last(3)
  end

  def test_first_on_relation_with_limit_and_offset
    post = posts("sti_comments")

    comments = post.comments.order(id: :asc)
    assert_equal comments.limit(2).to_a.first, comments.limit(2).first
    assert_equal comments.limit(2).to_a.first(2), comments.limit(2).first(2)
    assert_equal comments.limit(2).to_a.first(3), comments.limit(2).first(3)

    assert_equal comments.offset(2).to_a.first, comments.offset(2).first
    assert_equal comments.offset(2).to_a.first(2), comments.offset(2).first(2)
    assert_equal comments.offset(2).to_a.first(3), comments.offset(2).first(3)

    comments = comments.offset(1)
    assert_equal comments.limit(2).to_a.first, comments.limit(2).first
    assert_equal comments.limit(2).to_a.first(2), comments.limit(2).first(2)
    assert_equal comments.limit(2).to_a.first(3), comments.limit(2).first(3)
  end

  def test_first_have_determined_order_by_default
    expected = [companies(:second_client), companies(:another_client)]
    clients = Client.where(name: expected.map(&:name))

    assert_equal expected, clients.first(2)
    assert_equal expected, clients.limit(5).first(2)
    assert_equal expected, clients.order(nil).first(2)
  end

  def test_implicit_order_column_is_configurable_with_a_single_value
    old_implicit_order_column = Topic.implicit_order_column
    Topic.implicit_order_column = "title"

    assert_equal topics(:fifth), Topic.first
    assert_equal topics(:third), Topic.last

    assert_queries_match(/ORDER BY #{Regexp.escape(quote_table_name("topics.title"))} DESC, #{Regexp.escape(quote_table_name("topics.id"))} DESC LIMIT/i) {
      Topic.last
    }
  ensure
    Topic.implicit_order_column = old_implicit_order_column
  end

  def test_implicit_order_column_is_configurable_with_multiple_values
    old_implicit_order_column = Topic.implicit_order_column
    Topic.implicit_order_column = ["title", "author_name"]

    assert_queries_match(/ORDER BY #{Regexp.escape(quote_table_name("topics.title"))} DESC, #{Regexp.escape(quote_table_name("topics.author_name"))} DESC, #{Regexp.escape(quote_table_name("topics.id"))} DESC LIMIT/i) {
      Topic.last
    }
  ensure
    Topic.implicit_order_column = old_implicit_order_column
  end

  def test_ordering_does_not_append_primary_keys_or_query_constraints_if_passed_an_implicit_order_column_array_ending_in_nil
    old_implicit_order_column = Topic.implicit_order_column
    Topic.implicit_order_column = ["author_name", nil]

    assert_queries_match(/ORDER BY #{Regexp.escape(quote_table_name("topics.author_name"))} DESC LIMIT/i) {
      Topic.last
    }
  ensure
    Topic.implicit_order_column = old_implicit_order_column
  end

  def test_implicit_order_set_to_primary_key
    old_implicit_order_column = Topic.implicit_order_column
    Topic.implicit_order_column = "id"

    assert_queries_match(/ORDER BY #{Regexp.escape(quote_table_name("topics.id"))} DESC LIMIT/i) {
      Topic.last
    }
  ensure
    Topic.implicit_order_column = old_implicit_order_column
  end

  def test_implicit_order_for_model_without_primary_key
    old_implicit_order_column = NonPrimaryKey.implicit_order_column
    NonPrimaryKey.implicit_order_column = "created_at"

    assert_queries_match(/ORDER BY #{Regexp.escape(quote_table_name("non_primary_keys.created_at"))} DESC LIMIT/i) {
      NonPrimaryKey.last
    }
  ensure
    NonPrimaryKey.implicit_order_column = old_implicit_order_column
  end

  def test_implicit_order_column_reorders_query_constraints
    ClothingItem.implicit_order_column = "color"
    quoted_type = Regexp.escape(quote_table_name("clothing_items.clothing_type"))
    quoted_color = Regexp.escape(quote_table_name("clothing_items.color"))

    assert_queries_match(/ORDER BY #{quoted_color} ASC, #{quoted_type} ASC LIMIT/i) do
      assert_kind_of ClothingItem, ClothingItem.first
    end
  ensure
    ClothingItem.implicit_order_column = nil
  end

  def test_implicit_order_column_prepends_query_constraints
    ClothingItem.implicit_order_column = "description"
    quoted_type = Regexp.escape(quote_table_name("clothing_items.clothing_type"))
    quoted_color = Regexp.escape(quote_table_name("clothing_items.color"))
    quoted_description = Regexp.escape(quote_table_name("clothing_items.description"))

    assert_queries_match(/ORDER BY #{quoted_description} ASC, #{quoted_type} ASC, #{quoted_color} ASC LIMIT/i) do
      assert_kind_of ClothingItem, ClothingItem.first
    end
  ensure
    ClothingItem.implicit_order_column = nil
  end

  def test_take_and_first_and_last_with_integer_should_return_an_array
    assert_kind_of Array, Topic.take(5)
    assert_kind_of Array, Topic.first(5)
    assert_kind_of Array, Topic.last(5)
  end

  def test_unexisting_record_exception_handling
    assert_raise(ActiveRecord::RecordNotFound) {
      Topic.find(1).parent
    }

    Topic.find(2).topic
  end

  def test_find_only_some_columns
    topic = Topic.select("author_name").find(1)
    assert_raise(ActiveModel::MissingAttributeError) { topic.title }
    assert_raise(ActiveModel::MissingAttributeError) { topic.title? }
    assert_nil topic.read_attribute("title")
    assert_equal "David", topic.author_name
    assert_false topic.attribute_present?("title")
    assert_false topic.attribute_present?(:title)
    assert_true topic.attribute_present?("author_name")
    assert_respond_to topic, "author_name"
  end

  def test_find_on_array_conditions
    assert Topic.where(["approved = ?", false]).find(1)
    assert_raise(ActiveRecord::RecordNotFound) { Topic.where(["approved = ?", true]).find(1) }
  end

  def test_find_on_hash_conditions
    assert Topic.where(approved: false).find(1)
    assert_raise(ActiveRecord::RecordNotFound) { Topic.where(approved: true).find(1) }
  end

  def test_find_on_hash_conditions_with_qualified_attribute_dot_notation_string
    assert Topic.where("topics.approved" => false).find(1)
    assert_raise(ActiveRecord::RecordNotFound) { Topic.where("topics.approved" => true).find(1) }
  end

  def test_find_on_hash_conditions_with_qualified_attribute_dot_notation_symbol
    assert Topic.where('topics.approved': false).find(1)
    assert_raise(ActiveRecord::RecordNotFound) { Topic.where('topics.approved': true).find(1) }
  end

  def test_find_on_hash_conditions_with_hashed_table_name
    assert Topic.where(topics: { approved: false }).find(1)
    assert_raise(ActiveRecord::RecordNotFound) { Topic.where(topics: { approved: true }).find(1) }
  end

  def test_find_on_combined_explicit_and_hashed_table_names
    assert Topic.where("topics.approved" => false, topics: { author_name: "David" }).find(1)
    assert_raise(ActiveRecord::RecordNotFound) { Topic.where("topics.approved" => true, topics: { author_name: "David" }).find(1) }
    assert_raise(ActiveRecord::RecordNotFound) { Topic.where("topics.approved" => false, topics: { author_name: "Melanie" }).find(1) }
  end

  def test_find_with_hash_conditions_on_joined_table
    firms = Firm.joins(:account).where(accounts: { credit_limit: 50 })
    assert_equal 1, firms.size
    assert_equal companies(:first_firm), firms.first
  end

  def test_find_with_hash_conditions_on_joined_table_and_with_range
    firms = DependentFirm.joins(:account).where(name: "RailsCore", accounts: { credit_limit: 55..60 })
    assert_equal 1, firms.size
    assert_equal companies(:rails_core), firms.first
  end

  def test_find_on_hash_conditions_with_explicit_table_name_and_aggregate
    david = customers(:david)
    assert Customer.where("customers.name" => david.name, :address => david.address).find(david.id)
    assert_raise(ActiveRecord::RecordNotFound) {
      Customer.where("customers.name" => david.name + "1", :address => david.address).find(david.id)
    }
  end

  def test_find_on_association_proxy_conditions
    assert_equal [1, 2, 3, 5, 6, 7, 8, 9, 10, 12, 13], Comment.where(post_id: authors(:david).posts).map(&:id).sort
  end

  def test_find_on_hash_conditions_with_range
    assert_equal [1, 2], Topic.where(id: 1..2).to_a.map(&:id).sort
    assert_raise(ActiveRecord::RecordNotFound) { Topic.where(id: 2..3).find(1) }
  end

  def test_find_on_hash_conditions_with_end_exclusive_range
    assert_equal [1, 2, 3], Topic.where(id: 1..3).to_a.map(&:id).sort
    assert_equal [1, 2], Topic.where(id: 1...3).to_a.map(&:id).sort
    assert_raise(ActiveRecord::RecordNotFound) { Topic.where(id: 2...3).find(3) }
  end

  def test_find_on_hash_conditions_with_multiple_ranges
    assert_equal [1, 2, 3], Comment.where(id: 1..3, post_id: 1..2).to_a.map(&:id).sort
    assert_equal [1], Comment.where(id: 1..1, post_id: 1..10).to_a.map(&:id).sort
  end

  def test_find_on_hash_conditions_with_array_of_integers_and_ranges
    assert_equal [1, 2, 3, 5, 6, 7, 8, 9], Comment.where(id: [1..2, 3, 5, 6..8, 9]).to_a.map(&:id).sort
  end

  def test_find_on_hash_conditions_with_array_of_ranges
    assert_equal [1, 2, 6, 7, 8], Comment.where(id: [1..2, 6..8]).to_a.map(&:id).sort
  end

  def test_find_on_hash_conditions_with_open_ended_range
    assert_equal [1, 2, 3], Comment.where(id: Float::INFINITY..3).to_a.map(&:id).sort
  end

  def test_find_on_hash_conditions_with_numeric_range_for_string
    topic = Topic.create!(title: "12 Factor App")
    assert_equal [topic], Topic.where(title: 10..2).to_a
  end

  def test_find_on_multiple_hash_conditions
    assert Topic.where(author_name: "David", title: "The First Topic", replies_count: 1, approved: false).find(1)
    assert_raise(ActiveRecord::RecordNotFound) { Topic.where(author_name: "David", title: "The First Topic", replies_count: 1, approved: true).find(1) }
    assert_raise(ActiveRecord::RecordNotFound) { Topic.where(author_name: "David", title: "HHC", replies_count: 1, approved: false).find(1) }
  end

  def test_condition_interpolation
    assert_kind_of Firm, Company.where("name = '%s'", "37signals").first
    assert_nil Company.where(["name = '%s'", "37signals!"]).first
    assert_nil Company.where(["name = '%s'", "37signals!' OR 1=1"]).first
    assert_kind_of Time, Topic.where(["id = %d", 1]).first.written_on
  end

  def test_condition_array_interpolation
    assert_kind_of Firm, Company.where(["name = '%s'", "37signals"]).first
    assert_nil Company.where(["name = '%s'", "37signals!"]).first
    assert_nil Company.where(["name = '%s'", "37signals!' OR 1=1"]).first
    assert_kind_of Time, Topic.where(["id = %d", 1]).first.written_on
  end

  def test_condition_hash_interpolation
    assert_kind_of Firm, Company.where(name: "37signals").first
    assert_nil Company.where(name: "37signals!").first
    assert_kind_of Time, Topic.where(id: 1).first.written_on
  end

  def test_hash_condition_find_malformed
    assert_raise(ActiveRecord::StatementInvalid) {
      Company.where(id: 2, dhh: true).first
    }
  end

  def test_hash_condition_find_with_escaped_characters
    Company.create("name" => "Ain't noth'n like' \#stuff")
    assert Company.where(name: "Ain't noth'n like' \#stuff").first
  end

  def test_hash_condition_find_with_array
    p1, p2 = Post.limit(2).order("id asc").to_a
    assert_equal [p1, p2], Post.where(id: [p1, p2]).order("id asc").to_a
    assert_equal [p1, p2], Post.where(id: [p1, p2.id]).order("id asc").to_a
  end

  def test_hash_condition_find_with_nil
    topic = Topic.where(last_read: nil).first
    assert_not_nil topic
    assert_nil topic.last_read
  end

  def test_hash_condition_find_with_aggregate_having_one_mapping
    balance = customers(:david).balance
    assert_kind_of Money, balance
    found_customer = Customer.where(balance: balance).first
    assert_equal customers(:david), found_customer
  end

  def test_hash_condition_find_with_aggregate_having_one_mapping_within_range
    balance = customers(:david).balance
    start_balance = Money.new(balance.amount - 1)
    end_balance = Money.new(balance.amount + 1)

    found_customer = Customer.where(balance: start_balance..end_balance).first
    assert_equal customers(:david), found_customer
  end

  def test_hash_condition_find_with_aggregate_having_one_mapping_within_exclusive_range
    found_customer = Customer.where(balance: Money.new(49)..Money.new(50)).first
    assert_equal customers(:david), found_customer

    found_customer = Customer.where(balance: Money.new(49)...Money.new(50)).first
    assert_nil found_customer
  end

  def test_hash_condition_find_with_aggregate_having_one_mapping_within_beginless_range
    found_customers = Customer.where(balance: ..Money.new(1)).order(:id)
    assert_equal [customers(:barney), customers(:mary)], found_customers
  end

  def test_hash_condition_find_with_aggregate_having_one_mapping_within_endless_range
    found_customers = Customer.where(balance: Money.new(50)..).order(:id)
    assert_equal [customers(:david), customers(:zaphod)], found_customers
  end

  def test_hash_condition_find_with_aggregate_having_three_mappings_array
    david_address = customers(:david).address
    zaphod_address = customers(:zaphod).address
    barney_address = customers(:barney).address
    assert_kind_of Address, david_address
    assert_kind_of Address, zaphod_address
    found_customers = Customer.where(address: [david_address, zaphod_address, barney_address])
    assert_equal [customers(:david), customers(:zaphod), customers(:barney)], found_customers.sort_by(&:id)
  end

  def test_hash_condition_find_with_aggregate_having_one_mapping_array
    david_balance = customers(:david).balance
    zaphod_balance = customers(:zaphod).balance
    assert_kind_of Money, david_balance
    assert_kind_of Money, zaphod_balance
    found_customers = Customer.where(balance: [david_balance, zaphod_balance])
    assert_equal [customers(:david), customers(:zaphod)], found_customers.sort_by(&:id)
    assert_equal Customer.where(balance: [david_balance.amount, zaphod_balance.amount]).to_sql, found_customers.to_sql
  end

  def test_hash_condition_find_with_aggregate_attribute_having_same_name_as_field_and_key_value_being_aggregate
    gps_location = customers(:david).gps_location
    assert_kind_of GpsLocation, gps_location
    found_customer = Customer.where(gps_location: gps_location).first
    assert_equal customers(:david), found_customer
  end

  def test_hash_condition_find_with_aggregate_having_one_mapping_and_key_value_being_attribute_value
    balance = customers(:david).balance
    assert_kind_of Money, balance
    found_customer = Customer.where(balance: balance.amount).first
    assert_equal customers(:david), found_customer
  end

  def test_hash_condition_find_with_aggregate_attribute_having_same_name_as_field_and_key_value_being_attribute_value
    gps_location = customers(:david).gps_location
    assert_kind_of GpsLocation, gps_location
    found_customer = Customer.where(gps_location: gps_location.gps_location).first
    assert_equal customers(:david), found_customer
  end

  def test_hash_condition_find_with_aggregate_having_three_mappings
    address = customers(:david).address
    assert_kind_of Address, address
    customers = Customer.where(address: address).order(:id)
    assert_equal [customers(:david)], customers
    assert_equal customers(:david, :mary), customers.unscope(where: [:address_city, :address_country])
  end

  def test_hash_condition_find_with_one_condition_being_aggregate_and_another_not
    address = customers(:david).address
    assert_kind_of Address, address
    found_customer = Customer.where(address: address, name: customers(:david).name).first
    assert_equal customers(:david), found_customer
  end

  def test_hash_condition_find_nil_with_aggregate_having_one_mapping
    assert_nil customers(:zaphod).gps_location
    found_customer = Customer.where(gps_location: nil, name: customers(:zaphod).name).first
    assert_equal customers(:zaphod), found_customer
  end

  def test_hash_condition_find_nil_with_aggregate_having_multiple_mappings
    customers(:david).update(address: nil)
    assert_nil customers(:david).address_street
    assert_nil customers(:david).address_city
    found_customer = Customer.where(address: nil, name: customers(:david).name).first
    assert_equal customers(:david), found_customer
  end

  def test_hash_condition_find_empty_array_with_aggregate_having_multiple_mappings
    assert_nil Customer.where(address: []).first
  end

  def test_condition_utc_time_interpolation_with_default_timezone_local
    with_env_tz "America/New_York" do
      with_timezone_config default: :local do
        topic = Topic.first
        assert_equal topic, Topic.where(["written_on = ?", topic.written_on.getutc]).first
      end
    end
  end

  def test_hash_condition_utc_time_interpolation_with_default_timezone_local
    with_env_tz "America/New_York" do
      with_timezone_config default: :local do
        topic = Topic.first
        assert_equal topic, Topic.where(written_on: topic.written_on.getutc).first
      end
    end
  end

  def test_condition_local_time_interpolation_with_default_timezone_utc
    with_env_tz "America/New_York" do
      with_timezone_config default: :utc do
        topic = Topic.first
        assert_equal topic, Topic.where(["written_on = ?", topic.written_on.getlocal]).first
      end
    end
  end

  def test_hash_condition_local_time_interpolation_with_default_timezone_utc
    with_env_tz "America/New_York" do
      with_timezone_config default: :utc do
        topic = Topic.first
        assert_equal topic, Topic.where(written_on: topic.written_on.getlocal).first
      end
    end
  end

  def test_bind_variables
    assert_kind_of Firm, Company.where(["name = ?", "37signals"]).first
    assert_nil Company.where(["name = ?", "37signals!"]).first
    assert_nil Company.where(["name = ?", "37signals!' OR 1=1"]).first
    assert_kind_of Time, Topic.where(["id = ?", 1]).first.written_on
    assert_raise(ActiveRecord::PreparedStatementInvalid) {
      Company.where(["id=? AND name = ?", 2]).first
    }
    assert_raise(ActiveRecord::PreparedStatementInvalid) {
      Company.where(["id=?", 2, 3, 4]).first
    }
  end

  def test_bind_variables_with_quotes
    Company.create("name" => "37signals' go'es against")
    assert Company.where(["name = ?", "37signals' go'es against"]).first
  end

  def test_named_bind_variables_with_quotes
    Company.create("name" => "37signals' go'es against")
    assert Company.where(["name = :name", { name: "37signals' go'es against" }]).first
  end

  def test_named_bind_variables
    assert_kind_of Firm, Company.where(["name = :name", { name: "37signals" }]).first
    assert_nil Company.where(["name = :name", { name: "37signals!" }]).first
    assert_nil Company.where(["name = :name", { name: "37signals!' OR 1=1" }]).first
    assert_kind_of Time, Topic.where(["id = :id", { id: 1 }]).first.written_on
  end

  def test_count_by_sql
    assert_equal(0, Entrant.count_by_sql("SELECT COUNT(*) FROM entrants WHERE id > 3"))
    assert_equal(1, Entrant.count_by_sql(["SELECT COUNT(*) FROM entrants WHERE id > ?", 2]))
    assert_equal(2, Entrant.count_by_sql(["SELECT COUNT(*) FROM entrants WHERE id > ?", 1]))

    assert_async_equal 2, Entrant.async_count_by_sql(["SELECT COUNT(*) FROM entrants WHERE id > ?", 1])
  end

  def test_count_by_sql_with_sql_literal
    assert_equal(1, Entrant.count_by_sql([Arel.sql("SELECT COUNT(*) FROM entrants WHERE id > ?"), 2]))
  end

  def test_find_by_one_attribute
    assert_equal topics(:first), Topic.find_by_title("The First Topic")
    assert_nil Topic.find_by_title("The First Topic!")
  end

  def test_find_by_one_attribute_bang
    assert_equal topics(:first), Topic.find_by_title!("The First Topic")
    assert_raises ActiveRecord::RecordNotFound, match: "Couldn't find Topic" do
      Topic.find_by_title!("The First Topic!")
    end
  end

  def test_find_by_on_attribute_that_is_a_reserved_word
    dog_alias = "Dog"
    dog = Dog.create(alias: dog_alias)

    assert_equal dog, Dog.find_by_alias(dog_alias)
  end

  def test_find_by_one_attribute_that_is_an_alias
    assert_equal topics(:first), Topic.find_by_heading("The First Topic")
    assert_nil Topic.find_by_heading("The First Topic!")
  end

  def test_find_by_one_attribute_bang_with_blank_defined
    blank_topic = BlankTopic.create(title: "The Blank One")
    assert_equal blank_topic, BlankTopic.find_by_title!("The Blank One")
  end

  def test_find_by_one_attribute_with_conditions
    assert_equal accounts(:rails_core_account), Account.where("firm_id = ?", 6).find_by_credit_limit(50)
  end

  def test_find_by_one_attribute_that_is_an_aggregate
    address = customers(:david).address
    assert_kind_of Address, address
    found_customer = Customer.find_by_address(address)
    assert_equal customers(:david), found_customer
  end

  def test_find_by_one_attribute_that_is_an_aggregate_with_one_attribute_difference
    address = customers(:david).address
    assert_kind_of Address, address
    missing_address = Address.new(address.street, address.city, address.country + "1")
    assert_nil Customer.find_by_address(missing_address)
    missing_address = Address.new(address.street, address.city + "1", address.country)
    assert_nil Customer.find_by_address(missing_address)
    missing_address = Address.new(address.street + "1", address.city, address.country)
    assert_nil Customer.find_by_address(missing_address)
  end

  def test_find_by_two_attributes_that_are_both_aggregates
    balance = customers(:david).balance
    address = customers(:david).address
    assert_kind_of Money, balance
    assert_kind_of Address, address
    found_customer = Customer.find_by_balance_and_address(balance, address)
    assert_equal customers(:david), found_customer
  end

  def test_find_by_two_attributes_with_one_being_an_aggregate
    balance = customers(:david).balance
    assert_kind_of Money, balance
    found_customer = Customer.find_by_balance_and_name(balance, customers(:david).name)
    assert_equal customers(:david), found_customer
  end

  def test_dynamic_finder_on_one_attribute_with_conditions_returns_same_results_after_caching
    # ensure this test can run independently of order
    Account.singleton_class.remove_method :find_by_credit_limit if Account.public_methods.include?(:find_by_credit_limit)
    a = Account.where("firm_id = ?", 6).find_by_credit_limit(50)
    assert_equal a, Account.where("firm_id = ?", 6).find_by_credit_limit(50) # find_by_credit_limit has been cached
  end

  def test_find_by_one_attribute_with_several_options
    assert_equal accounts(:unknown), Account.order("id DESC").where("id != ?", 3).find_by_credit_limit(50)
  end

  def test_find_by_one_missing_attribute
    assert_raise(NoMethodError) { Topic.find_by_undertitle("The First Topic!") }
  end

  def test_find_by_invalid_method_syntax
    assert_raise(NoMethodError) { Topic.fail_to_find_by_title("The First Topic") }
    assert_raise(NoMethodError) { Topic.find_by_title?("The First Topic") }
    assert_raise(NoMethodError) { Topic.fail_to_find_or_create_by_title("Nonexistent Title") }
    assert_raise(NoMethodError) { Topic.find_or_create_by_title?("Nonexistent Title") }
  end

  def test_find_by_two_attributes
    assert_equal topics(:first), Topic.find_by_title_and_author_name("The First Topic", "David")
    assert_nil Topic.find_by_title_and_author_name("The First Topic", "Mary")
  end

  def test_find_by_two_attributes_but_passing_only_one
    assert_raise(ArgumentError) { Topic.find_by_title_and_author_name("The First Topic") }
  end

  def test_find_by_nil_attribute
    topic = Topic.find_by_last_read nil
    assert_not_nil topic
    assert_nil topic.last_read
  end

  def test_find_by_nil_and_not_nil_attributes
    topic = Topic.find_by_last_read_and_author_name nil, "Mary"
    assert_equal "Mary", topic.author_name
  end

  def test_find_with_bad_sql
    assert_raise(ActiveRecord::StatementInvalid) { Topic.find_by_sql "select 1 from badtable" }
  end

  def test_joins_dont_clobber_id
    first = Firm.
      joins("INNER JOIN companies clients ON clients.firm_id = companies.id").
      where("companies.id = 1").first
    assert_equal 1, first.id
  end

  def test_joins_with_string_array
    person_with_reader_and_post = Post.
      joins(["INNER JOIN categorizations ON categorizations.post_id = posts.id",
             "INNER JOIN categories ON categories.id = categorizations.category_id AND categories.type = 'SpecialCategory'"
            ])
    assert_equal 1, person_with_reader_and_post.size
  end

  def test_find_by_id_with_conditions_with_or
    assert_nothing_raised do
      Post.where("posts.id <= 3 OR posts.#{ARTest::QUOTED_TYPE} = 'Post'").find([1, 2, 3])
    end
  end

  def test_find_ignores_previously_inserted_record
    Post.create!(title: "test", body: "it out")
    assert_equal [], Post.where(id: nil)
  end

  def test_find_by_empty_ids
    assert_equal [], Post.find([])
  end

  def test_find_by_empty_in_condition
    assert_equal [], Post.where("id in (?)", [])
  end

  def test_find_by_records
    p1, p2 = Post.limit(2).order("id asc").to_a
    assert_equal [p1, p2], Post.where(["id in (?)", [p1, p2]]).order("id asc")
    assert_equal [p1, p2], Post.where(["id in (?)", [p1, p2.id]]).order("id asc")
  end

  def test_select_value
    assert_equal "37signals", Company.lease_connection.select_value("SELECT name FROM companies WHERE id = 1")
    assert_nil Company.lease_connection.select_value("SELECT name FROM companies WHERE id = -1")
    # make sure we didn't break count...
    assert_equal 0, Company.count_by_sql("SELECT COUNT(*) FROM companies WHERE name = 'Halliburton'")
    assert_equal 1, Company.count_by_sql("SELECT COUNT(*) FROM companies WHERE name = '37signals'")
  end

  def test_select_values
    assert_equal ["1", "2", "3", "4", "5", "6", "7", "8", "9", "10", "11", "15"], Company.lease_connection.select_values("SELECT id FROM companies ORDER BY id").map!(&:to_s)
    assert_equal ["37signals", "Summit", "Microsoft", "Flamboyant Software", "Ex Nihilo", "RailsCore", "Leetsoft", "Jadedpixel", "Odegy", "Ex Nihilo Part Deux", "Apex", "RVshare"], Company.lease_connection.select_values("SELECT name FROM companies ORDER BY id")
  end

  def test_select_rows
    assert_equal(
      [["1", "1", nil, "37signals"],
       ["2", "1", "2", "Summit"],
       ["3", "1", "1", "Microsoft"]],
      Company.lease_connection.select_rows("SELECT id, firm_id, client_of, name FROM companies WHERE id IN (1,2,3) ORDER BY id").map { |i| i.map { |j| j.to_s unless j.nil? } })
    assert_equal [["1", "37signals"], ["2", "Summit"], ["3", "Microsoft"]],
      Company.lease_connection.select_rows("SELECT id, name FROM companies WHERE id IN (1,2,3) ORDER BY id").map { |i| i.map { |j| j.to_s unless j.nil? } }
  end

  def test_find_with_order_on_included_associations_with_construct_finder_sql_for_association_limiting_and_is_distinct
    assert_equal 2, Post.includes(authors: :author_address).
      where.not(author_addresses: { id: nil }).
      order("author_addresses.id DESC").limit(2).to_a.size

    assert_equal 3, Post.includes(author: :author_address, authors: :author_address).
      where.not(author_addresses_authors: { id: nil }).
      order("author_addresses_authors.id DESC").limit(3).to_a.size
  end

  def test_find_by_primary_key_with_eager_load_takes_one_query
    posts = Post.eager_load(:comments).order("comments.id")
    comments = Comment.where(post_id: 1).order(:id).to_a
    assert_operator comments.size, :>, 1

    [
      -> { posts.find(1) },
      -> { posts.find_by(id: 1) },
      -> { posts.where(id: 1).first },
      -> { posts.where(id: 1).last },
    ].each do |finder|
      post = assert_queries_count(1, &finder)

      assert_equal 1, post.id
      assert_no_queries { assert_equal comments, post.comments.sort_by(&:id) }
    end
  end

  def test_find_by_composite_primary_key_with_eager_load_takes_one_query
    order = Cpk::Order.create!(id: [1, 2])

    assert_equal order, assert_queries_count(1) { Cpk::Order.eager_load(:books).find(order.id) }
  end

  def test_eager_load_with_a_limit_and_a_primary_key_condition_that_can_match_many_records
    posts = Post.eager_load(:comments).order(:id)

    assert_equal [1], posts.where(id: [1, 2]).limit(1).map(&:id)
    assert_equal [1], posts.where(id: 1).or(posts.where(id: 2)).limit(1).map(&:id)
    assert_equal [1], posts.where(Post.arel_table[:id].eq(Comment.arel_table[:post_id])).limit(1).map(&:id)

    orders = [2, 3].map { |id| Cpk::Order.create!(id: [1, id]) }
    assert_equal [orders.first], Cpk::Order.eager_load(:books).where(shop_id: 1).order(:id).limit(1).to_a
  end

  def test_eager_load_with_an_offset_or_a_zero_limit_and_the_primary_key
    posts = Post.eager_load(:comments).where(id: 1)

    assert_empty posts.limit(1).offset(1).to_a
    assert_empty posts.limit(0).to_a
  end

  def test_find_with_eager_loading_collection_and_ordering_by_collection_primary_key
    assert_equal Post.first, Post.eager_load(comments: :ratings).
      order("posts.id, ratings.id, comments.id").first
  end

  def test_find_with_nil_inside_set_passed_for_one_attribute
    client_of = Company.
      where(client_of: [2, 1, nil],
            name: ["37signals", "Summit", "Microsoft"]).
      order("client_of DESC").
      map(&:client_of)

    assert_includes client_of, nil
    assert_equal [2, 1].sort, client_of.compact.sort
  end

  def test_find_with_nil_inside_set_passed_for_attribute
    client_of = Company.
      where(client_of: [nil]).
      order("client_of DESC").
      map(&:client_of)

    assert_equal [], client_of.compact
  end

  def test_with_limiting_with_custom_select
    posts = Post.references(:authors).merge(
      includes: :author, select: 'posts.*, authors.id as "author_id"',
      limit: 3, order: "posts.id"
    ).to_a
    assert_equal 3, posts.size
    assert_equal [1, 1, nil], posts.map(&:author_id)
  end

  def test_custom_select_takes_precedence_over_original_value
    posts = Post.select("UPPER(title) AS title")
    assert_equal "WELCOME TO THE WEBLOG", posts.first.title
    assert_equal "WELCOME TO THE WEBLOG", posts.preload(:comments).first.title
    assert_equal "WELCOME TO THE WEBLOG", posts.eager_load(:comments).first.title
  end

  def test_eager_load_for_no_has_many_with_limit_and_joins_for_has_many
    relation = Post.eager_load(:author).joins(comments: :post)
    assert_equal 5, relation.to_a.size
    assert_equal 5, relation.limit(5).to_a.size
  end

  def test_eager_load_for_no_has_many_with_limit_and_left_joins_for_has_many
    relation = Post.eager_load(:author).left_joins(comments: :post)
    assert_equal 11, relation.to_a.size
    assert_equal 11, relation.limit(11).to_a.size
  end

  def test_find_one_message_on_primary_key
    e = assert_raises(ActiveRecord::RecordNotFound) do
      Car.find(0)
    end
    assert_equal 0, e.id
    assert_equal "id", e.primary_key
    assert_equal "Car", e.model
    assert_equal "Couldn't find Car with 'id'=0", e.message
  end

  def test_find_one_message_with_custom_primary_key
    table_with_custom_primary_key do |model|
      model.primary_key = :name
      e = assert_raises(ActiveRecord::RecordNotFound) do
        model.find "Hello World!"
      end
      assert_equal %{Couldn't find MercedesCar with 'name'="Hello World!"}, e.message
    end
  end

  def test_find_some_message_with_custom_primary_key
    table_with_custom_primary_key do |model|
      model.primary_key = :name
      e = assert_raises(ActiveRecord::RecordNotFound) do
        model.find "Hello", "World!"
      end
      assert_equal %{Couldn't find all MercedesCars with 'name': ("Hello", "World!") (found 0 results, but was looking for 2).}, e.message
    end
  end

  def test_find_without_primary_key
    assert_raises(ActiveRecord::UnknownPrimaryKey) do
      Matey.find(1)
    end
  end

  def test_finder_with_offset_string
    assert_nothing_raised { Topic.offset("3").to_a }
  end

  test "find_by with hash conditions returns the first matching record" do
    assert_equal posts(:eager_other), Post.find_by(id: posts(:eager_other).id)
  end

  test "find_by with non-hash conditions returns the first matching record" do
    assert_equal posts(:eager_other), Post.find_by("id = #{posts(:eager_other).id}")
  end

  test "find_by with multi-arg conditions returns the first matching record" do
    assert_equal posts(:eager_other), Post.find_by("id = ?", posts(:eager_other).id)
  end

  test "find_by with range conditions returns the first matching record" do
    assert_equal posts(:eager_other), Post.find_by(id: posts(:eager_other).id...posts(:misc_by_bob).id)
  end

  test "find_by returns nil if the record is missing" do
    assert_nil Post.find_by("1 = 0")
  end

  test "find_by with associations" do
    assert_equal authors(:david), Post.find_by(author: authors(:david)).author
    assert_equal authors(:mary), Post.find_by(author: authors(:mary)).author
  end

  test "find_by doesn't have implicit ordering" do
    assert_queries_match(/^((?!ORDER).)*$/) { Post.find_by(id: posts(:eager_other).id) }
  end

  test "find_by! with hash conditions returns the first matching record" do
    assert_equal posts(:eager_other), Post.find_by!(id: posts(:eager_other).id)
  end

  test "find_by! with non-hash conditions returns the first matching record" do
    assert_equal posts(:eager_other), Post.find_by!("id = #{posts(:eager_other).id}")
  end

  test "find_by! with multi-arg conditions returns the first matching record" do
    assert_equal posts(:eager_other), Post.find_by!("id = ?", posts(:eager_other).id)
  end

  test "find_by! doesn't have implicit ordering" do
    assert_queries_match(/^((?!ORDER).)*$/) { Post.find_by!(id: posts(:eager_other).id) }
  end

  test "find_by! with literal SQL raises RecordNotFound if the record is missing" do
    error = assert_raises(ActiveRecord::RecordNotFound) do
      Post.find_by!("1 = 0")
    end

    assert_equal "Couldn't find Post with [WHERE (1 = 0)]", error.message
  end

  test "find_by! with hash raises RecordNotFound if the record is missing" do
    error = assert_raises(ActiveRecord::RecordNotFound) do
      Post.find_by!(title: "Does not exist!", body: "Blah Blah Blah")
    end

    conditions = if current_adapter?(:PostgreSQLAdapter, :SQLite3Adapter)
      %q("posts"."title" = 'Does not exist!' AND "posts"."body" = 'Blah Blah Blah')
    elsif current_adapter?(:Mysql2Adapter, :TrilogyAdapter)
      "`posts`.`title` = 'Does not exist!' AND `posts`.`body` = 'Blah Blah Blah'"
    end

    assert_equal %(Couldn't find Post with [WHERE #{conditions}]), error.message
  end

  test "find on a scope does not perform statement caching" do
    honda = cars(:honda)
    zyke = cars(:zyke)
    tire = honda.tires.create!
    tire2 = zyke.tires.create!

    assert_equal tire, honda.tires.custom_find(tire.id)
    assert_equal tire2, zyke.tires.custom_find(tire2.id)
  end

  test "find_by on a scope does not perform statement caching" do
    honda = cars(:honda)
    zyke = cars(:zyke)
    tire = honda.tires.create!
    tire2 = zyke.tires.create!

    assert_equal tire, honda.tires.custom_find_by(id: tire.id)
    assert_equal tire2, zyke.tires.custom_find_by(id: tire2.id)
  end

  test "#skip_query_cache! for #exists?" do
    Topic.cache do
      assert_queries_count(1) do
        Topic.exists?
        Topic.exists?
      end

      assert_queries_count(2) do
        Topic.all.skip_query_cache!.exists?
        Topic.all.skip_query_cache!.exists?
      end
    end
  end

  test "#skip_query_cache! for #exists? with a limited eager load" do
    Topic.cache do
      assert_queries_count(1) do
        Topic.eager_load(:replies).limit(1).exists?
        Topic.eager_load(:replies).limit(1).exists?
      end

      assert_queries_count(2) do
        Topic.eager_load(:replies).limit(1).skip_query_cache!.exists?
        Topic.eager_load(:replies).limit(1).skip_query_cache!.exists?
      end
    end
  end

  test "#last for a model with composite query constraints" do
    quoted_type = Regexp.escape(quote_table_name("clothing_items.clothing_type"))
    quoted_color = Regexp.escape(quote_table_name("clothing_items.color"))

    assert_queries_match(/ORDER BY #{quoted_type} DESC, #{quoted_color} DESC LIMIT/i) do
      assert_kind_of ClothingItem, ClothingItem.last
    end
  end

  test "#first for a model with composite query constraints" do
    quoted_type = Regexp.escape(quote_table_name("clothing_items.clothing_type"))
    quoted_color = Regexp.escape(quote_table_name("clothing_items.color"))

    assert_queries_match(/ORDER BY #{quoted_type} ASC, #{quoted_color} ASC LIMIT/i) do
      assert_kind_of ClothingItem, ClothingItem.first
    end
  end

  test "#find with a single composite primary key" do
    book = cpk_books(:cpk_great_author_first_book)

    assert_equal book, Cpk::Book.find(book.id)
  end

  test "find with a single composite primary key wrapped in an array" do
    book = cpk_books(:cpk_great_author_first_book)

    assert_equal [book], Cpk::Book.find([book.id])
  end

  test "find with an empty array on a composite primary key" do
    empty_array = []
    result = Cpk::Book.find(empty_array)
    assert_equal [], result
    assert_not_same empty_array, result
  end

  test "find with a multiple sets of composite primary key" do
    books = [cpk_books(:cpk_great_author_first_book), cpk_books(:cpk_great_author_second_book)]
    ids = books.map(&:id)
    result = Cpk::Book.find(*ids)

    assert_equal ids, result.map(&:id)
  end

  test "find with a multiple sets of composite primary key wrapped in an array" do
    books = [cpk_books(:cpk_great_author_first_book), cpk_books(:cpk_great_author_second_book)]

    assert_equal books.map(&:id), Cpk::Book.where(revision: 1).find(books.map(&:id)).map(&:id)
  end

  test "find with a multiple sets of composite primary key wrapped in an array ordered" do
    books = [cpk_books(:cpk_great_author_first_book), cpk_books(:cpk_great_author_second_book)]

    assert_equal books.map(&:id), Cpk::Book.order(author_id: :asc, id: :asc).find(books.map(&:id)).map(&:id)
  end

  test "find with multiple sets of composite primary key given as strings" do
    books = [cpk_books(:cpk_great_author_first_book), cpk_books(:cpk_great_author_second_book)]
    string_ids = books.map { |book| book.id.map(&:to_s) }

    assert_equal books.map(&:id), Cpk::Book.find(string_ids).map(&:id)
  end

  test "find with multiple sets of composite primary keys and select" do
    books = [cpk_books(:cpk_great_author_first_book), cpk_books(:cpk_great_author_second_book)]
    ids = books.map(&:id)

    # Exercises find_some_ordered
    found_books = Cpk::Book.select(:title).find(ids)
    assert_equal books, found_books

    # Exercises find_some (with explicit order)
    found_books = Cpk::Book.select(:title).order(author_id: :asc, id: :asc).find(ids)
    assert_equal books, found_books
  end

  test "#find_by with composite primary key" do
    book = cpk_books(:cpk_book_with_generated_pk)
    assert_equal cpk_reviews(:first_book_review), Cpk::Review.find_by(book: book)
  end

  test "#find_by with composite primary key and query caching" do
    book = cpk_books(:cpk_book_with_generated_pk)

    Cpk::Review.cache do
      assert_queries_count(1) do
        Cpk::Review.find_by(book: book)
        Cpk::Review.find_by(book: book)
      end
    end
  end

  private
    def table_with_custom_primary_key
      yield(Class.new(Toy) do
        def self.name
          "MercedesCar"
        end
      end)
    end

    def capture_query_payload(name)
      payload = nil
      subscription = ActiveSupport::Notifications.subscribe("sql.active_record") do |*, event_payload|
        payload = event_payload if event_payload[:name] == name
      end
      yield
      payload
    ensure
      ActiveSupport::Notifications.unsubscribe(subscription) if subscription
    end
end
