# frozen_string_literal: true

require "cases/helper"

require "models/post"
require "models/author"
require "models/comment"
require "models/rating"
require "models/member"
require "models/member_type"
require "models/tag"
require "models/tagging"

require "models/pirate"
require "models/treasure"
require "models/parrot"

require "models/hotel"
require "models/department"

require "models/cpk/author"
require "models/cpk/book"
require "models/cpk/order"
require "models/cpk/order_agreement"

class HasManyThroughDisableJoinsAssociationsTest < ActiveRecord::TestCase
  fixtures :posts, :authors, :comments, :pirates, :author_addresses

  def setup
    @author = authors(:mary)
    @post = @author.posts.create(title: "title", body: "body")
    @member_type = MemberType.create(name: "club")
    @member = Member.create(member_type: @member_type)
    @comment = @post.comments.create(body: "text", origin: @member)
    @post2 = @author.posts.create(title: "title", body: "body")
    @member2 = Member.create(member_type: @member_type)
    @comment2 = @post2.comments.create(body: "text", origin: @member2)
    @rating1 = @comment.ratings.create(value: 8)
    @rating2 = @comment.ratings.create(value: 9)
  end

  def test_through_association_scope_cannot_unscope_foreign_key
    comments = @author.comments.sort_by(&:id)
    assert_not_equal Comment.count, comments.size

    assert_equal comments, @author.comments_on_posts_with_unscoped_where.sort_by(&:id)
    assert_equal comments, @author.no_joins_comments_on_posts_with_unscoped_where.sort_by(&:id)
  end

  def test_through_a_fallback_ordered_association_scope_cannot_unscope_foreign_key
    author = authors(:bob)
    first_post = author.posts.create!(title: "first", body: "body")
    second_post = author.posts.create!(title: "second", body: "body")
    first_comment = first_post.comments.create!(body: "first")
    second_comment = second_post.comments.create!(body: "second")

    assert_operator Comment.count, :>, 2
    assert_equal [second_comment, first_comment], author.no_joins_comments_of_posts_ordered_by_default_with_unscoped_key.to_a
  end

  def test_through_association_scope_unscoping_foreign_key_is_deprecated_when_association_scope_keeps_owner_conditions_is_false
    message = /conditions tying the records to the owner on `posts.author_id`/

    ActiveRecord.with(association_scope_keeps_owner_conditions: false) do
      assert_deprecated(message, ActiveRecord.deprecator) do
        assert_equal Comment.count, @author.comments_on_posts_with_unscoped_where.size
      end
      assert_deprecated(message, ActiveRecord.deprecator) do
        assert_equal Comment.count, @author.no_joins_comments_on_posts_with_unscoped_where.size
      end
    end
  end

  def test_through_association_scope_cannot_unscope_polymorphic_type
    post = posts(:welcome)
    Tagging.create!(taggable: post, tag: Tag.create!(name: "Other")).update_columns(taggable_type: "Other")
    Tagging.create!(taggable: post, tag: Tag.create!(name: "Post"))

    assert_equal post.tags.sort_by(&:id), post.no_joins_tags_unscoping_type.sort_by(&:id)
    assert_not_includes post.no_joins_tags_unscoping_type.map(&:name), "Other"
  end

  def test_through_association_scope_unscoping_polymorphic_type_is_deprecated_when_association_scope_keeps_owner_conditions_is_false
    post = posts(:welcome)
    other_tag = Tag.create!(name: "Other")
    Tagging.create!(taggable: post, tag: other_tag).update_columns(taggable_type: "Other")
    message = /conditions tying the records to the owner on `taggings.taggable_type`/

    ActiveRecord.with(association_scope_keeps_owner_conditions: false) do
      assert_deprecated(message, ActiveRecord.deprecator) do
        assert_includes post.no_joins_tags_unscoping_type, other_tag
      end
    end
  end

  def test_counting_on_disable_joins_through
    assert_equal @author.comments.count, @author.no_joins_comments.count
    assert_queries_count(2) { @author.no_joins_comments.count }
    assert_queries_count(1) { @author.comments.count }
  end

  def test_counting_on_disable_joins_through_using_custom_foreign_key
    assert_equal @author.comments_with_foreign_key.count, @author.no_joins_comments_with_foreign_key.count
    assert_queries_count(2) { @author.no_joins_comments_with_foreign_key.count }
    assert_queries_count(1) { @author.comments_with_foreign_key.count }
  end

  def test_pluck_on_disable_joins_through
    assert_equal @author.comments.pluck(:id).sort, @author.no_joins_comments.pluck(:id).sort
    assert_queries_count(2) { @author.no_joins_comments.pluck(:id) }
    assert_queries_count(1) { @author.comments.pluck(:id) }
  end

  def test_pluck_on_disable_joins_through_using_custom_foreign_key
    assert_equal @author.comments_with_foreign_key.pluck(:id).sort, @author.no_joins_comments_with_foreign_key.pluck(:id).sort
    assert_queries_count(2) { @author.no_joins_comments_with_foreign_key.pluck(:id) }
    assert_queries_count(1) { @author.comments_with_foreign_key.pluck(:id) }
  end

  def test_fetching_on_disable_joins_through
    assert_equal @author.comments.first.id, @author.no_joins_comments.first.id
    assert_queries_count(2) { @author.no_joins_comments.first.id }
    assert_queries_count(1) { @author.comments.first.id }
  end

  def test_fetching_on_disable_joins_through_using_custom_foreign_key
    assert_equal @author.comments_with_foreign_key.first.id, @author.no_joins_comments_with_foreign_key.first.id
    assert_queries_count(2) { @author.no_joins_comments_with_foreign_key.first.id }
    assert_queries_count(1) { @author.comments_with_foreign_key.first.id }
  end

  def test_to_a_on_disable_joins_through
    assert_equal @author.comments.sort_by(&:id), @author.no_joins_comments.sort_by(&:id)
    @author.reload
    assert_queries_count(2) { @author.no_joins_comments.to_a }
    assert_queries_count(1) { @author.comments.to_a }
  end

  def test_appending_on_disable_joins_through
    assert_difference(->() { @author.no_joins_comments.reload.size }) do
      @post.comments.create(body: "text")
    end
    assert_queries_count(2) { @author.no_joins_comments.reload.size }
    assert_queries_count(1) { @author.comments.reload.size }
  end

  def test_appending_on_disable_joins_through_using_custom_foreign_key
    assert_difference(->() { @author.no_joins_comments_with_foreign_key.reload.size }) do
      @post.comments.create(body: "text")
    end
    assert_queries_count(2) { @author.no_joins_comments_with_foreign_key.reload.size }
    assert_queries_count(1) { @author.comments_with_foreign_key.reload.size }
  end

  def test_empty_on_disable_joins_through
    empty_author = authors(:bob)
    assert_equal [], assert_queries_count(0) { empty_author.comments.all }
    assert_equal [], assert_queries_count(1) { empty_author.no_joins_comments.all }
  end

  def test_empty_on_disable_joins_through_using_custom_foreign_key
    empty_author = authors(:bob)
    assert_equal [], assert_queries_count(0) { empty_author.comments_with_foreign_key.all }
    assert_equal [], assert_queries_count(1) { empty_author.no_joins_comments_with_foreign_key.all }
  end

  def test_pluck_on_disable_joins_through_a_through
    rating_ids = Rating.where(comment: @comment).pluck(:id).sort
    assert_equal rating_ids, assert_queries_count(1) { @author.ratings.pluck(:id).sort }
    assert_equal rating_ids, assert_queries_count(3) { @author.no_joins_ratings.pluck(:id).sort }
  end

  def test_count_on_disable_joins_through_a_through
    ratings_count = Rating.where(comment: @comment).count
    assert_equal ratings_count, assert_queries_count(1) { @author.ratings.count }
    assert_equal ratings_count, assert_queries_count(3) { @author.no_joins_ratings.count }
  end

  def test_count_on_disable_joins_using_relation_with_scope
    assert_equal 2, assert_queries_count(1) { @author.good_ratings.count }
    assert_equal 2, assert_queries_count(3) { @author.no_joins_good_ratings.count }
  end

  def test_to_a_on_disable_joins_with_multiple_scopes
    assert_equal [@rating1, @rating2], assert_queries_count(1) { @author.good_ratings.to_a }
    assert_equal [@rating1, @rating2], assert_queries_count(3) { @author.no_joins_good_ratings.to_a }
  end

  def test_to_a_on_disable_joins_with_a_fallback_order_scope
    assert_queries_match(/ORDER BY .*value.* DESC/i, count: 1) do
      assert_equal [@rating2, @rating1], @author.no_joins_ratings_ordered_by_default.to_a
    end
    assert_equal [@rating2, @rating1], @author.ratings_ordered_by_default.to_a
  end

  def test_to_a_on_disable_joins_through_a_fallback_ordered_association
    author = authors(:bob)
    first_post = author.posts.create!(title: "first", body: "body")
    second_post = author.posts.create!(title: "second", body: "body")
    first_comment = first_post.comments.create!(body: "first")
    second_comment = second_post.comments.create!(body: "second")

    assert_equal [second_comment, first_comment], author.comments_of_posts_ordered_by_default.to_a
    assert_equal [second_comment, first_comment], author.no_joins_comments_of_posts_ordered_by_default.to_a
  end

  def test_to_a_on_disable_joins_through_keeps_the_order_of_the_first_of_several_associations
    author = authors(:bob)
    posts = 3.times.map { author.posts.create!(title: "title", body: "body") }
    second, first, third = posts.values_at(1, 2, 0).map { |post| post.comments.create!(body: "body").ratings.create! }
    ratings = [first, second, third]

    assert_equal ratings, author.ratings_of_comments_of_posts_ordered_by_default.to_a
    assert_equal ratings, author.no_joins_ratings_of_comments_of_posts_ordered_by_default.to_a
  end

  def test_to_a_on_disable_joins_with_a_fallback_order_scope_through_a_fallback_ordered_association
    author = authors(:bob)
    first_post = author.posts.create!(title: "first", body: "body")
    second_post = author.posts.create!(title: "second", body: "body")
    first_comment = first_post.comments.create!(body: "first")
    second_comment = second_post.comments.create!(body: "second")

    assert_equal [first_comment, second_comment], author.fallback_ordered_comments_of_posts_ordered_by_default.to_a
    assert_equal [first_comment, second_comment], author.no_joins_fallback_ordered_comments_of_posts_ordered_by_default.to_a
  end

  def test_to_a_on_disable_joins_through_applies_the_rest_of_the_scope
    expected = @author.scoped_comments.to_a
    comments = @author.no_joins_scoped_comments.to_a

    assert_equal 2, comments.size
    assert_equal expected, comments
    assert_equal %w[id post_id body], comments.first.attributes.keys
    assert comments.all?(&:readonly?)
    assert comments.all?(&:strict_loading?)
    assert comments.all? { |comment| comment.association(:ratings).loaded? }
  end

  def test_to_a_on_disable_joins_through_a_fallback_ordered_association_applies_the_rest_of_the_scope
    author = authors(:bob)
    first_post = author.posts.create!(title: "first", body: "body")
    second_post = author.posts.create!(title: "second", body: "body")
    first_comment = first_post.comments.create!(body: "first")
    second_comment = second_post.comments.create!(body: "second")

    comments = author.no_joins_scoped_comments_of_posts_ordered_by_default.to_a

    assert_equal [second_comment, first_comment], comments
    assert_equal %w[id body], comments.first.attributes.keys
    assert comments.all?(&:readonly?)
    assert comments.all?(&:strict_loading?)
    assert comments.all? { |comment| comment.association(:ratings).loaded? }
  end

  def test_to_a_on_disable_joins_through_a_fallback_ordered_association_applies_the_limit_of_the_scope
    author = authors(:bob)
    comments = 4.times.map { |i| author.posts.create!(title: "title", body: "body").comments.create!(body: "#{i}") }
    expected = [comments[2], comments[1]]

    assert_equal expected, author.limited_comments_of_posts_ordered_by_default.to_a
    assert_equal expected, author.no_joins_limited_comments_of_posts_ordered_by_default.to_a

    author.reload
    assert_equal 2, author.no_joins_limited_comments_of_posts_ordered_by_default.size
    assert_equal comments[2], author.no_joins_limited_comments_of_posts_ordered_by_default.first
    assert_equal comments[1], author.no_joins_limited_comments_of_posts_ordered_by_default.last
    assert_equal [comments[2]], author.no_joins_limited_comments_of_posts_ordered_by_default.limit(1).to_a
    assert_equal expected.map(&:id), author.no_joins_limited_comments_of_posts_ordered_by_default.pluck(:id)
  end

  def test_other_queries_on_disable_joins_through_a_fallback_ordered_association_apply_the_limit_of_the_scope
    author = authors(:bob)
    comments = 4.times.map { |i| author.posts.create!(title: "title", body: "body").comments.create!(body: "#{i}") }
    limited = author.no_joins_limited_comments_of_posts_ordered_by_default

    assert_equal [comments[1], comments[2]], Comment.where(id: limited.select(:id)).order(:id).to_a
    assert_equal [comments[1], comments[2]], Comment.merge(limited).sort_by(&:id)
    [author.limited_comments_of_posts_ordered_by_default, limited].each do |merged|
      assert_equal [comments[0]], Comment.where(id: comments.first(2)).merge(merged).to_a
    end
    assert_equal 2, limited.update_all(body: "updated")
    assert_equal ["0", "updated", "updated", "3"], comments.map { |comment| comment.reload.body }
  end

  def test_disable_joins_through_returns_a_record_for_each_record_in_between
    first_tag, second_tag = Tag.create!(name: "first"), Tag.create!(name: "second")
    [first_tag, second_tag, first_tag].each { |tag| Tagging.create!(tag: tag, taggable: @post) }
    tags, no_joins_tags = @post.tags, @post.no_joins_tags
    expected = [first_tag, first_tag, second_tag]

    assert_equal expected, tags.order(:id).to_a
    assert_equal expected, no_joins_tags.order(:id).to_a
    assert_equal expected, Post.preload(:no_joins_tags).find(@post.id).no_joins_tags.sort_by(&:id)
    assert_equal tags.order(:id).ids, no_joins_tags.order(:id).ids
    assert_equal expected.map(&:name), no_joins_tags.except(:includes).order(:id).pluck(:name)
    assert_equal expected.map(&:name), no_joins_tags.order(:id).select(:name).map(&:name)
    assert_equal [first_tag, second_tag], no_joins_tags.order(:id).offset(1).limit(2).to_a
    assert_equal [first_tag, second_tag], no_joins_tags.order(:id).distinct.to_a
    assert_predicate no_joins_tags.where(name: "first"), :many?
    assert_predicate no_joins_tags.offset(2), :exists?
    assert_equal 3, no_joins_tags.size
  end

  def test_last_on_disable_joins_through_an_unordered_association_with_repeated_records
    first_tag, second_tag = Tag.create!(name: "first"), Tag.create!(name: "second")
    [second_tag, first_tag, second_tag, first_tag].each { |tag| Tagging.create!(tag: tag, taggable: @post) }

    assert_equal second_tag, @post.no_joins_tags.last
    assert_equal [second_tag, second_tag], @post.no_joins_tags.last(2)
  end

  def test_calculations_on_disable_joins_through_use_a_record_for_each_record_in_between
    first_tag, second_tag = Tag.create!(name: "first"), Tag.create!(name: "second")
    [first_tag, second_tag, first_tag].each { |tag| Tagging.create!(tag: tag, taggable: @post) }
    tags, no_joins_tags = @post.tags, @post.no_joins_tags

    assert_equal 3, no_joins_tags.count
    assert_equal 2, no_joins_tags.limit(2).count
    assert_equal 2, no_joins_tags.distinct.count
    assert_equal tags.sum(:id), no_joins_tags.sum(:id)
    assert_equal tags.limit(1).sum(:id), no_joins_tags.limit(1).sum(:id)
    assert_in_delta tags.average(:id), no_joins_tags.average(:id), 0.001
    assert_equal second_tag.id, no_joins_tags.maximum(:id)
  end

  def test_eager_loading_on_disable_joins_through_returns_a_record_once
    first_tag, second_tag = Tag.create!(name: "first"), Tag.create!(name: "second")
    [first_tag, second_tag, first_tag].each { |tag| Tagging.create!(tag: tag, taggable: @post) }

    [@post.tags, @post.no_joins_tags].each do |tags|
      tags = tags.eager_load(:taggings).order(:id)

      assert_equal [first_tag, second_tag], tags.to_a
      assert_equal [first_tag, second_tag], tags.limit(2).to_a
      assert_equal 2, tags.count
    end
  end

  def test_disable_joins_through_an_ordered_association_returns_a_record_for_each_record_in_between
    first_tag, second_tag = Tag.create!(name: "first"), Tag.create!(name: "second")
    [first_tag, second_tag, first_tag].each { |tag| Tagging.create!(tag: tag, taggable: @post) }
    expected = [first_tag, second_tag, first_tag]

    assert_equal expected, @post.tags_by_tagging.to_a
    assert_equal expected, @post.no_joins_tags_by_tagging.to_a

    @post.reload
    assert_equal 3, @post.no_joins_tags_by_tagging.size
    assert_equal @post.tags_by_tagging.ids, @post.no_joins_tags_by_tagging.ids
    assert_equal expected.map(&:id), @post.no_joins_tags_by_tagging.except(:includes).ids
    assert_equal expected.first(2), @post.no_joins_tags_by_tagging.first(2)
    assert_equal expected.last(2), @post.no_joins_tags_by_tagging.last(2)
    assert_equal @post.tags_by_tagging.except(:includes).reorder(nil).group(:name).count, @post.no_joins_tags_by_tagging.except(:includes).group(:name).count

    distinct_tags = @post.no_joins_tags_by_tagging.distinct
    assert_equal [first_tag, second_tag], distinct_tags.to_a
    assert_equal [second_tag], distinct_tags.offset(1).limit(1).to_a
    assert_equal second_tag, distinct_tags.last
  end

  def test_preloading_has_many_through_disable_joins
    assert_queries_count(3) { Author.all.preload(:good_ratings).map(&:good_ratings) }
    assert_queries_count(4) { Author.all.preload(:no_joins_good_ratings).map(&:good_ratings) }
  end

  def test_polymophic_disable_joins_through_counting
    assert_equal 2, assert_queries_count(1) { @author.ordered_members.count }
    assert_equal 2, assert_queries_count(3) { @author.no_joins_ordered_members.count }
  end

  def test_polymophic_disable_joins_through_ordering
    assert_equal [@member2, @member], assert_queries_count(1) { @author.ordered_members.to_a }
    assert_equal [@member2, @member], assert_queries_count(3) { @author.no_joins_ordered_members.to_a }
  end

  def test_polymorphic_disable_joins_through_reordering
    assert_equal [@member, @member2], assert_queries_count(1) { @author.ordered_members.reorder(id: :asc).to_a }
    assert_equal [@member, @member2], assert_queries_count(3) { @author.no_joins_ordered_members.reorder(id: :asc).to_a }
  end

  def test_polymorphic_disable_joins_through_ordered_scopes
    assert_equal [@member2, @member], assert_queries_count(1) { @author.ordered_members.unnamed.to_a }
    assert_equal [@member2, @member], assert_queries_count(3) { @author.no_joins_ordered_members.unnamed.to_a }
  end

  def test_polymorphic_disable_joins_through_ordered_chained_scopes
    member3 = Member.create(member_type: @member_type)
    member4 = Member.create(member_type: @member_type, name: "named")
    @post2.comments.create(body: "text", origin: member3)
    @post2.comments.create(body: "text", origin: member4)

    assert_equal [member3, @member2, @member], assert_queries_count(1) { @author.ordered_members.unnamed.with_member_type_id(@member_type.id).to_a }
    assert_equal [member3, @member2, @member], assert_queries_count(3) { @author.no_joins_ordered_members.unnamed.with_member_type_id(@member_type.id).to_a }
  end

  def test_polymorphic_disable_joins_through_ordered_scope_limits
    assert_equal [@member2], assert_queries_count(1) { @author.ordered_members.unnamed.limit(1).to_a }
    assert_equal [@member2], assert_queries_count(3) { @author.no_joins_ordered_members.unnamed.limit(1).to_a }
  end

  def test_polymorphic_disable_joins_through_ordered_scope_first
    assert_equal @member2, assert_queries_count(1) { @author.ordered_members.unnamed.first }
    assert_equal @member2, assert_queries_count(3) { @author.no_joins_ordered_members.unnamed.first }
  end

  def test_order_applied_in_double_join
    assert_equal [@member2, @member], assert_queries_count(1) { @author.members.to_a }
    assert_equal [@member2, @member], assert_queries_count(3) { @author.no_joins_members.to_a }
  end

  def test_order_applied_to_plucked_values_in_double_join
    @member.update!(name: "first")
    @member2.update!(name: "second")
    members = @author.no_joins_members

    assert_equal [@member2.id, @member.id], @author.members.ids
    assert_equal [@member2.id, @member.id], members.ids
    assert_equal [@member.id, @member2.id], members.reverse_order.ids
    assert_equal ["second", "first"], members.pluck(:name)
    assert_equal [["second", @member2.id], ["first", @member.id]], members.pluck(:name, :id)
    assert_equal ["second", "first"], members.select(:name).map(&:name)
    assert_equal ["first"], members.offset(1).pluck(:name)
    assert_equal [@member2.id, @member.id], members.eager_load(:member_type).ids
  end

  def test_offset_and_reorder_in_double_join
    members = @author.no_joins_members

    assert_equal [@member], members.offset(1).to_a
    assert_equal [@member], members.offset(1).limit(1)
    assert_equal [@member, @member2].sort_by(&:id), members.reorder(:id).to_a
    assert_equal [@member, @member2].sort_by(&:id), members.find_each.to_a
  end

  def test_pick_with_a_condition_in_double_join
    assert_equal @member2.id, @author.no_joins_members.unnamed.pick(:id)
  end

  def test_first_and_scope_applied_in_double_join
    assert_equal @member2, assert_queries_count(1) { @author.members.unnamed.first }
    assert_equal @member2, assert_queries_count(3) { @author.no_joins_members.unnamed.first }
  end

  def test_first_with_count_preserves_order_in_double_join
    members = @author.no_joins_members.unnamed

    assert_equal [@member2], members.first(1)
    assert_equal [@member2, @member], members.first(3)
    assert_empty members.first(0)
    assert_empty members.first(-1)
  end

  def test_limit_and_scope_applied_in_double_join
    assert_equal [@member2], assert_queries_count(1) { @author.members.unnamed.limit(1).to_a }
    assert_equal [@member2], assert_queries_count(3) { @author.no_joins_members.unnamed.limit(1).to_a }
  end

  def test_limit_returns_a_relation_in_double_join
    @member.update!(name: "first")
    members = @author.no_joins_members

    assert_equal [@member2], members.limit(1).where(name: nil).to_a
    assert_equal [@member], members.limit(1).where(name: "first").to_a
    assert_equal [@member2.id], members.limit(1).ids
    assert_equal @member2.id, members.limit(1).pick(:id)
  end

  def test_merging_a_limit_or_an_offset_in_double_join
    members = @author.no_joins_members

    assert_equal [@member2], Member.merge(members.limit(1)).to_a
    assert_equal [@member], Member.merge(members.offset(1)).to_a
    assert_equal [@member], Member.limit(1).merge(members.offset(1)).to_a
    assert_equal [@member], members.offset(1).merge(members.offset(1)).to_a
    assert_equal [@comment], Comment.where(origin_type: "Member").joins("INNER JOIN members ON members.id = origin_id").merge(members.offset(1)).to_a
  end

  def test_merging_a_limit_in_double_join_applies_the_conditions_first
    @member.update!(name: "first")
    members = @author.no_joins_members

    assert_equal [@member], Member.where(name: "first").merge(members.limit(1)).to_a
  end

  def test_merging_an_offset_in_double_join_ignores_the_current_scope
    merged = @author.no_joins_members.offset(1)._exec_scope do
      members = self
      Member.where(name: nil).scoping { Member.unscoped.merge(members).to_a }
    end

    assert_equal [@member], merged
  end

  def test_delete_all_on_a_merged_limit_in_double_join
    assert_equal 1, Member.merge(@author.no_joins_members.limit(1)).delete_all
    assert_equal [@member], Member.where(id: [@member, @member2]).to_a
  end

  def test_finders_in_double_join
    [@author.no_joins_members, @author.no_joins_members.unnamed].each do |members|
      assert_equal @member2, members.take
      assert_equal [@member2, @member], members.take(2)
      assert_equal @member, members.last
      assert_equal [@member2, @member], members.last(2)
      assert_equal @member, members.find(@member.id)
      assert_equal @member, members.find_by(id: @member.id)
    end
  end

  def test_many_and_one_in_double_join
    assert_predicate @author.no_joins_members, :many?

    @comment2.destroy
    assert_predicate @author.reload.no_joins_members, :one?
  end

  def test_many_with_distinct_values_in_double_join
    @post.comments.create!(body: "text", origin: Member.create!(name: "last"))

    assert_equal [nil, nil, "last"], @author.no_joins_members.map(&:name)
    assert_predicate @author.no_joins_members.select(:name).distinct, :many?
  end

  def test_limit_in_double_join_returns_a_relation
    members, no_joins_members = @author.members, @author.no_joins_members

    assert_equal [@member2], no_joins_members.limit(1).where(name: nil).to_a
    assert_equal [@member2.id], no_joins_members.limit(1).pluck(:id)
    assert_equal [@member2.id], no_joins_members.limit(1).ids
    assert_equal [@member], no_joins_members.offset(1).limit(1).to_a
    assert_equal 1, no_joins_members.limit(1).count

    assert_equal members.last, no_joins_members.last
    assert_equal members.last(2), no_joins_members.last(2)
    assert_equal members.reverse_order.to_a, no_joins_members.reverse_order.to_a
    assert_equal members.find(@member.id), no_joins_members.find(@member.id)
    assert_includes members, no_joins_members.take
    assert_equal members.map(&:id).sort, no_joins_members.in_batches(of: 1).flat_map(&:ids)
  end

  def test_limit_in_double_join_picks_the_same_records_in_other_queries
    limited = @author.no_joins_members.limit(1)

    assert_equal [@member2], Member.where(id: limited).to_a
    assert_equal 1, limited.update_all(name: "updated")
    assert_equal ["updated", nil], [@member2, @member].map { |member| member.reload.name }
    assert_equal 1, @author.no_joins_members.limit(1).delete_all
    assert_equal [@member], Member.where(id: [@member, @member2]).to_a
  end

  def test_checking_existence_in_double_join_does_not_load_the_records
    sql = capture_sql { @author.no_joins_members.exists? }

    assert_equal 3, sql.size
    assert_match(/LIMIT/, sql.last)
  end

  def test_first_and_scope_in_double_join_does_not_load_the_other_records
    sql = capture_sql { @author.no_joins_members.unnamed.first }

    assert_match(/ORDER BY .+ LIMIT/, sql.last)
  end

  def test_other_relation_methods_in_double_join
    members = @author.no_joins_members

    assert_equal [@member2, @member], members.where(id: @member.id).or(members.where(id: @member2.id)).to_a
    assert_equal [@member2, @member], members.lock.to_a
    assert_equal [@member2, @member], members.eager_load(:member_type).limit(2).to_a
    assert_equal 2, members.update_all(name: "updated")
    assert_equal ["updated", "updated"], members.pluck(:name)
  end

  def test_distinct_in_double_join
    members = @author.no_joins_members.distinct

    assert_equal [@member2, @member], members.to_a
    assert_equal [@member, @member2], members.reverse_order.to_a
    assert_equal [@member2], members.limit(1).to_a
    assert_equal @member, members.last
    assert_equal [@member2, @member], members.eager_load(:member_type).to_a
    assert_equal [@member2], members.eager_load(:member_type).limit(1).to_a
    assert_equal 2, members.count
  end

  def test_group_in_double_join
    @member.update!(name: "first")
    @member2.update!(name: "second")
    members = @author.no_joins_members.group(:name)

    assert_equal({ "first" => 1, "second" => 1 }, members.count)
    assert_equal({ "first" => @member.id, "second" => @member2.id }, members.maximum(:id))
    assert_equal({ "first" => 1, "second" => 1 }, members.distinct.count)
  end

  def test_order_applied_in_double_join_without_support_for_values_tables
    @member.update!(name: "first")
    @member2.update!(name: "second")

    Member.lease_connection.stub(:supports_values_table?, false) do
      members = @author.no_joins_members

      assert_no_match(/VALUES/, capture_sql { assert_equal [@member2, @member], members.to_a }.last)
      assert_equal [@member, @member2], members.reverse_order.to_a
      assert_equal [@member2], members.limit(1).where.not(name: nil).to_a
      assert_equal ["second", "first"], members.pluck(:name)
      assert_equal [@member2, @member], members.distinct.to_a
      assert_equal({ "first" => 1, "second" => 1 }, members.group(:name).count)

      @post.comments.create!(body: "text", origin: @member2)
      assert_equal [@member2, @member], @author.reload.no_joins_members.to_a
    end
  end

  def test_order_by_a_composite_key_on_disable_joins_through_without_support_for_values_tables
    author = Cpk::Author.create!(name: "author")
    order1 = Cpk::Order.create!(id: [1, 1], status: "open")
    order2 = Cpk::Order.create!(id: [1, 2], status: "closed")
    Cpk::Book.create!(id: [author.id, 1], title: "first", order: order1)
    Cpk::Book.create!(id: [author.id, 2], title: "second", order: order2)

    Cpk::Order.lease_connection.stub(:supports_values_table?, false) do
      assert_equal [order2, order1], author.no_joins_orders.to_a
      assert_equal [order1, order2], author.no_joins_orders.reverse_order.to_a
    end
  end

  def test_subquery_of_an_ordered_disable_joins_association_without_ids
    author = authors(:bob)
    author.posts.destroy_all

    assert_empty Member.where(id: author.no_joins_members)
    assert_empty author.no_joins_members.pluck(:id)
    assert_equal 0, author.no_joins_members.count
  end

  def test_disable_joins_through_polymorphic_as_association_applies_type_condition
    tag = Tag.create!(name: "other")
    Tagging.create!(tag: tag, taggable: @post).update_columns(taggable_type: "Other")

    assert_not_includes @post.tags.to_a, tag
    assert_equal @post.tags.to_a, @post.no_joins_tags.to_a
    assert_not_includes @post.no_joins_tags.to_a, tag
  end

  def test_disable_joins_through_polymorphic_source_type_applies_type_condition
    member3 = Member.create!(member_type: @member_type)
    @post.comments.create!(body: "text", origin: member3).update_columns(origin_type: "Other")

    assert_equal @author.members.to_a, @author.no_joins_members.to_a
    assert_not_includes @author.no_joins_members.to_a, member3
  end

  def test_ordered_disable_joins_through_with_composite_primary_key_source
    author = Cpk::Author.create!(name: "Eddie")
    order1 = Cpk::Order.create!(shop_id: 1, status: "open")
    order2 = Cpk::Order.create!(shop_id: 1, status: "closed")
    Cpk::Book.create!(id: [author.id, 1], title: "first", order: order1)
    Cpk::Book.create!(id: [author.id, 2], title: "second", order: order2)

    assert_equal author.orders.to_a, author.no_joins_orders.to_a
    assert_equal [order2, order1], author.no_joins_orders.to_a

    Cpk::Book.create!(id: [author.id, 3], title: "third", order: order1)
    author.reload

    assert_equal [order1, order2, order1], author.orders.to_a
    assert_equal [order1, order2, order1], author.no_joins_orders.to_a
    assert_equal 3, author.no_joins_orders.count
    assert_equal author.orders.pluck(:status), author.no_joins_orders.pluck(:status)
    assert_equal author.orders.sum(:shop_id), author.no_joins_orders.sum(:shop_id)
    assert_equal [order1, order2], author.no_joins_orders.distinct.to_a
  end

  def test_disable_joins_through_with_composite_owner_foreign_key
    order = Cpk::Order.create!(shop_id: 1)
    book = Cpk::BookWithOrderAgreements.create!(id: [1, 2], order: order)
    order_agreement = Cpk::OrderAgreement.create!(order: order)

    assert_equal [order_agreement], book.no_joins_order_agreements.to_a
  end
end
