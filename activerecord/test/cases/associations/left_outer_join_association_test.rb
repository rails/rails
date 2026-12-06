# frozen_string_literal: true

require "cases/helper"
require "models/post"
require "models/comment"
require "models/rating"
require "models/author"
require "models/essay"
require "models/category"
require "models/categorization"
require "models/person"
require "models/friendship"
require "models/reference"
require "models/job"
require "models/tagging"
require "models/tag"

class LeftOuterJoinAssociationTest < ActiveRecord::TestCase
  fixtures :authors, :author_addresses, :essays, :posts, :comments, :ratings, :categorizations, :people,
    :taggings, :tags

  def test_where_missing_applies_to_its_own_join_when_eager_loading_the_same_table
    expected = Post.where.missing(:comments).order(:id).to_a
    posts = Post.eager_load(:special_comments).where.missing(:comments).order(:id)

    assert_not_empty expected
    assert_equal expected, posts.to_a
  end

  def test_left_joins_conditions_do_not_filter_the_eager_loaded_association
    post = posts(:welcome)
    assert_operator post.comments.size, :>, 1

    loaded = Post.left_joins(:comments).where(comments: { id: post.comments.first.id }).eager_load(:comments).find(post.id)

    assert_equal post.comments.sort_by(&:id), loaded.comments.sort_by(&:id)
  end

  def test_merging_multiple_left_joins_from_different_associations
    count = Author.joins(:posts).merge(Post.left_joins(:comments).merge(Comment.left_joins(:ratings))).count
    assert_equal 17, count

    count = Author.left_joins(:posts).merge(Post.left_joins(:comments).merge(Comment.left_joins(:ratings))).count
    assert_equal 17, count
  end

  def test_merging_joins_from_a_different_association_into_left_joins
    rated = Comment.joins(:ratings)

    expected = Post.joins(:comments).merge(rated).distinct.order(:id).to_a
    posts = Post.left_joins(:comments).merge(rated).distinct.order(:id)

    assert_not_empty expected

    assert_queries_match(/LEFT OUTER JOIN .comments..*INNER JOIN .ratings./) do
      assert_equal expected, posts.to_a
    end
  end

  def test_construct_finder_sql_applies_aliases_tables_on_association_conditions
    result = Author.left_outer_joins(:thinking_posts, :welcome_posts).first
    assert_equal authors(:david), result
  end

  def test_construct_finder_sql_does_not_table_name_collide_on_duplicate_associations
    assert_nothing_raised do
      queries = capture_sql do
        Person.left_outer_joins(agents: { agents: :agents })
              .left_outer_joins(agents: { agents: { primary_contact: :agents } }).to_a
      end
      assert queries.any? { |sql| /agents_people_4/i.match?(sql) }
    end
  end

  def test_left_outer_joins_count_is_same_as_size_of_loaded_results
    assert_equal 18, Post.left_outer_joins(:comments).to_a.size
    assert_equal 18, Post.left_outer_joins(:comments).count
  end

  def test_merging_left_joins_should_be_left_joins
    assert_equal 5, Author.left_joins(:posts).merge(Post.no_comments).count
  end

  def test_left_joins_aliases_left_outer_joins
    assert_equal Post.left_outer_joins(:comments).to_sql, Post.left_joins(:comments).to_sql
  end

  def test_left_outer_joins_return_has_value_for_every_comment
    all_post_ids = Post.pluck(:id)
    assert_equal all_post_ids, all_post_ids & Post.left_outer_joins(:comments).pluck(:id)
  end

  def test_left_outer_joins_actually_does_a_left_outer_join
    queries = capture_sql { Author.left_outer_joins(:posts).to_a }
    assert queries.any? { |sql| /LEFT OUTER JOIN/i.match?(sql) }
  end

  def test_left_outer_joins_is_deduped_when_same_association_is_joined
    queries = capture_sql { Author.joins(:posts).left_outer_joins(:posts).to_a }
    assert queries.any? { |sql| /INNER JOIN/i.match?(sql) }
    assert queries.none? { |sql| /LEFT OUTER JOIN/i.match?(sql) }
  end

  def test_construct_finder_sql_ignores_empty_left_outer_joins_hash
    queries = capture_sql { Author.left_outer_joins({}).to_a }
    assert queries.none? { |sql| /LEFT OUTER JOIN/i.match?(sql) }
  end

  def test_construct_finder_sql_ignores_empty_left_outer_joins_array
    queries = capture_sql { Author.left_outer_joins([]).to_a }
    assert queries.none? { |sql| /LEFT OUTER JOIN/i.match?(sql) }
  end

  def test_left_outer_joins_forbids_to_use_string_as_argument
    assert_raise(ArgumentError) { Author.left_outer_joins('LEFT OUTER JOIN "posts" ON "posts"."user_id" = "users"."id"').to_a }
  end

  def test_left_outer_joins_with_string_join
    assert_equal 17, Author.left_outer_joins(:posts).joins("LEFT OUTER JOIN comments ON comments.post_id = posts.id").count
  end

  def test_left_outer_joins_with_arel_join
    comments = Comment.arel_table
    posts = Post.arel_table
    constraint = comments[:post_id].eq(posts[:id])
    arel_join = comments.create_join(comments, comments.create_on(constraint), Arel::Nodes::OuterJoin)

    assert_equal 17, Author.left_outer_joins(:posts).joins(arel_join).count
  end

  def test_join_conditions_added_to_join_clause
    queries = capture_sql { Author.left_outer_joins(:essays).to_a }
    assert queries.any? { |sql| /writer_type.*?=.*?(Author|\?|\$1|:a1)/i.match?(sql) }
    assert queries.none? { |sql| /WHERE/i.match?(sql) }
  end

  def test_find_with_sti_join
    scope = Post.left_outer_joins(:special_comments).where(id: posts(:sti_comments).id)

    # The join should match SpecialComment and its subclasses only
    assert_empty scope.where("comments.type" => "Comment")
    assert_not_empty scope.where("comments.type" => "SpecialComment")
    assert_not_empty scope.where("comments.type" => "SubSpecialComment")
  end

  def test_does_not_override_select
    authors = Author.select("authors.name, #{%{(authors.author_address_id || ' ' || authors.author_address_extra_id) as addr_id}}").left_outer_joins(:posts)
    assert_predicate authors, :any?
    assert_respond_to authors.first, :addr_id
  end

  test "the default scope of the target is applied when joining associations" do
    author = Author.create! name: "Jon"
    author.categorizations.create!
    author.categorizations.create! special: true

    assert_equal [author], Author.where(id: author).left_outer_joins(:special_categorizations)
  end

  def test_left_outer_joins_includes_all_nested_associations
    sql, = capture_sql { Friendship.left_outer_joins(:friend_favorite_reference_job, :follower_favorite_reference_job).to_a }

    assert_match %r(#{Regexp.escape(quote_table_name("friendships.friend_id"))}), sql
    assert_match %r(#{Regexp.escape(quote_table_name("friendships.follower_id"))}), sql
  end

  def test_left_outer_joins_does_not_reuse_join_across_different_parent_paths
    friend = Person.create!(first_name: "Friend")
    follower = Person.create!(first_name: "Follower")
    friend_job = Job.create!
    follower_job = Job.create!
    Reference.create!(person: friend, job: friend_job, favorite: true)
    Reference.create!(person: follower, job: follower_job, favorite: true)
    friendship = Friendship.create!(friend: friend, follower: follower)

    jobs = Friendship.where(id: friendship).left_joins(
      friend: :favorite_reference_job,
      follower: :favorite_reference_job
    ).pick("jobs.id", "favorite_reference_jobs_people.id")

    assert_equal [friend_job.id, follower_job.id], jobs

    loaded_friendship = Friendship.where(id: friendship).eager_load(
      friend: :favorite_reference_job,
      follower: :favorite_reference_job
    ).take

    assert_equal friend_job, loaded_friendship.friend.favorite_reference_job
    assert_equal follower_job, loaded_friendship.follower.favorite_reference_job
  end

  if ActiveRecord::Base.lease_connection.supports_lateral_joins?
    def test_joins_with_a_lateral_join
      assert_equal Post.joins(:comments).order(:id).ids, posts_joined_with_lateral("latest").joins(:comments).order(:id).ids
    end

    def test_joins_does_not_table_name_collide_with_a_lateral_join
      assert_equal Post.joins(:comments).order(:id).ids, posts_joined_with_lateral("comments").joins(:comments).order(:id).ids
    end

    def test_includes_with_a_lateral_join
      posts = posts_joined_with_lateral("latest").includes(:comments)

      assert_not_predicate posts.references(:latest), :eager_loading?
      assert_predicate posts.references(:comments), :eager_loading?
      assert_equal Post.order(:id).ids, posts.references(:comments).order(:id).map(&:id)
    end
  end

  def test_left_joins_with_an_explicit_alias
    relation = Person.left_joins(agents: { _as: :staff }).where(staff: { id: nil })

    assert_equal ["staff"], joined_table_names(relation)
    assert_match(/LEFT OUTER JOIN/, relation.to_sql)
    assert_equal Person.where.missing(:agents).order(:id).to_a, relation.order(:id).to_a
    assert_includes relation, people(:michael)
  end

  def test_left_joins_with_an_explicit_alias_next_to_plain_names
    relation = Post.left_joins(:comments, author: { _as: :writer })

    assert_equal ["comments", "writer"], joined_table_names(relation)
    assert_equal Post.left_joins(:comments, :author).count, relation.count
    assert_equal [posts(:authorless)], relation.where(writer: { id: nil }).distinct.to_a
  end

  def test_left_joins_with_explicit_aliases_on_nested_associations
    relation = Person.left_joins(primary_contact: { _as: :boss, primary_contact: { _as: :grand_boss } })

    assert_equal ["boss", "grand_boss"], joined_table_names(relation)
    assert_equal [people(:michael), people(:susan)],
      relation.where(boss: { first_name: "David" }, grand_boss: { first_name: "Susan" }).order(:id).to_a
  end

  def test_left_joins_the_same_through_association_twice_with_explicit_aliases
    relation = Post.left_joins({ tags: { _as: :t1 } }, { tags: { _as: :t2 } })

    assert_equal ["t1_join", "t1", "t2_join", "t2"], joined_table_names(relation)
    assert_equal [posts(:misc_by_bob)],
      relation.where(t1: { name: "Misc" }, t2: { name: "Blue" }).distinct.to_a
  end

  def test_left_joins_with_an_explicit_alias_does_not_share_the_tables_a_through_association_goes_through
    assert_equal ["taggings", "tags"], joined_table_names(Post.left_joins(:taggings, :tags))
    assert_equal ["taggings", "t_join", "t"], joined_table_names(Post.left_joins(:taggings, tags: { _as: :t }))
    assert_equal ["t_join", "t", "taggings"], joined_table_names(Post.left_joins({ tags: { _as: :t } }, :taggings))
  end

  def test_where_on_the_table_a_left_joined_through_association_with_an_explicit_alias_goes_through
    relation = Post.left_joins(tags: { _as: :t }).where(t_join: { id: nil })
    expected = Post.where.missing(:taggings).order(:id).to_a

    assert_equal ["t_join", "t"], joined_table_names(relation)
    assert_not_empty expected
    assert_equal expected, relation.order(:id).to_a
  end

  def test_explicit_alias_is_the_same_for_joins_and_left_joins
    aliased = { tags: { _as: :t } }

    assert_equal joined_table_names(Post.joins(aliased)), joined_table_names(Post.left_joins(aliased))
    assert_equal ["authors", "t_join", "t"], joined_table_names(Post.joins(:author).left_joins(aliased))
    assert_equal ["t_join", "t", "authors"], joined_table_names(Post.left_joins(:author).joins(aliased))
  end

  def test_left_joins_with_an_explicit_alias_that_is_a_table_of_the_query_raises
    error = assert_raises(ArgumentError) do
      Person.left_joins(:agents, primary_contact: { _as: :agents_people }).to_sql
    end
    assert_match(/'agents_people' given with `_as` is also the name of another joined table/, error.message)

    error = assert_raises(ArgumentError) do
      Person.left_joins(primary_contact: { _as: :people }).to_sql
    end
    assert_match(/'people' is already the name of a table in the query/, error.message)
  end

  private
    def posts_joined_with_lateral(name)
      comments = Comment.arel_table
      latest = comments.project(comments[:id]).where(comments[:post_id].eq(Post.arel_table[:id])).order(comments[:id].desc).take(1)
      on = Arel::Nodes::On.new(Arel::Nodes::True.new)

      Post.joins(Arel::Nodes::OuterJoin.new(latest.lateral(name), on))
    end

    def joined_table_names(relation)
      relation.arel.join_sources.map { |join| join.left.name }
    end
end
