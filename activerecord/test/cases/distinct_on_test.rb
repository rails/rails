# frozen_string_literal: true

require "cases/helper"
require "models/post"
require "models/author"
require "models/comment"
require "models/topic"
require "models/reply"

class DistinctOnTest < ActiveRecord::TestCase
  fixtures :posts, :authors, :author_addresses, :comments, :topics

  class AuthorWithFirstPosts < ActiveRecord::Base
    self.table_name = "authors"
    has_many :first_post_of_each_type, -> { order(:type, :id).distinct_on(:type) }, class_name: "Post", foreign_key: :author_id
    has_many :post_of_each_type, -> { distinct_on(:type) }, class_name: "Post", foreign_key: :author_id
    has_many :comments_on_first_posts, through: :first_post_of_each_type, source: :comments
  end

  def setup
    skip "DISTINCT ON needs window functions on this database" unless supports_distinct_on?
  end

  def test_distinct_on_single_column
    posts = Post.order(:author_id, :id).distinct_on(:author_id).to_a

    assert_equal Post.distinct.pluck(:author_id).sort, posts.map(&:author_id)
    assert_equal Post.where(author_id: 1).minimum(:id), posts.find { |post| post.author_id == 1 }.id
  end

  def test_distinct_on_multiple_columns
    posts = Post.order(:author_id, :type, :id).distinct_on(:author_id, :type).to_a

    assert_equal Post.distinct.pluck(:author_id, :type).sort_by { |row| row.map(&:to_s) },
      posts.map { |post| [post.author_id, post.type] }.sort_by { |row| row.map(&:to_s) }
  end

  def test_distinct_on_picks_the_first_record_in_order
    assert_equal Post.where(author_id: 1).maximum(:id),
      Post.order(:author_id, id: :desc).distinct_on(:author_id).find { |post| post.author_id == 1 }.id
  end

  def test_distinct_on_keeps_the_order
    assert_equal Post.distinct.pluck(:author_id).sort.reverse,
      Post.order(author_id: :desc, id: :asc).distinct_on(:author_id).map(&:author_id)
  end

  def test_distinct_on_returns_only_the_selected_columns
    assert_equal Post.column_names, Post.order(:author_id).distinct_on(:author_id).first.attributes.keys
    assert_equal ["id", "author_id"], Post.select(:id, :author_id).order(:author_id).distinct_on(:author_id).first.attributes.keys
  end

  def test_distinct_on_with_several_columns_in_one_string
    relation = Post.order(:author_id, :id).distinct_on(:author_id)
    expected = relation.select(:id, :title).map(&:attributes)
    quoted_columns = ["posts.id", "posts.title"].map { |column| Post.lease_connection.quote_table_name(column) }

    assert_equal expected, relation.select("id, title").map(&:attributes)
    assert_equal expected, relation.select("posts.id,posts.title").map(&:attributes)
    assert_equal expected, relation.select(quoted_columns.join(", ")).map(&:attributes)
    assert_equal expected.map(&:values), relation.pluck(Arel.sql("id, title"))
  end

  def test_distinct_on_with_several_expressions_in_one_string
    relation = Post.order(:author_id, :id).distinct_on(:author_id)
    quoted_alias = Post.lease_connection.quote_column_name("a,b")
    post = relation.select("id, COALESCE(title, body) AS heading, 'c,d' AS #{quoted_alias}").first

    assert_equal ["id", "heading", "a,b"], post.attributes.keys
    assert_equal [relation.first.title, "c,d"], [post.heading, post["a,b"]]
  end

  def test_distinct_on_with_several_columns_in_one_string_argument
    relation = Post.order(:author_id, :type, :id)

    assert_equal relation.distinct_on(:author_id, :type).ids, relation.distinct_on("author_id, type").ids
  end

  def test_distinct_on_with_aliased_select
    post = Post.select(:author_id, "title AS heading").order(:author_id, :id).distinct_on(:author_id).first

    assert_not post.has_attribute?(:title)
    assert_equal Post.order(:author_id, :id).first.title, post.heading
  end

  def test_distinct_on_with_select_aliases_and_expressions
    relation = Post.order(:author_id, :id).distinct_on(:author_id)
    quoted_alias = Post.lease_connection.quote_column_name("a b")
    post = relation.select("title heading, CAST(id AS CHAR(10)), body AS #{quoted_alias}").first

    assert_equal Post.select("title heading, CAST(id AS CHAR(10)), body AS #{quoted_alias}").first.attributes.keys, post.attributes.keys
    assert_equal [relation.first.title, relation.first.body], [post.heading, post["a b"]]
  end

  def test_distinct_on_with_expression_aliases_without_as
    relation = Post.order(:author_id, :id).distinct_on(:author_id)
    is_post = "CASE WHEN type = 'Post' THEN 1 ELSE 0 END"

    assert_equal relation.select("id, LOWER(title) AS lt").map(&:attributes), relation.select("id, LOWER(title) lt").map(&:attributes)
    assert_equal relation.select("id, #{is_post} AS is_post").map(&:attributes), relation.select("id, #{is_post} is_post").map(&:attributes)
    assert_equal relation.select("id, #{is_post} AS is_post").map(&:attributes), relation.select("id, case when type = 'Post' then 1 else 0 end is_post").map(&:attributes)
  end

  def test_distinct_on_with_star_from_a_subquery_raises_error
    relation = Post.from(Post.select(:id, :author_id), :posts).order(:author_id, :id).distinct_on(:author_id)

    if Post.lease_connection.visitor.send(:emulate_distinct_on?, relation.arel.ast)
      error = assert_raises(ArgumentError) { relation.to_a }
      assert_match(/select the columns explicitly/, error.message)
      assert_raises(ArgumentError) { relation.select("*").to_a }
      assert_raises(ArgumentError) { relation.select("posts.*").to_a }
    else
      assert_equal relation.select(:id, :author_id).map(&:attributes), relation.map(&:attributes)
    end

    assert_equal relation.select(:id, :author_id).map(&:id), Post.order(:author_id, :id).distinct_on(:author_id).ids
  end

  def test_distinct_on_with_table_star_select
    relation = Post.order(:author_id, :id).distinct_on(:author_id)

    assert_equal relation.map(&:attributes), relation.select("posts.*").map(&:attributes)
    assert_equal Post.column_names + ["one"], relation.select("posts.*, 1 AS one").first.attributes.keys
  end

  def test_distinct_on_with_limit_and_offset
    author_ids = Post.distinct.pluck(:author_id).sort

    assert_equal author_ids[1, 2], Post.order(:author_id, :id).distinct_on(:author_id).limit(2).offset(1).map(&:author_id)
  end

  def test_pluck_with_distinct_on
    assert_equal Post.distinct.pluck(:author_id).sort, Post.order(:author_id, :id).distinct_on(:author_id).pluck(:author_id)
  end

  def test_pluck_and_pick_aggregates_with_distinct_on
    relation = Post.order(:author_id, :id).distinct_on(:author_id)
    ids = relation.ids

    assert_equal [ids.size], relation.pluck(Arel.sql("COUNT(*)"))
    assert_equal [[ids.size, ids.max]], relation.pluck(Arel.sql("COUNT(*)"), Arel.sql("MAX(posts.id)"))
    assert_equal ids.max, relation.pick(Arel.sql("MAX(posts.id)"))
    assert_equal ids.min, relation.pick(Post.arel_table[:id].minimum)
    assert_equal relation.to_a.group_by(&:type).transform_values(&:size).sort,
      relation.group(:type).pluck(:type, Arel.sql("COUNT(*)")).sort
  end

  def test_count_with_distinct_on
    assert_equal Post.distinct.count(:author_id) + (Post.where(author_id: nil).exists? ? 1 : 0),
      Post.order(:author_id, :id).distinct_on(:author_id).count
    assert_equal Post.where(author_id: 1).maximum(:id), Post.order(:author_id, id: :desc).distinct_on(:author_id).where(author_id: 1).maximum(:id)
  end

  def test_distinct_on_as_a_subquery
    ids = Post.order(:author_id, :id).distinct_on(:author_id).select(:id)

    assert_equal ids.map(&:id).sort, Post.where(id: ids).ids.sort
  end

  def test_distinct_on_with_joins
    posts = Post.joins(:author).order(:author_id, :id).distinct_on(:author_id).to_a

    assert_equal Post.joins(:author).distinct.pluck(:author_id).sort, posts.map(&:author_id)
  end

  def test_distinct_on_with_eager_loading
    posts = Post.eager_load(:author).where(author: authors(:david)).order(:author_id, :id).distinct_on(:author_id).to_a

    assert_equal 1, posts.size
    assert_no_queries { assert_equal authors(:david), posts.first.author }
  end

  def test_merge_keeps_distinct_on
    assert_equal Post.order(:author_id, :id).distinct_on(:author_id).to_a,
      Post.order(:author_id, :id).merge(Post.distinct_on(:author_id)).to_a
  end

  def test_merge_distinct_on_of_another_model
    comments = Comment.joins(:post).merge(Post.order(:type).distinct_on(:type)).order(:id)
    expected = Comment.joins(:post).order("posts.type", :id).to_a.uniq { |comment| comment.post.type }

    assert_equal expected, comments.to_a
  end

  def test_unscope_distinct_on
    assert_equal Post.count, Post.order(:author_id, :id).distinct_on(:author_id).unscope(:distinct_on).to_a.size
  end

  def test_distinct_on_cannot_be_combined_with_distinct
    assert_raises(ArgumentError) { Post.distinct.distinct_on(:author_id).to_a }
  end

  def test_distinct_on_with_lock_raises_error
    relation = Post.order(:author_id, :id).distinct_on(:author_id)

    assert_raises(ArgumentError, match: /Cannot combine lock with distinct_on/) { relation.lock.to_a }
    assert_raises(ArgumentError, match: /Cannot combine lock with distinct_on/) { relation.lock(true).first }
    assert_raises(ArgumentError, match: /Cannot combine lock with distinct_on/) { relation.reverse_order.lock.to_a }
  end

  def test_distinct_on_with_delete_all_raises_error
    error = assert_raises(ActiveRecord::ActiveRecordError) do
      Post.order(:author_id, :id).distinct_on(:author_id).delete_all
    end

    assert_equal "delete_all doesn't support distinct_on", error.message
  end

  def test_distinct_on_with_update_all_raises_error
    relation = Post.order(:author_id, :id).distinct_on(:author_id)

    error = assert_raises(ActiveRecord::ActiveRecordError) { relation.update_all(title: "Updated") }
    assert_equal "update_all doesn't support distinct_on", error.message
    assert_raises(ActiveRecord::ActiveRecordError) { Topic.order(:author_name, :id).distinct_on(:author_name).touch_all }
    assert_raises(ActiveRecord::ActiveRecordError) { relation.update_counters(tags_count: 1) }
    assert_not_equal "Updated", posts(:thinking).reload.title
  end

  def test_distinct_on_rows_with_delete_all_and_update_all_raises_error
    relation = Post.order(:author_id, :id).distinct_on(:author_id)

    assert_no_difference("Post.count") do
      assert_raises(ActiveRecord::ActiveRecordError, match: "delete_all doesn't support distinct_on") { relation.reverse_order.delete_all }
      assert_raises(ActiveRecord::ActiveRecordError, match: "delete_all doesn't support distinct_on") { relation.in_batches(use_ranges: true).delete_all }
    end
    assert_raises(ActiveRecord::ActiveRecordError, match: "update_all doesn't support distinct_on") { relation.in_batches(of: 1).update_all(title: "Updated") }
  end

  def test_include_with_distinct_on
    relation = Post.order(:author_id, :id).distinct_on(:author_id)

    assert_false relation.include?(posts(:thinking))
    assert_true relation.include?(posts(:welcome))
  end

  def test_exists_with_distinct_on
    relation = Post.order(:author_id, :id).distinct_on(:author_id)

    assert relation.exists?
    assert relation.exists?(posts(:welcome).id)
    assert_not relation.exists?(posts(:thinking).id)
    assert_not relation.exists?(id: posts(:thinking).id)
    assert_not Post.order(:author_id, id: :desc).distinct_on(:author_id).exists?(posts(:welcome).id)
  end

  def test_distinct_on_with_last_and_second_to_last
    posts = Post.order(:author_id, :id).distinct_on(:author_id).to_a

    assert_equal posts.last, Post.order(:author_id, :id).distinct_on(:author_id).last
    assert_equal posts.last(2), Post.order(:author_id, :id).distinct_on(:author_id).last(2)
    assert_equal posts[-2], Post.order(:author_id, :id).distinct_on(:author_id).second_to_last
  end

  def test_find_each_with_distinct_on
    expected = Post.order(:author_id, :id).distinct_on(:author_id).ids.sort

    assert_equal expected, Post.order(:author_id, :id).distinct_on(:author_id).find_each(batch_size: 2).map(&:id).sort
    assert_equal expected, Post.order(:author_id, :id).distinct_on(:author_id).in_batches(of: 2).flat_map { |batch| batch.map(&:id) }.sort
    assert_equal Post.order(:author_id, :id).distinct_on(:author_id).limit(3).ids.sort,
      Post.order(:author_id, :id).distinct_on(:author_id).limit(3).find_each(batch_size: 2).map(&:id).sort
  end

  def test_in_batches_with_distinct_on_and_batch_options
    relation = Post.order(:author_id, :id).distinct_on(:author_id)
    ids = relation.ids.sort

    assert_equal ids.reverse, relation.find_each(batch_size: 2, order: :desc).map(&:id)
    assert_equal ids.drop(1), relation.find_each(batch_size: 2, start: ids[1]).map(&:id)
    assert_equal ids[0..-2], relation.find_each(batch_size: 2, finish: ids[-2]).map(&:id)
    assert_equal relation.map(&:author_id).sort, relation.find_each(batch_size: 2, cursor: [:author_id, :id]).map(&:author_id)
    assert_equal ids, relation.in_batches(of: 2, use_ranges: true).flat_map(&:ids)
    assert_equal ids, relation.in_batches(of: 2, load: true).flat_map { |batch| batch.map(&:id) }
  end

  def test_in_batches_with_distinct_on_destroy_destroys_only_the_kept_rows
    relation = Post.order(:author_id, :id).distinct_on(:author_id)
    ids = relation.ids.sort
    other_ids = Post.where.not(id: ids).ids.sort

    assert_equal ids.size, relation.in_batches(of: 1).destroy_all
    assert_equal other_ids, Post.ids.sort
  end

  def test_find_each_with_distinct_on_destroy_destroys_only_the_kept_rows
    relation = Post.order(:author_id, :id).distinct_on(:author_id)
    ids = relation.ids.sort
    other_ids = Post.where.not(id: ids).ids.sort

    assert_equal ids, relation.find_each(batch_size: 1).map(&:destroy).map(&:id)
    assert_equal other_ids, Post.ids.sort
  end

  def test_find_each_with_distinct_on_and_writes_to_the_distinct_on_column
    relation = Post.order(:author_id, :id).distinct_on(:author_id)
    ids = relation.ids.sort

    assert_equal ids, relation.find_each(batch_size: 1).map { |post| post.update_column(:author_id, 99) && post.id }
    assert_equal ids, Post.where(author_id: 99).ids.sort
  end

  def test_find_each_with_distinct_on_and_writes_in_descending_order
    relation = Post.order(:author_id, id: :desc).distinct_on(:author_id)
    ids = relation.ids.sort

    assert_equal ids.reverse, relation.find_each(batch_size: 1, order: :desc).map { |post| post.update_column(:author_id, 99) && post.id }
    assert_equal ids, Post.where(author_id: 99).ids.sort
  end

  def test_find_each_with_distinct_on_and_moving_a_row_into_a_later_group
    relation = Post.order(:author_id, :id).distinct_on(:author_id)
    ids = relation.ids.sort
    # Moving the first kept row into the group of a later one makes DISTINCT ON
    # keep it there instead of that group's row, which is still to come.
    later_group = Post.find(ids[2]).author_id

    seen = relation.find_each(batch_size: 1).map do |post|
      post.update_column(:author_id, later_group) if post.id == ids.first
      post.id
    end

    assert_equal ids, seen
  end

  def test_in_batches_with_distinct_on_and_writes_with_a_custom_cursor
    relation = Post.order(:author_id, :id).distinct_on(:author_id)
    kept = relation.pluck(:author_id, :id).sort

    assert_equal kept, relation.find_each(batch_size: 1, cursor: [:author_id, :id]).map { |post| post.destroy && [post.author_id, post.id] }
    assert_empty Post.where(id: kept.map(&:last))
  end

  def test_in_batches_with_loaded_distinct_on_update_all_and_delete_all
    relation = Post.order(:author_id, :id).distinct_on(:author_id).load
    ids = relation.map(&:id).sort
    other_ids = Post.where.not(id: ids).ids.sort

    updated = relation.in_batches(of: 2).update_all(title: "Updated")
    assert_equal ids.size, updated
    assert_equal ids, Post.where(title: "Updated").ids.sort

    deleted = relation.in_batches(of: 2).delete_all
    assert_equal ids.size, deleted
    assert_equal other_ids, Post.ids.sort
  end

  def test_in_batches_with_distinct_on_uses_the_order
    relation = Post.order(:author_id, :id).distinct_on(:author_id)

    assert_equal relation.ids.sort, relation.find_each(batch_size: 2, error_on_ignore: true).map(&:id)
  end

  def test_find_each_size_with_distinct_on
    relation = Post.order(:author_id, :id).distinct_on(:author_id)
    start = relation.ids.sort[1]

    assert_equal 3, relation.find_each(batch_size: 2, start: start).size
    assert_equal 2, relation.find_in_batches(batch_size: 2, start: start).size
  end

  def test_find_each_with_distinct_on_keeps_relation_options
    posts = Post.preload(:author).readonly.strict_loading.order(:author_id, :id).distinct_on(:author_id).find_each(batch_size: 2).to_a

    assert_predicate posts, :any?
    assert posts.all?(&:readonly?)
    assert posts.all?(&:strict_loading?)
    assert_no_queries { posts.each(&:author) }
  end

  def test_find_each_with_distinct_on_and_includes
    relation = Post.order(:author_id, :id).distinct_on(:author_id)
    posts = relation.includes(:comments).find_each(batch_size: 1).to_a

    assert_equal relation.ids.sort, posts.map(&:id)
    assert_no_queries { posts.each { |post| post.comments.to_a } }
  end

  def test_find_with_distinct_on
    relation = Post.order(:author_id, :id).distinct_on(:author_id)

    assert_equal posts(:welcome), relation.find(posts(:welcome).id)
    assert_raises(ActiveRecord::RecordNotFound) { relation.find(posts(:thinking).id) }
    assert_raises(ActiveRecord::RecordNotFound) { relation.find([posts(:welcome).id, posts(:thinking).id]) }
  end

  def test_find_by_with_distinct_on
    relation = Post.order(:author_id, :id).distinct_on(:author_id)

    assert_equal posts(:welcome), relation.find_by(author_id: 1)
    assert_nil relation.find_by(id: posts(:thinking).id)
    assert_raises(ActiveRecord::RecordNotFound) { relation.find_by!(id: posts(:thinking).id) }
    assert_raises(ActiveRecord::RecordNotFound) { relation.find_sole_by(id: posts(:thinking).id) }
    assert_difference("Post.count") { relation.find_or_create_by(title: posts(:thinking).title, body: "Body") }
  end

  def test_group_calculations_with_distinct_on
    posts = Post.order(:author_id, :id).distinct_on(:author_id).to_a
    relation = Post.order(:author_id, :id).distinct_on(:author_id)

    assert_equal posts.group_by(&:type).transform_values(&:size), relation.group(:type).count
    assert_equal posts.group_by(&:type).transform_values { |group| group.sum(&:id) }, relation.group(:type).sum(:id)
    assert_equal posts.to_h { |post| [post.author_id, 1] }, relation.group(:author_id).count
  end

  def test_cache_version_with_distinct_on
    Topic.with(collection_cache_versioning: true) do
      relation = Topic.order(:author_name, :id).distinct_on(:author_name)

      assert_equal relation.to_a.size, relation.cache_version.to_i
      assert_equal relation.load.cache_version, Topic.order(:author_name, :id).distinct_on(:author_name).cache_version
    end

    assert_nothing_raised { Topic.order(:author_name, :id).distinct_on(:author_name).cache_key }
  end

  def test_cache_version_with_distinct_on_and_select
    Topic.with(collection_cache_versioning: true) do
      relation = Topic.order(:author_name, :id).distinct_on(:author_name)

      assert_equal relation.cache_version, relation.select(:id, :author_name).cache_version
      assert_equal relation.limit(2).cache_version, relation.select(:id, :author_name).limit(2).cache_version
    end
  end

  def test_first_with_distinct_on_and_no_order
    posts = Post.distinct_on(:author_id).to_a.sort_by(&:id)

    assert_equal posts.first, Post.distinct_on(:author_id).first
    assert_equal posts.second, Post.distinct_on(:author_id).second
    assert_equal posts.first(2), Post.distinct_on(:author_id).first(2)
  end

  def test_reverse_order_with_distinct_on
    relation = Post.order(:author_id, :id).distinct_on(:author_id)

    assert_equal relation.to_a.reverse, relation.reverse_order.to_a
    assert_equal relation.to_a.reverse.first(2), relation.reverse_order.limit(2).to_a
  end

  def test_finders_with_distinct_on_and_select
    relation = Post.select(:id, :author_id).order(:author_id, :id).distinct_on(:author_id)

    assert_equal relation.map(&:id).reverse, relation.reverse_order.map(&:id)
    assert_nil relation.find_by(id: posts(:thinking).id)
    assert_not relation.find_by(id: posts(:welcome).id).has_attribute?(:title)

    relation = Post.joins(:author).select("posts.id", "authors.name AS author_name").order(:author_id, :id).distinct_on(:author_id)
    assert_equal authors(:david).name, relation.find(posts(:welcome).id).author_name
  end

  def test_eager_load_with_distinct_on_and_select
    assert_equal 1, Post.select(:author_id).order(:author_id, :id).distinct_on(:author_id).eager_load(:comments).limit(1).to_a.size
  end

  def test_order_must_start_with_the_distinct_on_columns
    assert_nothing_raised { Post.order(author_id: :desc, id: :asc).distinct_on(:author_id).to_a }
    assert_nothing_raised { Post.order("posts.author_id DESC", :id).distinct_on(:author_id).to_a }
    assert_nothing_raised { Post.order(:type, :author_id, :id).distinct_on(:author_id, :type).to_a }
    assert_nothing_raised { Post.order(:author_id).distinct_on(:author_id, :type).to_a }

    assert_nothing_raised { Post.order(Arel.sql("COALESCE(posts.type, '') ASC, posts.id ASC")).distinct_on(Arel.sql("COALESCE(posts.type, '')")).to_a }
    assert_nothing_raised { Post.order(Arel.sql("COALESCE(posts.type, '(') ASC, posts.id ASC")).distinct_on(Arel.sql("COALESCE(posts.type, '(')")).to_a }

    assert_invalid_distinct_on_order { Post.order(:id).distinct_on(:author_id).to_a }
    assert_invalid_distinct_on_order { Post.order(:author_id, :id).distinct_on(:author_id, :type).to_a }
    assert_invalid_distinct_on_order { Post.order(Arel.sql("COALESCE(posts.type, 'a')")).distinct_on(Arel.sql("COALESCE(posts.type, 'A')")).to_a }
  end

  def test_eager_load_with_distinct_on_loads_every_associated_record
    posts = Post.eager_load(:comments).order(:author_id, :id).distinct_on(:author_id).to_a
    post = posts.find { |p| p.id == posts(:welcome).id }
    comments = Comment.where(post_id: post.id).sort_by(&:id)

    assert_equal Post.order(:author_id, :id).distinct_on(:author_id).ids, posts.map(&:id)
    assert_no_queries { assert_equal comments, post.comments.sort_by(&:id) }
    assert_equal Post.order(:author_id, :id).distinct_on(:author_id).limit(2).ids,
      Post.eager_load(:comments).order(:author_id, :id).distinct_on(:author_id).limit(2).map(&:id)
  end

  def test_association_scope_with_distinct_on
    author = AuthorWithFirstPosts.find(authors(:david).id)
    expected = Post.where(author_id: author.id).order(:type, :id).to_a.uniq(&:type)
    other_post = Post.where(author_id: author.id).where.not(id: expected).first

    assert_equal expected, author.first_post_of_each_type.to_a
    assert_equal expected.size, author.first_post_of_each_type.count
    assert_not author.first_post_of_each_type.include?(other_post)
    assert_raises(ActiveRecord::RecordNotFound) { author.first_post_of_each_type.find(other_post.id) }
  end

  def test_preload_association_scope_with_distinct_on
    authors = AuthorWithFirstPosts.where(id: [authors(:david).id, authors(:mary).id]).preload(:first_post_of_each_type).to_a

    authors.each do |author|
      expected = Post.where(author_id: author.id).order(:type, :id).to_a.uniq(&:type)
      assert_equal expected, author.first_post_of_each_type
    end
  end

  def test_preload_association_scope_with_distinct_on_and_no_order
    authors = AuthorWithFirstPosts.where(id: [authors(:david).id, authors(:mary).id]).preload(:post_of_each_type).to_a

    authors.each do |author|
      assert_equal Post.where(author_id: author.id).distinct.pluck(:type).sort, author.post_of_each_type.map(&:type).sort
    end
  end

  def test_eager_load_association_scope_with_distinct_on_raises_error
    error = assert_raises(ArgumentError) { AuthorWithFirstPosts.eager_load(:first_post_of_each_type).to_a }
    assert_match(/distinct_on/, error.message)
  end

  def test_through_association_with_distinct_on_scope_raises_error
    author = AuthorWithFirstPosts.find(authors(:david).id)

    error = assert_raises(ArgumentError) { author.comments_on_first_posts.to_a }
    assert_match(/distinct_on.*Use preload instead/, error.message)
    assert_raises(ArgumentError) { AuthorWithFirstPosts.eager_load(:comments_on_first_posts).to_a }
  end

  def test_preload_through_association_with_distinct_on_scope
    author = AuthorWithFirstPosts.preload(:comments_on_first_posts).find(authors(:david).id)
    expected = author.first_post_of_each_type.flat_map(&:comments)

    assert_equal expected.sort_by(&:id), author.comments_on_first_posts.sort_by(&:id)
  end

  private
    def assert_invalid_distinct_on_order(&block)
      # PostgreSQL raises, aborting the transaction, so run it in a savepoint.
      assert_raises(ActiveRecord::StatementInvalid, ArgumentError) { Post.transaction(requires_new: true, &block) }
    end

    def supports_distinct_on?
      connection = Post.lease_connection
      !connection.respond_to?(:supports_window_functions?) || connection.supports_window_functions?
    end
end
