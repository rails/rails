# frozen_string_literal: true

require "cases/helper"
require "models/post"
require "models/author"

class DistinctOnTest < ActiveRecord::TestCase
  fixtures :posts, :authors, :author_addresses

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

  def test_distinct_on_with_aliased_select
    post = Post.select(:author_id, "title AS heading").order(:author_id, :id).distinct_on(:author_id).first

    assert_not post.has_attribute?(:title)
    assert_equal Post.order(:author_id, :id).first.title, post.heading
  end

  def test_distinct_on_with_limit_and_offset
    author_ids = Post.distinct.pluck(:author_id).sort

    assert_equal author_ids[1, 2], Post.order(:author_id, :id).distinct_on(:author_id).limit(2).offset(1).map(&:author_id)
  end

  def test_pluck_with_distinct_on
    assert_equal Post.distinct.pluck(:author_id).sort, Post.order(:author_id, :id).distinct_on(:author_id).pluck(:author_id)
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

  def test_unscope_distinct_on
    assert_equal Post.count, Post.order(:author_id, :id).distinct_on(:author_id).unscope(:distinct_on).to_a.size
  end

  def test_distinct_on_cannot_be_combined_with_distinct
    assert_raises(ArgumentError) { Post.distinct.distinct_on(:author_id).to_a }
  end

  def test_distinct_on_with_delete_all_raises_error
    error = assert_raises(ActiveRecord::ActiveRecordError) do
      Post.order(:author_id, :id).distinct_on(:author_id).delete_all
    end

    assert_equal "delete_all doesn't support distinct_on", error.message
  end

  def test_distinct_on_with_update_all_is_deprecated
    assert_deprecated("`distinct_on` is not supported by `update_all`", ActiveRecord.deprecator) do
      Post.order(:author_id, :id).distinct_on(:author_id).update_all(title: "Updated")
    end
  end

  def test_include_with_distinct_on
    relation = Post.order(:author_id, :id).distinct_on(:author_id)

    assert_not relation.include?(posts(:thinking))
    assert relation.include?(posts(:welcome))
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

  private
    def supports_distinct_on?
      connection = Post.lease_connection
      !connection.respond_to?(:supports_window_functions?) || connection.supports_window_functions?
    end
end
