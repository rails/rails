# frozen_string_literal: true

require "cases/helper"
require "models/author"
require "models/lesson"
require "models/post"
require "models/pet"
require "models/student"
require "models/toy"
require "models/comment"
require "models/cpk"

class DeleteAllTest < ActiveRecord::TestCase
  fixtures :authors, :author_addresses, :comments, :posts, :pets, :toys, :cpk_orders, :cpk_order_agreements

  def test_delete_all_with_eager_load_leaves_out_unreferenced_joins
    posts = Post.eager_load(:comments).where(author_id: 1)
    count = Post.where(author_id: 1).count

    assert_queries_match(/\ADELETE((?!JOIN).)*\z/, count: 1) do
      assert_equal count, posts.delete_all
    end
    assert_empty Post.where(author_id: 1)
  end

  def test_delete_all_with_eager_load_and_limit
    ids = Post.order(:id).ids

    assert_queries_count(1) do
      assert_equal 3, Post.eager_load(:comments).order(:id).limit(3).delete_all
    end
    assert_equal ids.drop(3), Post.order(:id).ids
  end

  def test_delete_all_with_eager_load_keeps_joins_that_conditions_refer_to
    ids = Comment.where(id: 1..4).distinct.pluck(:post_id)

    Post.eager_load(:comments).where(comments: { id: 1..4 }).delete_all

    assert_equal Post.ids.sort, Post.where.not(id: ids).ids.sort
    assert_empty Post.where(id: ids)
  end

  def test_destroy_all
    davids = Author.where(name: "David")

    # Force load
    assert_equal [authors(:david)], davids.to_a
    assert_predicate davids, :loaded?

    assert_difference("Author.count", -1) do
      destroyed = davids.destroy_all
      assert_equal [authors(:david)], destroyed
      assert_true destroyed.first.frozen?
    end

    assert_equal [], davids.to_a
    assert_predicate davids, :loaded?
  end

  def test_delete_all
    davids = Author.where(name: "David")

    assert_difference("Author.count", -1) do
      assert_equal 1, davids.delete_all
    end
    assert_not_predicate davids, :loaded?
  end

  def test_delete_all_return_value_ignores_cascades
    student = Student.create(name: "Ruy Rocha")
    lesson = Lesson.create(name: "Anything Possible")
    student.lessons << lesson
    assert_equal 1, Student.delete_all
  end

  def test_delete_all_with_index_hint
    davids = Author.where(name: "David").from("#{Author.quoted_table_name} /*! USE INDEX (PRIMARY) */")

    assert_difference("Author.count", -1) { davids.delete_all }
    assert_not_predicate davids, :loaded?
  end

  def test_delete_all_loaded
    davids = Author.where(name: "David")

    # Force load
    assert_equal [authors(:david)], davids.to_a
    assert_predicate davids, :loaded?

    assert_difference("Author.count", -1) { davids.delete_all }

    assert_equal [], davids.to_a
    assert_predicate davids, :loaded?
  end

  def test_delete_all_with_group_by_and_having
    minimum_comments_count = 2
    posts_to_be_deleted = Post.most_commented(minimum_comments_count).all.to_a
    assert_operator posts_to_be_deleted.length, :>, 0

    assert_difference("Post.count", -posts_to_be_deleted.length) do
      Post.most_commented(minimum_comments_count).delete_all
    end

    posts_to_be_deleted.each do |deleted_post|
      assert_raise(ActiveRecord::RecordNotFound) { deleted_post.reload }
    end
  end

  def test_delete_all_with_group_by_and_having_without_joins
    posts = [
      Post.create!(title: "low", body: "x", legacy_comments_count: 0),
      Post.create!(title: "mid", body: "x", legacy_comments_count: 3),
      Post.create!(title: "high", body: "x", legacy_comments_count: 9),
    ]
    relation = Post.where(id: posts).group("posts.id").having("MAX(legacy_comments_count) >= 3")

    # Only the rows that survive the HAVING filter must be deleted, not every row.
    assert_equal 2, relation.delete_all

    assert Post.exists?(posts[0].id)
    assert_not Post.exists?(posts[1].id)
    assert_not Post.exists?(posts[2].id)
  end

  def test_delete_all_with_unpermitted_relation_raises_error
    assert_raises(ActiveRecord::ActiveRecordError) { Author.distinct.delete_all }
    assert_raises(ActiveRecord::ActiveRecordError) { Author.with(limited: Author.limit(2)).delete_all }
  end

  def test_delete_all_with_joins_and_where_part_is_hash
    pets = Pet.joins(:toys).where(toys: { name: "Bone" })

    assert_true pets.exists?
    sqls = capture_sql do
      assert_equal pets.count, pets.delete_all
    end

    if current_adapter?(:Mysql2Adapter, :TrilogyAdapter)
      assert_no_match %r/SELECT DISTINCT #{Regexp.escape(quote_table_name("pets.pet_id"))}/, sqls.last
    else
      assert_match %r/SELECT #{Regexp.escape(quote_table_name("pets.pet_id"))}/, sqls.last
    end
  end

  def test_delete_all_with_joins_and_where_part_is_not_hash
    pets = Pet.joins(:toys).where("toys.name = ?", "Bone")

    assert_true pets.exists?
    assert_equal pets.count, pets.delete_all
  end

  def test_delete_all_with_left_joins
    pets = Pet.left_joins(:toys).where(toys: { name: "Bone" })

    assert_true pets.exists?
    assert_equal pets.count, pets.delete_all
  end

  def test_delete_all_with_includes
    pets = Pet.includes(:toys).where(toys: { name: "Bone" })

    assert_true pets.exists?
    assert_equal pets.count, pets.delete_all
  end

  def test_delete_all_with_order_and_limit_deletes_subset_only
    author = authors(:david)
    limited_posts = Post.where(author: author).order(:id).limit(1)
    assert_equal 1, limited_posts.size
    assert_equal 2, limited_posts.limit(2).size
    assert_equal 1, limited_posts.delete_all
    assert_raise(ActiveRecord::RecordNotFound) { posts(:welcome) }
    assert posts(:thinking)
  end

  def test_delete_all_with_order_and_limit_and_offset_deletes_subset_only
    author = authors(:david)
    limited_posts = Post.where(author: author).order(:id).limit(1).offset(1)
    assert_equal 1, limited_posts.size
    assert_equal 2, limited_posts.limit(2).size
    assert_equal 1, limited_posts.delete_all
    assert_raise(ActiveRecord::RecordNotFound) { posts(:thinking) }
    assert posts(:welcome)
  end

  def test_delete_all_composite_model_with_join_subquery
    agreement = cpk_order_agreements(:order_agreement_three)
    join_scope = Cpk::Order.joins(:order_agreements).where(order_agreements: { signature: agreement.signature })
    assert_equal 1, join_scope.delete_all
  end

  def test_delete_all_composite_model_with_order_and_offset
    create_order_tags
    order_tags = Cpk::OrderTag.order(:attached_by).limit(2).offset(1)

    assert_equal 2, order_tags.delete_all
    assert_equal [[1, 1], [1, 2]], Cpk::OrderTag.order(:order_id, :tag_id).pluck(:order_id, :tag_id)
  end

  def test_delete_all_composite_model_with_joins_and_order_and_limit
    create_order_tags
    order_tags = Cpk::OrderTag.joins(:tag).order(:attached_by).limit(2)

    assert_equal 2, order_tags.delete_all
    assert_equal [[1, 2], [2, 1]], Cpk::OrderTag.order(:order_id, :tag_id).pluck(:order_id, :tag_id)
  end

  def test_delete_all_composite_model_with_eager_load_and_order_and_limit
    create_order_tags
    order_tags = Cpk::OrderTag.eager_load(:tag).where(cpk_tags: { name: ["one", "two"] }).order(:attached_by).limit(2)

    assert_equal 2, order_tags.delete_all
    assert_equal [[1, 2], [2, 1]], Cpk::OrderTag.order(:order_id, :tag_id).pluck(:order_id, :tag_id)
  end

  def test_delete_all_composite_model_with_group_and_having
    create_order_tags
    order_tags = Cpk::OrderTag.group(:order_id, :tag_id).having("MAX(attached_by) < 'c'")

    assert_equal 2, order_tags.delete_all
    assert_equal [[1, 2], [2, 1]], Cpk::OrderTag.order(:order_id, :tag_id).pluck(:order_id, :tag_id)
  end

  private
    # The rows share the values of both key columns, so that comparing each
    # column on its own would match more rows.
    def create_order_tags
      Cpk::Tag.insert_all!([{ id: 1, name: "one" }, { id: 2, name: "two" }])
      Cpk::OrderTag.delete_all
      Cpk::OrderTag.insert_all!([
        { order_id: 1, tag_id: 1, attached_by: "a" },
        { order_id: 2, tag_id: 2, attached_by: "b" },
        { order_id: 2, tag_id: 1, attached_by: "c" },
        { order_id: 1, tag_id: 2, attached_by: "d" },
      ])
    end
end
