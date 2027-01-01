# frozen_string_literal: true

require "pp"
require "cases/helper"
require "support/deprecated_associations_test_helpers.rb"
require "models/tag"
require "models/tagging"
require "models/post"
require "models/topic"
require "models/comment"
require "models/author"
require "models/entrant"
require "models/developer"
require "models/project"
require "models/person"
require "models/computer"
require "models/reply"
require "models/company"
require "models/contract"
require "models/bird"
require "models/car"
require "models/engine"
require "models/tire"
require "models/minivan"
require "models/possession"
require "models/reader"
require "models/category"
require "models/categorization"
require "models/edge"
require "models/clothing_item"
require "models/wheel"
require "models/subscriber"
require "models/cpk"
require "models/dats"

class RelationTest < ActiveRecord::TestCase
  fixtures :authors, :author_addresses, :topics, :entrants, :developers, :people, :companies, :developers_projects, :accounts, :categories, :categorizations, :categories_posts, :posts, :comments, :tags, :taggings, :cars, :minivans, :cpk_orders

  def test_do_not_double_quote_string_id
    van = Minivan.last
    assert van
    assert_equal van.id, Minivan.where(minivan_id: van).to_a.first.minivan_id
  end

  def test_do_not_double_quote_string_id_with_array
    van = Minivan.last
    assert van
    assert_equal van, Minivan.where(minivan_id: [van]).to_a.first
  end

  def test_two_scopes_with_includes_should_not_drop_any_include
    # heat habtm cache
    car = Car.incl_engines.incl_tires.first
    car.tires.length
    car.engines.length

    car = Car.incl_engines.incl_tires.first
    assert_no_queries { car.tires.length }
    assert_no_queries { car.engines.length }
  end

  def test_dynamic_finder
    x = Post.where("author_id = ?", 1)
    assert_respond_to x.model, :find_by_id
  end

  def test_multivalue_where
    posts = Post.where("author_id = ? AND id = ?", 1, 1)
    assert_equal 1, posts.to_a.size
  end

  def test_scoped
    topics = Topic.all
    assert_kind_of ActiveRecord::Relation, topics
    assert_equal 5, topics.size
  end

  def test_to_json
    assert_nothing_raised  { Bird.all.to_json }
    assert_nothing_raised  { Bird.all.to_a.to_json }
  end

  def test_to_yaml
    assert_nothing_raised  { Bird.all.to_yaml }
    assert_nothing_raised  { Bird.all.to_a.to_yaml }
  end

  def test_to_xml
    assert_nothing_raised  { Bird.all.to_xml }
    assert_nothing_raised  { Bird.all.to_a.to_xml }
  end

  def test_scoped_all
    topics = Topic.all.to_a
    assert_kind_of Array, topics
    assert_no_queries { assert_equal 5, topics.size }
  end

  def test_loaded_all
    topics = Topic.all

    assert_not_predicate topics, :loaded?
    assert_not_predicate topics, :loaded

    assert_queries_count(1) do
      2.times { assert_equal 5, topics.to_a.size }
    end

    assert_predicate topics, :loaded?
    assert_predicate topics, :loaded
  end

  def test_scoped_first
    topics = Topic.all.order("id ASC")

    assert_queries_count(1) do
      2.times { assert_equal "The First Topic", topics.first.title }
    end

    assert_not_predicate topics, :loaded?
  end

  def test_loaded_first
    topics = Topic.all.order("id ASC")
    topics.load # force load

    assert_no_queries do
      assert_equal "The First Topic", topics.first.title
    end

    assert_predicate topics, :loaded?
  end

  def test_loaded_first_with_limit
    topics = Topic.all.order("id ASC")
    topics.load # force load

    assert_no_queries do
      assert_equal ["The First Topic",
                    "The Second Topic of the day"], topics.first(2).map(&:title)
    end

    assert_predicate topics, :loaded?
  end

  def test_first_get_more_than_available
    topics = Topic.all.order("id ASC")
    unloaded_first = topics.first(10)
    topics.load # force load

    assert_no_queries do
      loaded_first = topics.first(10)
      assert_equal unloaded_first, loaded_first
    end
  end

  def test_reload
    topics = Topic.all

    assert_queries_count(1) do
      2.times { topics.to_a }
    end

    assert_predicate topics, :loaded?

    original_size = topics.to_a.size
    Topic.create! title: "fake"

    assert_queries_count(1) { topics.reload }
    assert_equal original_size + 1, topics.size
    assert_predicate topics, :loaded?
  end

  def test_finding_with_subquery
    relation = Topic.where(approved: true)
    assert_equal_unordered relation.to_a, Topic.select("*").from(relation).to_a
    assert_equal_unordered relation.to_a, Topic.select("subquery.*").from(relation).to_a
    assert_equal_unordered relation.to_a, Topic.select("a.*").from(relation, :a).to_a
  end

  def test_finding_with_subquery_with_binds
    relation = Post.first.comments
    assert_equal_unordered relation.to_a, Comment.select("*").from(relation).to_a
    assert_equal_unordered relation.to_a, Comment.select("subquery.*").from(relation).to_a
    assert_equal_unordered relation.to_a, Comment.select("a.*").from(relation, :a).to_a
  end

  def test_finding_with_subquery_without_select_does_not_change_the_select
    relation = Topic.where(approved: true)
    assert_raises(ActiveRecord::StatementInvalid) do
      Topic.from(relation).to_a
    end
  end

  def test_select_with_from_includes_original_table_name
    relation = Comment.joins(:post).select(:id).order(:id)
    subquery = Comment.from("#{Comment.table_name} /*! USE INDEX (PRIMARY) */").joins(:post).select(:id).order(:id)
    assert_equal relation.map(&:id), subquery.map(&:id)
  end

  def test_pluck_with_from_includes_original_table_name
    relation = Comment.joins(:post).order(:id)
    subquery = Comment.from("#{Comment.table_name} /*! USE INDEX (PRIMARY) */").joins(:post).order(:id)
    assert_equal relation.pluck(:id), subquery.pluck(:id)
  end

  def test_select_with_from_includes_quoted_original_table_name
    relation = Comment.joins(:post).select(:id).order(:id)
    subquery = Comment.from("#{Comment.quoted_table_name} /*! USE INDEX (PRIMARY) */").joins(:post).select(:id).order(:id)
    assert_equal relation.map(&:id), subquery.map(&:id)
  end

  def test_pluck_with_from_includes_quoted_original_table_name
    relation = Comment.joins(:post).order(:id)
    subquery = Comment.from("#{Comment.quoted_table_name} /*! USE INDEX (PRIMARY) */").joins(:post).order(:id)
    assert_equal relation.pluck(:id), subquery.pluck(:id)
  end

  def test_select_with_subquery_in_from_uses_original_table_name
    relation = Comment.joins(:post).select(:id).order(:id)
    # Avoid subquery flattening by adding distinct to work with SQLite < 3.20.0.
    subquery = Comment.from(Comment.all.distinct, Comment.quoted_table_name).joins(:post).select(:id).order(:id)
    assert_equal relation.map(&:id), subquery.map(&:id)
  end

  def test_pluck_with_subquery_in_from_uses_original_table_name
    relation = Comment.joins(:post).order(:id)
    subquery = Comment.from(Comment.all, Comment.quoted_table_name).joins(:post).order(:id)
    assert_equal relation.pluck(:id), subquery.pluck(:id)
  end

  def test_select_with_subquery_in_from_does_not_use_original_table_name
    relation = Comment.group(:type).select("COUNT(post_id) AS post_count, type")
    subquery = Comment.from(relation, "grouped_#{Comment.table_name}").select("type", "post_count")
    assert_equal(relation.map(&:post_count).sort, subquery.map(&:post_count).sort)
  end

  def test_group_with_subquery_in_from_does_not_use_original_table_name
    relation = Comment.group(:type).select("COUNT(post_id) AS post_count,type")
    subquery = Comment.from(relation, "grouped_#{Comment.table_name}").group("type").average("post_count")
    assert_equal(relation.map(&:post_count).sort, subquery.values.sort)
  end

  def test_select_with_subquery_string_in_from_does_not_use_original_table_name
    relation = Comment.group(:type).select("COUNT(post_id) AS post_count, type")
    subquery = Comment.from("(#{relation.to_sql}) #{Comment.table_name}_grouped").select("type", "post_count")
    assert_equal(relation.map(&:post_count).sort, subquery.map(&:post_count).sort)
  end

  def test_group_with_subquery_string_in_from_does_not_use_original_table_name
    relation = Comment.group(:type).select("COUNT(post_id) AS post_count,type")
    subquery = Comment.from("(#{relation.to_sql}) #{Comment.table_name}_grouped").group("type").average("post_count")
    assert_equal(relation.map(&:post_count).sort, subquery.values.sort)
  end

  def test_finding_with_subquery_with_eager_loading_in_from
    relation = Comment.includes(:post).where("posts.type": "Post").order(:id)
    assert_equal_unordered relation.to_a, Comment.select("*").from(relation).to_a
    assert_equal_unordered relation.to_a, Comment.select("subquery.*").from(relation).to_a
    assert_equal_unordered relation.to_a, Comment.select("a.*").from(relation, :a).to_a
  end

  unless current_adapter?(:SQLite3Adapter)
    def test_select_with_union_in_from
      arel1 = Comment.where(id: 1).arel
      arel2 = Comment.where(id: 2).arel
      union = Arel::Nodes::Union.new(arel1, arel2)
      expected = [comments(:greetings), comments(:more_greetings)]

      assert_equal_unordered expected, Comment.select("subquery.*").from(union).to_a
      assert_equal_unordered expected, Comment.select("a.*").from(union, :a).to_a
    end
  end

  def test_finding_with_subquery_with_eager_loading_in_where
    relation = Comment.includes(:post).where("posts.type": "Post")
    assert_equal relation.sort_by(&:id), Comment.where(id: relation).sort_by(&:id)
  end

  def test_finding_with_limited_subquery
    ids = Post.order(:id).ids

    [
      [Post.order(:id).limit(3), ids.first(3)],
      [Post.order(id: :desc).limit(2).offset(1), ids.last(3).first(2)],
      [Post.order(:id).offset(2), ids.drop(2)],
      [Post.where(author_id: 1).order(:id).limit(2).select(:id), Post.where(author_id: 1).order(:id).limit(2).ids],
      [Post.joins(:comments).order("comments.id").limit(1), Comment.order(:id).limit(1).pluck(:post_id)],
    ].each do |subquery, expected|
      assert_equal expected, Post.where(id: subquery).order(:id).ids
      assert_equal ids - expected, Post.where.not(id: subquery).order(:id).ids
    end
  end

  def test_updating_and_deleting_with_limited_subquery
    ids = Comment.order(:id).limit(2).ids

    assert_equal 2, Comment.where(id: Comment.order(:id).limit(2)).update_all(body: "limited")
    assert_equal ids, Comment.where(body: "limited").order(:id).ids

    assert_equal 2, Comment.where(id: Comment.order(:id).limit(2)).delete_all
    assert_empty Comment.where(id: ids)
  end

  def test_subquery_with_eager_loading_leaves_out_unreferenced_joins
    posts = Post.eager_load(:comments).where(author_id: 1)
    ids = Post.where(author_id: 1).ids.sort

    [
      posts,
      posts.select(:id).distinct,
      posts.order(:title),
      posts.order("comments.id"),
      Post.includes(:comments).references(:comments).where(author_id: 1),
    ].each do |subquery|
      queries = capture_sql { assert_equal ids, Post.where(id: subquery).map(&:id).sort }

      assert_equal 1, queries.size
      assert_no_match(/JOIN/, queries.first)
      assert_equal Post.where.not(id: ids).ids.sort, Post.where.not(id: subquery).ids.sort
    end
  end

  def test_subquery_with_eager_loading_keeps_joins_that_it_refers_to
    posts = Post.eager_load(:comments)
    ids = Comment.distinct.pluck(:post_id).sort

    [
      posts.where("comments.id > 0"),
      posts.where.not(comments: { id: nil }),
      posts.select("comments.post_id"),
      Post.eager_load(:author).joins(:comments),
    ].each do |subquery|
      queries = capture_sql { assert_equal ids, Post.where(id: subquery).map(&:id).sort }

      assert_equal 1, queries.size
      assert_match(/JOIN/, queries.first)
    end
  end

  def test_subquery_with_limited_eager_loading_does_not_read_the_ids_first
    limited = Post.eager_load(:comments, :taggings).where(author_id: 1).order(id: :desc)
    expected = Post.where(author_id: 1).order(id: :desc)

    [
      [limited.limit(2), expected.limit(2).ids],
      [limited.limit(2).offset(1), expected.limit(2).offset(1).ids],
      [limited.limit(2).select(:id), expected.limit(2).ids],
      [limited.limit(2).select(Post.arel_table[:id]).distinct, expected.limit(2).ids],
      [limited.limit(0), []],
    ].each do |subquery, ids|
      relation = nil
      assert_no_queries { relation = Post.where(id: subquery) }

      queries = capture_sql { assert_equal ids.sort, relation.map(&:id).sort }

      assert_equal 1, queries.size
      assert_no_match(/JOIN/, queries.first)
      assert_equal Post.where.not(id: ids).ids.sort, Post.where.not(id: subquery).ids.sort
    end
  end

  def test_subquery_with_limited_eager_loading_of_singular_associations_leaves_out_the_joins
    # The first post has two comments, which would take two rows of the limit.
    ids = Post.order(:id).limit(3).ids

    [
      Post.eager_load(:author),
      Post.eager_load(:last_comment),
      Post.includes(:author).references(:authors),
    ].each do |posts|
      relation = Post.where(id: posts.order(:id).limit(3))

      queries = capture_sql { assert_equal ids, relation.map(&:id).sort }

      assert_equal 1, queries.size
      assert_no_match(/JOIN/, queries.first)
    end
  end

  def test_subquery_with_limited_eager_loading_limits_records_before_distinct_values
    subquery = Post.eager_load(:comments).order(:id).limit(3).select(:author_id).distinct
    author_ids = Post.order(:id).limit(3).map(&:author_id).uniq

    relation = assert_no_queries { Post.where(author_id: subquery) }

    assert_equal Post.where(author_id: author_ids).ids.sort, relation.ids.sort
  end

  def test_subquery_with_limited_eager_loading_of_singular_associations_limits_distinct_values
    author_ids = Post.distinct.order(:author_id).pluck(:author_id)
    subquery = Post.eager_load(:author).select(:author_id).distinct.order(:author_id)

    {
      subquery.limit(3) => author_ids.first(3),
      subquery.offset(2).limit(1) => [author_ids.third],
    }.each do |limited, expected|
      queries = capture_sql do
        assert_equal expected, Post.where(author_id: limited).map(&:author_id).uniq.sort
      end

      assert_equal 1, queries.size
      assert_match(/SELECT DISTINCT/, queries.first)
      assert_no_match(/JOIN/, queries.first)
    end
  end

  def test_subquery_with_limited_eager_loading_of_singular_associations_leaves_out_distinct_for_the_primary_key
    posts = Post.eager_load(:author).distinct.order(:author_id, :id).limit(3)
    ids = Post.order(:author_id, :id).limit(3).ids

    [:id, "id", Post.arel_table[:id]].each do |column|
      queries = capture_sql { assert_equal ids.sort, Post.where(id: posts.select(column)).map(&:id).sort }

      assert_equal 1, queries.size
      assert_no_match(/DISTINCT|JOIN/, queries.first)
    end
  end

  def test_subquery_with_eager_loading_leaves_out_unreferenced_joins_however_the_column_is_written
    # The first post has two comments, which would take two rows of the offset.
    bodies = Post.order(:id).offset(2).limit(2).map(&:body)
    expected = Post.where(body: bodies).ids.sort

    [:body, "body", "posts.body", :text, "text", Post.arel_table[:body]].each do |column|
      [:author, :last_comment, :comments].each do |association|
        posts = Post.eager_load(association).select(column)
        relation = assert_no_queries { Post.where(body: posts.order(:id).offset(2).limit(2)) }

        queries = capture_sql { assert_equal expected, relation.map(&:id).sort, "#{association}: #{column}" }

        assert_equal 1, queries.size
        assert_no_match(/JOIN/, queries.first)

        # Without a limit, the order doesn't matter, so its table doesn't have to be joined.
        assert_equal Post.ids.sort, Post.where(body: posts.order("categories.name")).map(&:id).sort
      end
    end
  end

  def test_subquery_with_eager_loading_can_be_a_relation_that_was_used_already
    posts = Post.eager_load(:comments).select("posts.id")
    posts.arel

    assert_equal Post.ids.sort, Post.where(id: posts).map(&:id).sort
  end

  def test_subquery_with_limited_eager_loading_reads_the_ids_first_when_it_needs_the_joins
    posts = Post.eager_load(:comments).order(:id).limit(2)

    [
      posts.where(comments: { body: "Thank you for the welcome" }),
      posts.where("comments.id IS NOT NULL"),
      posts.reorder(Comment.arel_table[:id].desc),
      posts.select("comments.post_id"),
      posts.joins(:author),
    ].each do |subquery|
      relation = nil
      assert_queries_count(1) { relation = Post.where(id: subquery) }

      assert_equal subquery.except(:select).map(&:id).sort, relation.map(&:id).sort
    end
  end

  def test_finding_with_conditions
    assert_equal ["David"], Author.where(name: "David").map(&:name)
    assert_equal ["Mary"],  Author.where(["name = ?", "Mary"]).map(&:name)
    assert_equal ["Mary"],  Author.where("name = ?", "Mary").map(&:name)
  end

  def test_finding_with_order
    topics = Topic.order("id")
    assert_equal 5, topics.to_a.size
    assert_equal topics(:first).title, topics.first.title
  end

  def test_finding_with_arel_order
    topics = Topic.order(Topic.arel_table[:id].asc)
    assert_equal 5, topics.to_a.size
    assert_equal topics(:first).title, topics.first.title
  end

  def test_finding_with_assoc_order
    topics = Topic.order(id: :desc)
    assert_equal 5, topics.to_a.size
    assert_equal topics(:fifth).title, topics.first.title
  end

  def test_finding_with_arel_assoc_order
    topics = Topic.order(Arel.sql("id") => :desc)
    assert_equal 5, topics.to_a.size
    assert_equal topics(:fifth).title, topics.first.title
  end

  def test_finding_with_reversed_assoc_order
    topics = Topic.order(id: :asc).reverse_order
    assert_equal 5, topics.to_a.size
    assert_equal topics(:fifth).title, topics.first.title
  end

  def test_finding_with_reversed_arel_assoc_order
    topics = Topic.order(Arel.sql("id") => :asc).reverse_order
    assert_equal 5, topics.to_a.size
    assert_equal topics(:fifth).title, topics.first.title
  end

  def test_reverse_order_with_function
    topics = Topic.order("lower(title)").reverse_order
    assert_equal topics(:third).title, topics.first.title
  end

  def test_reverse_arel_order_with_function
    topics = Topic.order(Topic.arel_table[:title].lower).reverse_order
    assert_equal topics(:third).title, topics.first.title
  end

  def test_reverse_arel_assoc_order_with_function
    topics = Topic.order(Arel.sql("lower(title)") => :asc).reverse_order
    assert_equal topics(:third).title, topics.first.title
  end

  def test_reverse_order_with_function_other_predicates
    topics = Topic.order("author_name, length(title), id").reverse_order
    assert_equal topics(:second).title, topics.first.title
    topics = Topic.order("length(author_name), id, length(title)").reverse_order
    assert_equal topics(:fifth).title, topics.first.title
  end

  def test_reverse_order_with_multiargument_function
    assert_raises(ActiveRecord::IrreversibleOrderError) do
      Topic.order(Arel.sql("concat(author_name, title)")).reverse_order
    end
    assert_raises(ActiveRecord::IrreversibleOrderError) do
      Topic.order(Arel.sql("concat(lower(author_name), title)")).reverse_order
    end
    assert_raises(ActiveRecord::IrreversibleOrderError) do
      Topic.order(Arel.sql("concat(author_name, lower(title))")).reverse_order
    end
    assert_raises(ActiveRecord::IrreversibleOrderError) do
      Topic.order(Arel.sql("concat(lower(author_name), title, length(title)")).reverse_order
    end
  end

  def test_reverse_arel_assoc_order_with_multiargument_function
    assert_nothing_raised do
      Topic.order(Arel.sql("REPLACE(title, '', '')") => :asc).reverse_order
    end
  end

  def test_reverse_order_with_nulls_first_or_last
    assert_raises(ActiveRecord::IrreversibleOrderError) do
      Topic.order("title NULLS FIRST").reverse_order
    end
    assert_raises(ActiveRecord::IrreversibleOrderError) do
      Topic.order("title  NULLS  FIRST").reverse_order
    end
    assert_raises(ActiveRecord::IrreversibleOrderError) do
      Topic.order("title nulls last").reverse_order
    end
    assert_raises(ActiveRecord::IrreversibleOrderError) do
      Topic.order("title NULLS FIRST, author_name").reverse_order
    end
    assert_raises(ActiveRecord::IrreversibleOrderError) do
      Topic.order("author_name, title nulls last").reverse_order
    end
  end if current_adapter?(:PostgreSQLAdapter)

  def test_default_reverse_order_on_table_without_primary_key
    error = assert_raises(ActiveRecord::IrreversibleOrderError) do
      Edge.all.reverse_order
    end
    assert_match(/Relation has no order values/, error.message)
  end

  def test_default_reverse_order_on_table_without_primary_key_with_implicit_order_column
    ordered_edge = Class.new(Edge) do
      self.implicit_order_column = "source_id"
    end

    ordered_edge.delete_all

    edge_1 = ordered_edge.create!(source_id: 1, sink_id: 2)
    edge_2 = ordered_edge.create!(source_id: 2, sink_id: 3)
    assert_equal edge_1.source_id, ordered_edge.all.first.source_id
    assert_equal edge_2.source_id, ordered_edge.all.reverse_order.first.source_id
  end

  def test_reverse_order_uses_query_constraints
    ClothingItem.delete_all
    # Insert so that the id order is the reverse of the query_constraints order,
    # to catch a reverse_order that falls back to ordering by the primary key.
    zzz = ClothingItem.create!(clothing_type: "zzz", color: "red")
    aaa = ClothingItem.create!(clothing_type: "aaa", color: "blue")

    assert_equal aaa.id, ClothingItem.all.first.id
    assert_equal zzz.id, ClothingItem.all.last.id
    assert_equal zzz.id, ClothingItem.all.reverse_order.first.id
    assert_equal aaa.id, ClothingItem.all.reverse_order.last.id
  end

  def test_order_with_hash_and_symbol_generates_the_same_sql
    assert_equal Topic.order(:id).to_sql, Topic.order(id: :asc).to_sql
  end

  def test_finding_with_desc_order_with_string
    topics = Topic.order(id: "desc")
    assert_equal 5, topics.to_a.size
    assert_equal [topics(:fifth), topics(:fourth), topics(:third), topics(:second), topics(:first)], topics.to_a
  end

  def test_finding_with_asc_order_with_string
    topics = Topic.order(id: "asc")
    assert_equal 5, topics.to_a.size
    assert_equal [topics(:first), topics(:second), topics(:third), topics(:fourth), topics(:fifth)], topics.to_a
  end

  def test_support_upper_and_lower_case_directions
    assert_includes Topic.order(id: "ASC").to_sql, "ASC"
    assert_includes Topic.order(id: "asc").to_sql, "ASC"
    assert_includes Topic.order(id: :ASC).to_sql, "ASC"
    assert_includes Topic.order(id: :asc).to_sql, "ASC"

    assert_includes Topic.order(id: "DESC").to_sql, "DESC"
    assert_includes Topic.order(id: "desc").to_sql, "DESC"
    assert_includes Topic.order(id: :DESC).to_sql, "DESC"
    assert_includes Topic.order(id: :desc).to_sql, "DESC"
  end

  def test_raising_exception_on_invalid_hash_params
    e = assert_raise(ArgumentError) { Topic.order(:name, "id DESC", id: :asfsdf) }
    assert_equal 'Direction "asfsdf" is invalid. Valid directions are: [:asc, :desc, :ASC, :DESC, "asc", "desc", "ASC", "DESC"]', e.message
  end

  def test_finding_last_with_arel_order
    topics = Topic.order(Topic.arel_table[:id].asc)
    assert_equal topics(:fifth).title, topics.last.title
  end

  def test_finding_with_order_concatenated
    topics = Topic.order("author_name").order("title")
    assert_equal 5, topics.to_a.size
    assert_equal topics(:fourth).title, topics.first.title
  end

  def test_finding_with_order_by_aliased_attributes
    topics = Topic.order(:heading)
    assert_equal 5, topics.to_a.size
    assert_equal topics(:fifth).title, topics.first.title
  end

  def test_finding_with_assoc_order_by_aliased_attributes
    topics = Topic.order(heading: :desc)
    assert_equal 5, topics.to_a.size
    assert_equal topics(:third).title, topics.first.title
  end

  def test_finding_with_reorder
    topics = Topic.order("author_name").order("title").reorder("id").to_a
    topics_titles = topics.map(&:title)
    assert_equal ["The First Topic", "The Second Topic of the day", "The Third Topic of the day", "The Fourth Topic of the day", "The Fifth Topic of the day"], topics_titles
  end

  def test_reorder_deduplication
    topics = Topic.reorder("id desc", "id desc")
    assert_equal ["id desc"], topics.order_values
  end

  def test_regroup_deduplication
    topics = Topic.regroup(:author_id, :author_id)
    assert_equal [:author_id], topics.group_values
  end

  def test_fallback_order_deduplication
    topics = Topic.fallback_order("id desc", "id desc")
    assert_equal ["id desc"], topics.fallback_order_values
  end

  def test_order_with_table_name_does_not_modify_receiver
    topics = Topic.all.load

    assert_equal ["replies"], topics.order(:"replies.id").references_values
    assert_equal ["replies"], topics.reorder("replies.id" => :desc).references_values
    assert_equal ["replies"], topics.fallback_order(replies: { id: :desc }).references_values
    assert_empty topics.references_values
  end

  def test_finding_with_reorder_by_aliased_attributes
    topics = Topic.order("author_name").reorder(:heading)
    assert_equal 5, topics.to_a.size
    assert_equal topics(:fifth).title, topics.first.title
  end

  def test_finding_with_assoc_reorder_by_aliased_attributes
    topics = Topic.order("author_name").reorder(heading: :desc)
    assert_equal 5, topics.to_a.size
    assert_equal topics(:third).title, topics.first.title
  end

  def test_finding_with_order_and_take
    entrants = Entrant.order("id ASC").limit(2).to_a

    assert_equal 2, entrants.size
    assert_equal entrants(:first).name, entrants.first.name
  end

  def test_finding_with_cross_table_order_and_limit
    tags = Tag.includes(:taggings).
              order("tags.name asc", "taggings.taggable_id asc", Arel.sql("REPLACE('abc', taggings.taggable_type, taggings.taggable_type)")).
              limit(1).to_a
    assert_equal 1, tags.length
  end

  def test_finding_with_complex_order_and_limit
    tags = Tag.includes(:taggings).references(:taggings).order(Arel.sql("REPLACE('abc', taggings.taggable_type, taggings.taggable_type)")).limit(1).to_a
    assert_equal 1, tags.length
  end

  def test_finding_with_complex_order
    tags = Tag.includes(:taggings).references(:taggings).order(Arel.sql("REPLACE('abc', taggings.taggable_type, taggings.taggable_type)")).to_a
    assert_equal 3, tags.length
  end

  def test_finding_with_sanitized_order
    query = Tag.order([Arel.sql("field(id, ?)"), [1, 3, 2]]).to_sql
    if current_adapter?(:Mysql2Adapter, :TrilogyAdapter)
      assert_match(/field\(id, '1',\s*'3',\s*'2'\)/, query)
    else
      assert_match(/field\(id, 1,\s*3,\s*2\)/, query)
    end

    query = Tag.order([Arel.sql("field(id, ?)"), []]).to_sql
    assert_match(/field\(id, NULL\)/, query)

    query = Tag.order([Arel.sql("field(id, ?)"), nil]).to_sql
    assert_match(/field\(id, NULL\)/, query)
  end

  def test_finding_with_arel_sql_order
    query = Tag.order(Arel.sql("field(id, ?)", [1, 3, 2])).to_sql
    if current_adapter?(:Mysql2Adapter, :TrilogyAdapter)
      assert_match(/field\(id, '1', '3', '2'\)/, query)
    else
      assert_match(/field\(id, 1, 3, 2\)/, query)
    end

    query = Tag.order(Arel.sql("field(id, ?)", [])).to_sql
    assert_match(/field\(id, NULL\)/, query)

    query = Tag.order(Arel.sql("field(id, ?)", nil)).to_sql
    assert_match(/field\(id, NULL\)/, query)
  end

  def test_finding_with_order_limit_and_offset
    entrants = Entrant.order("id ASC").limit(2).offset(1)

    assert_equal 2, entrants.to_a.size
    assert_equal entrants(:second).name, entrants.first.name

    entrants = Entrant.order("id ASC").limit(2).offset(2)
    assert_equal 1, entrants.to_a.size
    assert_equal entrants(:third).name, entrants.first.name
  end

  def test_finding_with_group
    developers = Developer.group("salary").select("salary").to_a
    assert_equal 4, developers.size
    assert_equal 4, developers.map(&:salary).uniq.size
  end

  def test_select_with_block
    even_ids = Developer.all.select { |d| d.id % 2 == 0 }.map(&:id)
    assert_equal [2, 4, 6, 8, 10], even_ids.sort
  end

  def test_joins_with_nil_argument
    assert_nothing_raised { DependentFirm.joins(nil).first }
  end

  def test_finding_with_hash_conditions_on_joined_table
    firms = DependentFirm.joins(:account).where(name: "RailsCore", accounts: { credit_limit: 55..60 }).to_a
    assert_equal 1, firms.size
    assert_equal companies(:rails_core), firms.first
  end

  def test_find_all_with_join
    developers_on_project_one = Developer.joins("LEFT JOIN developers_projects ON developers.id = developers_projects.developer_id").
      where("project_id=1").to_a

    assert_equal 3, developers_on_project_one.length
    developer_names = developers_on_project_one.map(&:name)
    assert_includes developer_names, "David"
    assert_includes developer_names, "Jamis"
  end

  def test_find_on_hash_conditions
    assert_equal Topic.all.merge!(where: { approved: false }).to_a, Topic.where(approved: false).to_a
  end

  def test_joins_with_string_array
    person_with_reader_and_post = Post.joins(
      [
        "INNER JOIN categorizations ON categorizations.post_id = posts.id",
        "INNER JOIN categories ON categories.id = categorizations.category_id AND categories.type = 'SpecialCategory'"
      ]
    ).to_a
    assert_equal 1, person_with_reader_and_post.size
  end

  %w( references includes preload eager_load group order reorder reselect unscope
      joins left_joins left_outer_joins optimizer_hints annotate regroup ).each do |method|
    class_eval <<~RUBY
      def test_no_arguments_to_#{method}_raise_errors
        error = assert_raises(ArgumentError) { Topic.#{method}() }
        assert_equal "The method .#{method}() must contain arguments.", error.message
      end
    RUBY
  end

  def test_blank_like_arguments_to_query_methods_dont_raise_errors
    assert_nothing_raised { Topic.references([]) }
    assert_nothing_raised { Topic.includes([]) }
    assert_nothing_raised { Topic.preload([]) }
    assert_nothing_raised { Topic.group([]) }
    assert_nothing_raised { Topic.reorder([]) }
    assert_nothing_raised { Topic.order([]) }
    assert_nothing_raised { Topic.eager_load([]) }
    assert_nothing_raised { Topic.reselect([]) }
    assert_nothing_raised { Topic.unscope([]) }
    assert_nothing_raised { Topic.joins([]) }
    assert_nothing_raised { Topic.left_joins([]) }
    assert_nothing_raised { Topic.optimizer_hints([]) }
    assert_nothing_raised { Topic.annotate([]) }
  end

  def test_respond_to_dynamic_finders
    relation = Topic.all

    ["find_by_title", "find_by_title_and_author_name"].each do |method|
      assert_respond_to relation, method
    end
  end

  def test_respond_to_class_methods_and_scopes
    assert_respond_to Topic.all, :by_lifo
  end

  def test_find_with_readonly_option
    Developer.all.each { |d| assert_not d.readonly? }
    Developer.all.readonly.each { |d| assert_predicate d, :readonly? }
  end

  def test_eager_association_loading_of_stis_with_multiple_references
    authors = Author.eager_load(posts: { special_comments: { post: [ :special_comments, :very_special_comment ] } }).
      order("comments.body, very_special_comments_posts.body").where("posts.id = 4").to_a

    assert_equal [authors(:david)], authors
    assert_no_queries do
      authors.first.posts.first.special_comments.first.post.special_comments
      authors.first.posts.first.special_comments.first.post.very_special_comment
    end
  end

  def test_find_with_preloaded_associations
    assert_queries_count(2) do
      posts = Post.preload(:comments).order("posts.id")
      assert posts.first.comments.first
    end

    assert_queries_count(2) do
      posts = Post.preload(:comments).order("posts.id")
      assert posts.first.comments.first
    end

    assert_queries_count(2) do
      posts = Post.preload(:author).order("posts.id")
      assert posts.first.author
    end

    assert_queries_count(2) do
      posts = Post.preload(:author).order("posts.id")
      assert posts.first.author
    end

    assert_queries_count(3) do
      posts = Post.preload(:author, :comments).order("posts.id")
      assert posts.first.author
      assert posts.first.comments.first
    end
  end

  def test_preload_applies_to_all_chained_preloaded_scopes
    assert_queries_count(3) do
      post = Post.with_comments.with_tags.first
      assert post
    end
  end

  def test_extracted_association
    relation_authors = assert_queries_count(2) { Post.all.extract_associated(:author) }
    root_authors = assert_queries_count(2) { Post.extract_associated(:author) }
    assert_equal relation_authors, root_authors
    assert_equal Post.all.collect(&:author), relation_authors
  end

  def test_find_with_included_associations
    assert_queries_count(2) do
      posts = Post.includes(:comments).order("posts.id")
      assert posts.first.comments.first
    end

    assert_queries_count(2) do
      posts = Post.all.includes(:comments).order("posts.id")
      assert posts.first.comments.first
    end

    assert_queries_count(2) do
      posts = Post.includes(:author).order("posts.id")
      assert posts.first.author
    end

    assert_queries_count(3) do
      posts = Post.includes(:author, :comments).order("posts.id")
      assert posts.first.author
      assert posts.first.comments.first
    end
  end

  def test_default_scoping_finder_methods
    developers = DeveloperCalledDavid.order("id").map(&:id).sort
    assert_equal Developer.where(name: "David").map(&:id).sort, developers
  end

  def test_includes_with_select
    query = Post.select("legacy_comments_count AS ranking").order("ranking").includes(:comments)
      .where(comments: { id: 1 })

    assert_equal ["legacy_comments_count AS ranking"], query.select_values
    assert_equal 1, query.to_a.size
  end

  def test_preloading_with_associations_and_merges
    post = Post.create! title: "Uhuu", body: "body"
    reader = Reader.create! post_id: post.id, person_id: 1
    comment = Comment.create! post_id: post.id, body: "body"

    assert_not_respond_to comment, :readers

    post_rel = Post.preload(:readers).joins(:readers).where(title: "Uhuu")
    result_comment = Comment.joins(:post).merge(post_rel).to_a.first
    assert_equal comment, result_comment

    assert_no_queries do
      assert_equal post, result_comment.post
      assert_equal [reader], result_comment.post.readers.to_a
    end

    post_rel = Post.includes(:readers).where(title: "Uhuu")
    result_comment = Comment.joins(:post).merge(post_rel).first
    assert_equal comment, result_comment

    assert_no_queries do
      assert_equal post, result_comment.post
      assert_equal [reader], result_comment.post.readers.to_a
    end
  end

  def test_preloading_with_associations_default_scopes_and_merges
    post = Post.create! title: "Uhuu", body: "body"
    reader = Reader.create! post_id: post.id, person_id: 1

    post_rel = PostWithPreloadDefaultScope.preload(:readers).joins(:readers).where(title: "Uhuu")
    result_post = PostWithPreloadDefaultScope.all.merge(post_rel).to_a.first

    assert_no_queries do
      assert_equal [reader], result_post.readers.to_a
    end

    post_rel = PostWithIncludesDefaultScope.includes(:readers).where(title: "Uhuu")
    result_post = PostWithIncludesDefaultScope.all.merge(post_rel).to_a.first

    assert_no_queries do
      assert_equal [reader], result_post.readers.to_a
    end
  end

  def test_loading_with_one_association
    posts = Post.preload(:comments)
    post = posts.find { |p| p.id == 1 }
    assert_equal 2, post.comments.size
    assert_includes post.comments, comments(:greetings)

    post = Post.where("posts.title = 'Welcome to the weblog'").preload(:comments).first
    assert_equal 2, post.comments.size
    assert_includes post.comments, comments(:greetings)

    posts = Post.preload(:last_comment)
    post = posts.find { |p| p.id == 1 }
    assert_equal Post.find(1).last_comment, post.last_comment
  end

  def test_to_sql_on_eager_join
    expected = capture_sql {
      Post.eager_load(:last_comment).order("comments.id DESC").to_a
    }.first
    actual = Post.eager_load(:last_comment).order("comments.id DESC").to_sql
    assert_equal expected, actual
  end

  def test_to_sql_on_eager_load_with_limit
    # Posts without comments need an order of their own, or any of them can be picked.
    orders = [
      "posts.id DESC",
      "comments.id DESC, posts.id",
      "LENGTH(comments.body), comments.id, posts.id",
      "LENGTH(posts.title), posts.id",
      "posts.id, LENGTH(posts.title)",
    ]

    orders.each do |order|
      relation = Post.eager_load(:comments).order(Arel.sql(order)).limit(3).offset(1)

      sql = assert_no_queries { relation.to_sql }
      assert_equal relation.map(&:id).sort, Post.lease_connection.select_rows(sql).map { |row| row.first.to_i }.uniq.sort, order
    end
  end

  def test_to_sql_on_eager_load_with_limit_and_composite_primary_key
    3.times { |i| Cpk::Order.create!(id: [7, i + 1]).books.create!(id: [7, i + 1]) }

    ["cpk_orders.id DESC", "cpk_books.id DESC", "ABS(cpk_orders.id) DESC"].each do |order|
      relation = Cpk::Order.eager_load(:books).where(shop_id: 7).order(Arel.sql(order)).limit(2)

      sql = assert_no_queries { relation.to_sql }
      assert_equal relation.map(&:id).sort, Cpk::Order.find_by_sql("SELECT shop_id, id FROM cpk_orders WHERE (id, shop_id) IN (SELECT t0_r0, t0_r1 FROM (#{sql}) AS loaded)").map(&:id).sort, order
    end
  end

  def test_to_sql_on_scoped_proxy
    auth = Author.first
    Post.where("1=1").written_by(auth)
    assert_not auth.posts.to_sql.include?("1=1")
  end

  def test_loading_with_one_association_with_non_preload
    posts = Post.eager_load(:last_comment).order("comments.id DESC")
    post = posts.find { |p| p.id == 1 }
    assert_equal Post.find(1).last_comment, post.last_comment
  end

  def test_dynamic_find_by_attributes
    david = authors(:david)
    author = Author.preload(:taggings).find_by_id(david.id)
    expected_taggings = taggings(:welcome_general, :thinking_general)

    assert_no_queries do
      assert_equal expected_taggings, author.taggings.uniq.sort_by(&:id)
    end

    authors = Author.all
    assert_equal david, authors.find_by_id_and_name(david.id, david.name)
    assert_equal david, authors.find_by_id_and_name!(david.id, david.name)
  end

  def test_dynamic_find_by_attributes_bang
    author = Author.all.find_by_id!(authors(:david).id)
    assert_equal "David", author.name

    assert_raises(ActiveRecord::RecordNotFound) { Author.all.find_by_id_and_name!(20, "invalid") }
  end

  def test_find_id
    authors = Author.all

    david = authors.find(authors(:david).id)
    assert_equal "David", david.name

    assert_raises(ActiveRecord::RecordNotFound) { authors.where(name: "lifo").find("42") }
  end

  def test_find_ids
    authors = Author.order("id ASC")

    results = authors.find(authors(:david).id, authors(:mary).id)
    assert_kind_of Array, results
    assert_equal 2, results.size
    assert_equal "David", results[0].name
    assert_equal "Mary", results[1].name
    assert_equal results, authors.find([authors(:david).id, authors(:mary).id])

    assert_raises(ActiveRecord::RecordNotFound) { authors.where(name: "lifo").find(authors(:david).id, "42") }
    assert_raises(ActiveRecord::RecordNotFound) { authors.find(["42", 43]) }
  end

  def test_find_in_empty_array
    authors = Author.all.where(id: [])
    assert_predicate authors.to_a, :blank?
  end

  def test_where_with_ar_object
    author = Author.first
    authors = Author.all.where(id: author)
    assert_equal 1, authors.to_a.length
  end

  def test_where_with_ar_relation
    author = Post.last.author
    posts = Post.all.where(author: author)
    assert_equal 3, posts.to_a.length
  end

  def test_where_id_with_delegated_ar_object
    decorator = Class.new(SimpleDelegator)
    author = Author.first
    assert_equal 1, Author.where(id: decorator.new(author)).to_a.length
    assert_equal 1, Author.where(id: [decorator.new(author)]).to_a.length
  end

  def test_where_id_with_list_of_delegated_ar_objects
    decorator = Class.new(SimpleDelegator)
    authors = Author.first(2)
    assert_equal authors, Author.where(id: authors.map { |author| decorator.new(author) }).order(:id).to_a
  end

  def test_where_relation_with_delegated_ar_object
    decorator = Class.new(SimpleDelegator)
    author = Post.last.author
    assert_equal 3, Post.where(author: decorator.new(author)).to_a.length
    assert_equal 3, Post.where(author: [decorator.new(author)]).to_a.length
  end

  def test_find_by_with_delegated_ar_object
    decorator = Class.new(SimpleDelegator)
    author = Author.first
    assert_equal author, Author.find_by(id: decorator.new(author))
    assert_equal author, Author.find_by(id: [decorator.new(author)])
  end

  def test_find_with_list_of_ar
    author = Author.first
    authors = Author.find([author.id])
    assert_equal author, authors.first
  end

  def test_find_by_id_with_list_of_ar
    author = Author.first
    authors = Author.find_by_id([author])
    assert_equal author, authors
  end

  def test_find_all_using_where_twice_should_or_the_relation
    david = authors(:david)
    relation = Author.unscoped
    relation = relation.where(name: david.name)
    relation = relation.where(name: "Santiago")
    relation = relation.where(id: david.id)
    assert_equal [], relation.to_a
  end

  def test_multi_where_ands_queries
    relation = Author.unscoped
    david = authors(:david)
    sql = relation.where(name: david.name).where(name: "Santiago").to_sql
    assert_match("AND", sql)
  end

  def test_find_all_with_multiple_should_use_and
    david = authors(:david)
    relation = [
      { name: david.name },
      { name: "Santiago" },
      { name: "tenderlove" },
    ].inject(Author.unscoped) do |memo, param|
      memo.where(param)
    end
    assert_equal [], relation.to_a
  end

  def test_typecasting_where_with_array
    ids = Author.pluck(:id)
    slugs = ids.map { |id| "#{id}-as-a-slug" }

    assert_equal Author.where(id: ids).to_a, Author.where(id: slugs).to_a
  end

  def test_find_all_using_where_with_relation
    david = authors(:david)
    assert_queries_count(1) {
      relation = Author.where(id: Author.where(id: david.id))
      assert_equal [david], relation.to_a
    }

    assert_queries_count(1) {
      relation = Author.where("id in (?)", Author.where(id: david).select(:id))
      assert_equal [david], relation.to_a
    }

    assert_queries_count(1) do
      relation = Author.where("id in (:author_ids)", author_ids: Author.where(id: david).select(:id))
      assert_equal [david], relation.to_a
    end
  end

  def test_find_all_using_where_with_relation_with_bound_values
    david = authors(:david)
    davids_posts = david.posts.order(:id).to_a

    assert_queries_count(1) do
      relation = Post.where(id: david.posts.select(:id))
      assert_equal davids_posts, relation.order(:id).to_a
    end

    assert_queries_count(1) do
      relation = Post.where("id in (?)", david.posts.select(:id))
      assert_equal davids_posts, relation.order(:id).to_a, "should process Relation as bind variables"
    end

    assert_queries_count(1) do
      relation = Post.where("id in (:post_ids)", post_ids: david.posts.select(:id))
      assert_equal davids_posts, relation.order(:id).to_a, "should process Relation as named bind variables"
    end
  end

  def test_find_all_using_where_with_relation_and_alternate_primary_key
    cool_first = minivans(:cool_first)
    assert_queries_count(1) {
      relation = Minivan.where(minivan_id: Minivan.where(name: cool_first.name))
      assert_equal [cool_first], relation.to_a
    }
  end

  def test_find_all_using_where_with_relation_with_no_selects_and_composite_primary_key_raises
    order = cpk_orders(:cpk_groceries_order_1)
    subquery = Cpk::Order.where(Cpk::Order.primary_key => [order.id])

    assert_nothing_raised do
      Cpk::Order.where(id: subquery.select(:id)).to_a
    end

    error = assert_raise(ArgumentError) do
      Cpk::Order.where(id: subquery).to_a
    end

    assert_equal "Cannot map composite primary key [\"shop_id\", \"id\"] to id", error.message
  end

  def test_find_all_using_where_with_relation_does_not_alter_select_values
    david = authors(:david)

    subquery = Author.where(id: david.id)

    assert_queries_count(1) {
      relation = Author.where(id: subquery)
      assert_equal [david], relation.to_a
    }

    assert_equal 0, subquery.select_values.size
  end

  def test_find_all_using_where_with_relation_with_joins
    david = authors(:david)
    assert_queries_count(1) {
      relation = Author.where(id: Author.joins(:posts).where(id: david.id))
      assert_equal [david], relation.to_a
    }
  end

  def test_find_all_using_where_with_relation_with_select_to_build_subquery
    david = authors(:david)
    assert_queries_count(1) {
      relation = Author.where(name: Author.where(id: david.id).select(:name))
      assert_equal [david], relation.to_a
    }
  end

  def test_last
    authors = Author.all
    assert_equal authors(:bob), authors.last
  end

  def test_select_with_aggregates
    posts = Post.select(:title, :body)

    assert_equal 11, posts.count(:all)
    assert_equal 11, posts.size
    assert_predicate posts, :any?
    assert_predicate posts, :many?
    assert_not_empty posts
  end

  def test_select_takes_a_variable_list_of_args
    david = developers(:david)

    developer = Developer.where(id: david.id).select(:name, :salary).first
    assert_equal david.name, developer.name
    assert_equal david.salary, developer.salary
  end

  def test_select_takes_an_aliased_attribute
    first = topics(:first)

    topic = Topic.where(id: first.id).select(:heading).first
    assert_equal first.heading, topic.heading
  end

  def test_count
    posts = Post.all

    assert_equal 11, posts.count
    assert_equal 11, posts.count(:all)
    assert_equal 11, posts.count(:id)

    assert_equal 3, posts.where("legacy_comments_count > 1").count
    assert_equal 6, posts.where(comments_count: 0).count
  end

  def test_count_with_block
    posts = Post.all
    assert_equal 8, posts.count { |p| p.comments_count.even? }
  end

  def test_count_on_association_relation
    author = Author.last
    another_author = Author.first
    posts = Post.where(author_id: author.id)

    assert_equal author.posts.where(author_id: author.id).size, posts.count

    assert_equal 0, author.posts.where(author_id: another_author.id).size
    assert_empty author.posts.where(author_id: another_author.id)
  end

  def test_count_with_distinct
    posts = Post.all

    assert_equal 4, posts.distinct(true).count(:comments_count)
    assert_equal 11, posts.distinct(false).count(:comments_count)

    assert_equal 4, posts.distinct(true).select(:comments_count).count
    assert_equal 11, posts.distinct(false).select(:comments_count).count
  end

  def test_size_with_distinct
    posts = Post.distinct.select(:author_id, :comments_count)
    assert_queries_count(1) { assert_equal 8, posts.size }
    assert_queries_count(1) { assert_equal 8, posts.load.size }
  end

  def test_size_with_eager_loading_and_custom_order
    posts = Post.includes(:comments).order("comments.id")
    assert_queries_count(1) { assert_equal 11, posts.size }
    assert_queries_count(1) { assert_equal 11, posts.load.size }
  end

  def test_size_with_eager_loading_and_custom_select_and_order
    posts = Post.includes(:comments).order("comments.id").select(:type)
    assert_queries_count(1) { assert_equal 11, posts.size }
    assert_queries_count(1) { assert_equal 11, posts.load.size }
  end

  def test_size_with_eager_loading_and_custom_order_and_distinct
    posts = Post.includes(:comments).order("comments.id").distinct
    assert_queries_count(1) { assert_equal 11, posts.size }
    assert_queries_count(1) { assert_equal 11, posts.load.size }
  end

  def test_size_with_eager_loading_and_manual_distinct_select_and_custom_order
    accounts = Account.select("DISTINCT accounts.firm_id").order("accounts.firm_id")

    assert_queries_count(1) { assert_equal 5, accounts.size }
    assert_queries_count(1) { assert_equal 5, accounts.load.size }
  end

  def test_count_explicit_columns
    Post.update_all(comments_count: nil)
    posts = Post.all

    assert_equal [0], posts.select("comments_count").where("id is not null").group("id").order("id").count.values.uniq
    assert_equal 0, posts.where("id is not null").select("comments_count").count

    assert_equal 11, posts.select("comments_count").count("id")
    assert_equal 0, posts.select("comments_count").count
    assert_equal 0, posts.count(:comments_count)
    assert_equal 0, posts.count("comments_count")
  end

  def test_multiple_selects
    post = Post.all.select("comments_count").select("title").order("id ASC").first
    assert_equal "Welcome to the weblog", post.title
    assert_equal 2, post.comments_count
  end

  def test_size
    posts = Post.all

    assert_queries_count(1) { assert_equal 11, posts.size }
    assert_not_predicate posts, :loaded?

    best_posts = posts.where(comments_count: 0)
    best_posts.load # force load
    assert_no_queries { assert_equal 6, best_posts.size }
  end

  def test_size_with_limit
    posts = Post.limit(10)

    assert_queries_count(1) { assert_equal 10, posts.size }
    assert_not_predicate posts, :loaded?

    best_posts = posts.where(comments_count: 0)
    best_posts.load # force load
    assert_no_queries { assert_equal 6, best_posts.size }
  end

  def test_size_with_zero_limit
    posts = Post.limit(0)

    assert_no_queries { assert_equal 0, posts.size }
    assert_not_predicate posts, :loaded?

    posts.load # force load
    assert_no_queries { assert_equal 0, posts.size }
  end

  def test_empty_with_zero_limit
    posts = Post.limit(0)

    assert_no_queries { assert_true posts.empty? }
    assert_not_predicate posts, :loaded?
  end

  def test_count_complex_chained_relations
    posts = Post.select("comments_count").where("id is not null").group("author_id").where("legacy_comments_count > 0")

    expected = { 1 => 4, 2 => 1 }
    assert_equal expected, posts.count
  end

  def test_empty
    posts = Post.all

    assert_queries_count(1) { assert_false posts.empty? }
    assert_not_predicate posts, :loaded?

    no_posts = posts.where(title: "")
    assert_queries_count(1) { assert_true no_posts.empty? }
    assert_not_predicate no_posts, :loaded?

    best_posts = posts.where(comments_count: 0)
    best_posts.load # force load
    assert_no_queries { assert_false best_posts.empty? }
  end

  def test_empty_complex_chained_relations
    posts = Post.select("comments_count").where("id is not null").group("author_id").where("legacy_comments_count > 0")

    assert_queries_count(1) { assert_false posts.empty? }
    assert_not_predicate posts, :loaded?

    no_posts = posts.where(title: "")
    assert_queries_count(1) { assert_true no_posts.empty? }
    assert_not_predicate no_posts, :loaded?
  end

  def test_any
    posts = Post.all

    assert_queries_count(3) do
      assert_predicate posts, :any? # Uses COUNT()
      assert_not_predicate posts.where(id: nil), :any?

      assert posts.any? { |p| p.id > 0 }
      assert_not posts.any? { |p| p.id <= 0 }

      assert posts.any?(Post)
      assert_not posts.any?(Comment)
    end

    assert_predicate posts, :loaded?
  end

  def test_many
    posts = Post.all

    assert_queries_count(2) do
      assert_predicate posts, :many? # Uses COUNT()
      assert posts.many? { |p| p.id > 0 }
      assert_not posts.many? { |p| p.id < 2 }
    end

    assert_predicate posts, :loaded?
  end

  def test_many_with_limits
    posts_with_limit = Post.limit(5)
    posts_with_limit_one = Post.limit(1)

    assert_predicate posts_with_limit, :many?
    assert_not_predicate posts_with_limit, :loaded?

    assert_not_predicate posts_with_limit_one, :many?
    assert_not_predicate posts_with_limit_one, :loaded?
  end

  def test_many_with_group
    posts = Post.joins(:comments).group(:id)

    assert_queries_count(1) do
      assert_predicate posts, :many?
    end
    assert_not_predicate posts, :loaded?

    assert_not_predicate posts.where(id: 1), :many?
    assert_not_predicate posts.where(id: -1), :many?
  end

  def test_many_with_aggregate_select_and_group
    posts = Post.select("posts.*, COUNT(comments.id) AS comments_count").joins(:comments).group(:id)

    assert_predicate posts, :many?
    assert_not_predicate posts.where(id: 1), :many?
  end

  def test_many_with_multiple_select_values
    posts = Post.select("posts.*, 1 AS one")

    assert_predicate posts, :many?
    assert_predicate posts.limit(5), :many?
    assert_not_predicate posts.where(id: 1), :many?
  end

  def test_none?
    posts = Post.all
    assert_queries_count(1) do
      assert_not posts.none? # Uses COUNT()
    end

    assert_not_predicate posts, :loaded?

    assert_queries_count(1) do
      assert posts.none? { |p| p.id < 0 }
      assert_not posts.none? { |p| p.id == 1 }

      assert posts.none?(Comment)
      assert_not posts.none?(Post)
    end

    assert_predicate posts, :loaded?
  end

  def test_one
    posts = Post.all
    assert_queries_count(1) do
      assert_not posts.one? # Uses COUNT()
    end

    assert_not_predicate posts, :loaded?

    assert_queries_count(1) do
      assert_not posts.one? { |p| p.id < 3 }
      assert posts.one? { |p| p.id == 1 }

      assert_not posts.one?(Post)
      assert_not posts.one?(Comment)
    end

    assert_predicate posts, :loaded?
  end

  def test_one_with_group
    posts = Post.joins(:comments).group(:id)

    assert_queries_count(1) do
      assert_not_predicate posts, :one?
    end
    assert_not_predicate posts, :loaded?

    assert_operator Post.find(1).comments.count, :>, 1
    assert_predicate posts.where(id: 1), :one?
    assert_not_predicate posts.where(id: -1), :one?
  end

  def test_one_with_aggregate_select_and_group
    posts = Post.select("posts.*, COUNT(comments.id) AS comments_count").joins(:comments).group(:id)

    assert_not_predicate posts, :one?
    assert_predicate posts.where(id: 1), :one?
  end

  def test_one_with_multiple_select_values
    posts = Post.select("posts.*, 1 AS one")

    assert_not_predicate posts, :one?
    assert_predicate posts.where(id: 1), :one?
  end

  def test_one_with_destroy
    posts = Post.all
    assert_queries_count(1) do
      assert_not posts.one?
    end

    posts.where.not(id: Post.first).destroy_all

    assert_equal 1, posts.size
    assert_predicate posts, :one?
  end

  def test_to_a_should_dup_target
    posts = Post.all

    original_size = posts.size
    removed = posts.to_a.pop

    assert_equal original_size, posts.size
    assert_includes posts.to_a, removed
  end

  def test_build
    posts = Post.all

    post = posts.new
    assert_kind_of Post, post
  end

  def test_scoped_build
    posts = Post.where(title: "You told a lie")

    post = posts.new
    assert_kind_of Post, post
    assert_equal "You told a lie", post.title
  end

  def test_create
    birds = Bird.all

    sparrow = birds.create
    assert_kind_of Bird, sparrow
    assert_not_predicate sparrow, :persisted?

    hen = birds.where(name: "hen").create
    assert_predicate hen, :persisted?
    assert_equal "hen", hen.name
  end

  def test_create_bang
    birds = Bird.all

    assert_raises(ActiveRecord::RecordInvalid) { birds.create! }

    hen = birds.where(name: "hen").create!
    assert_kind_of Bird, hen
    assert_predicate hen, :persisted?
    assert_equal "hen", hen.name
  end

  def test_create_with_polymorphic_association
    author = authors(:david)
    post = posts(:welcome)
    comment = Comment.where(post: post, author: author).create!(body: "hello")

    assert_equal author, comment.author
    assert_equal post, comment.post
  end

  def test_new_with_array
    green_birds = Bird.where(color: "green").new([{ name: "parrot" }, { name: "canary" }])
    assert_equal ["parrot", "canary"], green_birds.map(&:name)
    assert_equal ["green", "green"], green_birds.map(&:color)
    green_birds.each { |bird| assert_not_predicate bird, :persisted? }
  end

  def test_build_with_array
    green_birds = Bird.where(color: "green").build([{ name: "parrot" }, { name: "canary" }])
    assert_equal ["parrot", "canary"], green_birds.map(&:name)
    assert_equal ["green", "green"], green_birds.map(&:color)
    green_birds.each { |bird| assert_not_predicate bird, :persisted? }
  end

  def test_create_with_array
    green_birds = Bird.where(color: "green").create([{ name: "parrot" }, { name: "canary" }])
    assert_equal ["parrot", "canary"], green_birds.map(&:name)
    assert_equal ["green", "green"], green_birds.map(&:color)
    green_birds.each { |bird| assert_predicate bird, :persisted? }
  end

  def test_create_with_block
    sparrow = Bird.create do |bird|
      bird.name = "sparrow"
      bird.color = "gray"
    end

    assert_kind_of Bird, sparrow
    assert_predicate sparrow, :persisted?
    assert_equal "sparrow", sparrow.name
    assert_equal "gray", sparrow.color
  end

  def test_create_bang_with_array
    green_birds = Bird.where(color: "green").create!([{ name: "parrot" }, { name: "canary" }])
    assert_equal ["parrot", "canary"], green_birds.map(&:name)
    assert_equal ["green", "green"], green_birds.map(&:color)
    green_birds.each { |bird| assert_predicate bird, :persisted? }
  end

  def test_first_or_create
    parrot = Bird.where(color: "green").first_or_create(name: "parrot")
    assert_kind_of Bird, parrot
    assert_predicate parrot, :persisted?
    assert_equal "parrot", parrot.name
    assert_equal "green", parrot.color

    same_parrot = Bird.where(color: "green").first_or_create(name: "parakeet")
    assert_kind_of Bird, same_parrot
    assert_predicate same_parrot, :persisted?
    assert_equal parrot, same_parrot

    canary = Bird.where(Bird.arel_table[:color].is_distinct_from("green")).first_or_create(name: "canary")
    assert_equal "canary", canary.name
    assert_nil canary.color
  end

  def test_first_or_create_with_no_parameters
    parrot = Bird.where(color: "green").first_or_create
    assert_kind_of Bird, parrot
    assert_not_predicate parrot, :persisted?
    assert_equal "green", parrot.color
  end

  def test_first_or_create_with_block
    canary = Bird.create!(color: "yellow", name: "canary")
    parrot = Bird.where(color: "green").first_or_create do |bird|
      bird.name = "parrot"
      bird.enable_count = true
      assert_equal canary, Bird.find_by!(name: "canary")
    end
    assert_equal 1, parrot.total_count
    assert_kind_of Bird, parrot
    assert_predicate parrot, :persisted?
    assert_equal "green", parrot.color
    assert_equal "parrot", parrot.name

    same_parrot = Bird.where(color: "green").first_or_create { |bird| bird.name = "parakeet" }
    assert_equal parrot, same_parrot
  end

  def test_first_or_create_with_array
    several_green_birds = Bird.where(color: "green").first_or_create([{ name: "parrot" }, { name: "parakeet" }])
    assert_kind_of Array, several_green_birds
    several_green_birds.each { |bird| assert_predicate bird, :persisted? }

    same_parrot = Bird.where(color: "green").first_or_create([{ name: "hummingbird" }, { name: "macaw" }])
    assert_kind_of Bird, same_parrot
    assert_equal several_green_birds.first, same_parrot
  end

  def test_first_or_create_bang_with_valid_options
    parrot = Bird.where(color: "green").first_or_create!(name: "parrot")
    assert_kind_of Bird, parrot
    assert_predicate parrot, :persisted?
    assert_equal "parrot", parrot.name
    assert_equal "green", parrot.color

    same_parrot = Bird.where(color: "green").first_or_create!(name: "parakeet")
    assert_kind_of Bird, same_parrot
    assert_predicate same_parrot, :persisted?
    assert_equal parrot, same_parrot
  end

  def test_first_or_create_bang_with_invalid_options
    assert_raises(ActiveRecord::RecordInvalid) { Bird.where(color: "green").first_or_create!(pirate_id: 1) }
  end

  def test_first_or_create_bang_with_no_parameters
    assert_raises(ActiveRecord::RecordInvalid) { Bird.where(color: "green").first_or_create! }
  end

  def test_first_or_create_bang_with_valid_block
    canary = Bird.create!(color: "yellow", name: "canary")
    parrot = Bird.where(color: "green").first_or_create! do |bird|
      bird.name = "parrot"
      bird.enable_count = true
      assert_equal canary, Bird.find_by!(name: "canary")
    end
    assert_equal 1, parrot.total_count
    assert_kind_of Bird, parrot
    assert_predicate parrot, :persisted?
    assert_equal "green", parrot.color
    assert_equal "parrot", parrot.name

    same_parrot = Bird.where(color: "green").first_or_create! { |bird| bird.name = "parakeet" }
    assert_equal parrot, same_parrot
  end

  def test_first_or_create_bang_with_invalid_block
    assert_raise(ActiveRecord::RecordInvalid) do
      Bird.where(color: "green").first_or_create! { |bird| bird.pirate_id = 1 }
    end
  end

  def test_first_or_create_bang_with_valid_array
    several_green_birds = Bird.where(color: "green").first_or_create!([{ name: "parrot" }, { name: "parakeet" }])
    assert_kind_of Array, several_green_birds
    several_green_birds.each { |bird| assert_predicate bird, :persisted? }

    same_parrot = Bird.where(color: "green").first_or_create!([{ name: "hummingbird" }, { name: "macaw" }])
    assert_kind_of Bird, same_parrot
    assert_equal several_green_birds.first, same_parrot
  end

  def test_first_or_create_bang_with_invalid_array
    assert_raises(ActiveRecord::RecordInvalid) { Bird.where(color: "green").first_or_create!([ { name: "parrot" }, { pirate_id: 1 } ]) }
  end

  def test_first_or_initialize
    parrot = Bird.where(color: "green").first_or_initialize(name: "parrot")
    assert_kind_of Bird, parrot
    assert_not_predicate parrot, :persisted?
    assert_predicate parrot, :valid?
    assert_predicate parrot, :new_record?
    assert_equal "parrot", parrot.name
    assert_equal "green", parrot.color

    canary = Bird.where(Bird.arel_table[:color].is_distinct_from("green")).first_or_initialize(name: "canary")
    assert_equal "canary", canary.name
    assert_nil canary.color
  end

  def test_first_or_initialize_with_no_parameters
    parrot = Bird.where(color: "green").first_or_initialize
    assert_kind_of Bird, parrot
    assert_not_predicate parrot, :persisted?
    assert_not_predicate parrot, :valid?
    assert_predicate parrot, :new_record?
    assert_equal "green", parrot.color
  end

  def test_first_or_initialize_with_block
    canary = Bird.create!(color: "yellow", name: "canary")
    parrot = Bird.where(color: "green").first_or_initialize do |bird|
      bird.name = "parrot"
      bird.enable_count = true
      assert_equal canary, Bird.find_by!(name: "canary")
    end
    assert_equal 1, parrot.total_count
    assert_kind_of Bird, parrot
    assert_not_predicate parrot, :persisted?
    assert_predicate parrot, :valid?
    assert_predicate parrot, :new_record?
    assert_equal "green", parrot.color
    assert_equal "parrot", parrot.name
  end

  def test_find_or_create_by
    assert_nil Bird.find_by(name: "bob")

    bird = Bird.find_or_create_by(name: "bob")
    assert_predicate bird, :persisted?

    assert_equal bird, Bird.find_or_create_by(name: "bob")
  end

  def test_find_or_create_by_race_condition
    assert_nil Subscriber.find_by(nick: "bob")

    bob = Subscriber.create!(nick: "bob")
    relation = Subscriber.all

    results = [nil, bob]
    find_by_mock = -> (*) do
      assert_not_predicate results, :empty?
      results.shift
    end

    relation.stub(:find_by, find_by_mock) do
      relation.stub(:take!, find_by_mock) do # use :take! instead of :find_by! because of the rewhere change
        assert_equal bob, relation.find_or_create_by(nick: "bob")
      end
    end

    assert_predicate results, :empty?
  end

  def test_find_or_create_by_with_create_with
    assert_nil Bird.find_by(name: "bob")

    bird = Bird.create_with(color: "green").find_or_create_by(name: "bob")
    assert_predicate bird, :persisted?
    assert_equal "green", bird.color

    assert_equal bird, Bird.create_with(color: "blue").find_or_create_by(name: "bob")
  end

  def test_find_or_create_by_with_block
    assert_nil Bird.find_by(name: "bob")

    bird = Bird.find_or_create_by(name: "bob") do |record|
      record.color = "blue"
    end
    assert_predicate bird, :persisted?
    assert_equal "bob", bird.name
    assert_equal "blue", bird.color

    assert_equal bird, Bird.find_or_create_by(name: "bob", color: "blue")
  end

  def test_find_or_create_by!
    assert_raises(ActiveRecord::RecordInvalid) { Bird.find_or_create_by!(color: "green") }
  end

  def test_create_or_find_by
    assert_nil Subscriber.find_by(nick: "bob")

    subscriber = Subscriber.create!(nick: "bob")

    assert_equal subscriber, Subscriber.create_or_find_by(nick: "bob")
    assert_not_equal subscriber, Subscriber.create_or_find_by(nick: "cat")
  end

  def test_create_or_find_by_with_polluted_scope
    subscriber = Subscriber.create!(nick: "bob")

    scoped_relation = Subscriber.where(nick: "alice")

    assert_equal subscriber, scoped_relation.create_or_find_by(nick: "bob")
  end

  def test_create_or_find_by_bang_with_polluted_scope
    subscriber = Subscriber.create!(nick: "bob")
    scoped_relation = Subscriber.where(nick: "alice")

    assert_equal subscriber, scoped_relation.create_or_find_by!(nick: "bob")
  end

  def test_create_or_find_by_rollbacks_a_transaction
    assert_no_difference(-> { Car.count }) do
      car = BrokenCar.create_or_find_by(name: "Civic")

      assert_instance_of(BrokenCar, car)
      assert_not_predicate(car, :persisted?)
    end
  end

  def test_create_or_find_by_bang_rollbacks_a_transaction
    assert_no_difference(-> { Car.count }) do
      car = BrokenCar.create_or_find_by!(name: "Civic")

      assert_instance_of(BrokenCar, car)
      assert_not_predicate(car, :persisted?)
    end
  end

  def test_create_or_find_by_on_a_collections_rollbacks_a_transaction_when_owner_is_not_persisted
    car = BrokenCar.create(name: "Civic")
    assert_not_predicate(car, :persisted?)

    assert_raises(ActiveRecord::RecordNotSaved) do
      car.wheels.create_or_find_by!(size: 1500)
    end
  end

  def test_create_or_find_by_with_block
    assert_nil Subscriber.find_by(nick: "bob")

    subscriber = Subscriber.create_or_find_by(nick: "bob") do |record|
      record.name = "the builder"
    end

    assert_equal "bob", subscriber.nick
    assert_equal "the builder", subscriber.name
    assert_predicate subscriber, :persisted?
    assert_equal subscriber, Subscriber.create_or_find_by(nick: "bob")
    assert_not_equal subscriber, Subscriber.create_or_find_by(nick: "cat")
  end

  def test_create_or_find_by_should_not_raise_due_to_validation_errors
    assert_nothing_raised do
      bird = Bird.create_or_find_by(color: "green")
      assert_true bird.invalid?
    end
  end

  def test_create_or_find_by_with_non_unique_attributes
    Subscriber.create!(nick: "bob", name: "the builder")

    assert_raises(ActiveRecord::RecordNotFound) do
      Subscriber.create_or_find_by(nick: "bob", name: "the cat")
    end
  end

  def test_create_or_find_by_within_transaction
    assert_nil Subscriber.find_by(nick: "bob")

    subscriber = Subscriber.create!(nick: "bob")

    Subscriber.transaction do
      assert_equal subscriber, Subscriber.create_or_find_by(nick: "bob")
      assert_not_equal subscriber, Subscriber.create_or_find_by(nick: "cat")
    end
  end

  def test_create_or_find_by_with_bang
    assert_nil Subscriber.find_by(nick: "bob")

    subscriber = Subscriber.create!(nick: "bob")

    assert_equal subscriber, Subscriber.create_or_find_by!(nick: "bob")
    assert_not_equal subscriber, Subscriber.create_or_find_by!(nick: "cat")
  end

  def test_create_or_find_by_with_bang_should_raise_due_to_validation_errors
    assert_raises(ActiveRecord::RecordInvalid) { Bird.create_or_find_by!(color: "green") }
  end

  def test_create_or_find_by_with_bang_with_non_unique_attributes
    Subscriber.create!(nick: "bob", name: "the builder")

    assert_raises(ActiveRecord::RecordNotFound) do
      Subscriber.create_or_find_by!(nick: "bob", name: "the cat")
    end
  end

  def test_create_or_find_by_with_bang_within_transaction
    assert_nil Subscriber.find_by(nick: "bob")

    subscriber = Subscriber.create!(nick: "bob")

    Subscriber.transaction do
      assert_equal subscriber, Subscriber.create_or_find_by!(nick: "bob")
      assert_not_equal subscriber, Subscriber.create_or_find_by!(nick: "cat")
    end
  end

  def test_find_or_initialize_by
    assert_nil Bird.find_by(name: "bob")

    bird = Bird.find_or_initialize_by(name: "bob")
    assert_predicate bird, :new_record?
    bird.save!

    assert_equal bird, Bird.find_or_initialize_by(name: "bob")
  end

  def test_find_or_initialize_by_with_block
    assert_nil Bird.find_by(name: "bob")

    bird = Bird.find_or_initialize_by(name: "bob") do |record|
      record.color = "blue"
    end
    assert_predicate bird, :new_record?
    assert_equal "bob", bird.name
    assert_equal "blue", bird.color
    bird.save!

    assert_equal bird, Bird.find_or_initialize_by(name: "bob", color: "blue")
  end

  def test_find_or_initialize_by_with_cpk_association
    order1 = Cpk::Order.create!(id: [1, 1])
    order2 = Cpk::Order.create!(id: [1, 2])
    Cpk::Book.create!(id: [2, 1], order: order1)
    book = Cpk::Book.find_or_initialize_by(order: order2)
    assert_equal order2, book.order
  end

  def test_explicit_create_with
    hens = Bird.where(name: "hen")
    assert_equal "hen", hens.new.name

    hens = hens.create_with(name: "cock")
    assert_equal "cock", hens.new.name
  end

  def test_create_with_nested_attributes
    assert_difference("Project.count", 1) do
      developers = Developer.where(name: "Aaron")
      developers = developers.create_with(
        projects_attributes: [{ name: "p1" }]
      )
      developers.create!
    end
  end

  def test_except
    relation = Post.where(author_id: 1).order("id ASC").limit(1)
    assert_equal [posts(:welcome)], relation.to_a

    author_posts = relation.except(:order, :limit)
    assert_equal Post.where(author_id: 1).sort_by(&:id), author_posts.sort_by(&:id)
    assert_equal author_posts.sort_by(&:id), relation.scoping { Post.except(:order, :limit).sort_by(&:id) }

    all_posts = relation.except(:where, :order, :limit)
    assert_equal Post.all.sort_by(&:id), all_posts.sort_by(&:id)
    assert_equal all_posts.sort_by(&:id), relation.scoping { Post.except(:where, :order, :limit).sort_by(&:id) }
  end

  def test_only
    relation = Post.where(author_id: 1).order("id ASC").limit(1)
    assert_equal [posts(:welcome)], relation.to_a

    author_posts = relation.only(:where)
    assert_equal Post.where(author_id: 1).sort_by(&:id), author_posts.sort_by(&:id)
    assert_equal author_posts.sort_by(&:id), relation.scoping { Post.only(:where).sort_by(&:id) }

    all_posts = relation.only(:order)
    assert_equal Post.order("id ASC").to_a, all_posts.to_a
    assert_equal all_posts.to_a, relation.scoping { Post.only(:order).to_a }
  end

  def test_anonymous_extension
    relation = Post.where(author_id: 1).order("id ASC").extending do
      def author # rubocop:disable Lint/NestedMethodDefinition
        "lifo"
      end
    end

    assert_equal "lifo", relation.author
    assert_equal "lifo", relation.limit(1).author
  end

  def test_named_extension
    relation = Post.where(author_id: 1).order("id ASC").extending(Post::NamedExtension)
    assert_equal "lifo", relation.author
    assert_equal "lifo", relation.limit(1).author
  end

  def test_order_by_relation_attribute
    assert_equal Post.order(Post.arel_table[:title]).to_a, Post.order("title").to_a
  end

  def test_default_scope_order_with_scope_order
    assert_equal "zyke", CoolCar.order_using_new_style.limit(1).first.name
    assert_equal "zyke", FastCar.order_using_new_style.limit(1).first.name
  end

  def test_order_using_scoping
    car1 = CoolCar.order("id DESC").scoping do
      CoolCar.all.merge!(order: "id asc").first
    end
    assert_equal "zyke", car1.name

    car2 = FastCar.order("id DESC").scoping do
      FastCar.all.merge!(order: "id asc").first
    end
    assert_equal "zyke", car2.name
  end

  def test_unscoped_block_style
    assert_equal "honda", CoolCar.unscoped { CoolCar.order_using_new_style.limit(1).first.name }
    assert_equal "honda", FastCar.unscoped { FastCar.order_using_new_style.limit(1).first.name }
  end

  def test_intersection_with_array
    relation = Author.where(name: "David")
    rails_author = relation.first

    assert_equal [rails_author], [rails_author] & relation
    assert_equal [rails_author], relation & [rails_author]
  end

  def test_primary_key
    assert_equal "id", Post.all.primary_key
  end

  def test_ordering_with_extra_spaces
    assert_equal authors(:david), Author.order("id DESC , name DESC").last
  end

  def test_distinct
    tag1 = Tag.create(name: "Foo")
    tag2 = Tag.create(name: "Foo")

    query = Tag.select(:name).where(id: [tag1.id, tag2.id])

    assert_equal ["Foo", "Foo"], query.map(&:name)
    assert_queries_match(/DISTINCT/) do
      assert_equal ["Foo"], query.distinct.map(&:name)
    end
    assert_queries_match(/DISTINCT/) do
      assert_equal ["Foo"], query.distinct(true).map(&:name)
    end
    assert_equal ["Foo", "Foo"], query.distinct(true).distinct(false).map(&:name)
  end

  def test_doesnt_add_having_values_if_options_are_blank
    scope = Post.having("")
    assert_empty scope.having_clause

    scope = Post.having([])
    assert_empty scope.having_clause
  end

  def test_having_with_binds_for_both_where_and_having
    post = Post.first
    having_then_where = Post.having(id: post.id).where(title: post.title).group(:id)
    where_then_having = Post.where(title: post.title).having(id: post.id).group(:id)

    assert_equal [post], having_then_where
    assert_equal [post], where_then_having
  end

  def test_multiple_where_and_having_clauses
    post = Post.first
    having_then_where = Post.having(id: post.id).where(title: post.title)
      .having(id: post.id).where(title: post.title).group(:id)

    assert_equal [post], having_then_where
  end

  def test_grouping_by_column_with_reserved_name
    assert_equal [], Possession.select(:where).group(:where).to_a
  end

  def test_joined_includes_values_is_deprecated
    scope = Post.includes(:comments, :author).joins(:comments)

    assert_deprecated("joined_includes_values is deprecated", ActiveRecord.deprecator) do
      assert_equal [:comments], scope.joined_includes_values
    end
  end

  def test_includes_with_joins_on_same_association_triggers_eager_loading
    assert_true Post.includes(:comments).joins(:comments).eager_loading?
    assert_false Post.includes(:author).joins(:comments).eager_loading?
  end

  def test_references_triggers_eager_loading
    scope = Post.includes(:comments)
    assert_false scope.eager_loading?
    assert_true scope.references(:comments).eager_loading?
  end

  def test_eager_loading_does_not_build_joins_without_references_to_other_tables
    scope = Post.includes(:author).joins(:comments)

    [scope, scope.references(:posts), scope.order("posts.title")].each do |relation|
      assert_not_called(relation, :build_joins) do
        assert_false relation.eager_loading?
      end
    end
  end

  def test_references_to_own_and_other_tables_with_joins
    scope = Post.includes(:author).joins(:comments)

    assert_false scope.references(:posts, :comments).eager_loading?
    assert_true scope.references(:posts, :authors).eager_loading?
  end

  def test_references_to_a_table_alias_in_a_string_join_does_not_trigger_eager_loading
    ["c", "cs"].each do |name|
      scope = Post.includes(:author).joins("LEFT JOIN comments #{name} ON #{name}.post_id = posts.id")

      assert_false scope.references(name).eager_loading?
      assert_true scope.references(name, :authors).eager_loading?
    end
  end

  def test_references_doesnt_trigger_eager_loading_if_reference_not_included
    scope = Post.references(:comments)
    assert_false scope.eager_loading?
  end

  def test_order_triggers_eager_loading
    scope = Post.includes(:comments).order("comments.label ASC")
    assert_true scope.eager_loading?
  end

  def test_order_doesnt_trigger_eager_loading_when_ordering_using_the_owner_table
    scope = Post.includes(:comments).order("posts.title ASC")
    assert_false scope.eager_loading?
  end

  def test_order_triggers_eager_loading_when_ordering_using_symbols
    scope = Post.includes(:comments).order(:"comments.label")
    assert_true scope.eager_loading?
  end

  def test_order_doesnt_trigger_eager_loading_when_ordering_using_owner_table_and_symbols
    scope = Post.includes(:comments).order(:"posts.title")
    assert_false scope.eager_loading?
  end

  def test_order_triggers_eager_loading_when_ordering_using_hash_syntax
    scope = Post.includes(:comments).order({ "comments.label": :ASC })
    assert_true scope.eager_loading?
  end

  def test_order_doesnt_trigger_eager_loading_when_ordering_using_the_owner_table_and_hash_syntax
    scope = Post.includes(:comments).order({ "posts.title": :ASC })
    assert_false scope.eager_loading?
  end

  def test_order_doesnt_trigger_eager_loading_when_ordering_using_an_sql_literal_with_a_direction
    scope = Post.includes(:comments).order(Arel.sql("1.0 * posts.tags_count").desc)
    assert_false scope.eager_loading?
  end

  def test_order_triggers_eager_loading_when_ordering_using_an_sql_literal_of_a_qualified_column
    scope = Post.includes(:comments).order(Arel.sql("comments.id").desc)
    assert_true scope.eager_loading?
    assert_not_empty scope.to_a

    scope = Post.includes(:comments).order(Arel.sql("comments.id") => :desc)
    assert_true scope.eager_loading?
    assert_not_empty scope.to_a
  end

  if current_adapter?(:PostgreSQLAdapter)
    class Song < ActiveRecord::Base
      self.table_name = "music.songs"
      has_one :album
    end

    class Album < ActiveRecord::Base
      self.table_name = "music.albums"
    end

    def test_order_doesnt_trigger_eager_loading_when_ordering_using_the_owner_schema_and_table
      scope = Song.includes(:album).order("music.songs.id DESC")
      assert_not_predicate scope, :eager_loading?
    end

    def test_order_triggers_eager_loading_when_ordering_using_the_owner_schema_and_different_table
      scope = Song.includes(:album).order("music.albums.id DESC")
      assert_predicate scope, :eager_loading?
    end

    def test_order_triggers_eager_loading_when_ordering_using_a_different_schema
      scope = Song.includes(:album).order("songs.id DESC")
      assert_predicate scope, :eager_loading?

      scope = Song.includes(:album).order("rock.songs.id DESC")
      assert_predicate scope, :eager_loading?
    end
  end

  def test_automatically_added_where_references
    scope = Post.where(comments: { body: "Bla" })
    assert_equal ["comments"], scope.references_values

    scope = Post.where("comments.body" => "Bla")
    assert_equal ["comments"], scope.references_values
  end

  def test_automatically_added_where_not_references
    scope = Post.where.not(comments: { body: "Bla" })
    assert_equal ["comments"], scope.references_values

    scope = Post.where.not("comments.body" => "Bla")
    assert_equal ["comments"], scope.references_values
  end

  def test_automatically_added_having_references
    scope = Post.having(comments: { body: "Bla" })
    assert_equal ["comments"], scope.references_values

    scope = Post.having("comments.body" => "Bla")
    assert_equal ["comments"], scope.references_values
  end

  def test_automatically_added_order_references
    scope = Post.order("comments.body")
    assert_equal ["comments"], scope.references_values

    scope = Post.order("#{Comment.quoted_table_name}.#{Comment.quoted_primary_key}")

    assert_equal ["comments"], scope.references_values

    scope = Post.order("comments.body", "yaks.body")
    assert_equal ["comments", "yaks"], scope.references_values

    # Don't infer yaks, let's not go down that road again...
    scope = Post.order("comments.body, yaks.body")
    assert_equal ["comments"], scope.references_values

    scope = Post.order("comments.body asc")
    assert_equal ["comments"], scope.references_values

    scope = Post.order("foo(comments.body)")
    assert_equal [], scope.references_values
  end

  def test_automatically_added_reorder_references
    scope = Post.reorder("comments.body")
    assert_equal %w(comments), scope.references_values

    scope = Post.reorder("#{Comment.quoted_table_name}.#{Comment.quoted_primary_key}")

    assert_equal ["comments"], scope.references_values

    scope = Post.reorder("comments.body", "yaks.body")
    assert_equal %w(comments yaks), scope.references_values

    # Don't infer yaks, let's not go down that road again...
    scope = Post.reorder("comments.body, yaks.body")
    assert_equal %w(comments), scope.references_values

    scope = Post.reorder("comments.body asc")
    assert_equal %w(comments), scope.references_values

    scope = Post.reorder("foo(comments.body)")
    assert_equal [], scope.references_values
  end

  def test_order_with_reorder_nil_removes_the_order
    relation = Post.order(:title).reorder(nil)

    assert_nil relation.order_values.first
  end

  def test_reverse_order_with_reorder_nil_removes_the_order
    relation = Post.order(:title).reverse_order.reorder(nil)

    assert_nil relation.order_values.first
  end

  def test_fallback_order
    comments = posts(:welcome).comments.fallback_order(:body)
    assert_equal [2, 1], comments.pluck(:id)
    assert_equal 2, comments.first.id

    comments = comments.order(:id)
    assert_equal [1, 2], comments.pluck(:id)
    assert_equal 1, comments.first.id
  end

  def test_reverse_order_reverses_fallback_order
    # reverse_order should reverse the default order, just like a regular
    # order, rather than discarding it in favor of the primary key.
    assert_equal Post.order("title ASC").reverse_order.ids, Post.fallback_order("title ASC").reverse_order.ids

    relation = Post.fallback_order("title ASC").reverse_order
    assert_match(/ORDER BY title DESC/, relation.to_sql)
  end

  def test_unscope_fallback_order
    relation = Post.fallback_order("title ASC").unscope(:fallback_order)
    assert_empty relation.fallback_order_values
    assert_no_match(/ORDER BY/, relation.to_sql)

    relation_with_both = Post.order("id DESC").fallback_order("title ASC").unscope(:fallback_order)
    assert_empty relation_with_both.fallback_order_values
    assert_equal ["id DESC"], relation_with_both.order_values
    assert_match(/ORDER BY id DESC/, relation_with_both.to_sql)
  end

  def test_unscope_order_preserves_fallback_order
    relation = Post.order("id DESC").fallback_order("title ASC").unscope(:order)
    assert_empty relation.order_values
    assert_equal ["title ASC"], relation.fallback_order_values
    assert_match(/ORDER BY title ASC/, relation.to_sql)
  end

  def test_unscope_order_and_fallback_order
    relation = Post.order("id DESC").fallback_order("title ASC").unscope(:order, :fallback_order)
    assert_empty relation.order_values
    assert_empty relation.fallback_order_values
    assert_no_match(/ORDER BY/, relation.to_sql)
  end

  def test_merge_with_unscope_fallback_order
    merged = Post.fallback_order("title ASC").merge(Post.unscope(:fallback_order))
    assert_empty merged.fallback_order_values
    assert_no_match(/ORDER BY/, merged.to_sql)
  end

  def test_reorder_nil_with_fallback_order
    relation = Post.fallback_order(:title).reorder(nil)
    assert_empty relation.fallback_order_values
    assert_no_match(/ORDER BY/, relation.to_sql)
  end

  def test_reorder_with_fallback_order
    relation = Post.fallback_order(:title).reorder(:body)
    assert_empty relation.fallback_order_values
    assert_equal [Post.arel_table[:body].asc], relation.order_values
    column = "#{Post.connection.quote_table_name('posts')}.#{Post.connection.quote_column_name('body')}"
    assert_match(/ORDER BY #{Regexp.escape(column)} ASC/, relation.to_sql)
  end

  def test_reorder_with_hash_and_fallback_order
    relation = Post.fallback_order(:title).reorder(body: :desc)
    assert_empty relation.fallback_order_values
    assert_equal [Post.arel_table[:body].desc], relation.order_values
    column = "#{Post.connection.quote_table_name('posts')}.#{Post.connection.quote_column_name('body')}"
    assert_match(/ORDER BY #{Regexp.escape(column)} DESC/, relation.to_sql)
  end

  def test_merge_with_reorder_nil_and_fallback_order
    scope = Post.reorder(nil).fallback_order(:title)
    merged = Post.all.merge(scope)
    assert_equal scope.fallback_order_values, merged.fallback_order_values
    column = "#{Post.connection.quote_table_name('posts')}.#{Post.connection.quote_column_name('title')}"
    assert_match(/ORDER BY #{Regexp.escape(column)} ASC/, merged.to_sql)
  end

  def test_merge_fallback_order_overwrites_left_hand_fallback_order
    left = Post.fallback_order(:title)
    right = Post.fallback_order(:id)
    merged = left.merge(right)

    assert_equal right.fallback_order_values, merged.fallback_order_values
    column = "#{Post.connection.quote_table_name('posts')}.#{Post.connection.quote_column_name('id')}"
    assert_match(/ORDER BY #{Regexp.escape(column)} ASC/, merged.to_sql)
  end

  def test_merge_with_reorder_nil_clears_left_hand_fallback_order
    left = Post.fallback_order(:title)
    right = Post.reorder(nil)
    merged = left.merge(right)

    assert_empty merged.fallback_order_values
    assert_no_match(/ORDER BY/, merged.to_sql)
  end

  def test_reorder_with_first
    post = nil

    sql_log = capture_sql do
      post = Post.order(:title).reorder(nil).first
    end

    assert_equal posts(:welcome), post
    assert sql_log.any? { |sql| /order by/i.match?(sql) }, "ORDER BY was not used in the query: #{sql_log}"
  end

  def test_reorder_with_take
    sql_log = capture_sql do
      assert Post.order(:title).reorder(nil).take
    end
    assert sql_log.all? { |sql| !/order by/i.match?(sql) }, "ORDER BY was used in the query: #{sql_log}"
  end

  def test_equality
    author = authors(:david)
    posts = Post.where(author_id: author.id).order(:id)

    assert_true posts == Post.where(author_id: author.id).order(:id)
    assert_true posts == posts.to_a
    assert_true posts == author.posts.order(:id)

    assert_false posts == Post.order(:id)
    assert_false posts == []
  end

  def test_equality_with_unrelated_objects
    posts = Post.all

    assert_no_queries do
      assert_false posts == nil
      assert_false posts == Post
      assert_false posts == "posts"
    end
  end

  def test_presence
    topics = Topic.all

    # the first query is triggered because there are no topics yet.
    assert_queries_count(1) { assert_predicate topics, :present? }

    # checking if there are topics is used before you actually display them,
    # thus it shouldn't invoke an extra count query.
    assert_no_queries { assert_predicate topics, :present? }
    assert_no_queries { assert_not topics.blank? }

    # shows count of topics and loops after loading the query should not trigger extra queries either.
    assert_no_queries { topics.size }
    assert_no_queries { topics.length }
    assert_no_queries { topics.each }

    # count always trigger the COUNT query.
    assert_queries_count(1) { topics.count }

    assert_predicate topics, :loaded?
  end

  def test_delete_by
    david = authors(:david)

    assert_difference("Post.count", -3) { david.posts.delete_by(body: "hello") }

    deleted = Author.delete_by(id: david.id)
    assert_equal 1, deleted
  end

  def test_destroy_by
    david = authors(:david)

    assert_difference("Post.count", -3) { david.posts.destroy_by(body: "hello") }

    destroyed = Author.destroy_by(id: david.id)
    assert_equal [david], destroyed
  end

  test "find_by with hash conditions returns the first matching record" do
    assert_equal posts(:eager_other), Post.order(:id).find_by(author_id: 2)
  end

  test "find_by with non-hash conditions returns the first matching record" do
    assert_equal posts(:eager_other), Post.order(:id).find_by("author_id = 2")
  end

  test "find_by with multi-arg conditions returns the first matching record" do
    assert_equal posts(:eager_other), Post.order(:id).find_by("author_id = ?", 2)
  end

  test "find_by returns nil if the record is missing" do
    assert_nil Post.all.find_by("1 = 0")
  end

  test "find_by doesn't have implicit ordering" do
    assert_queries_match(/^((?!ORDER).)*$/) { Post.all.find_by(author_id: 2) }
  end

  test "find_by requires at least one argument" do
    assert_raises(ArgumentError) { Post.all.find_by }
  end

  test "find_by! with hash conditions returns the first matching record" do
    assert_equal posts(:eager_other), Post.order(:id).find_by!(author_id: 2)
  end

  test "find_by! with non-hash conditions returns the first matching record" do
    assert_equal posts(:eager_other), Post.order(:id).find_by!("author_id = 2")
  end

  test "find_by! with multi-arg conditions returns the first matching record" do
    assert_equal posts(:eager_other), Post.order(:id).find_by!("author_id = ?", 2)
  end

  test "find_by! doesn't have implicit ordering" do
    assert_queries_match(/^((?!ORDER).)*$/) { Post.all.find_by!(author_id: 2) }
  end

  test "find_by! raises RecordNotFound if the record is missing" do
    assert_raises(ActiveRecord::RecordNotFound) do
      Post.all.find_by!("1 = 0")
    end
  end

  test "find_by! requires at least one argument" do
    assert_raises(ArgumentError) { Post.all.find_by! }
  end

  test "where! takes bind values" do
    assert_equal [1], Post.all.where!("id = ?", 1).pluck(:id)
    assert_equal [1, 2], Post.all.where!("id = ? OR id = ?", 1, 2).order(:id).pluck(:id)
    assert_equal [1, 2], Post.all.where!("id IN (?)", [1, 2]).order(:id).pluck(:id)
    assert_equal [1], Post.all.where!("id = :id", id: 1).pluck(:id)
  end

  test "having! takes bind values" do
    assert_equal [1], Post.group(:id).having!("id = ?", 1).pluck(:id)
    assert_equal [1, 2], Post.group(:id).having!("id IN (?)", [1, 2]).order(:id).pluck(:id)
    assert_equal [1], Post.group(:id).having!("id = :id", id: 1).pluck(:id)
  end

  test "loaded relations cannot be mutated by multi value methods" do
    relation = Post.all
    relation.to_a

    assert_raises(ActiveRecord::UnmodifiableRelation) do
      relation.where! "foo"
    end
  end

  test "loaded relations cannot be mutated by single value methods" do
    relation = Post.all
    relation.to_a

    assert_raises(ActiveRecord::UnmodifiableRelation) do
      relation.limit! 5
    end
  end

  test "loaded relations cannot be mutated by merge!" do
    relation = Post.all
    relation.to_a

    assert_raises(ActiveRecord::UnmodifiableRelation) do
      relation.merge! where: "foo"
    end
  end

  test "loaded relations cannot be mutated by extending!" do
    relation = Post.all
    relation.to_a

    assert_raises(ActiveRecord::UnmodifiableRelation) do
      relation.extending! Module.new
    end
  end

  test "relations with cached arel can't be mutated [internal API]" do
    relation = Post.all
    relation.arel

    assert_raises(ActiveRecord::UnmodifiableRelation) { relation.limit!(5) }
    assert_raises(ActiveRecord::UnmodifiableRelation) { relation.where!("1 = 2") }
  end

  test "relations show the records in #inspect" do
    relation = Post.order(:id).limit(2)
    assert_equal "#<ActiveRecord::Relation [#{Post.order(:id).limit(2).map(&:inspect).join(', ')}]>", relation.inspect
  end

  test "relations limit the records in #inspect at 10" do
    relation = Post.order(:id).limit(11)
    assert_equal "#<ActiveRecord::Relation [#{Post.order(:id).limit(10).map(&:inspect).join(', ')}, ...]>", relation.inspect
  end

  test "relations don't load all records in #inspect" do
    assert_queries_match(/LIMIT|ROWNUM <=|FETCH FIRST/) do
      Post.all.inspect
    end
  end

  test "loading query is annotated in #inspect" do
    assert_queries_match(%r(/\* loading for inspect \*/)) do
      Post.all.inspect
    end
  end

  test "already-loaded relations don't perform a new query in #inspect" do
    relation = Post.limit(2)
    relation.to_a

    expected = "#<ActiveRecord::Relation [#{Post.limit(2).map(&:inspect).join(', ')}]>"

    assert_no_queries do
      assert_equal expected, relation.inspect
    end
  end

  test "relations limit the records in #pretty_print at 10" do
    relation = Post.limit(11)
    out = StringIO.new
    PP.pp(relation, out)
    assert_equal 10, out.string.scan(/#<\w*Post:/).size
    assert out.string.end_with?("\"...\"]\n"), "Did not end with an ellipsis."
  end

  test "relations don't load all records in #pretty_print" do
    assert_queries_match(/LIMIT|ROWNUM <=|FETCH FIRST/) do
      PP.pp Post.all, StringIO.new # avoid outputting.
    end
  end

  test "loading query is annotated in #pretty_print" do
    assert_queries_match(%r(/\* loading for pp \*/)) do
      PP.pp Post.all, StringIO.new # avoid outputting.
    end
  end

  test "already-loaded relations don't perform a new query in #pretty_print" do
    relation = Post.limit(2)
    relation.to_a

    assert_no_queries do
      PP.pp relation, StringIO.new # avoid outputting.
    end
  end

  test "using a custom table affects the wheres" do
    post = posts(:welcome)

    assert_equal post, custom_post_relation.where!(title: post.title).take
  end

  test "using a custom table with joins affects the joins" do
    post = posts(:welcome)

    assert_equal post, custom_post_relation.joins(:author).where!(title: post.title).take
  end

  test "arel_table respects a custom table" do
    assert_equal [posts(:sti_comments)], custom_post_relation.ranked_by_comments.limit_by(1).to_a
  end

  test "alias_tracker respects a custom table" do
    assert_equal posts(:welcome), custom_post_relation("categories_posts").joins(:categories).first
  end

  test "#load" do
    relation = Post.all
    assert_queries_count(1) do
      assert_equal relation, relation.load
    end
    assert_no_queries { relation.to_a }
  end

  test "group with select and includes" do
    authors_count = Post.select("author_id, COUNT(author_id) AS num_posts").
      group("author_id").order("author_id").includes(:author).to_a

    assert_no_queries do
      result = authors_count.map do |post|
        [post.num_posts, post.author&.name]
      end

      expected = [[1, nil], [5, "David"], [3, "Mary"], [2, "Bob"]]
      assert_equal expected, result
    end
  end

  test "joins with select" do
    posts = Post.joins(:author).select("id", "authors.author_address_id").order("posts.id").limit(3)
    assert_equal [1, 2, 4], posts.map(&:id)
    assert_equal [1, 1, 1], posts.map(&:author_address_id)
  end

  test "joins with select custom attribute" do
    contract = Company.create!(name: "test").contracts.create!
    company = Company.joins(:contracts).select(:id, :metadata).find(contract.company_id)
    assert_equal contract.metadata, company.metadata
  end

  test "joins with order by custom attribute" do
    companies = Company.create!([{ name: "test1" }, { name: "test2" }])
    companies.each { |company| company.contracts.create! }
    # In ordering by Contract#metadata, we rely on that JSON string to
    # be consistent
    assert_equal companies, Company.joins(:contracts).order(:metadata, :count)
    assert_equal companies.reverse, Company.joins(:contracts).order(metadata: :desc, count: :desc)
  end

  test "delegations do not leak to other classes" do
    Topic.all.by_lifo
    assert Topic.all.class.method_defined?(:by_lifo)
    assert_not_respond_to Post.all, :by_lifo
  end

  def test_unscope_with_subquery
    p1 = Post.where(id: 1)
    p2 = Post.where(id: 2)

    assert_not_equal p1, p2

    comments = Comment.where(post: p1).unscope(where: :post_id).where(post: p2)

    assert_not_equal p1.first.comments, comments
    assert_equal p2.first.comments, comments
  end

  def test_unscope_with_merge
    p0 = Post.where(author_id: 0)
    p1 = Post.where(author_id: 1, comments_count: 1)

    assert_equal [posts(:authorless)], p0
    assert_equal [posts(:thinking)], p1

    comments = Comment.merge(p0).unscope(where: { posts: :author_id }).where(post: p1)

    assert_not_equal p0.first.comments, comments
    assert_equal p1.first.comments, comments
  end

  def test_unscope_merge_does_not_unscope_joined_table_column
    expected = Post.joins(:comments).where(comments: { body: "test" })
    relation = Post.joins(:comments).where(body: "post", comments: { body: "test" }).merge(Post.unscope(where: :body))

    assert_equal expected.where_clause, relation.where_clause
    assert_equal expected.to_sql, relation.to_sql
  end

  def test_unscope_merge_array_containing_hash
    expected = Post.joins(:comments)
    relation = Post.joins(:comments).where(body: "post", comments: { body: "test" }).merge(Post.unscope(where: [:body, { comments: :body }]))

    assert_equal expected.where_clause, relation.where_clause
    assert_equal expected.to_sql, relation.to_sql
  end

  def test_unscope_merge_array_containing_arel_attribute
    expected = Post.joins(:comments)
    relation = Post.joins(:comments).where(body: "post", comments: { body: "test" }).merge(Post.unscope(where: [:body, Comment.arel_table[:body]]))

    assert_equal expected.where_clause, relation.where_clause
    assert_equal expected.to_sql, relation.to_sql
  end

  def test_unscope_unqualified_column_removing_conditions_on_other_tables_is_deprecated
    relation = Post.joins(:comments).where(body: "post", comments: { body: "test" })

    unscoped = assert_deprecated(/also removes conditions on other tables \(comments\.body\)/, ActiveRecord.deprecator) do
      relation.unscope(where: :body)
    end

    assert_predicate unscoped.where_clause, :empty?
  end

  def test_unscope_unqualified_column_only_on_own_table_is_not_deprecated
    relation = Post.joins(:comments).where(body: "post", comments: { post_id: 1 })

    unscoped = assert_not_deprecated(ActiveRecord.deprecator) do
      relation.unscope(where: :body)
    end

    assert_equal Post.joins(:comments).where(comments: { post_id: 1 }).where_clause, unscoped.where_clause
  end

  def test_unscope_qualified_column_on_other_table_is_not_deprecated
    relation = Post.joins(:comments).where(body: "post", comments: { body: "test" })
    expected = Post.joins(:comments).where(body: "post").where_clause

    assert_not_deprecated(ActiveRecord.deprecator) do
      assert_equal expected, relation.unscope(where: "comments.body").where_clause
      assert_equal expected, relation.unscope(where: { comments: :body }).where_clause
      assert_equal expected, relation.unscope(where: Comment.arel_table[:body]).where_clause
    end
  end

  def test_rewhere_is_not_deprecated_for_column_on_other_tables
    relation = Post.joins(:comments).where(body: "post", comments: { body: "test" })

    rewhered = assert_not_deprecated(ActiveRecord.deprecator) do
      relation.rewhere(body: "other")
    end

    assert_equal Post.joins(:comments).where(comments: { body: "test" }).where(body: "other").where_clause, rewhered.where_clause
  end

  def test_unscope_with_unknown_column
    comment = comments(:greetings)
    comment.update!(comments: 1)

    comments = Comment.where(comments: 1).unscope(where: :unknown_column)
    assert_equal [comment], comments

    comments = Comment.where(comments: 1).unscope(where: { comments: :unknown_column })
    assert_equal [comment], comments
  end

  def test_unscope_specific_where_value
    posts = Post.where(title: "Welcome to the weblog", body: "Such a lovely day")

    assert_equal 1, posts.count
    assert_equal 1, posts.unscope(where: :title).count
    assert_equal 1, posts.unscope(where: :body).count
  end

  def test_unscope_with_aliased_column
    posts = Post.where(author: authors(:mary), text: "hullo").order(:id)
    assert_equal [posts(:misc_by_mary)], posts

    posts = posts.unscope(where: :"posts.text")
    assert_equal posts(:eager_other, :misc_by_mary, :other_by_mary), posts
  end

  def test_unscope_with_unqualified_aliased_column
    relation = Post.where(author: authors(:mary), text: "hullo").order(:id)
    expected = posts(:eager_other, :misc_by_mary, :other_by_mary)

    assert_equal expected, relation.unscope(where: :text)
  end

  def test_unscope_with_table_name_qualified_column
    comments = Comment.joins(:post).where("posts.id": posts(:thinking))
    assert_equal [comments(:does_it_hurt)], comments

    comments = comments.where(id: comments(:greetings))
    assert_empty comments

    comments = comments.unscope(where: :"posts.id")
    assert_equal [comments(:greetings)], comments
  end

  def test_unscope_with_table_name_qualified_hash
    comments = Comment.joins(:post).where("posts.id": posts(:thinking))
    assert_equal [comments(:does_it_hurt)], comments

    comments = comments.where(id: comments(:greetings))
    assert_empty comments

    comments = comments.unscope(where: { posts: :id })
    assert_equal [comments(:greetings)], comments
  end

  def test_unscope_with_arel_sql
    posts = Post.where(Arel.sql("'Welcome to the weblog'").eq(Post.arel_table[:title]))

    assert_equal 1, posts.count
    assert_equal Post.count, posts.unscope(where: :title).count

    posts = Post.where(Arel.sql("posts.title").eq("Welcome to the weblog"))

    assert_equal 1, posts.count
    assert_equal 1, posts.unscope(where: :title).count
  end

  def test_unscope_grouped_where
    posts = Post.where(
      title: ["Welcome to the weblog", "So I was thinking", nil]
    )

    assert_equal 2, posts.count
    assert_equal Post.count, posts.unscope(where: :title).count
  end

  def test_unscope_with_double_dot_where
    posts = Post.where(id: 1..2)

    assert_equal 2, posts.count
    assert_equal Post.count, posts.unscope(where: :id).count
  end

  def test_unscope_with_triple_dot_where
    posts = Post.where(id: 1...3)

    assert_equal 2, posts.count
    assert_equal Post.count, posts.unscope(where: :id).count
  end

  def test_unscope_with_where_not_range
    [1..2, 1...3].each do |range|
      posts = Post.where.not(id: range)

      assert_equal Post.count - 2, posts.count
      assert_equal Post.count, posts.unscope(where: :id).count
    end
  end

  def test_unscope_with_where_not_array_containing_nil
    posts = Post.where.not(id: [1, 2, nil])

    assert_equal Post.count - 2, posts.count
    assert_equal Post.count, posts.unscope(where: :id).count
  end

  def test_unscope_with_where_not_on_several_columns
    posts = Post.where.not(id: 1, title: "Welcome to the weblog")

    assert_equal Post.count - 1, posts.count
    assert_equal Post.count, posts.unscope(where: [:id, :title]).count
  end

  def test_locked_should_not_build_arel
    posts = Post.locked
    assert_predicate posts, :locked?
    assert_nothing_raised { posts.lock!(false) }
  end

  def test_relation_join_method
    assert_equal "Thank you for the welcome,Thank you again for the welcome", Post.first.comments.order(:id).join(",")
  end

  def test_relation_with_private_kernel_method
    accounts = Account.all
    assert_equal [accounts(:signals37)], accounts.open
    assert_equal [accounts(:signals37)], accounts.available

    sub_accounts = SubAccount.all
    assert_equal [accounts(:signals37)], sub_accounts.open
    assert_equal [accounts(:signals37)], sub_accounts.available

    assert_equal [topics(:second)], topics(:first).open_replies
  end

  def test_where_with_take_memoization
    5.times do |idx|
      Post.create!(title: idx.to_s, body: idx.to_s)
    end

    posts = Post.all
    first_post = posts.take
    third_post = posts.where(title: "3").take

    assert_equal "3", third_post.title
    assert_not_same first_post, third_post
  end

  def test_find_by_with_take_memoization
    5.times do |idx|
      Post.create!(title: idx.to_s, body: idx.to_s)
    end

    posts = Post.all
    first_post = posts.take
    third_post = posts.find_by(title: "3")

    assert_equal "3", third_post.title
    assert_not_same first_post, third_post
  end

  test "#skip_query_cache!" do
    Post.cache do
      assert_queries_count(1) do
        Post.all.load
        Post.all.load
      end

      assert_queries_count(2) do
        Post.all.skip_query_cache!.load
        Post.all.skip_query_cache!.load
      end
    end
  end

  test "#skip_query_cache! with an eager load" do
    Post.cache do
      assert_queries_count(1) do
        Post.eager_load(:comments).load
        Post.eager_load(:comments).load
      end

      assert_queries_count(2) do
        Post.eager_load(:comments).skip_query_cache!.load
        Post.eager_load(:comments).skip_query_cache!.load
      end
    end
  end

  test "#skip_query_cache! with a preload" do
    Post.cache do
      assert_queries_count(2) do
        Post.preload(:comments).load
        Post.preload(:comments).load
      end

      assert_queries_count(4) do
        Post.preload(:comments).skip_query_cache!.load
        Post.preload(:comments).skip_query_cache!.load
      end
    end
  end

  test "#where with set" do
    david = authors(:david)
    mary = authors(:mary)

    authors = Author.where(name: ["David", "Mary"].to_set)
    assert_equal [david, mary], authors.order(:id)
  end

  test "#where with empty set" do
    authors = Author.where(name: Set.new)
    assert_empty authors
  end

  (ActiveRecord::Relation::MULTI_VALUE_METHODS - [:extending, :with]).each do |method|
    test "#{method} with blank value" do
      authors = Author.public_send(method, [""])
      assert_empty authors.public_send(:"#{method}_values")
    end
  end

  private
    def custom_post_relation(alias_name = "omg_posts")
      table_alias = Post.arel_table.alias(alias_name)

      ActiveRecord::Relation.create(Post, table: table_alias)
    end
end

class CreateOrFindByWithinTransactions < ActiveRecord::TestCase
  unless current_adapter?(:SQLite3Adapter)
    self.use_transactional_tests = false

    def teardown
      Subscriber.delete_all
    end

    def test_multiple_find_or_create_by_within_transactions
      duel { Subscriber.find_or_create_by(nick: "bob") }
    end

    def test_multiple_find_or_create_by_bang_within_transactions
      duel { Subscriber.find_or_create_by!(nick: "bob") }
    end

    if current_adapter?(:Mysql2Adapter, :TrilogyAdapter)
      def test_three_concurrent_find_or_create_by_within_repeatable_read_transactions
        three_concurrent_creates(:find_or_create_by, :repeatable_read)
      end

      def test_three_concurrent_find_or_create_by_bang_within_repeatable_read_transactions
        three_concurrent_creates(:find_or_create_by!, :repeatable_read)
      end

      def test_three_concurrent_find_or_create_by_within_savepoints_in_repeatable_read_transactions
        three_concurrent_creates(:find_or_create_by, :repeatable_read, requires_new: true) do
          Subscriber.create!(nick: "after_#{Thread.current.object_id}")
        end

        assert_equal 2, Subscriber.where("nick LIKE 'after_%'").count
      end

      def test_three_concurrent_find_or_create_by_within_read_committed_transactions
        three_concurrent_creates(:find_or_create_by, :read_committed)
      end

      def test_three_concurrent_find_or_create_by_bang_within_read_committed_transactions
        three_concurrent_creates(:find_or_create_by!, :read_committed)
      end
    end

    private
      def three_concurrent_creates(method, isolation, requires_new: false)
        threads = []
        assert_nil Subscriber.find_by(nick: "bob")

        ready = Concurrent::CountDownLatch.new(2)
        winner_committed = Concurrent::Event.new
        duplicate_inserts = Concurrent::CyclicBarrier.new(2)

        subscriber = ->(*args) do
          payload = args.last
          if threads.include?(Thread.current) && payload[:exception_object].is_a?(ActiveRecord::RecordNotUnique)
            # Both duplicate INSERTs must hold their shared record locks before
            # either transaction attempts the readback.
            raise "Timed out waiting for duplicate INSERTs" unless duplicate_inserts.wait(10)
          end
        end

        ActiveSupport::Notifications.subscribed(subscriber, "sql.active_record") do
          2.times do
            threads << Thread.new do
              Thread.current.report_on_exception = false
              Subscriber.transaction(isolation: isolation) do
                # Read in the outer transaction so requires_new uses a savepoint
                # instead of restarting the parent transaction.
                Subscriber.find_by(nick: "bob") if requires_new
                record = Subscriber.transaction(requires_new: requires_new) do
                  Subscriber.public_send(method, nick: "bob") do
                    # The initial SELECT has missed the row, establishing a stale
                    # snapshot under REPEATABLE READ before the winner commits.
                    ready.count_down
                    raise "Timed out waiting for the winner to commit" unless winner_committed.wait(10)
                  end
                end
                yield if block_given?
                record
              end
            end
          end

          assert ready.wait(10), "Timed out waiting for the initial SELECTs"
          winner = Subscriber.transaction { Subscriber.create!(nick: "bob") }
          winner_committed.set

          threads.each do |thread|
            assert thread.join(15), "Timed out waiting for find_or_create_by"
            assert_equal winner, thread.value
          end
          assert_equal 1, Subscriber.where(nick: "bob").count
        end
      ensure
        threads.each { |thread| thread.kill if thread.alive? }
        threads.each { |thread| thread.join unless thread.status.nil? }
      end

      def duel
        assert_nil Subscriber.find_by(nick: "bob")

        a_wakeup = Concurrent::Event.new
        b_wakeup = Concurrent::Event.new

        a = Thread.new do
          Subscriber.transaction do
            a_wakeup.wait
            yield
            b_wakeup.set
          end
        end

        b = Thread.new do
          Subscriber.transaction do
            # Read the record prematurely for MySQL REPEATABLE READ to kick in
            Subscriber.find_by(nick: "bob")

            a_wakeup.set
            b_wakeup.wait
            yield
          end
        end

        a.join
        b.join

        assert_equal 1, Subscriber.where(nick: "bob").count
      end
  end
end

class DeprecatedAssociationsRelationSimpleTest < ActiveRecord::TestCase
  include DeprecatedAssociationsTestHelpers

  fixtures :cars

  setup do
    @model = DATS::Car
  end

  test "includes reports deprecated associations" do
    assert_not_deprecated_association(:tires) do
      @model.includes(:tires).to_a
    end

    assert_deprecated_association(:deprecated_tires, context: context_for_preload) do
      @model.includes(:deprecated_tires).to_a
    end
  end

  test "eager_load reports deprecated associations" do
    assert_not_deprecated_association(:tires) do
      @model.eager_load(:tires).to_a
    end

    assert_deprecated_association(:deprecated_tires, context: context_for_join) do
      @model.eager_load(:deprecated_tires).to_a
    end
  end

  test "preload reports deprecated associations" do
    assert_not_deprecated_association(:tires) do
      @model.preload(:tires).to_a
    end

    assert_deprecated_association(:deprecated_tires, context: context_for_preload) do
      @model.preload(:deprecated_tires).to_a
    end
  end

  test "extract_associated reports deprecated associations" do
    assert_not_deprecated_association(:tires) do
      @model.extract_associated(:tires).to_a
    end

    assert_deprecated_association(:deprecated_tires, context: context_for_preload) do
      @model.extract_associated(:deprecated_tires).to_a
    end
  end

  test "joins reports deprecated associations" do
    assert_not_deprecated_association(:tires) do
      @model.joins(:tires).to_a
    end

    assert_deprecated_association(:deprecated_tires, context: context_for_join) do
      @model.joins(:deprecated_tires).to_a
    end
  end

  test "left_outer_joins reports deprecated associations" do
    assert_not_deprecated_association(:tires) do
      @model.left_outer_joins(:tires).to_a
    end

    assert_deprecated_association(:deprecated_tires, context: context_for_join) do
      @model.left_outer_joins(:deprecated_tires).to_a
    end
  end

  test "left_joins reports deprecated associations" do
    assert_not_deprecated_association(:tires) do
      @model.left_joins(:tires).to_a
    end

    assert_deprecated_association(:deprecated_tires, context: context_for_join) do
      @model.left_joins(:deprecated_tires).to_a
    end
  end

  test "associated reports deprecated associations" do
    assert_not_deprecated_association(:tires) do
      @model.where.associated(:tires).to_a
    end

    assert_deprecated_association(:deprecated_tires, context: context_for_join) do
      @model.where.associated(:deprecated_tires).to_a
    end
  end

  test "missing reports deprecated associations" do
    assert_not_deprecated_association(:tires) do
      @model.where.missing(:tires).to_a
    end

    assert_deprecated_association(:deprecated_tires, context: context_for_join) do
      @model.where.missing(:deprecated_tires).to_a
    end
  end
end

class DeprecatedAssociationsRelationComplexTest < ActiveRecord::TestCase
  include DeprecatedAssociationsTestHelpers

  fixtures :posts, :authors, :author_addresses

  setup do
    @model = DATS::Post
  end

  test "includes reports deprecated associations" do
    assert_not_deprecated_association(:tires) do
      @model.includes(:comments, author: :author_favorites).to_a
    end

    assert_deprecated_association(:deprecated_comments, context: context_for_preload) do
      @model.includes(:deprecated_comments, author: :deprecated_author_favorites).to_a
    end

    assert_deprecated_association(:deprecated_author_favorites, model: DATS::Author, context: context_for_preload) do
      @model.includes(:deprecated_comments, author: :deprecated_author_favorites).to_a
    end
  end

  test "eager_load reports deprecated associations" do
    assert_not_deprecated_association(:tires) do
      @model.eager_load(:comments, author: :author_favorites).to_a
    end

    assert_deprecated_association(:deprecated_comments, context: context_for_join) do
      @model.eager_load(:deprecated_comments, author: :deprecated_author_favorites).to_a
    end

    assert_deprecated_association(:deprecated_author_favorites, model: DATS::Author, context: context_for_join) do
      @model.eager_load(:deprecated_comments, author: :deprecated_author_favorites).to_a
    end
  end

  test "preload reports deprecated associations" do
    assert_not_deprecated_association(:tires) do
      @model.preload(:comments, author: :author_favorites).to_a
    end

    assert_deprecated_association(:deprecated_comments, context: context_for_preload) do
      @model.preload(:deprecated_comments, author: :deprecated_author_favorites).to_a
    end

    assert_deprecated_association(:deprecated_author_favorites, model: DATS::Author, context: context_for_preload) do
      @model.preload(:deprecated_comments, author: :deprecated_author_favorites).to_a
    end
  end

  test "joins reports deprecated associations" do
    assert_not_deprecated_association(:tires) do
      @model.joins(:comments, author: :author_favorites).to_a
    end

    assert_deprecated_association(:deprecated_comments, context: context_for_join) do
      @model.joins(:deprecated_comments, author: :deprecated_author_favorites).to_a
    end

    assert_deprecated_association(:deprecated_author_favorites, model: DATS::Author, context: context_for_join) do
      @model.joins(:deprecated_comments, author: :deprecated_author_favorites).to_a
    end
  end

  test "left_outer_joins reports deprecated associations" do
    assert_not_deprecated_association(:tires) do
      @model.left_outer_joins(:comments, author: :author_favorites).to_a
    end

    assert_deprecated_association(:deprecated_comments, context: context_for_join) do
      @model.left_outer_joins(:deprecated_comments, author: :deprecated_author_favorites).to_a
    end

    assert_deprecated_association(:deprecated_author_favorites, model: DATS::Author, context: context_for_join) do
      @model.left_outer_joins(:deprecated_comments, author: :deprecated_author_favorites).to_a
    end
  end

  test "left_joins reports deprecated associations" do
    assert_not_deprecated_association(:tires) do
      @model.left_joins(:comments, author: :author_favorites).to_a
    end

    assert_deprecated_association(:deprecated_comments, context: context_for_join) do
      @model.left_joins(:deprecated_comments, author: :deprecated_author_favorites).to_a
    end

    assert_deprecated_association(:deprecated_author_favorites, model: DATS::Author, context: context_for_join) do
      @model.left_joins(:deprecated_comments, author: :deprecated_author_favorites).to_a
    end
  end

  test "associated reports deprecated associations" do
    assert_not_deprecated_association(:tires) do
      @model.where.associated(:comments, :author_favorites).to_a
    end

    assert_deprecated_association(:deprecated_comments, context: context_for_join) do
      @model.where.associated(:deprecated_comments, :author_favorites).to_a
    end

    assert_deprecated_association(:deprecated_author_favorites, model: DATS::Author, context: context_for_through(:author_favorites)) do
      # :author_favorites is correct, this one is a has_many through and
      # :deprecated_author_favorites is a nested one.
      @model.where.associated(:deprecated_comments, :author_favorites).to_a
    end
  end

  test "missing reports deprecated associations" do
    assert_not_deprecated_association(:tires) do
      @model.where.missing(:comments, :author_favorites).to_a
    end

    assert_deprecated_association(:deprecated_comments, context: context_for_join) do
      @model.where.missing(:deprecated_comments, :author_favorites).to_a
    end

    assert_deprecated_association(:deprecated_author_favorites, model: DATS::Author, context: context_for_through(:author_favorites)) do
      # :author_favorites is correct, this one is a has_many through and
      # :deprecated_author_favorites is a nested one we get a notification for.
      @model.where.missing(:deprecated_comments, :author_favorites).to_a
    end
  end
end
