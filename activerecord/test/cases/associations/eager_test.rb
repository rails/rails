# frozen_string_literal: true

require "cases/helper"
require "models/post"
require "models/tagging"
require "models/tag"
require "models/rating"
require "models/comment"
require "models/author"
require "models/essay"
require "models/category"
require "models/company"
require "models/person"
require "models/reader"
require "models/owner"
require "models/pet"
require "models/reference"
require "models/job"
require "models/subscriber"
require "models/subscription"
require "models/book"
require "models/citation"
require "models/developer"
require "models/computer"
require "models/project"
require "models/member"
require "models/membership"
require "models/club"
require "models/categorization"
require "models/sponsor"
require "models/mentor"
require "models/contract"
require "models/pirate"
require "models/matey"
require "models/parrot"
require "models/sharded"
require "models/cpk"

class EagerLoadingTooManyIdsTest < ActiveRecord::TestCase
  fixtures :citations

  def test_preloading_too_many_ids
    assert_equal Citation.count, Citation.preload(:reference_of).to_a.size
  end

  def test_eager_loading_too_many_ids
    assert_equal Citation.count, Citation.eager_load(:citations).offset(0).size
  end
end

class EagerAssociationTest < ActiveRecord::TestCase
  fixtures :posts, :comments, :authors, :essays, :author_addresses, :categories, :categories_posts,
            :companies, :accounts, :tags, :taggings, :ratings, :people, :readers, :categorizations,
            :owners, :pets, :author_favorites, :jobs, :references, :subscribers, :subscriptions, :books,
            :developers, :projects, :developers_projects, :members, :memberships, :clubs, :sponsors,
            :pirates, :mateys, :sharded_blogs, :sharded_blog_posts, :sharded_comments, :sharded_blog_posts_tags,
            :sharded_tags, :cpk_authors, :cpk_orders, :cpk_books, :cpk_order_agreements

  def test_eager_with_has_one_through_join_model_with_conditions_on_the_through
    member = Member.all.merge!(includes: :favorite_club).find(members(:some_other_guy).id)
    assert_nil member.favorite_club
  end

  def test_should_work_inverse_of_with_eager_load
    author = authors(:david)
    assert_same author, author.posts.first.author
    assert_same author, author.posts.eager_load(:comments).first.author
  end

  def test_loading_with_one_association
    posts = Post.all.merge!(includes: :comments).to_a
    post = posts.find { |p| p.id == 1 }
    assert_equal 2, post.comments.size
    assert_includes post.comments, comments(:greetings)

    post = Post.all.merge!(includes: :comments, where: "posts.title = 'Welcome to the weblog'").first
    assert_equal 2, post.comments.size
    assert_includes post.comments, comments(:greetings)

    posts = Post.all.merge!(includes: :last_comment).to_a
    post = posts.find { |p| p.id == 1 }
    assert_equal Post.find(1).last_comment, post.last_comment
  end

  def test_loading_with_one_association_with_non_preload
    posts = Post.all.merge!(includes: :last_comment, order: "comments.id DESC").to_a
    post = posts.find { |p| p.id == 1 }
    assert_equal Post.find(1).last_comment, post.last_comment
  end

  def test_loading_conditions_with_or
    posts = authors(:david).posts.references(:comments).merge(
      includes: :comments,
      where: "comments.body like 'Normal%' OR comments.#{ARTest::QUOTED_TYPE} = 'SpecialComment'"
    ).to_a
    assert_nil posts.detect { |p| p.author_id != authors(:david).id },
      "expected to find only david's posts"
  end

  def test_loading_polymorphic_association_with_mixed_table_conditions
    rating = Rating.first
    assert_equal [taggings(:normal_comment_rating)], rating.taggings_without_tag

    rating = Rating.preload(:taggings_without_tag).first
    assert_equal [taggings(:normal_comment_rating)], rating.taggings_without_tag

    rating = Rating.eager_load(:taggings_without_tag).first
    assert_equal [taggings(:normal_comment_rating)], rating.taggings_without_tag
  end

  def test_loading_association_with_string_joins
    rating = Rating.first
    assert_equal [taggings(:normal_comment_rating)], rating.taggings_with_no_tag

    rating = Rating.preload(:taggings_with_no_tag).first
    assert_equal [taggings(:normal_comment_rating)], rating.taggings_with_no_tag

    rating = Rating.eager_load(:taggings_with_no_tag).first
    assert_equal [taggings(:normal_comment_rating)], rating.taggings_with_no_tag
  end

  def test_eager_load_with_scope_filtering_on_its_own_outer_joins
    authors(:david).posts_missing_comments.each { |post| post.comments.create!(body: "Now with a comment") }

    expected = Author.order(:id).to_h { |author| [author.id, author.posts_with_no_comments_2.map(&:id).sort] }
    assert_includes expected.values, []
    assert_not_empty expected.values.flatten

    [
      :posts_with_no_comments,
      :posts_with_no_comments_2,
      :posts_missing_comments,
      :posts_with_no_comments_by_string_joins,
      :posts_with_no_comments_by_arel_joins,
    ].each do |association|
      loaded = Author.eager_load(association).order(:id).to_h { |author| [author.id, author.association(association).target.map(&:id).sort] }
      assert_equal expected, loaded, association
    end

    # Nested under another association, and with one of its own.
    authors = Author.eager_load(posts_missing_comments: :taggings).order(:id).to_a
    assert_equal expected.values, authors.map { |author| author.posts_missing_comments.map(&:id).sort }
    addresses = AuthorAddress.eager_load(author: :posts_missing_comments).where.not(authors: { id: nil }).order("authors.id").to_a
    assert_equal addresses.map { |address| expected[address.author.id] }, addresses.map { |address| address.author.posts_missing_comments.map(&:id).sort }
  end

  def test_eager_load_with_scope_filtering_on_several_joins_of_its_own
    klass = Class.new(Author) do
      has_many :untagged_posts, -> { left_joins(:comments, :taggings).where(comments: { id: nil }, taggings: { id: nil }) },
        class_name: "Post", foreign_key: :author_id
      has_many :categorized_untagged_posts, -> { joins(:categorizations).left_joins(:taggings).where(taggings: { id: nil }) },
        class_name: "Post", foreign_key: :author_id

      def self.name
        "Author"
      end
    end
    without_posts = klass.create!(name: "Without posts")
    only_excluded = klass.create!(name: "Only excluded posts")
    excluded = Post.create!(title: "Excluded", body: "Tagged", author_id: only_excluded.id)
    excluded.taggings.create!(tag: tags(:general))
    untagged = Post.create!(title: "Untagged", body: "No comments", author_id: authors(:mary).id)
    [excluded, untagged].each { |post| post.categorizations.create!(category: categories(:general)) }

    [:untagged_posts, :categorized_untagged_posts].each do |association|
      expected = klass.preload(association).order(:id).to_h { |author| [author.id, author.public_send(association).map(&:id).uniq.sort] }
      loaded = klass.eager_load(association).order(:id).to_h { |author| [author.id, author.public_send(association).map(&:id).sort] }

      assert_equal expected, loaded, association
      assert_not_empty expected.values.flatten, association
      assert_empty expected.fetch(without_posts.id), association
      assert_empty expected.fetch(only_excluded.id), association
    end
  end

  def test_eager_load_with_scope_filtering_on_its_own_outer_joins_nests_them_unless_they_are_materialized
    sql = Author.eager_load(:posts_missing_comments).to_sql

    if Author.lease_connection.materializes_nested_joins?
      assert_match(/EXISTS \(SELECT 1 FROM/, sql)
      assert_no_match(/JOIN \(/, sql)
    else
      assert_no_match(/EXISTS/, sql)
      assert_match(/JOIN \(/, sql)
    end

    # An inner join is not materialized.
    assert_match(/JOIN \(/, Author.joins(:posts_missing_comments).to_sql)
  end

  def test_through_a_scope_filtering_on_its_own_outer_join_of_the_source_matches_it_once
    klass = Class.new(Author) do
      has_many :posts_without_other_comments, -> { left_joins(:comments).where(comments: { type: [nil, "SpecialComment"] }) },
        class_name: "Post", foreign_key: :author_id
      has_many :comments_of_those_posts, through: :posts_without_other_comments, source: :comments
      has_many :posts_without_other_special_comments, -> { left_joins(:special_comments).where(comments: { type: [nil, "SpecialComment"] }) },
        class_name: "Post", foreign_key: :author_id
      has_many :special_comments_of_those_posts, through: :posts_without_other_special_comments, source: :special_comments

      def self.name
        "Author"
      end
    end
    author = klass.create!(name: "Two posts without comments and one with two")
    2.times { Post.create!(title: "Without comments", body: "Body", author_id: author.id) }
    commented = Post.create!(title: "With comments", body: "Body", author_id: author.id)
    comments = Array.new(2) { SpecialComment.create!(body: "Special", post: commented) }

    [:comments_of_those_posts, :special_comments_of_those_posts].each do |association|
      preloaded = klass.preload(association).find(author.id).public_send(association)
      assert_equal comments, preloaded.uniq.sort_by(&:id), association
      assert_equal comments, klass.eager_load(association).find(author.id).public_send(association).sort_by(&:id), association
      assert_equal [author.id] * 2, klass.where(id: author.id).joins(association).pluck(:id), association

      # A row for each comment and for each post without one.
      left_joined = klass.where(id: author.id).left_joins(association)
      assert_equal [author.id] * 4, left_joined.pluck(:id), association

      sql = left_joined.to_sql.gsub(/EXISTS (\((?:[^()]|\g<1>)*\))/, "")
      conditions = sql.scan(/[\w"`.]+ = [\w"`.']+/)
      assert_not_empty conditions, association
      assert_equal conditions.uniq, conditions, association
    end
  end

  def test_loading_with_scope_comparing_own_column_with_joined_table
    expected = [categorizations(:david_welcome_general)]

    assert_equal expected, authors(:david).own_post_categorizations
    assert_equal expected, Author.preload(:own_post_categorizations).find(authors(:david).id).own_post_categorizations
    assert_equal expected, Author.eager_load(:own_post_categorizations).find(authors(:david).id).own_post_categorizations
  end

  def test_loading_with_scope_including_joins
    member = Member.first
    assert_equal members(:groucho), member
    assert_equal clubs(:boring_club), member.general_club

    member = Member.preload(:general_club).first
    assert_equal members(:groucho), member
    assert_equal clubs(:boring_club), member.general_club

    member = Member.eager_load(:general_club).first
    assert_equal members(:groucho), member
    assert_equal clubs(:boring_club), member.general_club
  end

  def test_loading_association_with_same_table_joins
    super_memberships = [memberships(:super_membership_of_boring_club)]

    member = Member.joins(:favorite_memberships).first
    assert_equal members(:groucho), member
    assert_equal super_memberships, member.super_memberships

    member = Member.joins(:favorite_memberships).preload(:super_memberships).first
    assert_equal members(:groucho), member
    assert_equal super_memberships, member.super_memberships

    member = Member.joins(:favorite_memberships).eager_load(:super_memberships).first
    assert_equal members(:groucho), member
    assert_equal super_memberships, member.super_memberships
  end

  def test_loading_association_with_intersection_joins
    member = Member.joins(:current_membership).first
    assert_equal members(:groucho), member
    assert_equal clubs(:boring_club), member.club
    assert_equal memberships(:membership_of_boring_club), member.current_membership

    member = Member.joins(:current_membership).preload(:club, :current_membership).first
    assert_equal members(:groucho), member
    assert_equal clubs(:boring_club), member.club
    assert_equal memberships(:membership_of_boring_club), member.current_membership

    member = Member.joins(:current_membership).eager_load(:club, :current_membership).first
    assert_equal members(:groucho), member
    assert_equal clubs(:boring_club), member.club
    assert_equal memberships(:membership_of_boring_club), member.current_membership
  end

  def test_loading_associations_dont_leak_instance_state
    assertions = ->(firm) {
      assert_equal companies(:first_firm), firm

      assert_predicate firm.association(:readonly_account), :loaded?
      assert_predicate firm.association(:accounts), :loaded?

      assert_equal accounts(:signals37), firm.readonly_account
      assert_equal [accounts(:signals37)], firm.accounts

      assert_true firm.readonly_account.readonly?
      assert firm.accounts.none?(&:readonly?)
    }

    assertions.call(Firm.preload(:readonly_account, :accounts).first)
    assertions.call(Firm.eager_load(:readonly_account, :accounts).first)
  end

  class ScopeJoinsPost < ActiveRecord::Base
    self.table_name = "posts"
    self.inheritance_column = nil

    has_many :categorizations, foreign_key: :post_id
    has_many :categories, through: :categorizations
    has_many :comments, foreign_key: :post_id
    has_many :named_categorizations, -> { joins(:category).where("categories.name": ["General", "Technology"]) },
      class_name: "Categorization", foreign_key: :post_id
    has_many :general_authors, -> { where(categorizations: { category_id: 1 }) }, through: :categorizations, source: :author
    has_many :qualified_categorizations, -> { where(categorizations: { special: true }) },
      class_name: "Categorization", foreign_key: :post_id
    has_many :authored_categorizations, -> { where(author_id: Author.select(:id)) },
      class_name: "Categorization", foreign_key: :post_id
    has_many :general_categorizations, -> { where(category: { name: "General" }) },
      class_name: "Categorization", foreign_key: :post_id
  end

  class ScopeJoinsAuthor < ActiveRecord::Base
    self.table_name = "authors"

    with_options class_name: "EagerAssociationTest::ScopeJoinsPost", foreign_key: :author_id do
      has_many :general_posts, -> { joins(:categories).where("categories.name": "General") }
      has_many :categorized_posts, -> { joins(:categories).where("categorizations.category_id": 1) }
      has_many :joined_posts, -> { joins(:categorizations).where("categorizations.category_id": 1) }
      has_many :included_posts, -> { includes(:categorizations).where("categorizations.category_id": 1) }
      has_many :left_joined_posts, -> { left_joins(:categorizations).where("categorizations.category_id": 1) }
      has_many :included_authored_posts, -> { includes(:authored_categorizations).where("categorizations.category_id": 1) }
      has_many :left_joined_authored_posts, -> {
        left_joins(:authored_categorizations).where(authored_categorizations: { category_id: [nil, 1] })
      }
      has_many :sql_joined_posts, -> { joins(:categorizations).where("categorizations.category_id = 1") }
      has_many :nested_joined_posts, -> { joins(categorizations: :category).where("categories.name": "General") }
      has_many :string_nested_joined_posts, -> { joins(categorizations: "category").where("categories.name": "General") }
      has_many :joined_named_posts, -> { joins(:categorizations, :categories).where("categorizations.category_id": 1) }
      has_many :general_posts_of_owner, ->(author) { joins(:categories).where("categorizations.category_id": 1, author_id: author.id) }
      has_many :named_posts, -> { joins(:named_categorizations).where(named_categorizations: { category_id: 1 }) }
      has_many :included_named_posts, -> { includes(:named_categorizations).where(named_categorizations: { category_id: 1 }) }
      has_many :twice_joined_posts, -> {
        joins(:named_categorizations, :categorizations).
          where(named_categorizations: { category_id: 1 }, categorizations: { category_id: 2 })
      }
      has_many :arel_joined_posts, -> {
        aliased = Categorization.arel_table.alias("aliased")
        on = table.create_on(aliased[:post_id].eq(table[:id]))
        joins(table.create_join(aliased, on)).joins(:categorizations).
          where(aliased[:category_id].eq(1)).where("categorizations.category_id": 2)
      }
    end

    has_many :categorizations, foreign_key: :author_id
    has_many :written_posts, class_name: "EagerAssociationTest::ScopeJoinsPost", through: :categorizations, source: :post
    has_many :general_written_posts, -> { where(categorizations: { category_id: 1 }) },
      class_name: "EagerAssociationTest::ScopeJoinsPost", through: :categorizations, source: :post
    has_many :general_coauthors, through: :written_posts, source: :general_authors

    has_many :general_post_named_categorizations, through: :general_posts, source: :named_categorizations
    has_many :categorized_post_categorizations, through: :categorized_posts, source: :categorizations
    has_many :technology_categorizations, -> { joins(:category).where(category: { name: "Technology" }) },
      class_name: "Categorization", foreign_key: :author_id
    has_many :referenced_categorizations, -> { joins(:category).references(:category).where("categories.name = 'General'") },
      class_name: "Categorization", foreign_key: :author_id
    has_many :sql_named_categorizations, -> {
      joins(:category).joins("INNER JOIN categories category ON category.id = 1").where(category: { name: "General" })
    }, class_name: "Categorization", foreign_key: :author_id

    has_many :named_post_comments, through: :named_posts, source: :comments
    has_many :named_post_categorizations, through: :named_posts, source: :named_categorizations
    has_many :included_named_post_comments, through: :included_named_posts, source: :comments
    has_many :technology_categorization_posts, through: :technology_categorizations, source: :post
    has_many :technology_categorization_categories, through: :technology_categorizations, source: :category
    has_many :referenced_categorization_posts, through: :referenced_categorizations, source: :post
    has_many :sql_named_categorization_posts, through: :sql_named_categorizations, source: :post
    has_many :joined_general_categorizations, -> { joins(:category) }, through: :general_posts, source: :general_categorizations
    has_many :included_post_named_categorizations, through: :included_posts, source: :named_categorizations
    has_many :arel_joined_post_categorizations, through: :arel_joined_posts, source: :named_categorizations
    has_many :twice_joined_post_comments, through: :twice_joined_posts, source: :comments
    has_many :arel_joined_post_comments, through: :arel_joined_posts, source: :comments
    has_many :joined_post_categorizations, through: :joined_posts, source: :categorizations
    has_many :included_post_categorizations, through: :included_posts, source: :categorizations
    has_many :left_joined_post_categorizations, through: :left_joined_posts, source: :categorizations
    has_many :sql_joined_post_categorizations, through: :sql_joined_posts, source: :categorizations
    has_many :nested_joined_post_categorizations, through: :nested_joined_posts, source: :categorizations
    has_many :string_nested_joined_post_categorizations, through: :string_nested_joined_posts, source: :categorizations
    has_many :joined_named_post_categorizations, through: :joined_named_posts, source: :categorizations

    has_many :left_joined_authored_categorizations, through: :left_joined_authored_posts, source: :authored_categorizations
    with_options source: :categorizations do
      has_many :categorized_post_technology_categorizations, -> { where(category_id: 2) }, through: :categorized_posts
      has_many :included_post_technology_categorizations, -> { where(category_id: 2) }, through: :included_authored_posts
      has_many :owner_post_technology_categorizations, -> { where(category_id: 2) }, through: :general_posts_of_owner
      has_many :categorized_post_ordered_categorizations, -> { where(category_id: [1, 2]).order(category_id: :desc, id: :asc) },
        through: :categorized_posts
    end
  end

  def test_loading_through_a_scope_with_conditions_by_the_name_of_an_association
    {
      named_post_comments: [:named_posts, :comments],
      named_post_categorizations: [:named_posts, :named_categorizations],
      included_named_post_comments: [:included_named_posts, :comments],
      technology_categorization_posts: [:technology_categorizations, :post],
      technology_categorization_categories: [:technology_categorizations, :category],
    }.each do |association, (through, source)|
      expected = ScopeJoinsAuthor.order(:id).map { |a| a.public_send(through).uniq.flat_map(&source).map(&:id).uniq.sort }
      assert_not_empty expected.flatten, association

      [ScopeJoinsAuthor.order(:id), ScopeJoinsAuthor.order(:id).preload(association)].each do |authors|
        assert_equal expected, authors.map { |a| a.public_send(association).map(&:id).uniq.sort }, association
      end
    end
  end

  def test_joining_a_scope_with_conditions_by_a_name_that_its_sql_join_has
    mary = ScopeJoinsAuthor.where(id: authors(:mary).id)
    expected = categorizations(:mary_thinking_sti, :mary_thinking_general)

    assert_equal expected, mary.first.sql_named_categorizations.sort_by(&:id)
    assert_equal expected, mary.eager_load(:sql_named_categorizations).first.sql_named_categorizations.sort_by(&:id)
    assert_equal 2, mary.joins(:sql_named_categorizations).count
    assert_equal 2, mary.left_joins(:sql_named_categorizations).count
  end

  def test_loading_through_a_scope_with_conditions_by_a_name_that_its_sql_join_has
    mary = ScopeJoinsAuthor.find(authors(:mary).id)
    thinking = posts(:thinking).id

    assert_equal [thinking, thinking], mary.sql_named_categorization_posts.ids
    assert_equal [thinking], mary.sql_named_categorization_posts.where("categories.name = 'General'").ids
  end

  def test_including_through_a_scope_with_references_does_not_eager_load
    author = ScopeJoinsAuthor.find(authors(:david).id)
    Categorization.create!(post: posts(:welcome), category: categories(:general), author: authors(:david))
    referenced = author.referenced_categorization_posts.includes(:comments)

    assert_not_predicate referenced, :eager_loading?
    assert_equal [posts(:welcome).id] * 2, referenced.map(&:id)
  end

  def test_loading_through_a_source_with_conditions_by_the_name_of_an_association_that_the_scope_joins
    author = ScopeJoinsAuthor.find(authors(:david).id)
    expected = categorizations(:david_welcome_general, :mary_thinking_general)

    assert_equal expected, author.joined_general_categorizations.sort_by(&:id)
  end

  def test_loading_through_a_scope_with_conditions_on_a_table_joined_again
    Categorization.create!(post: posts(:welcome), category_id: 2, author: authors(:david))

    {
      general_post_named_categorizations: [:general_posts, :named_categorizations],
      categorized_post_categorizations: [:categorized_posts, :categorizations],
      included_post_named_categorizations: [:included_posts, :named_categorizations],
      arel_joined_post_categorizations: [:arel_joined_posts, :named_categorizations],
    }.each do |association, (through, source)|
      expected = ScopeJoinsAuthor.order(:id).map { |a| a.public_send(through).uniq.flat_map(&source).map(&:id).sort }
      actual = ScopeJoinsAuthor.order(:id).map { |a| a.public_send(association).map(&:id).uniq.sort }
      assert_not_empty expected.flatten, association
      assert_equal expected, actual, association

      # Another join of the table leaves the conditions where they are.
      joined = ScopeJoinsAuthor.order(:id).map { |a| a.public_send(association).joins(:category, :post).distinct.ids.sort }
      assert_equal expected, joined, association
    end
  end

  def test_preloading_a_filtered_association_through_a_scope_that_joins_the_source_table
    Categorization.create!(post: posts(:welcome), category_id: 2, author: authors(:david))

    %i[
      left_joined_authored_categorizations
      categorized_post_technology_categorizations
      included_post_technology_categorizations
      owner_post_technology_categorizations
    ].each do |association|
      read = ->(authors) { authors.order(:id).map { |a| a.public_send(association).map(&:id).uniq.sort } }
      expected = read.(ScopeJoinsAuthor.all)

      assert_not_empty expected.flatten, association
      assert_equal expected, read.(ScopeJoinsAuthor.preload(association)), association
    end
  end

  def test_preloading_an_association_with_sql_conditions_through_a_scope_that_joins_the_source_table
    Categorization.create!(post: posts(:welcome), category_id: 2, author: authors(:david))

    categories = Category.where("categories.id = categorizations.category_id AND categories.name = 'Technology'")
    scopes = {
      unqualified: -> { where("category_id = 2") },
      qualified: -> { where("categorizations.category_id = 2") },
      negated: -> { where.not("categorizations.category_id = 1") },
      joined: -> { joins(:category).where("categorizations.category_id = 2") },
      subquery: -> { where(categories.arel.exists) },
    }
    post_class = Class.new(ScopeJoinsPost) do
      def self.name = "Post"

      scopes.each { |name, scope| has_many name, scope, class_name: "Categorization", foreign_key: :post_id }
    end
    author_class = Class.new(ScopeJoinsAuthor) do
      def self.name = "Author"

      has_many :categorized_posts, -> { joins(:categorizations).distinct }, anonymous_class: post_class, foreign_key: :author_id
      scopes.each_key do |name|
        has_many name, through: :categorized_posts
        has_many :"#{name}_of_welcome", -> { where("posts.title = 'Welcome to the weblog'") }, through: :categorized_posts, source: name
      end
    end

    scopes.keys.flat_map { |name| [name, :"#{name}_of_welcome"] }.each do |association|
      read = ->(authors) { authors.order(:id).map { |a| a.public_send(association).map(&:id).uniq.sort } }
      expected = read.(author_class.all)

      assert_not_empty expected.flatten, association
      assert_equal expected, read.(author_class.preload(association)), association
    end
  end

  def test_preloading_through_scopes_that_both_have_joins
    Categorization.create!(post: posts(:welcome), category_id: 2, author: authors(:david))
    Categorization.create!(post: posts(:thinking), category_id: 2, author: authors(:mary))

    sources = {
      unscoped: -> { },
      unqualified: -> { where("category_id = 2") },
      qualified: -> { where("categorizations.category_id = 2") },
    }
    links = {
      joined: -> { joins(:categorizations).distinct },
      included: -> { includes(:categorizations).where(categorizations: { category_id: 1 }) },
    }
    title = posts(:welcome).title
    own_scopes = {
      hash: -> { joins(:post).where(posts: { title: title }) },
      bind: -> { joins(:post).where("posts.title = ?", title) },
      other_table: -> { joins(:category).where(posts: { title: title }, categories: { name: "Technology" }) },
      ordered: -> { joins(:post).where("posts.title = ?", title).order("posts.title, categorizations.id") },
      limited: -> { joins(:post).where("posts.title = ?", title).limit(50) },
    }
    post_class = Class.new(ScopeJoinsPost) do
      def self.name = "Post"

      sources.each { |name, scope| has_many name, scope, class_name: "Categorization", foreign_key: :post_id }
    end
    names = links.keys.product(sources.keys, own_scopes.keys).index_by { |key| key.join("_").to_sym }
    author_class = Class.new(ScopeJoinsAuthor) do
      def self.name = "Author"

      links.each { |name, scope| has_many name, scope, anonymous_class: post_class, foreign_key: :author_id }
      names.each { |name, (link, source, own)| has_many name, own_scopes[own], through: link, source: source }
    end

    names.each do |name, (link, source, own)|
      expected = author_class.order(:id).map do |author|
        posts = author.public_send(link).select { |post| post.title == title }
        records = posts.flat_map { |post| post_class.find(post.id).public_send(source).to_a }
        records.select! { |record| record.category_id == 2 } if own == :other_table
        records.map(&:id).sort
      end
      authors = author_class.order(:id).preload(name)

      assert_not_empty expected.flatten, name
      assert_equal expected, authors.map { |author| author.public_send(name).map(&:id).uniq.sort }, name
    end
  end

  def test_loading_an_association_with_unqualified_sql_through_a_scope_that_joins_the_source_table
    categorization = Categorization.create!(post: posts(:welcome), category_id: 2, author: authors(:david))

    sources = {
      condition: -> { where("category_id = 2") },
      bind: -> { where("category_id = ?", 2) },
      ordered: -> { where(category_id: 2).order("category_id") },
    }
    post_class = Class.new(ScopeJoinsPost) do
      def self.name = "Post"

      sources.each { |name, scope| has_many name, scope, class_name: "Categorization", foreign_key: :post_id }
    end
    author_class = Class.new(ScopeJoinsAuthor) do
      def self.name = "Author"

      has_many :joined_posts, -> { joins(:categorizations).where(categorizations: { category_id: 1 }) },
        anonymous_class: post_class, foreign_key: :author_id
      sources.each_key { |name| has_many name, through: :joined_posts }
    end
    david = author_class.where(id: authors(:david).id)

    sources.each_key do |name|
      assert_equal [categorization.id], david.sole.public_send(name).map(&:id), name
      assert_equal [categorization.id], david.joins(name).pluck("categorizations.id"), name
      [david.preload(name), david.eager_load(name)].each do |authors|
        assert_equal [categorization.id], authors.sole.public_send(name).map(&:id), name
      end
    end
  end

  def test_preloading_an_ordered_association_through_a_scope_that_joins_the_source_table
    Categorization.create!(post: posts(:welcome), category_id: 2, author: authors(:david))
    read = ->(relation) { relation.find(authors(:david).id).categorized_post_ordered_categorizations.map(&:id) }
    expected = read.(ScopeJoinsAuthor)

    assert_equal [2, 1, 1], Categorization.find(expected).map(&:category_id)
    assert_equal expected, read.(ScopeJoinsAuthor.preload(:categorized_post_ordered_categorizations))
  end

  def test_joining_through_a_scope_with_conditions_on_a_table_joined_again
    {
      general_post_named_categorizations: [:general_posts, :named_categorizations],
      categorized_post_categorizations: [:categorized_posts, :categorizations],
    }.each do |association, (through, source)|
      expected = ScopeJoinsAuthor.all.index_with { |a| a.public_send(through).uniq.flat_map(&source).map(&:id).sort }
      expected.reject! { |_, ids| ids.empty? }
      assert_not_empty expected, association

      joined = ScopeJoinsAuthor.joins(association)
      assert_equal expected.keys.map(&:id).sort, joined.distinct.ids.sort, association
      assert_equal expected.values.flatten.uniq.sort, joined.distinct.pluck("categorizations.id").sort, association

      loaded = ScopeJoinsAuthor.eager_load(association).index_with { |a| a.public_send(association).map(&:id).sort }
      assert_equal expected, loaded.reject { |_, ids| ids.empty? }, association
    end
  end

  def test_eager_loading_with_conditions_on_a_through_table_joined_again
    Categorization.create!(post: posts(:thinking), category_id: 2, author: authors(:david))
    authors = ScopeJoinsAuthor.where(id: authors(:david).id)

    [authors.eager_load(:general_written_posts), authors.joins(:categorizations).eager_load(:general_written_posts)].each do |relation|
      assert_equal [posts(:welcome).id], relation.flat_map(&:general_written_posts).map(&:id)
    end
  end

  def test_eager_loading_with_conditions_on_the_last_of_the_through_tables_with_the_same_name
    Categorization.create!(post: posts(:thinking), category_id: 2, author: authors(:david))
    authors = ScopeJoinsAuthor.where(id: authors(:david).id).eager_load(:general_coauthors)

    assert_equal [authors(:david).id, authors(:mary).id], authors.flat_map(&:general_coauthors).map(&:id).sort
  end

  def test_joining_through_a_scope_that_joins_a_table_twice
    Categorization.create!(post: posts(:welcome), category_id: 2, author: authors(:david))
    expected = posts(:welcome).comments.ids.sort
    assert_not_empty expected

    # Takes the name of the table, so that the joins of the scope take aliases.
    authors = ScopeJoinsAuthor.joins("INNER JOIN categorizations ON categorizations.author_id = authors.id")

    %i[twice_joined_post_comments arel_joined_post_comments].each do |association|
      [ScopeJoinsAuthor, authors].each do |relation|
        assert_equal expected, relation.joins(association).distinct.pluck("comments.id").sort, association
      end
    end
  end

  def test_reading_through_a_scope_that_joins_the_source_applies_its_conditions_to_the_source
    %i[joined_post_categorizations included_post_categorizations left_joined_post_categorizations].each do |association|
      read = ->(authors) { authors.order(:id).map { |a| a.public_send(association).map(&:id).uniq.sort } }
      expected = ScopeJoinsAuthor.order(:id).map do |a|
        Categorization.where(post_id: ScopeJoinsPost.where(author_id: a.id), category_id: 1).ids.sort
      end
      owners = ScopeJoinsAuthor.order(:id).ids.zip(expected).reject { |_, ids| ids.empty? }.map(&:first)
      assert_not_equal ScopeJoinsAuthor.count, owners.size

      assert_equal expected, read.(ScopeJoinsAuthor.all), association
      assert_equal expected.reject(&:empty?), read.(ScopeJoinsAuthor.eager_load(association)).reject(&:empty?), association
      assert_equal owners, ScopeJoinsAuthor.joins(association).distinct.ids.sort, association
      assert_equal expected.flatten, ScopeJoinsAuthor.joins(association).distinct.pluck("categorizations.id").sort, association
    end
  end

  def test_reading_through_a_scope_that_joins_the_source_returns_each_record_once
    author = ScopeJoinsAuthor.find(authors(:david).id)
    Categorization.create!(post: posts(:welcome), category_id: 2, author: authors(:david))
    expected = Categorization.where(post_id: ScopeJoinsPost.where(author_id: author.id), category_id: 1).order(:id).to_a
    assert_equal 2, expected.size

    %i[joined_post_categorizations left_joined_post_categorizations sql_joined_post_categorizations].each do |association|
      reader = author.public_send(association)
      assert_equal expected, reader.sort_by(&:id), association
      assert_equal 2, reader.count, association
      assert_equal expected, reader.find(expected.map(&:id)), association
      assert_equal expected.map(&:id), ScopeJoinsAuthor.where(id: author.id).joins(association).pluck("categorizations.id").sort, association
    end
  end

  def test_reading_through_a_scope_with_a_join_nested_under_the_source_reads_every_record
    author = ScopeJoinsAuthor.find(authors(:david).id)
    technology = Categorization.create!(post: posts(:welcome), category_id: 2, author: authors(:david))

    assert_includes author.nested_joined_post_categorizations, technology
    assert_includes author.string_nested_joined_post_categorizations, technology
  end

  def test_reading_through_a_scope_with_a_left_join_nested_under_the_source
    author = Class.new(ScopeJoinsAuthor) do
      def self.name = "Author"

      has_many :general_nested_categorizations, -> {
        left_joins(category: "categorizations").where("categories.name": "General")
      }, class_name: "Categorization", foreign_key: :author_id
      has_many :general_categories, through: :general_nested_categorizations, source: :category
    end.find(authors(:david).id)

    assert_equal [categories(:general)], author.general_categories.distinct
  end

  def test_reading_through_a_scope_that_joins_a_singular_source_twice_applies_its_conditions_to_the_source
    author = Class.new(ScopeJoinsAuthor) do
      def self.name = "Author"

      has_many :general_named_categorizations, -> {
        joins(:category, :named_category).where("categories.name": "General")
      }, class_name: "Categorization", foreign_key: :author_id
      has_many :general_categories, through: :general_named_categorizations, source: :category
    end.find(authors(:david).id)
    categorizations(:david_welcome_general).update!(named_category_name: "Technology")

    assert_equal [categories(:general)], author.general_categories
  end

  def test_reading_through_a_scope_that_joins_the_source_twice_applies_its_conditions_to_the_source
    author = ScopeJoinsAuthor.find(authors(:david).id)
    Categorization.create!(post: posts(:welcome), category_id: 2, author: authors(:david))
    expected = Categorization.where(post_id: ScopeJoinsPost.where(author_id: author.id), category_id: 1).ids.sort

    assert_equal expected, author.joined_named_post_categorizations.distinct.ids.sort
    assert_equal expected, ScopeJoinsAuthor.where(id: author.id).joins(:joined_named_post_categorizations).distinct.pluck("categorizations.id").sort
  end

  class ScopeJoinsComment < ActiveRecord::Base
    self.table_name = "comments"
    self.inheritance_column = nil

    belongs_to :post, class_name: "EagerAssociationTest::ScopeJoinsPost"

    with_options class_name: "EagerAssociationTest::ScopeJoinsComment" do
      belongs_to :parent
      has_many :children, foreign_key: :parent_id

      with_options foreign_key: :parent_id do
        has_many :children_with_labeled, -> { joins(:children).where("children_comments.label = 1") }
        has_many :children_of_labeled, -> { joins(:parent).where("parents_comments.label": 1) }
        has_many :children_by_parent, -> { joins(:parent).order("parents_comments.id") }
        has_many :children_of_welcome, -> { joins(:post).where("posts.title": "Welcome to the weblog") }
      end
    end

    has_many :grandchildren_with_labeled, through: :children_with_labeled, source: :children
    has_many :parents_of_labeled, through: :children_of_labeled, source: :parent
    has_many :parents_by_parent, through: :children_by_parent, source: :parent
    has_many :grandchildren_of_welcome, through: :children_of_welcome, source: :children
  end

  def test_reading_through_a_scope_that_reads_its_join_of_the_source_by_an_alias
    post_class = Class.new(ScopeJoinsPost) do
      def self.name = "Post"

      has_many :other_categorizations, class_name: "Categorization", foreign_key: :post_id
    end
    author_class = Class.new(ScopeJoinsAuthor) do
      def self.name = "Author"

      with_options anonymous_class: post_class, foreign_key: :author_id do
        has_many :sql_posts, -> { joins(:categorizations, :other_categorizations).where("other_categorizations_posts.category_id = 1") }
        has_many :hash_posts, -> { joins(:categorizations, :other_categorizations).where("other_categorizations_posts.category_id": 1) }
      end
      has_many :sql_categorizations, through: :sql_posts, source: :other_categorizations
      has_many :hash_categorizations, through: :hash_posts, source: :other_categorizations
    end
    author = author_class.find(authors(:david).id)

    %i[sql_categorizations hash_categorizations].each do |association|
      expected = author_class.preload(association).find(author.id).public_send(association).map(&:id).sort
      assert_not_empty expected
      assert_equal expected, author.public_send(association).ids.sort, association
    end
  end

  def test_reading_through_a_scope_that_joins_its_own_table_or_another_joins_them_to_the_records_in_between
    welcome, thinking = posts(:welcome), posts(:thinking)
    root = ScopeJoinsComment.create!(post_id: welcome.id, body: "root", label: 1)
    child, other_child = [welcome, thinking].map { |post| ScopeJoinsComment.create!(post_id: post.id, body: "child", parent: root) }
    grandchild = ScopeJoinsComment.create!(post_id: thinking.id, body: "grandchild", label: 1, parent: child)
    ScopeJoinsComment.create!(post_id: welcome.id, body: "grandchild", label: 0, parent: other_child)

    {
      grandchildren_with_labeled: [grandchild],
      parents_of_labeled: [root, root],
      parents_by_parent: [root, root],
      grandchildren_of_welcome: [grandchild],
    }.each do |association, expected|
      assert_equal expected, root.public_send(association).to_a, association
      assert_equal expected, ScopeJoinsComment.preload(association).find(root.id).public_send(association).to_a, association
    end
  end

  def test_joining_through_a_scope_that_reads_its_join_of_the_source_by_an_alias
    post_class = Class.new(ScopeJoinsPost) do
      def self.name = "Post"

      with_options class_name: "EagerAssociationTest::ScopeJoinsComment", foreign_key: :post_id do
        has_many :sql_comments, -> { joins(:children).where("children_comments.label = 1") }
        has_many :hash_comments, -> { joins(:children).where("children_comments.label": 1) }
      end
      has_many :sql_children, through: :sql_comments, source: :children
      has_many :hash_children, through: :hash_comments, source: :children
    end
    post = post_class.create!(title: "Post", body: "Body")
    parent, other_parent = Array.new(2) { ScopeJoinsComment.create!(post_id: post.id, body: "parent") }
    children = [1, 0].map { |label| ScopeJoinsComment.create!(post_id: 0, body: "child", label: label, parent: parent) }
    ScopeJoinsComment.create!(post_id: 0, body: "child", label: 0, parent: other_parent)

    %i[sql_children hash_children].each do |association|
      assert_equal children, post.public_send(association).sort_by(&:id), association
      assert_equal children, post_class.preload(association).find(post.id).public_send(association).sort_by(&:id), association
      assert_equal children, post_class.eager_load(association).find(post.id).public_send(association).sort_by(&:id), association
      assert_equal [post.id] * 2, post_class.joins(association).ids, association
    end
  end

  def test_joining_through_a_scope_with_conditions_on_a_join_nested_under_a_collection
    author = ScopeJoinsAuthor.create!(name: "Author")
    post = ScopeJoinsPost.create!(title: "Post", body: "Body", author_id: author.id)
    general, technology = %i[general technology].map { |name| Categorization.create!(post_id: post.id, category: categories(name)) }
    other_post = ScopeJoinsPost.create!(title: "Post", body: "Body", author_id: author.id)
    Categorization.create!(post_id: other_post.id, category: categories(:technology))

    author_class = Class.new(ScopeJoinsAuthor) do
      def self.name = "Author"

      with_options class_name: "EagerAssociationTest::ScopeJoinsPost", foreign_key: :author_id do
        has_many :sql_posts, -> { joins(categorizations: :category).where("categories.name = 'General'") }
        has_many :left_joined_nested_posts, -> { left_joins(categorizations: :category).where("categories.name": "General") }
        has_many :source_filtered_posts, -> { joins(categorizations: :category).where("categorizations.category_id": 1) }
      end
      has_many :sql_post_categorizations, through: :sql_posts, source: :categorizations
      has_many :left_joined_nested_post_categorizations, through: :left_joined_nested_posts, source: :categorizations
      has_many :source_filtered_post_categorizations, through: :source_filtered_posts, source: :categorizations
    end

    {
      nested_joined_post_categorizations: [general, technology],
      string_nested_joined_post_categorizations: [general, technology],
      sql_post_categorizations: [general, technology],
      left_joined_nested_post_categorizations: [general, technology],
      source_filtered_post_categorizations: [general],
    }.each do |association, expected|
      loaded = author_class.eager_load(association).find(author.id)
      assert_equal expected, loaded.public_send(association).sort_by(&:id), association
      assert_equal expected.map(&:id), author_class.where(id: author.id).joins(association).pluck("categorizations.id").sort, association
      assert_equal expected, author_class.find(author.id).public_send(association).uniq.sort_by(&:id), association
    end
  end

  def test_joining_through_a_scope_that_joins_the_table_of_the_source_by_another_association_too
    author_class = Class.new(ScopeJoinsAuthor) do
      def self.name = "Author"

      with_options class_name: "EagerAssociationTest::ScopeJoinsPost", foreign_key: :author_id do
        has_many :source_last_posts, -> { joins(:named_categorizations, :categorizations).where("categorizations.category_id": 4) }
        has_many :source_first_posts, -> { joins(:categorizations, :named_categorizations).where("categorizations.category_id": 4) }
        has_many :qualified_posts, -> { joins(:qualified_categorizations, :categorizations).where("categorizations.category_id": 4) }
      end

      with_options source: :categorizations do
        has_many :source_last_categorizations, through: :source_last_posts
        has_many :source_first_categorizations, through: :source_first_posts
        has_many :qualified_post_categorizations, through: :qualified_posts
      end
    end

    author = author_class.find(authors(:david).id)
    named = Post.create!(author_id: author.id, title: "Post", body: "Post")
    unnamed = Post.create!(author_id: author.id, title: "Post", body: "Post")
    Categorization.create!(post: named, category_id: 1)
    categorization = Categorization.create!(post: named, category_id: 4, special: true)
    Categorization.create!(post: unnamed, category_id: 4)

    assert_equal [categorization], author.source_last_categorizations.distinct
    assert_equal [categorization], author.source_first_categorizations.distinct
    assert_equal [categorization], author.qualified_post_categorizations.distinct

    assert_equal [categorization], author_class.eager_load(:source_last_categorizations).find(author.id).source_last_categorizations
    assert_equal [categorization], author_class.eager_load(:source_first_categorizations).find(author.id).source_first_categorizations
    assert_equal [categorization], author_class.eager_load(:qualified_post_categorizations).find(author.id).qualified_post_categorizations

    david = author_class.where(id: author.id).distinct
    assert_equal [categorization.id], david.joins(:source_last_categorizations).pluck("categorizations.id")
    assert_equal [categorization.id], david.joins(:source_first_categorizations).pluck("categorizations.id")
    assert_equal [categorization.id], david.joins(:qualified_post_categorizations).pluck("categorizations.id")

    assert_equal [categorization.id], david.left_joins(:source_last_categorizations).pluck("categorizations.id")
    assert_equal [categorization.id], david.left_joins(:source_first_categorizations).pluck("categorizations.id")
    assert_equal [categorization.id], david.left_joins(:qualified_post_categorizations).pluck("categorizations.id")
  end

  def test_joining_through_a_scope_with_an_outer_join_of_the_source_keeps_the_records_in_between
    author = Class.new(ScopeJoinsAuthor) do
      def self.name = "Author"

      has_many :uncategorized_posts, -> { joins(:comments).where.missing(:categorizations) },
        class_name: "EagerAssociationTest::ScopeJoinsPost", foreign_key: :author_id
      has_many :missing_categorizations, through: :uncategorized_posts, source: :categorizations
    end.create!(name: "Author")
    post = Post.create!(author_id: author.id, title: "Post", body: "Post")
    Comment.create!(post: post, body: "Comment")

    loaded = author.class.eager_load(:missing_categorizations, :uncategorized_posts).find(author.id)
    assert_equal [post.id], loaded.uncategorized_posts.map(&:id)
    assert_empty loaded.missing_categorizations
  end

  def test_eager_loading_with_scope_including_joins_keeps_owners_without_records
    author = Author.create!(name: "Without categorizations")

    %i[
      general_categorizations general_posts general_categories general_typed_categories
      hash_categorizations posted_categories own_post_categories
    ].each do |association|
      expected = Author.preload(association).order(:id).index_with { |a| a.public_send(association).uniq.sort_by(&:id) }
      actual = Author.eager_load(association).order(:id).index_with { |a| a.public_send(association).uniq.sort_by(&:id) }

      assert_equal expected, actual, association
      assert_empty actual.fetch(author), association
      assert_equal Author.count, Author.left_joins(association).distinct.count, association
      assert_not_includes Author.joins(association), author, association
    end
  end

  def test_eager_loading_with_scope_including_joins_nests_them_unless_they_are_materialized
    [ScopeJoinsAuthor.eager_load(:general_posts), Author.eager_load(:general_categorizations)].each do |relation|
      sql = relation.to_sql
      if Author.lease_connection.materializes_nested_joins?
        assert_match(/EXISTS \(SELECT 1 FROM/, sql)
        assert_no_match(/JOIN \(/, sql)
      else
        # MySQL can return wrong rows for an `EXISTS` in the `ON` of an outer join.
        assert_no_match(/EXISTS/, sql)
        assert_match(/JOIN \(/, sql)
      end
    end
  end

  def test_eager_loading_with_scope_including_joins_as_sql_keeps_owners_without_records
    klass = Class.new(ActiveRecord::Base) do
      self.table_name = "authors"

      def self.name
        "Author"
      end

      has_many :general_categorizations, -> {
        joins("INNER JOIN categories ON categories.id = categorizations.category_id").where("categories.name": "General")
      }, class_name: "Categorization", foreign_key: :author_id
    end
    read = ->(relation) { relation.order(:id).map { |a| [a.id, a.general_categorizations.map(&:id).sort] } }
    author = klass.create!(name: "Without categorizations")

    assert_equal read.(klass.preload(:general_categorizations)), read.(klass.eager_load(:general_categorizations))
    assert_equal [author.id, []], read.(klass.eager_load(:general_categorizations)).last
  end

  def test_nested_eager_loading_with_scope_including_joins_keeps_owners_without_records
    author = Author.create!(name: "Without categorizations", author_address: AuthorAddress.create!)

    addresses = AuthorAddress.eager_load(author: { general_categorizations: :post }).order(:id).to_a

    assert_equal AuthorAddress.order(:id).to_a, addresses
    assert_empty addresses.last.author.general_categorizations
    assert_equal author, addresses.last.author
  end

  def test_eager_loading_with_scope_including_joins_finds_the_tables_it_references
    authors = Author.includes(:general_categorizations).references(:categories).order(:id)

    assert_equal Author.order(:id).to_a, authors.to_a
    assert_equal [authors(:david), authors(:mary)], authors.where(categories: { name: "General" }).to_a
  end

  def test_includes_with_left_joins_of_a_scope_including_joins_is_not_eager_loaded_by_its_tables
    authors = Author.left_joins(:general_categorizations).includes(:posts)

    assert_not_predicate authors.references(:categorizations, :categories), :eager_loading?
    assert_predicate authors.references(:posts), :eager_loading?
  end

  def test_with_ordering
    list = Post.all.merge!(includes: :comments, order: "posts.id DESC").to_a
    [:other_by_mary, :other_by_bob, :misc_by_mary, :misc_by_bob, :eager_other,
     :sti_habtm, :sti_post_and_comments, :sti_comments, :authorless, :thinking, :welcome
    ].each_with_index do |post, index|
      assert_equal posts(post), list[index]
    end
  end

  def test_has_many_through_with_order
    authors = Author.includes(:favorite_authors).to_a
    assert authors.count > 0
    assert_no_queries { authors.map(&:favorite_authors) }
  end

  def test_eager_loaded_has_one_association_with_references_does_not_run_additional_queries
    Post.update_all(author_id: nil)
    authors = Author.includes(:post).references(:post).to_a
    assert authors.count > 0
    assert_no_queries { authors.map(&:post) }
  end

  def test_eager_loaded_has_one_association_without_primary_key
    pirate = pirates(:redbeard)
    attacker_matey = pirate.attacker_matey
    eager_loaded = Pirate.eager_load(:attacker_matey).where(id: pirate).first

    assert_no_queries do
      assert_equal attacker_matey.attributes, eager_loaded.attacker_matey.attributes
    end
  end

  def test_eager_loaded_has_many_association_without_primary_key
    pirate = pirates(:blackbeard)
    mateys = pirate.mateys.to_a
    eager_loaded = Pirate.eager_load(:mateys).where(id: pirate).first

    assert_not_empty mateys
    assert_no_queries do
      assert_equal mateys.map(&:attributes), eager_loaded.mateys.map(&:attributes)
    end
  end

  def test_eager_loaded_has_many_association_without_primary_key_with_multiple_owners
    blackbeard, redbeard = pirates(:blackbeard), pirates(:redbeard)
    blackbeard.mateys.create!(target: blackbeard, weight: 20)
    redbeard.mateys.create!(target: blackbeard, weight: 30)

    pirates = Pirate.where(id: [blackbeard, redbeard]).order(:id)
    expected = pirates.map { |pirate| pirate.mateys.order(:weight).map(&:attributes) }
    eager_loaded = pirates.eager_load(:mateys).order("mateys.weight")

    assert_equal expected, eager_loaded.map { |pirate| pirate.mateys.map(&:attributes) }
  end

  def test_type_cast_in_where_references_association_name
    parent = comments(:greetings)
    child = parent.children.create!(label: "child", body: "hi", post_id: parent.post_id)

    comment = Comment.includes(:children).where("children.label": "child").last

    assert_equal parent, comment
    assert_equal [child], comment.children
  end

  def test_attribute_alias_in_where_references_association_name
    firm = Firm.includes(:clients).where("clients.new_name": "Summit").last
    assert_equal companies(:first_firm), firm
    assert_equal [companies(:first_client)], firm.clients
  end

  def test_calculate_with_string_in_from_and_eager_loading
    assert_equal 10, Post.from("authors, posts").eager_load(:comments).where("posts.author_id = authors.id").count
  end

  def test_with_two_tables_in_from_without_getting_double_quoted
    posts = Post.select("posts.*").from("authors, posts").eager_load(:comments).where("posts.author_id = authors.id").order("posts.id").to_a
    assert_equal 2, posts.first.comments.size
  end

  def test_loading_with_multiple_associations
    posts = Post.all.merge!(includes: [ :comments, :author, :categories ], order: "posts.id").to_a
    assert_equal 2, posts.first.comments.size
    assert_equal 2, posts.first.categories.size
    assert_includes posts.first.comments, comments(:greetings)
  end

  def test_duplicate_middle_objects
    comments = Comment.all.merge!(where: "post_id = 1", includes: [post: :author]).to_a
    assert_no_queries do
      comments.each { |comment| comment.post.author.name }
    end
  end

  def test_including_duplicate_objects_from_belongs_to
    popular_post = Post.create!(title: "foo", body: "I like cars!")
    comment = popular_post.comments.create!(body: "lol")
    popular_post.readers.create!(person: people(:michael))
    popular_post.readers.create!(person: people(:david))

    readers = Reader.all.merge!(where: ["post_id = ?", popular_post.id],
                                includes: { post: :comments }).to_a
    readers.each do |reader|
      assert_equal [comment], reader.post.comments
    end
  end

  def test_including_duplicate_objects_from_has_many
    car_post = Post.create!(title: "foo", body: "I like cars!")
    car_post.categories << categories(:general)
    car_post.categories << categories(:technology)

    comment = car_post.comments.create!(body: "hmm")
    categories = Category.all.merge!(where: { "posts.id" => car_post.id },
                                 includes: { posts: :comments }).to_a
    categories.each do |category|
      assert_equal [comment], category.posts[0].comments
    end
  end

  def test_associations_loaded_for_all_records
    post = Post.create!(title: "foo", body: "I like cars!")
    SpecialComment.create!(body: "Come on!", post: post)
    first_category = Category.create! name: "First!", posts: [post]
    second_category = Category.create! name: "Second!", posts: [post]

    categories = Category.where(id: [first_category.id, second_category.id]).includes(posts: :special_comments)
    assert_equal [true, true], categories.map { |category| category.posts.first.special_comments.loaded? }
  end

  def test_finding_with_includes_on_has_many_association_with_same_include_includes_only_once
    author_id = authors(:david).id
    author = assert_queries_count(3) { Author.all.merge!(includes: { posts_with_comments: :comments }).find(author_id) } # find the author, then find the posts, then find the comments
    author.posts_with_comments.each do |post_with_comments|
      assert_equal post_with_comments.comments.length, post_with_comments.comments.count
      assert_nil post_with_comments.comments.to_a.uniq!
    end
  end

  def test_finding_with_includes_on_has_one_association_with_same_include_includes_only_once
    author = authors(:david)
    post = author.post_about_thinking_with_last_comment
    last_comment = post.last_comment
    author = assert_queries_count(3) { Author.all.merge!(includes: { post_about_thinking_with_last_comment: :last_comment }).find(author.id) } # find the author, then find the posts, then find the comments
    assert_no_queries do
      assert_equal post, author.post_about_thinking_with_last_comment
      assert_equal last_comment, author.post_about_thinking_with_last_comment.last_comment
    end
  end

  def test_finding_with_includes_on_belongs_to_association_with_same_include_includes_only_once
    post = posts(:welcome)
    author = post.author
    author_address = author.author_address
    post = assert_queries_count(3) { Post.all.merge!(includes: { author_with_address: :author_address }).find(post.id) } # find the post, then find the author, then find the address
    assert_no_queries do
      assert_equal author, post.author_with_address
      assert_equal author_address, post.author_with_address.author_address
    end
  end

  def test_finding_with_includes_on_null_belongs_to_association_with_same_include_includes_only_once
    post = posts(:welcome)
    post.update!(author: nil)
    post = assert_queries_count(1) { Post.all.merge!(includes: { author_with_address: :author_address }).find(post.id) }
    # find the post, then find the author which is null so no query for the author or address
    assert_no_queries do
      assert_nil post.author_with_address
    end
  end

  def test_finding_with_includes_on_null_composite_belongs_to_association_includes_only_once
    book = cpk_books(:cpk_great_author_first_book)
    book.update_columns(shop_id: nil, order_id: nil)
    book = assert_queries_count(1) { Cpk::Book.all.merge!(includes: :order).find(book.id) }
    assert_no_queries do
      assert_nil book.order
    end
  end

  def test_finding_with_includes_on_null_belongs_to_polymorphic_association
    sponsor = sponsors(:moustache_club_sponsor_for_groucho)
    sponsor.update!(sponsorable: nil)
    sponsor = assert_queries_count(1) { Sponsor.all.merge!(includes: :sponsorable).find(sponsor.id) }
    assert_no_queries do
      assert_nil sponsor.sponsorable
    end
  end

  def test_finding_with_includes_on_empty_polymorphic_type_column
    sponsor = sponsors(:moustache_club_sponsor_for_groucho)
    sponsor.update!(sponsorable_type: "", sponsorable_id: nil) # sponsorable_type column might be declared NOT NULL
    sponsor = assert_queries_count(1) do
      assert_nothing_raised { Sponsor.all.merge!(includes: :sponsorable).find(sponsor.id) }
    end
    assert_no_queries do
      assert_nil sponsor.sponsorable
    end
  end

  def test_loading_from_an_association
    posts = authors(:david).posts.merge(includes: :comments, order: "posts.id").to_a
    assert_equal 2, posts.first.comments.size
  end

  def test_loading_from_an_association_that_has_a_hash_of_conditions
    assert_not_empty Author.all.merge!(includes: :hello_posts_with_hash_conditions).find(authors(:david).id).hello_posts
  end

  def test_loading_with_no_associations
    assert_nil Post.all.merge!(includes: :author).find(posts(:authorless).id).author
  end

  # Regression test for 21c75e5
  def test_nested_loading_does_not_raise_exception_when_association_does_not_exist
    assert_nothing_raised do
      Post.all.merge!(includes: { author: :non_existing_association }).find(posts(:authorless).id)
    end
  end

  def test_three_level_nested_preloading_does_not_raise_exception_when_association_does_not_exist
    post_id = Comment.where(author_id: nil).where.not(post_id: nil).first.post_id

    assert_nothing_raised do
      Post.preload(comments: [{ author: :essays }]).find(post_id)
    end
  end

  def test_nested_loading_through_has_one_association
    aa = AuthorAddress.all.merge!(includes: { author: :posts }).find(author_addresses(:david_address).id)
    assert_equal aa.author.posts.count, aa.author.posts.length
  end

  def test_nested_loading_through_has_one_association_with_order
    aa = AuthorAddress.all.merge!(includes: { author: :posts }, order: "author_addresses.id").find(author_addresses(:david_address).id)
    assert_equal aa.author.posts.count, aa.author.posts.length
  end

  def test_nested_loading_through_has_one_association_with_order_on_association
    aa = AuthorAddress.all.merge!(includes: { author: :posts }, order: "authors.id").find(author_addresses(:david_address).id)
    assert_equal aa.author.posts.count, aa.author.posts.length
  end

  def test_nested_loading_through_has_one_association_with_order_on_nested_association
    aa = AuthorAddress.all.merge!(includes: { author: :posts }, order: "posts.id").find(author_addresses(:david_address).id)
    assert_equal aa.author.posts.count, aa.author.posts.length
  end

  def test_nested_loading_through_has_one_association_with_conditions
    aa = AuthorAddress.references(:author_addresses).merge(
      includes: { author: :posts },
      where: "author_addresses.id > 0"
    ).find author_addresses(:david_address).id
    assert_equal aa.author.posts.count, aa.author.posts.length
  end

  def test_nested_loading_through_has_one_association_with_conditions_on_association
    aa = AuthorAddress.references(:authors).merge(
      includes: { author: :posts },
      where: "authors.id > 0"
    ).find author_addresses(:david_address).id
    assert_equal aa.author.posts.count, aa.author.posts.length
  end

  def test_nested_loading_through_has_one_association_with_conditions_on_nested_association
    aa = AuthorAddress.references(:posts).merge(
      includes: { author: :posts },
      where: "posts.id > 0"
    ).find author_addresses(:david_address).id
    assert_equal aa.author.posts.count, aa.author.posts.length
  end

  def test_eager_association_loading_with_belongs_to_and_foreign_keys
    pets = Pet.all.merge!(includes: :owner).to_a
    assert_equal 4, pets.length
  end

  def test_eager_association_loading_with_belongs_to
    comments = Comment.all.merge!(includes: :post).to_a
    assert_equal 12, comments.length
    titles = comments.map { |c| c.post.title }
    assert_includes titles, posts(:welcome).title
    assert_includes titles, posts(:sti_post_and_comments).title
  end

  def test_eager_association_loading_with_belongs_to_and_limit
    comments = Comment.all.merge!(includes: :post, limit: 5, order: "comments.id").to_a
    assert_equal 5, comments.length
    assert_equal [1, 2, 3, 5, 6], comments.collect(&:id)
  end

  def test_eager_association_loading_with_belongs_to_and_limit_and_conditions
    comments = Comment.all.merge!(includes: :post, where: "post_id = 4", limit: 3, order: "comments.id").to_a
    assert_equal 3, comments.length
    assert_equal [5, 6, 7], comments.collect(&:id)
  end

  def test_eager_association_loading_with_belongs_to_and_limit_and_offset
    comments = Comment.all.merge!(includes: :post, limit: 3, offset: 2, order: "comments.id").to_a
    assert_equal 3, comments.length
    assert_equal [3, 5, 6], comments.collect(&:id)
  end

  def test_eager_association_loading_with_belongs_to_and_limit_and_offset_and_conditions
    comments = Comment.all.merge!(includes: :post, where: "post_id = 4", limit: 3, offset: 1, order: "comments.id").to_a
    assert_equal 3, comments.length
    assert_equal [6, 7, 8], comments.collect(&:id)
  end

  def test_eager_association_loading_with_belongs_to_and_limit_and_offset_and_conditions_array
    comments = Comment.all.merge!(includes: :post, where: ["post_id = ?", 4], limit: 3, offset: 1, order: "comments.id").to_a
    assert_equal 3, comments.length
    assert_equal [6, 7, 8], comments.collect(&:id)
  end

  def test_eager_association_loading_with_belongs_to_and_conditions_string_with_unquoted_table_name
    assert_nothing_raised do
      Comment.includes(:post).references(:posts).where("posts.id = ?", 4)
    end
  end

  def test_eager_association_loading_with_belongs_to_and_conditions_hash
    comments = []
    assert_nothing_raised do
      comments = Comment.all.merge!(includes: :post, where: { posts: { id: 4 } }, limit: 3, order: "comments.id").to_a
    end
    assert_equal 3, comments.length
    assert_equal [5, 6, 7], comments.collect(&:id)
    assert_no_queries do
      comments.first.post
    end
  end

  def test_eager_association_loading_with_belongs_to_and_conditions_string_with_quoted_table_name
    assert_nothing_raised do
      Comment.includes(:post).references(:posts).where("#{quote_table_name("posts.id")} = ?", 4)
    end
  end

  def test_eager_association_loading_with_belongs_to_and_order_string_with_unquoted_table_name
    assert_nothing_raised do
      Comment.includes(:post).references(:posts).order("posts.id")
    end
  end

  def test_eager_association_loading_with_belongs_to_and_order_string_with_quoted_table_name
    assert_nothing_raised do
      Comment.includes(:post).references(:posts).order(quote_table_name("posts.id"))
    end
  end

  def test_eager_association_loading_with_belongs_to_and_limit_and_multiple_associations
    posts = Post.all.merge!(includes: [:author, :very_special_comment], limit: 1, order: "posts.id").to_a
    assert_equal 1, posts.length
    assert_equal [1], posts.collect(&:id)
  end

  def test_eager_association_loading_with_belongs_to_and_limit_and_offset_and_multiple_associations
    posts = Post.all.merge!(includes: [:author, :very_special_comment], limit: 1, offset: 1, order: "posts.id").to_a
    assert_equal 1, posts.length
    assert_equal [2], posts.collect(&:id)
  end

  def test_eager_association_loading_with_belongs_to_inferred_foreign_key_from_association_name
    author_favorite = AuthorFavorite.all.merge!(includes: :favorite_author).first
    assert_equal authors(:mary), assert_no_queries { author_favorite.favorite_author }
  end

  def test_eager_load_belongs_to_quotes_table_and_column_names
    job = Job.includes(:ideal_reference).find jobs(:unicyclist).id
    references(:michael_unicyclist)
    assert_no_queries { assert_equal references(:michael_unicyclist), job.ideal_reference }
  end

  def test_eager_load_has_one_quotes_table_and_column_names
    michael = Person.all.merge!(includes: :favorite_reference).find(people(:michael).id)
    references(:michael_unicyclist)
    assert_no_queries { assert_equal references(:michael_unicyclist), michael.favorite_reference }
  end

  def test_eager_load_has_many_quotes_table_and_column_names
    michael = Person.all.merge!(includes: :references).find(people(:michael).id)
    references(:michael_magician, :michael_unicyclist)
    assert_no_queries { assert_equal references(:michael_magician, :michael_unicyclist), michael.references.sort_by(&:id) }
  end

  def test_eager_load_has_many_through_quotes_table_and_column_names
    michael = Person.all.merge!(includes: :jobs).find(people(:michael).id)
    jobs(:magician, :unicyclist)
    assert_no_queries { assert_equal jobs(:unicyclist, :magician), michael.jobs.sort_by(&:id) }
  end

  def test_eager_load_has_many_with_string_keys
    subscriptions = subscriptions(:webster_awdr, :webster_rfr)
    subscriber = Subscriber.all.merge!(includes: :subscriptions).find(subscribers(:second).id)
    assert_equal subscriptions, subscriber.subscriptions.sort_by(&:id)
  end

  def test_string_id_column_joins
    s = Subscriber.create! do |c|
      c.id = "PL"
    end

    b = Book.create!

    Subscription.create!(subscriber_id: "PL", book_id: b.id)
    s.reload
    assert_equal [b.id], s.book_ids
  end

  def test_eager_load_has_many_through_with_string_keys
    books = books(:awdr, :rfr)
    subscriber = Subscriber.all.merge!(includes: :books).find(subscribers(:second).id)
    assert_equal books, subscriber.books.sort_by(&:id)
  end

  def test_eager_load_belongs_to_with_string_keys
    subscriber = subscribers(:second)
    subscription = Subscription.all.merge!(includes: :subscriber).find(subscriptions(:webster_awdr).id)
    assert_equal subscriber, subscription.subscriber
  end

  def test_eager_association_loading_with_explicit_join
    posts = Post.all.merge!(includes: :comments, joins: "INNER JOIN authors ON posts.author_id = authors.id AND authors.name = 'Mary'", limit: 1, order: "author_id").to_a
    assert_equal 1, posts.length
  end

  def test_eager_with_has_many_through
    posts_with_comments = people(:michael).posts.merge(includes: :comments, order: "posts.id").to_a
    posts_with_author = people(:michael).posts.merge(includes: :author, order: "posts.id").to_a
    posts_with_comments_and_author = people(:michael).posts.merge(includes: [ :comments, :author ], order: "posts.id").to_a
    assert_equal 2, posts_with_comments.inject(0) { |sum, post| sum + post.comments.size }
    assert_equal authors(:david), assert_no_queries { posts_with_author.first.author }
    assert_equal authors(:david), assert_no_queries { posts_with_comments_and_author.first.author }
  end

  def test_eager_with_has_many_through_a_belongs_to_association
    author = authors(:mary)
    Post.create!(author: author, title: "TITLE", body: "BODY")
    author.author_favorites.create(favorite_author_id: 1)
    author.author_favorites.create(favorite_author_id: 2)
    posts_with_author_favorites = author.posts.merge(includes: :author_favorites).to_a
    assert_no_queries { posts_with_author_favorites.first.author_favorites.first.author_id }
  end

  def test_eager_with_has_many_through_an_sti_join_model
    author = Author.all.merge!(includes: :special_post_comments, order: "authors.id").first
    assert_equal [comments(:does_it_hurt)], assert_no_queries { author.special_post_comments }
  end

  def test_preloading_sti_keeps_type_condition_when_association_scope_has_a_type_condition
    post = Post.preload(:special_comments_except_sub, :special_comments_except_sub_ratings).find(posts(:sti_comments).id)

    assert_equal [comments(:eager_sti_on_associations_s_comment1), comments(:eager_sti_on_associations_s_comment2)],
      assert_no_queries { post.special_comments_except_sub.sort_by(&:id) }
    assert_equal [ratings(:special_comment_rating)], assert_no_queries { post.special_comments_except_sub_ratings.to_a }
  end

  def test_preloading_sti_keeps_type_condition_unscoped_by_association_scope
    post = Post.create!(title: "TITLE", body: "BODY")
    Comment.create!(post: post, body: "TEST")
    special_comment = SpecialComment.create!(post: post, body: "TEST")
    post_with_preload = Post.preload(:special_comments_unscoping_type).find(post.id)

    assert_equal [special_comment], post.special_comments_unscoping_type.to_a
    assert_equal [special_comment], assert_no_queries { post_with_preload.special_comments_unscoping_type.to_a }
  end

  def test_preloading_sti_removes_type_condition_unscoped_by_association_scope_when_association_scope_keeps_sti_type_condition_is_false
    post = Post.create!(title: "TITLE", body: "BODY")
    comments = [Comment.create!(post: post, body: "TEST"), SpecialComment.create!(post: post, body: "TEST")]

    ActiveRecord.with(association_scope_keeps_sti_type_condition: false) do
      message = /An association scope removes the STI type condition of `SpecialComment`/
      post_with_preload = assert_deprecated(message, ActiveRecord.deprecator) do
        Post.preload(:special_comments_unscoping_type).find(post.id)
      end

      assert_deprecated(message, ActiveRecord.deprecator) do
        assert_equal comments.map(&:id), post.special_comments_unscoping_type.map(&:id).sort
      end
      assert_equal comments.map(&:id), assert_no_queries { post_with_preload.special_comments_unscoping_type.map(&:id).sort }
    end
  end

  def test_preloading_through_sti_keeps_type_condition_of_through_scope
    author = authors(:david)
    sub_sti_post = SubStiPost.create!(author: author, title: "TITLE", body: "BODY")
    comment = SpecialComment.create!(post: sub_sti_post, body: "TEST")
    author_with_preload = Author.preload(:sub_sti_post_special_comments).find(author.id)

    assert_equal [comment], author.sub_sti_post_special_comments.to_a
    assert_equal [comment], assert_no_queries { author_with_preload.sub_sti_post_special_comments.to_a }
  end

  def test_preloading_with_has_one_through_an_sti_with_after_initialize
    author_a = Author.create!(name: "A")
    author_b = Author.create!(name: "B")
    post_a = StiPost.create!(author: author_a, title: "TITLE", body: "BODY")
    post_b = SpecialPost.create!(author: author_b, title: "TITLE", body: "BODY")
    comment_a = SpecialComment.create!(post: post_a, body: "TEST")
    comment_b = SpecialComment.create!(post: post_b, body: "TEST")
    reset_callbacks(StiPost, :initialize) do
      StiPost.after_initialize { author }
      SpecialComment.where(id: [comment_a.id, comment_b.id]).includes(:author).each do |comment|
        assert comment.author
      end
    end
  end

  def test_preloading_has_many_through_with_implicit_source
    authors = Author.includes(:very_special_comments).to_a.sort_by(&:id)
    assert_no_queries do
      special_comment_authors = authors.map { |author| [author.name, author.very_special_comments.size] }
      assert_equal [["David", 1], ["Mary", 0], ["Bob", 0]], special_comment_authors
    end
  end

  def test_preloading_nested_association_under_already_preloaded_has_many_through
    author = Author.preload(:comments, comments: :ratings).find(authors(:david).id)

    assert_no_queries do
      assert_equal 3, author.comments.sum { |comment| comment.ratings.size }
    end
  end

  def test_preloading_nested_association_under_ordered_has_many_through_loaded_on_some_owners
    loaded_author = authors(:david)
    loaded_author.comments_desc.load
    other_author = Author.create!(name: "alice")
    other_author.posts.create!(title: "Hello", body: "World").comments.create!([{ body: "Nice" }, { body: "Great" }])

    ActiveRecord::Associations::Preloader.new(records: [loaded_author, other_author], associations: { comments_desc: :ratings }).call

    assert_no_queries do
      assert_equal 3, loaded_author.comments_desc.sum { |comment| comment.ratings.size }
      assert_equal 0, other_author.comments_desc.sum { |comment| comment.ratings.size }
    end
  end

  def test_preloading_ordered_nested_has_many_through_keeps_the_order_across_its_through_records
    author = Author.create!(name: "alice")
    author.posts.create!(title: "Hello", body: "World").comments.create!(body: "Nice").ratings.create!([{ value: 5 }, { value: 1 }])
    author.posts.create!(title: "Bye", body: "World").comments.create!(body: "Great").ratings.create!([{ value: 4 }, { value: 2 }])

    preloaded = Author.preload(:ratings_desc).find(author.id).ratings_desc

    assert_equal [5, 4, 2, 1], preloaded.map(&:value)
  end

  def test_preloading_nested_association_under_has_many_through_with_two_objects_for_the_same_owner
    category = Category.find(categories(:general).id)
    category.categorizations.create!(author: authors(:david), post: posts(:thinking))
    loaded_author, other_copy = category.authors.load.select { |author| author.id == authors(:david).id }
    assert_not_same loaded_author, other_copy
    loaded_author.comments.load

    categorization = category.categorizations.preload(category: { authors: { comments: :ratings } }).first

    assert_same category, categorization.category

    assert_no_queries do
      assert_equal 3, loaded_author.comments.sum { |comment| comment.ratings.size }
      assert_equal 3, other_copy.comments.sum { |comment| comment.ratings.size }
    end
  end

  def test_preloading_ordered_nested_has_many_through_with_a_new_record_in_a_loaded_source
    persisted = developers(:david).project_developers_by_salary.map(&:salary)
    developer = Developer.find(developers(:david).id)
    developer.contracts.create!(company: companies(:first_firm))
    project = developer.projects.load.first
    project.developers_by_salary.load
    project.developers_by_salary.build(name: "alice", salary: 1_000_000)
    project.developers_by_salary.build(name: "bob", salary: 2_000_000)

    contract = developer.contracts.preload(developer: :project_developers_by_salary).first

    assert_same developer, contract.developer
    assert_equal [*persisted, 1_000_000, 2_000_000], developer.project_developers_by_salary.map(&:salary)
  end

  def test_eager_with_has_many_through_an_sti_join_model_with_conditions_on_both
    author = Author.all.merge!(includes: :special_nonexistent_post_comments, order: "authors.id").first
    assert_equal [], author.special_nonexistent_post_comments
  end

  def test_eager_with_has_many_through_join_model_with_conditions
    assert_equal Author.all.merge!(includes: :hello_post_comments,
                             order: "authors.id").first.hello_post_comments.sort_by(&:id),
                 Author.all.merge!(order: "authors.id").first.hello_post_comments.sort_by(&:id)
  end

  def test_eager_with_has_many_through_join_model_with_conditions_on_top_level
    assert_equal comments(:more_greetings), Author.all.merge!(includes: :comments_with_order_and_conditions).find(authors(:david).id).comments_with_order_and_conditions.first
  end

  def test_eager_with_has_many_through_join_model_with_include
    author_comments = Author.all.merge!(includes: :comments_with_include).find(authors(:david).id).comments_with_include.to_a
    assert_no_queries do
      author_comments.first.post.title
    end
  end

  def test_preload_has_many_through_with_conditions_and_preload_or_eager_load_in_scope
    expected = authors(:david).comments_with_include.map { |comment| [comment.id, comment.ratings.map(&:id).sort] }.sort
    assert expected.any? { |_, ratings| ratings.any? }

    [:comments_with_preload, :comments_with_eager_load].each do |association|
      comments = Author.preload(association).find(authors(:david).id).public_send(association).to_a
      assert comments.all? { |comment| comment.association(:ratings).loaded? }
      assert_no_queries do
        assert_equal expected, comments.map { |comment| [comment.id, comment.ratings.map(&:id).sort] }.sort
      end
    end
  end

  def test_eager_with_has_many_through_with_conditions_join_model_with_include
    post_tags = Post.find(posts(:welcome).id).misc_tags
    eager_post_tags = Post.all.merge!(includes: :misc_tags).find(1).misc_tags
    assert_equal post_tags, eager_post_tags
  end

  def test_eager_with_has_many_through_join_model_ignores_default_includes
    assert_nothing_raised do
      authors(:david).comments_on_posts_with_default_include.to_a
    end
  end

  def test_eager_with_has_many_and_limit
    posts = Post.all.merge!(order: "posts.id asc", includes: [ :author, :comments ], limit: 2).to_a
    assert_equal 2, posts.size
    assert_equal 3, posts.inject(0) { |sum, post| sum + post.comments.size }
  end

  def test_eager_with_has_many_and_limit_and_conditions
    posts = Post.all.merge!(includes: [ :author, :comments ], limit: 2, where: "posts.body = 'hello'", order: "posts.id").to_a
    assert_equal 2, posts.size
    assert_equal [4, 5], posts.collect(&:id)
  end

  def test_eager_with_has_many_and_limit_and_conditions_array
    posts = Post.all.merge!(includes: [ :author, :comments ], limit: 2, where: [ "posts.body = ?", "hello" ], order: "posts.id").to_a
    assert_equal 2, posts.size
    assert_equal [4, 5], posts.collect(&:id)
  end

  def test_eager_with_has_many_and_limit_and_conditions_array_on_the_eagers
    posts = Post.includes(:author, :comments).limit(2).references("author").where("authors.name = ?", "David")
    assert_equal 2, posts.size

    count = Post.includes(:author, :comments).limit(2).references("author").where("authors.name = ?", "David").count
    assert_equal posts.size, count
  end

  def test_eager_with_has_many_and_limit_and_high_offset
    posts = Post.all.merge!(includes: [ :author, :comments ], limit: 2, offset: 10, where: { "authors.name" => "David" }).to_a
    assert_equal 0, posts.size
  end

  def test_eager_with_has_many_and_limit_and_high_offset_and_multiple_array_conditions
    assert_queries_count(1) do
      posts = Post.references(:authors, :comments).
        merge(includes: [ :author, :comments ], limit: 2, offset: 10,
          where: [ "authors.name = ? and comments.body = ?", "David", "go wild" ]).to_a
      assert_equal 0, posts.size
    end
  end

  def test_eager_with_has_many_and_limit_and_high_offset_and_multiple_hash_conditions
    assert_queries_count(1) do
      posts = Post.all.merge!(includes: [ :author, :comments ], limit: 2, offset: 10,
        where: { "authors.name" => "David", "comments.body" => "go wild" }).to_a
      assert_equal 0, posts.size
    end
  end

  def test_count_eager_with_has_many_and_limit_and_high_offset
    posts = Post.all.merge!(includes: [ :author, :comments ], limit: 2, offset: 10, where: { "authors.name" => "David" }).count(:all)
    assert_equal 0, posts
  end

  def test_eager_with_has_many_and_limit_with_no_results
    posts = Post.all.merge!(includes: [ :author, :comments ], limit: 2, where: "posts.title = 'magic forest'").to_a
    assert_equal 0, posts.size
  end

  def test_eager_count_performed_on_a_has_many_association_with_multi_table_conditional
    author = authors(:david)
    author_posts_without_comments = author.posts.select { |post| post.comments.blank? }
    assert_equal author_posts_without_comments.size, author.posts.includes(:comments).where("comments.id is null").references(:comments).count
  end

  def test_eager_count_performed_on_a_has_many_through_association_with_multi_table_conditional
    person = people(:michael)
    person_posts_without_comments = person.posts.select { |post| post.comments.blank? }
    assert_equal person_posts_without_comments.size, person.posts_with_no_comments.count
  end

  def test_eager_with_has_and_belongs_to_many_and_limit
    posts = Post.all.merge!(includes: :categories, order: "posts.id", limit: 3).to_a
    assert_equal 3, posts.size
    assert_equal 2, posts[0].categories.size
    assert_equal 1, posts[1].categories.size
    assert_equal 0, posts[2].categories.size
    assert_includes posts[0].categories, categories(:technology)
    assert_includes posts[1].categories, categories(:general)
  end

  # Since the preloader for habtm gets raw row hashes from the database and then
  # instantiates them, this test ensures that it only instantiates one actual
  # object per record from the database.
  def test_has_and_belongs_to_many_should_not_instantiate_same_records_multiple_times
    welcome    = posts(:welcome)
    categories = Category.includes(:posts)

    general    = categories.find { |c| c == categories(:general) }
    technology = categories.find { |c| c == categories(:technology) }

    post1 = general.posts.to_a.find { |p| p == welcome }
    post2 = technology.posts.to_a.find { |p| p == welcome }

    assert_same post1, post2
  end

  def test_eager_with_has_many_and_limit_and_conditions_on_the_eagers
    posts =
      authors(:david).posts
        .includes(:comments)
        .where("comments.body like 'Normal%' OR comments.#{ARTest::QUOTED_TYPE}= 'SpecialComment'")
        .references(:comments)
        .limit(2)
        .to_a
    assert_equal 2, posts.size

    count =
      Post.includes(:comments, :author)
        .where("authors.name = 'David' AND (comments.body like 'Normal%' OR comments.#{ARTest::QUOTED_TYPE}= 'SpecialComment')")
        .references(:authors, :comments)
        .limit(2)
        .count
    assert_equal count, posts.size
  end

  def test_eager_with_has_many_and_limit_and_scoped_conditions_on_the_eagers
    posts = nil
    Post.includes(:comments)
      .where("comments.body like 'Normal%' OR comments.#{ARTest::QUOTED_TYPE}= 'SpecialComment'")
      .references(:comments)
      .scoping do
      posts = authors(:david).posts.limit(2).to_a
      assert_equal 2, posts.size
    end

    Post.includes(:comments, :author)
      .where("authors.name = 'David' AND (comments.body like 'Normal%' OR comments.#{ARTest::QUOTED_TYPE}= 'SpecialComment')")
      .references(:authors, :comments)
      .scoping do
      count = Post.limit(2).count
      assert_equal count, posts.size
    end
  end

  def test_eager_association_loading_with_habtm
    posts = Post.all.merge!(includes: :categories, order: "posts.id").to_a
    assert_equal 2, posts[0].categories.size
    assert_equal 1, posts[1].categories.size
    assert_equal 0, posts[2].categories.size
    assert_includes posts[0].categories, categories(:technology)
    assert_includes posts[1].categories, categories(:general)
  end

  def test_eager_with_inheritance
    posts = SpecialPost.all.merge!(includes: [ :comments ]).to_a
    assert_equal 1, posts.size
  end

  def test_eager_has_one_with_association_inheritance
    post = Post.all.merge!(includes: [ :very_special_comment ]).find(4)
    assert_equal "VerySpecialComment", post.very_special_comment.class.to_s
  end

  def test_eager_has_many_with_association_inheritance
    post = Post.all.merge!(includes: [ :special_comments ]).find(4)
    post.special_comments.each do |special_comment|
      assert special_comment.is_a?(SpecialComment)
    end
  end

  def test_eager_habtm_with_association_inheritance
    post = Post.all.merge!(includes: [ :special_categories ]).find(6)
    assert_equal 1, post.special_categories.size
    post.special_categories.each do |special_category|
      assert_equal "SpecialCategory", special_category.class.to_s
    end
  end

  def test_eager_with_has_one_dependent_does_not_destroy_dependent
    assert_not_nil companies(:first_firm).account
    f = Firm.all.merge!(includes: :account,
            where: ["companies.name = ?", "37signals"]).first
    assert_not_nil f.account
    assert_equal companies(:first_firm, :reload).account, f.account
  end

  def test_eager_with_multi_table_conditional_properly_counts_the_records_when_using_size
    author = authors(:david)
    posts_with_no_comments = author.posts.select { |post| post.comments.blank? }
    assert_equal posts_with_no_comments.size, author.posts_with_no_comments.size
    assert_equal posts_with_no_comments, author.posts_with_no_comments
  end

  def test_eager_with_invalid_association_reference
    e = assert_raise(ActiveRecord::AssociationNotFoundError) {
      Post.all.merge!(includes: :monkeys).find(6)
    }
    assert_match(/Association named 'monkeys' was not found on Post; perhaps you misspelled it\?/, e.message)

    e = assert_raise(ActiveRecord::AssociationNotFoundError) {
      Post.all.merge!(includes: [ :monkeys ]).find(6)
    }
    assert_match(/Association named 'monkeys' was not found on Post; perhaps you misspelled it\?/, e.message)

    e = assert_raise(ActiveRecord::AssociationNotFoundError) {
      Post.all.merge!(includes: [ "monkeys" ]).find(6)
    }
    assert_match(/Association named 'monkeys' was not found on Post; perhaps you misspelled it\?/, e.message)

    e = assert_raise(ActiveRecord::AssociationNotFoundError) {
      Post.all.merge!(includes: [ :monkeys, :elephants ]).find(6)
    }
    assert_match(/Association named 'monkeys' was not found on Post; perhaps you misspelled it\?/, e.message)
  end

  test "exceptions have suggestions for fix" do
    error = assert_raise(ActiveRecord::AssociationNotFoundError) {
      Post.all.merge!(includes: :taggingz).find(6)
    }
    assert_match "Did you mean?  tagging", error.detailed_message
  end

  def test_eager_has_many_through_with_order
    tag = OrderedTag.create(name: "Foo")
    post1 = Post.create!(title: "Beaches", body: "I like beaches!")
    post2 = Post.create!(title: "Pools", body: "I like pools!")

    Tagging.create!(taggable_type: "Post", taggable_id: post1.id, tag: tag)
    Tagging.create!(taggable_type: "Post", taggable_id: post2.id, tag: tag)

    tag_with_includes = OrderedTag.includes(:tagged_posts).find(tag.id)
    assert_equal tag_with_includes.ordered_taggings.map(&:taggable).map(&:title), tag_with_includes.tagged_posts.map(&:title)
  end

  def test_eager_has_many_through_multiple_with_order
    tag1 = OrderedTag.create!(name: "Bar")
    tag2 = OrderedTag.create!(name: "Foo")

    post1 = Post.create!(title: "Beaches", body: "I like beaches!")
    post2 = Post.create!(title: "Pools", body: "I like pools!")

    Tagging.create!(taggable: post1, tag: tag1)
    Tagging.create!(taggable: post2, tag: tag1)
    Tagging.create!(taggable: post2, tag: tag2)
    Tagging.create!(taggable: post1, tag: tag2)

    tags_with_includes = OrderedTag.where(id: [tag1, tag2].map(&:id)).includes(:tagged_posts).order(:id).to_a
    tag1_with_includes = tags_with_includes.first
    tag2_with_includes = tags_with_includes.last

    assert_equal([post2, post1].map(&:title), tag1_with_includes.tagged_posts.map(&:title))
    assert_equal([post1, post2].map(&:title), tag2_with_includes.tagged_posts.map(&:title))
  end

  def test_eager_with_default_scope
    developer = EagerDeveloperWithDefaultScope.where(name: "David").first
    projects = Project.order(:id).to_a
    assert_no_queries do
      assert_equal(projects, developer.projects)
    end
  end

  def test_eager_with_default_scope_as_class_method
    developer = EagerDeveloperWithClassMethodDefaultScope.where(name: "David").first
    projects = Project.order(:id).to_a
    assert_no_queries do
      assert_equal(projects, developer.projects)
    end
  end

  def test_eager_with_default_scope_as_class_method_using_find_method
    david = developers(:david)
    developer = EagerDeveloperWithClassMethodDefaultScope.find(david.id)
    projects = Project.order(:id).to_a
    assert_no_queries do
      assert_equal(projects, developer.projects)
    end
  end

  def test_eager_with_default_scope_as_class_method_using_find_by_method
    developer = EagerDeveloperWithClassMethodDefaultScope.find_by(name: "David")
    projects = Project.order(:id).to_a
    assert_no_queries do
      assert_equal(projects, developer.projects)
    end
  end

  def test_eager_with_default_scope_as_lambda
    developer = EagerDeveloperWithLambdaDefaultScope.where(name: "David").first
    projects = Project.order(:id).to_a
    assert_no_queries do
      assert_equal(projects, developer.projects)
    end
  end

  def test_eager_with_default_scope_as_block
    # warm up the habtm cache
    EagerDeveloperWithBlockDefaultScope.where(name: "David").first.projects
    developer = EagerDeveloperWithBlockDefaultScope.where(name: "David").first
    projects = Project.order(:id).to_a
    assert_no_queries do
      assert_equal(projects, developer.projects)
    end
  end

  def test_eager_with_default_scope_as_callable
    developer = EagerDeveloperWithCallableDefaultScope.where(name: "David").first
    projects = Project.order(:id).to_a
    assert_no_queries do
      assert_equal(projects, developer.projects)
    end
  end

  def test_limited_eager_with_order
    assert_equal(
      posts(:thinking, :sti_comments),
      Post.all.merge!(
        includes: [:author, :comments], where: { "authors.name" => "David" },
        order: "UPPER(posts.title)", limit: 2, offset: 1
      ).to_a
    )
    assert_equal(
      posts(:sti_post_and_comments, :sti_comments),
      Post.all.merge!(
        includes: [:author, :comments], where: { "authors.name" => "David" },
        order: "UPPER(posts.title) DESC", limit: 2, offset: 1
      ).to_a
    )
  end

  def test_limited_eager_with_fallback_order
    posts = Post.includes(:author, :comments).where("authors.name" => "David").limit(2).offset(1)

    assert_equal posts(:thinking, :sti_comments), posts.fallback_order("UPPER(posts.title)").to_a
    assert_equal posts(:sti_post_and_comments, :sti_comments), posts.fallback_order("UPPER(posts.title) DESC").to_a
  end

  def test_limited_eager_with_multiple_order_columns
    assert_equal(
      posts(:thinking, :sti_comments),
      Post.all.merge!(
        includes: [:author, :comments], where: { "authors.name" => "David" },
        order: ["UPPER(posts.title)", "posts.id"], limit: 2, offset: 1
      ).to_a
    )
    assert_equal(
      posts(:sti_post_and_comments, :sti_comments),
      Post.all.merge!(
        includes: [:author, :comments], where: { "authors.name" => "David" },
        order: ["UPPER(posts.title) DESC", "posts.id"], limit: 2, offset: 1
      ).to_a
    )
  end

  def test_limited_eager_load_with_direction_in_string_literal
    post = posts(:thinking)
    post.update_columns(title: "in desc order")

    assert_equal [post], Post.eager_load(:comments).in_order_of(:title, ["in desc order"]).limit(2)

    order = Arel.sql("CASE WHEN posts.title = 'in desc order' THEN 0 ELSE 1 END, posts.id DESC")
    assert_equal post, Post.eager_load(:comments).order(order).limit(2).first
  end

  if current_adapter?(:Mysql2Adapter, :TrilogyAdapter)
    def test_limited_eager_load_with_direction_or_apostrophe_in_double_quotes
      post = posts(:thinking)

      ["it's", "in desc order"].each do |title|
        post.update_columns(title: title)

        order = Arel.sql(%{FIELD(posts.title, "#{title}") DESC, FIELD(posts.title, 'x') DESC, posts.id})
        assert_equal post, Post.eager_load(:comments).order(order).limit(2).first
      end
    end
  end

  def test_limited_eager_load_with_binds_in_order
    post = posts(:thinking)
    title = Post.predicate_builder[:title, post.title]
    has_title = Arel::Nodes::Case.new.when(title).then(1).else(0)
    relation = Post.eager_load(:comments).where("posts.id > ?", 0).where(author_id: post.author_id).limit(2)

    [
      has_title.desc,
      has_title.desc.nulls_last,
      Arel.sql("CASE WHEN posts.title = ? THEN 0 ELSE 1 END", post.title),
      Arel.sql("CASE WHEN posts.title = :title THEN 1 ELSE 0 END DESC", title: post.title),
    ].each do |order|
      expected = relation.unscope(:limit).order(order, :id).to_a.first(2)

      assert_equal post, expected.first
      assert_equal expected, relation.order(order, :id).to_a
    end
  end

  def test_limited_eager_with_order_on_the_own_table_does_not_number_rows
    queries = capture_sql { Post.eager_load(:comments).order("UPPER(posts.title)", id: :desc).limit(2).load }

    assert_match(/SELECT DISTINCT/, queries.first)
    assert_no_match(/ROW_NUMBER/, queries.first)
  end

  def test_limited_eager_load_in_random_order_returns_as_many_records_as_the_limit
    random = current_adapter?(:Mysql2Adapter, :TrilogyAdapter) ? "RAND()" : "RANDOM()"
    posts = Post.eager_load(:comments).where.not(comments: { id: nil })
    count = posts.count

    [
      [Arel.sql(random)],
      [Arel.sql("#{random} DESC")],
      [Arel.sql(random).desc],
      [:author_id, Arel.sql(random)],
      [Arel.sql("posts.author_id DESC, #{random}")],
    ].each do |order|
      10.times { assert_equal count, posts.order(*order).limit(count).to_a.size }
    end

    author_ids = posts.order(:author_id, Arel.sql(random)).limit(count).map(&:author_id)
    assert_equal author_ids.sort, author_ids
  end

  def test_limited_eager_load_in_random_order_leaves_out_unreferenced_joins
    random = current_adapter?(:Mysql2Adapter, :TrilogyAdapter) ? "RAND()" : "RANDOM()"
    queries = capture_sql do
      assert_equal 5, Post.eager_load(:comments).order(Arel.sql(random)).limit(5).to_a.size
    end

    assert_no_match(/JOIN|DISTINCT|GROUP BY/, queries.first)
  end

  def test_limited_eager_with_order_on_own_column_or_no_column_does_not_number_rows
    random = current_adapter?(:Mysql2Adapter, :TrilogyAdapter) ? "RAND()" : "RANDOM()"

    ["title", "TITLE DESC, tags_with_destroy_count", :title, Arel.sql(random), Arel.sql("1")].each do |order|
      queries = capture_sql { Post.eager_load(:comments).order(order).limit(2).load }

      assert_no_match(/ROW_NUMBER/, queries.first)
    end
  end

  if ActiveRecord::Base.lease_connection.supports_window_functions?
    def test_limited_eager_with_order_on_has_many
      posts = Post.eager_load(:comments).where.not(comments: { id: nil })

      ["comments.id", "comments.id DESC", "ABS(comments.id) DESC", { "comments.id": :desc }].each do |order|
        ids = Comment.order(order.is_a?(Hash) ? { id: :desc } : order).pluck(:post_id).uniq

        assert_equal ids.first(3), posts.order(order).limit(3).map(&:id)
        assert_equal ids[1, 3], posts.order(order).limit(3).offset(1).map(&:id)
      end

      ids = Comment.order(:id).pluck(:post_id).uniq
      assert_equal ids[2, 2], posts.distinct.order("comments.id").limit(2).offset(2).map(&:id)
    end

    def test_limited_eager_with_order_on_has_many_column_without_a_table_name
      Comment.update_all("children_count = id")
      posts = Post.eager_load(:comments).where.not(comments: { id: nil })

      ["children_count", "title, children_count DESC", { children_count: :desc }, Arel.sql("children_count").desc.nulls_last].each do |order|
        ids = Comment.joins(:post).order(order).pluck(:post_id).uniq

        assert_equal ids.first(3), posts.order(order).limit(3).map(&:id), order.inspect
      end
    end

    def test_limited_eager_with_order_on_has_many_numbers_rows_however_the_table_is_named
      posts = Post.eager_load(:comments).joins("LEFT JOIN comments c ON c.post_id = posts.id")
      orders = [{ "comments.id": :desc }, Comment.arel_table[:id].desc.nulls_last, "ABS(comments.id)", "c.id"]
      orders << Arel.sql("[comments].[id]") if current_adapter?(:SQLite3Adapter)

      orders.each do |order|
        queries = capture_sql { posts.order(order).limit(2).load }

        assert_match(/ROW_NUMBER/, queries.first)
      end
    end

    def test_limited_eager_with_order_on_own_table_does_not_number_rows_however_the_table_is_named
      orders = [{ id: :desc }, "posts.id", "LOWER(posts.title)"]
      # The case of a table name can matter on MySQL.
      orders << "POSTS.id" unless current_adapter?(:Mysql2Adapter, :TrilogyAdapter)

      orders.each do |order|
        queries = capture_sql { Post.eager_load(:comments).order(order).limit(2).load }

        assert_no_match(/ROW_NUMBER/, queries.first)
      end
    end

    unless current_adapter?(:SQLite3Adapter)
      def test_limited_eager_with_order_on_has_many_and_schema_qualified_table_name
        schema = current_adapter?(:PostgreSQLAdapter) ? "public" : Post.lease_connection.current_database

        post = Class.new(ActiveRecord::Base) do
          self.table_name = "#{schema}.posts"
          self.inheritance_column = nil
          def self.name; "Post"; end
          has_many :comments, foreign_key: :post_id
        end

        posts = post.eager_load(:comments).where.not(comments: { id: nil }).order("comments.id").limit(3)

        assert_equal Comment.order(:id).pluck(:post_id).uniq.first(3), posts.map(&:id)
      end
    end

    def test_limited_eager_with_order_on_has_many_loads_all_associated_records
      posts = Post.eager_load(:comments).where.not(comments: { id: nil }).order("comments.id").limit(3).to_a

      assert_equal posts(:welcome, :thinking, :sti_comments), posts
      posts.each { |post| assert_equal Comment.where(post_id: post.id).order(:id), post.comments }
    end

    def test_limited_eager_with_order_on_own_table_and_has_many
      posts = Post.eager_load(:comments).where.not(comments: { id: nil }).order("posts.author_id", "comments.id DESC")
      ids = Comment.joins(:post).order("posts.author_id", "comments.id DESC").pluck(:post_id).uniq

      assert_equal ids.first(3), posts.limit(3).map(&:id)
      assert_equal ids[2, 3], posts.limit(3).offset(2).map(&:id)
    end

    def test_limited_eager_with_order_on_has_many_and_composite_primary_key
      orders = 3.times.map { |i| Cpk::Order.create!(id: [900 + i % 2, 9000 + i]) }
      titles = %w[a a c a b]
      [0, 0, 1, 1, 2].each_with_index do |order, i|
        Cpk::Book.create!(id: [990, 9000 + i], order: orders[order], title: "limited #{titles[i]}#{i}")
      end

      relation = Cpk::Order.eager_load(:books).where("cpk_books.title LIKE 'limited%'").order("cpk_books.title")

      assert_equal orders.values_at(0, 1), relation.limit(2).to_a
      assert_equal orders.values_at(1, 2), relation.limit(2).offset(1).to_a
    end
  end

  def test_limited_eager_with_numeric_in_association
    assert_equal(
      people(:david, :susan),
      Person.references(:number1_fans_people).merge(
        includes: [:readers, :primary_contact, :number1_fan],
        where: "number1_fans_people.first_name like 'M%'",
        order: "people.id", limit: 2, offset: 0
      ).to_a
    )
  end

  def test_polymorphic_type_condition
    post = Post.all.merge!(includes: :taggings).find(posts(:thinking).id)
    assert_includes post.taggings, taggings(:thinking_general)
    post = SpecialPost.all.merge!(includes: :taggings).find(posts(:thinking).id)
    assert_includes post.taggings, taggings(:thinking_general)
  end

  def test_eager_with_multiple_associations_with_same_table_has_many_and_habtm
    # Test regular association, association with conditions, association with
    # STI, and association with conditions assured not to be true
    post_types = [:posts, :other_posts, :special_posts]
    # test both has_many and has_and_belongs_to_many
    [Author, Category].each do |className|
      d1 = find_all_ordered(className)
      # test including all post types at once
      d2 = find_all_ordered(className, post_types)
      d1.each_index do |i|
        assert_equal(d1[i], d2[i])
        assert_equal_after_sort(d1[i].posts, d2[i].posts)
        post_types[1..-1].each do |post_type|
          # test including post_types together
          d3 = find_all_ordered(className, [:posts, post_type])
          assert_equal(d1[i], d3[i])
          assert_equal_after_sort(d1[i].posts, d3[i].posts)
          assert_equal_after_sort(d1[i].public_send(post_type), d2[i].public_send(post_type), d3[i].public_send(post_type))
        end
      end
    end
  end

  def test_eager_with_multiple_associations_with_same_table_has_one
    d1 = find_all_ordered(Firm)
    d2 = find_all_ordered(Firm, :account)
    d1.each_index do |i|
      assert_equal(d1[i], d2[i])
      if d1[i].account.nil?
        assert_nil(d2[i].account)
      else
        assert_equal(d1[i].account, d2[i].account)
      end
    end
  end

  def test_eager_with_multiple_associations_with_same_table_belongs_to
    firm_types = [:firm, :firm_with_basic_id, :firm_with_other_name, :firm_with_condition]
    d1 = find_all_ordered(Client)
    d2 = find_all_ordered(Client, firm_types)
    d1.each_index do |i|
      assert_equal(d1[i], d2[i])
      firm_types.each do |type|
        if (expected = d1[i].public_send(type)).nil?
          assert_nil(d2[i].public_send(type))
        else
          assert_equal(expected, d2[i].public_send(type))
        end
      end
    end
  end
  def test_eager_with_valid_association_as_string_not_symbol
    assert_nothing_raised { Post.all.merge!(includes: "comments").to_a }
  end

  def test_eager_with_floating_point_numbers
    assert_queries_count(2) do
      # Before changes, the floating-point numbers will be interpreted as table names and will cause this to run in one query
      Comment.all.merge!(where: "123.456 = 123.456", includes: :post).to_a
    end
  end

  def test_preconfigured_includes_with_belongs_to
    author = posts(:welcome).author_with_posts
    assert_no_queries { assert_equal 5, author.posts.size }
  end

  def test_preconfigured_includes_with_has_one
    comment = posts(:sti_comments).very_special_comment_with_post
    assert_no_queries { assert_equal posts(:sti_comments), comment.post }
  end

  def test_eager_association_with_scope_with_joins
    assert_nothing_raised do
      Post.includes(:very_special_comment_with_post_with_joins).to_a
    end
  end

  def test_preconfigured_includes_with_has_many
    posts = authors(:david).posts_with_comments
    one = posts.detect { |p| p.id == 1 }
    assert_no_queries do
      assert_equal 5, posts.size
      assert_equal 2, one.comments.size
    end
  end

  def test_preconfigured_includes_with_habtm
    posts = authors(:david).posts_with_categories
    one = posts.detect { |p| p.id == 1 }
    assert_no_queries do
      assert_equal 5, posts.size
      assert_equal 2, one.categories.size
    end
  end

  def test_preconfigured_includes_with_has_many_and_habtm
    posts = authors(:david).posts_with_comments_and_categories
    one = posts.detect { |p| p.id == 1 }
    assert_no_queries do
      assert_equal 5, posts.size
      assert_equal 2, one.comments.size
      assert_equal 2, one.categories.size
    end
  end

  def test_count_with_include
    assert_equal 3, authors(:david).posts_with_comments.where("length(comments.body) > 15").references(:comments).count
  end

  def test_association_loading_notification
    notification = assert_notification("instantiation.active_record", class_name: Developer.name) do
      Developer.all.merge!(includes: "projects", where: { "developers_projects.access_level" => 1 }, limit: 5).to_a.size
    end

    count = Developer.all.merge!(includes: "projects", where: { "developers_projects.access_level" => 1 }, limit: 5).to_a.size

    # eagerloaded row count should be greater than just developer count
    assert_operator notification.payload[:record_count], :>, count
  end

  def test_base_messages
    expected_payload = { record_count: Developer.all.to_a.count, class_name: Developer.name }
    assert_notification("instantiation.active_record", expected_payload) { Developer.all.to_a }
  end

  def test_load_with_sti_sharing_association
    assert_queries_count(2) do # should not do 1 query per subclass
      Comment.includes(:post).to_a
    end
  end

  def test_conditions_on_join_table_with_include_and_limit
    assert_equal 3, Developer.all.merge!(includes: "projects", where: { "developers_projects.access_level" => 1 }, limit: 5).to_a.size
  end

  def test_dont_create_temporary_active_record_instances
    Developer.instance_count = 0
    developers = Developer.all.merge!(includes: "projects", where: { "developers_projects.access_level" => 1 }, limit: 5).to_a
    assert_equal developers.count, Developer.instance_count
  end

  def test_order_on_join_table_with_include_and_limit
    assert_equal 5, Developer.all.merge!(includes: "projects", order: "developers_projects.joined_on DESC", limit: 5).to_a.size
  end

  def test_eager_loading_with_order_on_joined_table_preloads
    posts = assert_queries_count(2) do
      Post.all.merge!(joins: :comments, includes: :author, order: "comments.id DESC").to_a
    end
    assert_equal posts(:eager_other), posts[2]
    assert_equal authors(:mary), assert_no_queries { posts[2].author }
  end

  def test_eager_loading_with_conditions_on_joined_table_preloads
    posts = assert_queries_count(2) do
      Post.all.merge!(select: "distinct posts.*", includes: :author, joins: [:comments], where: "comments.body like 'Thank you%'", order: "posts.id").to_a
    end
    assert_equal [posts(:welcome)], posts
    assert_equal authors(:david), assert_no_queries { posts[0].author }

    posts = assert_queries_count(2) do
      Post.all.merge!(includes: :author, joins: { taggings: :tag }, where: "tags.name = 'General'", order: "posts.id").to_a
    end
    assert_equal posts(:welcome, :thinking), posts

    posts = assert_queries_count(2) do
      Post.all.merge!(includes: :author, joins: { taggings: { tag: :taggings } }, where: "taggings_tags.super_tag_id=2", order: "posts.id").to_a
    end
    assert_equal posts(:welcome, :thinking), posts
  end

  def test_preload_unscoped_and_scoped_has_many_through_on_the_same_through_association
    author = Author.create!(name: "Preload Test")
    Categorization.create!(author: author, post: posts(:thinking), category: categories(:general))
    Categorization.create!(author: author, post: posts(:welcome), category: categories(:technology))
    Categorization.create!(author: author, post: posts(:welcome), category: categories(:cooking))

    author_with_preloads = Author.preload(:categories, :categories_like_general).find(author.id)
    assert_equal 3, author_with_preloads.categories.size
    assert_equal [categories(:general)], author_with_preloads.categories_like_general

    author_with_preloads = Author.preload(:categories_like_general, :categories).find(author.id)
    assert_equal [categories(:general)], author_with_preloads.categories_like_general
    assert_equal 3, author_with_preloads.categories.size
  end

  def test_preload_scoped_has_many_through_reuses_eager_loaded_source_records
    author = Author.create!(name: "Preload Test")
    Categorization.create!(author: author, post: posts(:thinking), category: categories(:general))

    author_with_preloads = assert_queries_count(2) do
      Author.preload(:categories_like_general).find(author.id)
    end
    assert_no_queries do
      assert_equal [categories(:general)], author_with_preloads.categories_like_general
    end
  end

  def test_preload_scoped_has_many_through_without_conditions_reuses_loaded_source_records
    author = authors(:david)
    expected = author.unique_categorized_posts.to_a

    author_with_preloads = assert_queries_count(3) do
      Author.preload(:categorized_posts, :unique_categorized_posts).find(author.id)
    end
    assert_no_queries do
      assert_equal expected, author_with_preloads.unique_categorized_posts
    end
  end

  def test_preload_ordered_has_many_through_after_unordered_one_on_the_same_through_association
    author = Author.create!(name: "Preload Test")
    Categorization.create!(author: author, post: posts(:thinking), category: categories(:general))
    Categorization.create!(author: author, post: posts(:welcome), category: categories(:general))
    expected = [posts(:thinking), posts(:welcome)]

    author_with_preloads = Author.preload(:categorized_posts, :categorized_posts_desc).find(author.id)
    assert_equal expected, author_with_preloads.categorized_posts_desc
  end

  def test_preload_customized_has_many_through_after_uncustomized_one_on_the_same_through_association
    author = Author.create!(name: "Preload Test")
    Categorization.create!(author: author, post: posts(:welcome), category: categories(:general))
    Categorization.create!(author: author, post: posts(:authorless), category: categories(:general))

    %i[commented_categorized_posts readonly_categorized_posts first_categorized_posts].each do |association|
      expected = Author.preload(association).find(author.id).public_send(association).to_a
      preloaded = Author.preload(:categorized_posts, association).find(author.id).public_send(association)

      assert_equal expected, preloaded, association
      assert_equal expected.map(&:readonly?), preloaded.map(&:readonly?), association
    end
  end

  def test_preload_customized_nested_has_many_through_after_uncustomized_one_on_the_same_through_association
    %i[post_categories_desc readonly_post_categories].each do |association|
      expected = authors(:david).public_send(association).to_a
      preloaded = Author.preload(:post_categories, association).find(authors(:david).id).public_send(association)

      assert_equal expected, preloaded, association
      assert_equal expected.map(&:readonly?), preloaded.map(&:readonly?), association
    end
  end

  def test_preload_readonly_filtered_has_many_through
    Rating.create!(comment: comments(:greetings), value: 1)

    %i[readonly_welcome_post_comments readonly_plain_comment_ratings].each do |association|
      expected = authors(:david).public_send(association).sort_by(&:id)
      assert_not_empty expected, association

      preloaded = Author.preload(association).find(authors(:david).id).public_send(association).sort_by(&:id)

      assert_equal expected, preloaded, association
      preloaded.each { |record| assert_predicate record, :readonly?, association }
    end
  end

  def test_preload_filtered_has_many_through_a_nested_one_after_a_sibling
    Rating.create!(comment: comments(:greetings), value: 9)
    expected = authors(:david).good_ratings.to_a
    assert_not_empty expected

    assert_equal expected, Author.preload(:post_comment_ratings, :good_ratings).find(authors(:david).id).good_ratings
  end

  # The nested through's own conditions need its through table, so the source
  # records its through scope eager loads are reused rather than queried alone.
  def test_preload_filtered_has_many_through_a_nested_one_filtered_on_its_through_table
    Rating.create!(comment: comments(:greetings), value: 9)
    Rating.create!(comment: comments(:greetings), value: 1)
    expected = authors(:david).good_welcome_post_ratings.to_a
    assert_equal [9], expected.map(&:value)

    assert_equal expected, Author.preload(:good_welcome_post_ratings).find(authors(:david).id).good_welcome_post_ratings
  end

  # The nested through loads the comments with its own query, which loads their
  # ratings without the condition of the outer association.
  def test_preload_filtered_has_many_through_a_nested_one_loading_the_source_records
    Rating.create!(comment: comments(:greetings), value: 9)
    Rating.create!(comment: comments(:greetings), value: 1)

    %i[good_ratings_of_comments_with_preload good_ratings_of_comments_with_eager_load].each do |association|
      preloaded = Author.preload(association).find(authors(:david).id).public_send(association)
      assert_equal [9], preloaded.map(&:value), association
    end
  end

  def test_preload_has_many_through_with_fallback_order
    author = Author.create!(name: "Preload Test")
    [posts(:welcome), posts(:sti_post_and_comments), posts(:sti_comments), posts(:thinking)].each do |post|
      Categorization.create!(author: author, post: post, category: categories(:general))
    end
    expected = [posts(:sti_post_and_comments), posts(:sti_comments), posts(:thinking), posts(:welcome)]

    assert_equal expected, Author.preload(:categorized_posts_by_default_desc).find(author.id).categorized_posts_by_default_desc
    assert_equal expected, Author.preload(:categorized_posts, :categorized_posts_by_default_desc).find(author.id).categorized_posts_by_default_desc
    assert_equal expected.map(&:id), Author.preload(:categorized_posts_with_fallback_order_scope).find(author.id).categorized_posts_with_fallback_order_scope.map(&:id)

    expected = [posts(:sti_post_and_comments), posts(:sti_comments), posts(:welcome)]
    assert_equal expected, Author.preload(:popular_categorized_posts_by_default_desc).find(author.id).popular_categorized_posts_by_default_desc
    assert_equal expected, Author.preload(:popular_categorized_posts_reordered_by_default_desc).find(author.id).popular_categorized_posts_reordered_by_default_desc
  end

  def test_preload_has_many_through_with_fallback_order_keeps_the_explicit_order_of_the_through_association
    author = Author.create!(name: "Preload Test")
    expected = [posts(:welcome), posts(:sti_comments), posts(:thinking)]
    expected.each do |post|
      Categorization.create!(author: author, post: post, category: categories(:general))
    end

    assert_equal expected, author.ordered_categorized_posts_by_default_desc.to_a
    assert_equal expected, Author.preload(:ordered_categorized_posts_by_default_desc).find(author.id).ordered_categorized_posts_by_default_desc
  end

  def test_preload_has_many_through_a_source_scope_with_joins_and_conditions_loads_each_record_once
    post_class = Class.new(ActiveRecord::Base) do
      self.table_name = "posts"
      self.inheritance_column = nil
      def self.name; "Post"; end

      has_many :early_comments, -> { joins(:post).where("comments.id < 9") },
        class_name: "Comment", foreign_key: :post_id
      has_many :left_joined_comments, -> { left_joins(:post).where("comments.id < 9") },
        class_name: "Comment", foreign_key: :post_id
    end
    author_class = Class.new(ActiveRecord::Base) do
      self.table_name = "authors"
      def self.name; "Author"; end

      has_many :posts, anonymous_class: post_class, foreign_key: :author_id
      has_many :early_comments, through: :posts
      has_many :left_joined_comments, through: :posts
    end

    [:early_comments, :left_joined_comments].each do |association|
      expected = author_class.find(authors(:david).id).public_send(association).map(&:id).sort
      assert_predicate expected, :many?

      preloaded = author_class.preload(association).find(authors(:david).id)
      assert_equal expected, preloaded.public_send(association).map(&:id).sort, association
    end
  end

  def test_preload_has_many_through_scoped_with_joins_and_conditions_loads_only_the_matching_records
    joined = -> { joins(:category).where(categories: { name: "General" }).order(id: :desc) }
    left_joined = -> { left_joins(:category).where(categories: { name: "General" }).order(id: :desc) }

    author_class = Class.new(ActiveRecord::Base) do
      self.table_name = "authors"
      def self.name; "Author"; end

      has_many :posts, foreign_key: :author_id
      has_many :joined, joined, through: :posts, source: :standard_categorizations
      has_many :left_joined, left_joined, through: :posts, source: :standard_categorizations
      has_many :through_joined, through: :joined, source: :category
      has_many :through_left_joined, through: :left_joined, source: :category
    end
    organization_class = Class.new(ActiveRecord::Base) do
      self.table_name = "organizations"
      def self.name; "Organization"; end

      has_many :authors, anonymous_class: author_class, primary_key: :name, foreign_key: :organization_id
      has_many :posts, through: :authors
      has_many :joined, joined, through: :posts, source: :standard_categorizations
      has_many :left_joined, left_joined, through: :posts, source: :standard_categorizations
      has_many :author_joined, through: :authors, source: :joined
      has_many :author_left_joined, through: :authors, source: :left_joined
    end

    organization = organization_class.create!(name: "Preload Test")
    author = author_class.create!(name: "Preload Test", organization_id: organization.name)
    post = author.posts.create!(title: "Preload Test", body: "Preload Test")
    general, technology = categories(:general, :technology)
    first, _, last, _ = [general, technology, general, nil].map { |category| Categorization.create!(post: post, category: category) }

    {
      author => { joined: [last, first], left_joined: [last, first],
        through_joined: [general, general], through_left_joined: [general, general] },
      organization => { joined: [last, first], left_joined: [last, first],
        author_joined: [last, first], author_left_joined: [last, first] },
    }.each do |owner, associations|
      associations.each do |association, expected|
        assert_equal expected, owner.public_send(association).to_a, association
        assert_equal expected, owner.class.preload(association).find(owner.id).public_send(association).to_a, association
      end
    end
  end

  def test_preload_has_many_through_with_conditions_on_the_through_table_and_order_on_the_source_table
    author = Author.create!(name: "Preload Test")
    [categories(:technology), categories(:cooking), categories(:general)].each do |category|
      Categorization.create!(author: author, post: posts(:welcome), category: category, special: true)
    end
    expected = [categories(:cooking), categories(:general), categories(:technology)]

    assert_equal expected, author.special_categories_by_name.to_a
    assert_equal expected, Author.preload(:special_categories_by_name).find(author.id).special_categories_by_name
  end

  def test_preload_has_many_through_with_conditions_on_the_through_and_source_tables_and_order_on_the_source_table
    author = Author.create!(name: "Preload Test")
    [categories(:technology), categories(:cooking), categories(:general)].each do |category|
      Categorization.create!(author: author, post: posts(:welcome), category: category, special: true)
    end
    expected = [categories(:cooking), categories(:technology)]

    assert_equal expected, author.special_categories_except_general_by_name.to_a
    assert_equal expected, Author.preload(:special_categories_except_general_by_name).find(author.id).special_categories_except_general_by_name
  end

  def test_preload_has_many_through_with_source_type_ignores_other_types_in_loaded_through_records
    tag = tags(:general)
    expected = tag.tagged_posts.sort_by(&:id)
    assert tag.taggings.any? { |tagging| tagging.taggable_type == "FakeModel" }

    tag_with_preloads = assert_queries_count(3) do
      Tag.preload(:taggings, :tagged_posts).find(tag.id)
    end
    assert_no_queries do
      assert_equal expected, tag_with_preloads.tagged_posts.sort_by(&:id)
    end
  end

  def test_preload_has_one_through_with_symbol_source_type_and_loaded_through_record
    club = clubs(:moustache_club)
    expected = club.sponsored_member
    assert_not_nil expected

    club_with_preloads = Club.preload(:sponsor, :sponsored_member).find(club.id)
    assert_no_queries do
      assert_equal expected, club_with_preloads.sponsored_member
    end
  end

  def test_preload_has_many_through_with_source_type_and_conditions_ignores_loaded_source_records
    tag = tags(:blue)
    expected = tag.tagged_posts_by_bob.to_a
    assert_not_equal tag.tagged_posts.to_a, expected

    tag_with_preloads = Tag.preload(taggings: :taggable).preload(:tagged_posts_by_bob).find(tag.id)
    assert_no_queries do
      assert_equal expected, tag_with_preloads.tagged_posts_by_bob
    end
  end

  def test_preload_has_many_through_with_source_type_and_conditions_on_through_table
    tags = Tag.where(id: [tags(:misc).id, tags(:blue).id]).order(:id).to_a
    assert_equal [[], [posts(:misc_by_bob)]], tags.map { |tag| tag.second_tagged_posts.to_a }

    tags_with_preloads = Tag.where(id: tags.map(&:id)).order(:id)
    assert_queries_count(2) do
      assert_equal [[], [posts(:misc_by_bob)]], tags_with_preloads.preload(:second_tagged_posts).map { |tag| tag.second_tagged_posts.to_a }
    end
  end

  def test_preload_has_many_through_with_source_type_and_conditions_uses_primary_key_of_inverse
    author = Author.create!(name: "Author", author_code: "code")
    post = posts(:welcome)
    post.polymorphic_comments.create!(body: "plain", person: author)
    assert_equal [author], post.authors_of_plain_comments.to_a

    post = Post.preload(:authors_of_plain_comments).find(post.id)
    assert_no_queries do
      assert_equal [author], post.authors_of_plain_comments.to_a
    end
  end

  def test_preload_has_many_through_with_source_type_and_conditions_and_preload_in_scope
    post = posts(:misc_by_bob)
    expected = post.taggings.map { |tagging| [tagging.id, tagging.taggable] }.sort_by(&:first)
    assert_not_empty expected

    posts = Tag.preload(:second_tagged_posts_with_taggings).find(tags(:blue).id).second_tagged_posts_with_taggings.to_a
    assert_equal [post], posts
    assert_no_queries do
      assert_equal expected, posts.first.taggings.map { |tagging| [tagging.id, tagging.taggable] }.sort_by(&:first)
    end
  end

  def test_preload_has_many_through_with_source_type_and_conditions_on_through_and_source_tables_ignores_loaded_through_records
    tag = tags(:blue)
    expected = [posts(:misc_by_bob), posts(:other_by_bob)]
    assert_equal expected, tag.first_tagged_posts_by_bob.sort_by(&:id)

    tag_with_preloads = Tag.preload(taggings: :taggable).preload(:first_tagged_posts_by_bob).find(tag.id)
    assert_no_queries do
      assert_equal expected, tag_with_preloads.first_tagged_posts_by_bob.sort_by(&:id)
    end
  end

  def test_preload_has_many_through_with_disable_joins_and_conditions_ignores_loaded_source_records
    author = authors(:david)
    expected = author.no_joins_good_ratings.to_a
    assert_not_equal author.ratings.to_a, expected

    author_with_preloads = Author.preload(comments: :ratings).preload(:no_joins_good_ratings).find(author.id)
    assert_no_queries do
      assert_equal expected, author_with_preloads.no_joins_good_ratings
    end
  end

  def test_preload_has_many_with_association_condition_and_default_scope
    post = Post.create!(title: "Beaches", body: "I like beaches!")
    Reader.create! person: people(:david), post: post
    LazyReader.create! person: people(:susan), post: post

    assert_equal 1, post.lazy_readers.to_a.size
    assert_equal 2, post.lazy_readers_skimmers_or_not.to_a.size

    post_with_readers = Post.includes(:lazy_readers_skimmers_or_not).find(post.id)
    assert_equal 2, post_with_readers.lazy_readers_skimmers_or_not.to_a.size
  end

  def test_eager_loading_with_conditions_on_string_joined_table_preloads
    posts = assert_queries_count(2) do
      Post.all.merge!(select: "distinct posts.*", includes: :author, joins: "INNER JOIN comments on comments.post_id = posts.id", where: "comments.body like 'Thank you%'", order: "posts.id").to_a
    end
    assert_equal [posts(:welcome)], posts
    assert_equal authors(:david), assert_no_queries { posts[0].author }

    posts = assert_queries_count(2) do
      Post.all.merge!(select: "distinct posts.*", includes: :author, joins: ["INNER JOIN comments on comments.post_id = posts.id"], where: "comments.body like 'Thank you%'", order: "posts.id").to_a
    end
    assert_equal [posts(:welcome)], posts
    assert_equal authors(:david), assert_no_queries { posts[0].author }
  end

  def test_eager_loading_with_select_on_joined_table_preloads
    posts = assert_queries_count(2) do
      Post.all.merge!(select: "posts.*, authors.name as author_name", includes: :comments, joins: :author, order: "posts.id").to_a
    end
    assert_equal "David", posts[0].author_name
    assert_equal posts(:welcome).comments.sort_by(&:id), assert_no_queries { posts[0].comments.sort_by(&:id) }
  end

  def test_eager_loading_with_conditions_on_join_model_preloads
    authors = assert_queries_count(2) do
      Author.all.merge!(includes: :author_address, joins: :comments, where: "posts.title like 'Welcome%'").to_a
    end
    assert_equal authors(:david), authors[0]
    assert_equal author_addresses(:david_address), authors[0].author_address
  end

  def test_preload_belongs_to_uses_exclusive_scope
    people = Person.males.includes(:primary_contact).to_a
    assert_equal 2, people.length
    people.each do |person|
      assert_no_queries { assert_not_nil person.primary_contact }
      assert_equal Person.find(person.id).primary_contact, person.primary_contact
    end
  end

  def test_preload_has_many_uses_exclusive_scope
    people = Person.males.includes(:agents).to_a
    assert_equal 2, people.length
    people.each do |person|
      assert_equal Person.find(person.id).agents.sort_by(&:id), person.agents.sort_by(&:id)
    end
  end

  def test_preload_has_many_using_primary_key
    expected = Firm.first.clients_using_primary_key.sort_by(&:id)
    firm = Firm.includes(:clients_using_primary_key).first
    assert_no_queries do
      assert_equal expected, firm.clients_using_primary_key.sort_by(&:id)
    end
  end

  def test_preloading_has_many_without_selecting_the_owner_key
    firm = Firm.select(:id).preload(:clients_using_primary_key).find(companies(:first_firm).id)

    assert_no_queries { assert_empty firm.clients_using_primary_key }
  end

  # A scope that selects without the key the records are matched to their
  # owners by has it read beside them and kept out of the records.
  def test_preloading_a_scope_that_selects_without_the_key
    klass = Class.new(Author) do
      has_many :titles, -> { select(:title).order(:id) }, class_name: "Post", foreign_key: :author_id

      def self.name
        "Author"
      end
    end

    authors = klass.preload(:titles).order(:id).to_a
    assert_predicate authors.flat_map(&:titles), :any?

    authors.each do |author|
      assert_equal Post.where(author_id: author.id).order(:id).pluck(:title), author.titles.map(&:title)
      author.titles.each do |post|
        assert_raises(ActiveModel::MissingAttributeError) { post.author_id }
      end
    end
  end

  # One that names an expression is left alone: it may name the key already.
  def test_preloading_a_scope_that_selects_an_expression_without_the_key
    klass = Class.new(Author) do
      has_many :titles, -> { select("UPPER(posts.title) AS title").order(:id) },
        class_name: "Post", foreign_key: :author_id

      def self.name
        "Author"
      end
    end

    assert_empty klass.preload(:titles).order(:id).flat_map(&:titles)
  end

  def test_include_has_many_using_primary_key
    expected = Firm.find(1).clients_using_primary_key.sort_by(&:name)
    firm = Firm.all.merge!(includes: :clients_using_primary_key, order: "clients_using_primary_keys_companies.name").find(1)
    assert_no_queries do
      assert_equal expected, firm.clients_using_primary_key
    end
  end

  def test_preload_has_one_using_primary_key
    expected = accounts(:signals37)
    firm = Firm.all.merge!(includes: :account_using_primary_key, order: "companies.id").first
    assert_no_queries do
      assert_equal expected, firm.account_using_primary_key
    end
  end

  def test_include_has_one_using_primary_key
    expected = accounts(:signals37)
    firm = Firm.all.merge!(includes: :account_using_primary_key, order: "accounts.id").to_a.detect { |f| f.id == 1 }
    assert_no_queries do
      assert_equal expected, firm.account_using_primary_key
    end
  end

  def test_preloading_empty_belongs_to
    c = Client.create!(name: "Foo", client_of: Company.maximum(:id) + 1)

    client = assert_queries_count(2) { Client.preload(:firm).find(c.id) }
    assert_no_queries { assert_nil client.firm }
    assert_equal c.client_of, client.client_of
  end

  def test_preloading_empty_belongs_to_polymorphic
    t = Tagging.create!(taggable_type: "Post", taggable_id: Post.maximum(:id) + 1, tag: tags(:general))

    tagging = assert_queries_count(2) { Tagging.preload(:taggable).find(t.id) }
    assert_no_queries { assert_nil tagging.taggable }
    assert_equal t.taggable_id, tagging.taggable_id
  end

  def test_preloading_through_empty_belongs_to
    c = Client.create!(name: "Foo", client_of: Company.maximum(:id) + 1)

    client = assert_queries_count(2) { Client.preload(:accounts).find(c.id) }
    assert_no_queries { assert_predicate client.accounts, :empty? }
  end

  def test_preloading_has_many_through_with_distinct
    mary = Author.includes(:unique_categorized_posts).where(id: authors(:mary).id).first
    assert_equal 1, mary.unique_categorized_posts.length
    assert_equal 1, mary.unique_categorized_post_ids.length
  end

  def test_preloading_has_one_using_reorder
    klass = Class.new(ActiveRecord::Base) do
      def self.name; "TempAuthor"; end
      self.table_name = "authors"
      has_one :post, class_name: "PostWithDefaultScope", foreign_key: :author_id
      has_one :reordered_post, -> { reorder(title: :desc) }, class_name: "PostWithDefaultScope", foreign_key: :author_id
    end

    author = klass.first
    # PRECONDITION: make sure ordering results in different results
    assert_not_equal author.post, author.reordered_post

    preloaded_reordered_post = klass.preload(:reordered_post).first.reordered_post

    assert_equal author.reordered_post, preloaded_reordered_post
    assert_equal Post.order(title: :desc).first.title, preloaded_reordered_post.title
  end

  def test_preloading_polymorphic_with_custom_foreign_type
    sponsor = sponsors(:moustache_club_sponsor_for_groucho)
    groucho = members(:groucho)

    sponsor = assert_queries_count(2) {
      Sponsor.includes(:thing).where(id: sponsor.id).first
    }
    assert_no_queries { assert_equal groucho, sponsor.thing }
  end

  def test_joins_with_includes_should_preload_via_joins
    post = assert_queries_count(1) { Post.includes(:comments).joins(:comments).order("posts.id desc").to_a.first }

    assert_no_queries do
      assert_not_equal 0, post.comments.to_a.count
    end
  end

  def test_join_eager_with_empty_order_should_generate_valid_sql
    assert_nothing_raised do
      Post.includes(:comments).order("").where(comments: { body: "Thank you for the welcome" }).first
    end
  end

  def test_deep_including_through_habtm
    # warm up habtm cache
    posts = Post.all.merge!(includes: { categories: :categorizations }, order: "posts.id").to_a
    posts[0].categories[0].categorizations.length

    posts = Post.all.merge!(includes: { categories: :categorizations }, order: "posts.id").to_a
    assert_no_queries { assert_equal 2, posts[0].categories.sort_by(&:id)[0].categorizations.length }
    assert_no_queries { assert_equal 1, posts[0].categories.sort_by(&:id)[1].categorizations.length }
    assert_no_queries { assert_equal 2, posts[1].categories[0].categorizations.length }
  end

  def test_eager_load_multiple_associations_with_references
    mentor = Mentor.create!(name: "Barış Can DAYLIK")
    developer = Developer.create!(name: "Mehmet Emin İNAÇ", mentor: mentor)
    Contract.create!(developer: developer)
    project = Project.create!(name: "VNGRS", mentor: mentor)
    project.developers << developer
    projects = Project.references(:mentors).includes(mentor: { developers: :contracts }, developers: :contracts)
    assert_equal projects.last.mentor.developers.first.contracts, projects.last.developers.last.contracts
  end

  def test_preloading_has_many_through_with_custom_scope
    project = Project.includes(:developers_named_david_with_hash_conditions).find(projects(:active_record).id)
    assert_equal [developers(:david)], project.developers_named_david_with_hash_conditions
  end

  test "scoping with a circular preload" do
    assert_equal Comment.find(1), Comment.preload(post: :comments).scoping { Comment.find(1) }
  end

  test "circular preload does not modify unscoped" do
    expected = FirstPost.unscoped.find(2)
    FirstPost.preload(comments: :first_post).find(1)
    assert_equal expected, FirstPost.unscoped.find(2)
  end

  test "belongs_to association ignores the scoping" do
    post = Comment.find(1).post

    Post.where("1=0").scoping do
      assert_equal post, Comment.find(1).post
      assert_equal post, Comment.preload(:post).find(1).post
      assert_equal post, Comment.eager_load(:post).find(1).post
    end
  end

  test "has_many association ignores the scoping" do
    comments = Post.find(1).comments.to_a

    Comment.where("1=0").scoping do
      assert_equal_unordered comments, Post.find(1).comments
      assert_equal_unordered comments, Post.preload(:comments).find(1).comments
      assert_equal_unordered comments, Post.eager_load(:comments).find(1).comments
    end
  end

  test "deep preload" do
    post = Post.preload(author: :posts, comments: :post).first

    assert_predicate post.author.association(:posts), :loaded?
    assert_predicate post.comments.first.association(:post), :loaded?
  end

  test "preloading does not cache has many association subset when preloaded with a through association" do
    author = Author.includes(:comments_with_order_and_conditions, :posts).first
    assert_no_queries { assert_equal 2, author.comments_with_order_and_conditions.size }
    assert_no_queries { assert_equal 5, author.posts.size, "should not cache a subset of the association" }
  end

  test "preloading a scoped through association does not cache the filtered subset on the inverse of its records" do
    post = posts(:welcome)
    post.comments.create!(body: "Not matching")

    author = Author.preload(:comments_with_order_and_conditions).find(authors(:david).id)
    comment = author.comments_with_order_and_conditions.find { |c| c.post_id == post.id }

    assert_equal post.comments.ids.sort, comment.post.comments.map(&:id).sort

    author = Author.preload(comments_with_order_and_conditions: { post: :comments }).find(authors(:david).id)
    comment = author.comments_with_order_and_conditions.find { |c| c.post_id == post.id }

    assert_equal post.comments.ids.sort, comment.post.comments.map(&:id).sort
  end

  test "preloading a through association with conditions only on the records in between keeps the source records on them" do
    [Author.all, Author.strict_loading].each do |relation|
      author = relation.preload(:comments_with_preload).find(authors(:david).id)
      comments = author.comments_with_preload.select { |comment| comment.post_id == posts(:welcome).id }
      assert_not_empty comments

      assert_no_queries do
        comments.each { |comment| assert_equal comments.sort_by(&:id), comment.post.comments.sort_by(&:id) }
      end
    end
  end

  test "preloading a nested scoped through association keeps the source records preloaded on the records in between" do
    author = Author.preload(:good_welcome_post_ratings, welcome_post_comments: :ratings).find(authors(:david).id)

    assert_not_empty author.welcome_post_comments
    assert(author.welcome_post_comments.all? { |comment| comment.association(:ratings).loaded? })
  end

  test "preloading a loaded scoped through association again runs no query" do
    author = Author.preload(:comments_with_order_and_conditions).find(authors(:david).id)

    assert_no_queries do
      ActiveRecord::Associations::Preloader.new(records: [author], associations: :comments_with_order_and_conditions).call
    end
  end

  test "preloading a through association twice does not reset it" do
    members = Member.includes(current_membership: :club).includes(:club).to_a
    assert_no_queries {
      assert_equal 3, members.map(&:current_membership).map(&:club).size
    }
  end

  test "works in combination with order(:symbol) and reorder(:symbol)" do
    author = Author.includes(:posts).references(:posts).order(:name).find_by("posts.title IS NOT NULL")
    assert_equal authors(:bob), author

    author = Author.includes(:posts).references(:posts).reorder(:name).find_by("posts.title IS NOT NULL")
    assert_equal authors(:bob), author
  end

  test "preloading with a polymorphic association and using the existential predicate but also using a select" do
    assert_equal authors(:david), authors(:david).essays.includes(:writer).first.writer

    assert_nothing_raised do
      authors(:david).essays.includes(:writer).select(:name).any?
    end
  end

  test "preloading the same association twice works" do
    Member.create!
    members = Member.preload(:current_membership).includes(current_membership: :club).all.to_a
    assert_no_queries {
      members_with_membership = members.select(&:current_membership)
      assert_equal 3, members_with_membership.map(&:current_membership).map(&:club).size
    }
  end

  test "preloading with a polymorphic association and using the existential predicate" do
    assert_equal authors(:david), authors(:david).essays.includes(:writer).first.writer

    assert_nothing_raised do
      authors(:david).essays.includes(:writer).any?
      authors(:david).essays.includes(:writer).exists?
      authors(:david).essays.includes(:owner).where("name IS NOT NULL").exists?
    end
  end

  test "preloading associations with string joins and order references" do
    author = assert_queries_count(2) {
      Author.includes(:posts).joins("LEFT JOIN posts ON posts.author_id = authors.id").order("posts.title DESC").first
    }
    assert_no_queries {
      assert_equal 5, author.posts.size
    }
  end

  test "including associations with where.not adds implicit references" do
    author = assert_queries_count(2) {
      Author.includes(:posts).where.not(posts: { title: "Welcome to the weblog" }).last
    }

    assert_no_queries {
      assert_equal 2, author.posts.size
    }
  end

  test "including association based on sql condition and no database column" do
    assert_equal pets(:parrot), Owner.including_last_pet.first.last_pet
  end

  test "preloading of instance dependent associations is supported" do
    authors = Author.preload(:posts_with_signature).to_a
    assert_not authors.empty?
    authors.each do |author|
      assert_predicate author.posts_with_signature, :loaded?
    end
  end

  test "eager loading of instance dependent associations is not supported" do
    message = "association scope 'posts_with_signature' is"
    error = assert_raises(ArgumentError) do
      Author.eager_load(:posts_with_signature).to_a
    end
    assert_match message, error.message
  end

  test "preloading of optional instance dependent associations is supported" do
    authors = Author.includes(:posts_mentioning_author).to_a
    assert_not authors.empty?
    authors.each do |author|
      assert_predicate author.posts_mentioning_author, :loaded?
    end
  end

  test "eager loading of optional instance dependent associations is not supported" do
    message = "association scope 'posts_mentioning_author' is"
    error = assert_raises(ArgumentError) do
      Author.eager_load(:posts_mentioning_author).to_a
    end
    assert_match message, error.message
  end

  test "preload with invalid argument" do
    exception = assert_raises(ArgumentError) do
      Author.preload(10).to_a
    end
    assert_match(/Association names must be Symbol or String, got: Integer/, exception.message)

    exception = assert_raises(ActiveRecord::AssociationNotFoundError) do
      Author.preload(:does_not_exists).to_a
    end
    assert_match(/Association named 'does_not_exists' was not found on Author; perhaps you misspelled it\?/, exception.message)
  end

  test "associations with extensions are not instance dependent" do
    assert_nothing_raised do
      Author.includes(:posts_with_extension).to_a
    end
  end

  test "including associations with extensions and an instance dependent scope is supported" do
    authors = Author.includes(:posts_with_extension_and_instance).to_a
    assert_not authors.empty?
    authors.each do |author|
      assert_predicate author.posts_with_extension_and_instance, :loaded?
    end
  end

  test "preloading readonly association" do
    # has-one
    firm = Firm.where(id: "1").preload(:readonly_account).first!
    assert_true firm.readonly_account.readonly?

    # has_and_belongs_to_many
    project = Project.where(id: "2").preload(:readonly_developers).first!
    assert_true project.readonly_developers.first.readonly?

    # has-many :through
    david = Author.where(id: "1").preload(:readonly_comments).first!
    assert_true david.readonly_comments.first.readonly?
  end

  test "eager-loading non-readonly association" do
    # has_one
    firm = Firm.where(id: "1").eager_load(:account).first!
    assert_false firm.account.readonly?

    # has_and_belongs_to_many
    project = Project.where(id: "2").eager_load(:developers).first!
    assert_false project.developers.first.readonly?

    # has_many :through
    david = Author.where(id: "1").eager_load(:comments).first!
    assert_false david.comments.first.readonly?

    # belongs_to
    post = Post.where(id: "1").eager_load(:author).first!
    assert_false post.author.readonly?
  end

  test "eager-loading readonly association" do
    # has-one
    firm = Firm.where(id: "1").eager_load(:readonly_account).first!
    assert_true firm.readonly_account.readonly?

    # has_and_belongs_to_many
    project = Project.where(id: "2").eager_load(:readonly_developers).first!
    assert_true project.readonly_developers.first.readonly?

    # has-many :through
    david = Author.where(id: "1").eager_load(:readonly_comments).first!
    assert_true david.readonly_comments.first.readonly?

    # belongs_to
    post = Post.where(id: "1").eager_load(:readonly_author).first!
    assert_true post.readonly_author.readonly?
  end

  test "preloading a polymorphic association with references to the associated table" do
    post = Post.includes(:tags).references(:tags).where("tags.name = ?", "General").first
    assert_equal posts(:welcome), post
  end

  test "eager-loading a polymorphic association with references to the associated table" do
    post = Post.eager_load(:tags).where("tags.name = ?", "General").first
    assert_equal posts(:welcome), post
  end

  test "eager-loading with a polymorphic association won't work consistently" do
    assert_raise(ActiveRecord::EagerLoadPolymorphicError) { authors(:david).essays.eager_load(:writer).to_a }
    assert_raise(ActiveRecord::EagerLoadPolymorphicError) { authors(:david).essays.eager_load(:writer).count }
    assert_raise(ActiveRecord::EagerLoadPolymorphicError) { authors(:david).essays.eager_load(:writer).exists? }
  end

  # CollectionProxy#reader is expensive, so the preloader avoids calling it.
  test "preloading has_many_through association avoids calling association.reader" do
    assert_not_called_on_instance_of(ActiveRecord::Associations::HasManyAssociation, :reader) do
      Author.preload(:readonly_comments).first!
    end
  end

  test "preloading through a polymorphic association doesn't require the association to exist" do
    sponsors = []
    assert_queries_count 5 do
      sponsors = Sponsor.where(sponsorable_id: 1).preload(sponsorable: [:post, :membership]).to_a
    end
    # check the preload worked
    assert_queries_count 0 do
      sponsors.map(&:sponsorable).map { |s| s.respond_to?(:posts) ? s.post.author : s.membership }
    end
  end

  test "preloading a regular association through a polymorphic association doesn't require the association to exist on all types" do
    sponsors = []
    assert_queries_count 6 do
      sponsors = Sponsor.where(sponsorable_id: 1).preload(sponsorable: [{ post: :first_comment }, :membership]).to_a
    end
    # check the preload worked
    assert_queries_count 0 do
      sponsors.map(&:sponsorable).map { |s| s.respond_to?(:posts) ? s.post.author : s.membership }
    end
  end

  test "preloading a regular association with a typo through a polymorphic association still raises" do
    # this test contains an intentional typo of first -> fist
    assert_raises(ActiveRecord::AssociationNotFoundError) do
      Sponsor.where(sponsorable_id: 1).preload(sponsorable: [{ post: :fist_comment }, :membership]).to_a
    end
  end

  test "preloading belongs_to association associated by a composite query_constraints" do
    blog_ids = [sharded_blogs(:sharded_blog_one).id, sharded_blogs(:sharded_blog_two).id]
    posts = Sharded::BlogPost.where(blog_id: blog_ids).includes(:comments).to_a
    assert posts.all? { |post| post.comments.loaded? }

    post = posts.find { |post| post.id == sharded_blog_posts(:great_post_blog_one).id }
    expected_comments = Sharded::Comment.where(blog_id: post.blog_id, blog_post_id: post.id).to_a
    assert_equal(post.comments.sort, expected_comments.sort)
  end

  test "preloading belongs_to association SQL" do
    blog_ids = [sharded_blogs(:sharded_blog_one).id, sharded_blogs(:sharded_blog_two).id]
    posts = Sharded::BlogPost.where(blog_id: blog_ids).includes(:comments)

    sql = capture_sql do
      comments_collection = posts.map(&:comments)
      assert_equal 3, comments_collection.size
    end.last

    quoted_blog_id = Regexp.escape(quote_table_name("sharded_comments.blog_id"))
    quoted_blog_post_id = Regexp.escape(quote_table_name("sharded_comments.blog_post_id"))
    assert_match(/WHERE #{quoted_blog_id} IN \(.+\) AND #{quoted_blog_post_id} IN \(.+\)/, sql)
  end

  test "preloading has_many association associated by a composite query_constraints" do
    blog_ids = [sharded_blogs(:sharded_blog_one).id, sharded_blogs(:sharded_blog_two).id]
    comments = Sharded::Comment.where(blog_id: blog_ids).includes(:blog_post).to_a
    assert comments.all? { |comment| comment.association(:blog_post).loaded? }

    comment = comments.find { |comment| comment.id == sharded_comments(:great_comment_blog_post_one).id }
    assert_equal(comment.blog_post, sharded_blog_posts(:great_post_blog_one))
  end

  test "preloading has_many through association associated by a composite query_constraints" do
    blog_ids = [sharded_blogs(:sharded_blog_one).id, sharded_blogs(:sharded_blog_two).id]
    blog_posts = Sharded::BlogPost.where(blog_id: blog_ids).includes(:tags).to_a
    assert blog_posts.all? { |post| post.association(:tags).loaded? }

    expected_blog_post = sharded_blog_posts(:great_post_blog_one)
    expected_tag_ids = Sharded::BlogPostTag
      .where(blog_id: expected_blog_post.blog_id, blog_post_id: expected_blog_post.id)
      .pluck(:tag_id)

    assert_not_empty(expected_tag_ids)

    blog_post = blog_posts.find { |post| post.id == expected_blog_post.id }

    assert_equal(expected_tag_ids.sort, blog_post.tags.map(&:id).sort)
  end

  test "preloading belongs_to CPK model with one of the keys being shared between models" do
    post1 = Cpk::Post.create!(title: "post1", author: "the_same_author")
    Cpk::Comment.create!(post: post1, text: "great post1!")

    post2 = Cpk::Post.create!(title: "post2", author: "the_same_author")
    Cpk::Comment.create!(post: post2, text: "great post2!")

    comments = Cpk::Comment.eager_load(:post).to_a
    expected = {
      "great post1!" => "post1",
      "great post2!" => "post2"
    }

    actual = comments.each_with_object({}) do |comment, hash|
      hash[comment.text] = comment.post.title
    end

    assert_equal expected, actual
  end

  test "preloading belongs_to with cpk" do
    order = Cpk::Order.create!(shop_id: 2)
    order_agreement = Cpk::OrderAgreement.create!(order: order)
    assert_equal order, Cpk::OrderAgreement.eager_load(:order).find_by(id: order_agreement.id).order
  end

  test "preloading has_many with cpk" do
    order_1 = Cpk::Order.create!(shop_id: 200)
    order_2 = Cpk::Order.create!(shop_id: 300)
    agreement_1 = order_1.order_agreements.create!(signature: "A")
    agreement_2 = order_1.order_agreements.create!(signature: "Z")
    agreement_3 = order_2.order_agreements.create!(signature: "A")
    agreement_4 = order_2.order_agreements.create!(signature: "Z")

    relation = Cpk::Order.where(shop_id: [200, 300]).eager_load(:order_agreements)
    results = relation.to_a.sort_by(&:shop_id)

    assert_equal [order_1, order_2], results
    assert_equal [agreement_1, agreement_2], results.first.order_agreements.sort_by(&:signature)
    assert_equal [agreement_3, agreement_4], results.last.order_agreements.sort_by(&:signature)
  end

  test "preloading has_many with cpk and explicit select" do
    order = Cpk::Order.create!(shop_id: 200)
    agreement = order.order_agreements.create!(signature: "A")

    relation = Cpk::Order.where(id: order.id).eager_load(:order_agreements).select("cpk_orders.status")
    loaded_order = relation.to_a.first

    assert_equal order, loaded_order
    assert_equal [agreement], loaded_order.order_agreements
  end

  # Both of a composite key's columns are read beside the records.
  test "preloading has_many with cpk and a scope that selects without the key" do
    klass = Class.new(Cpk::Order) do
      has_many :titles, -> { select(:title).order(:id) }, class_name: "Cpk::Book",
        foreign_key: [:shop_id, :order_id]

      def self.name
        "Cpk::Order"
      end
    end

    order = klass.create!(shop_id: 400)
    order.books.create!(id: [400, 1], title: "One")
    order.books.create!(id: [400, 2], title: "Two")

    loaded = klass.where(shop_id: 400).preload(:titles).to_a.first

    assert_equal ["One", "Two"], loaded.titles.map(&:title)
    assert_raises(ActiveModel::MissingAttributeError) { loaded.titles.first.order_id }
  end

  test "preloading has_one with cpk" do
    order = Cpk::Order.create!(shop_id: 2)
    book = Cpk::Book.create!(order: order, id: [1, 3])
    assert_equal book, Cpk::Order.eager_load(:book).find_by(id: order.id).book
  end

  test "eager loading has_many with limit and offset with cpk" do
    books = create_cpk_books_with_chapters
    relation = Cpk::Book.where(author_id: [900, 901]).eager_load(:chapters).order(:author_id, :id)

    assert_equal books.first(4), relation.limit(4).to_a
    assert_equal books.last(2), relation.limit(4).offset(4).to_a
    assert_equal 2, relation.limit(4).first.chapters.size
    assert_equal 4, relation.limit(4).count
  end

  test "eager loading has_many with limit with cpk matches ids of the same author in one list" do
    create_cpk_books_with_chapters
    relation = Cpk::Book.where(author_id: [900, 901]).eager_load(:chapters).order(:author_id, :id)

    assert_equal 0, capture_sql { relation.limit(3).to_a }.last.scan(" OR ").size
    assert_equal 1, capture_sql { relation.limit(6).to_a }.last.scan(" OR ").size
  end

  test "updating and deleting eager loaded has_many with limit with cpk" do
    create_cpk_books_with_chapters
    books = Cpk::Book.where(author_id: [900, 901])

    assert_equal 5, books.eager_load(:chapters).limit(5).update_all(title: "updated")
    assert_equal 5, books.where(title: "updated").count
    assert_equal 5, books.eager_load(:chapters).limit(5).delete_all
    assert_equal 1, books.count
  end

  def test_limited_ids_query_leaves_out_unreferenced_joins
    relation = Post.eager_load(:comments, taggings: :tag).where(author_id: 1).order(:title, :id).limit(2)
    expected = Post.where(author_id: 1).order(:title, :id).limit(2).to_a

    ids_sql, load_sql = capture_sql { assert_equal expected, relation.to_a }

    assert_no_match(/JOIN|DISTINCT/, ids_sql)
    assert_equal ["comments", "taggings", "tags"], left_joined_tables(load_sql)
  end

  def test_limited_ids_query_leaves_out_unreferenced_joins_with_distinct
    relation = Post.eager_load(:comments, :taggings).distinct.order(:title, :id).limit(2)

    ids_sql = limited_ids_sql(relation) { |posts| assert_equal Post.order(:title, :id).limit(2).to_a, posts }

    assert_no_match(/JOIN|DISTINCT/, ids_sql)
  end

  def test_limited_ids_query_keeps_distinct_with_a_from_clause_that_repeats_records
    repeated = Post.joins(:comments)
    relation = Post.from(repeated, :posts).eager_load(:taggings).order(:id).limit(2)

    ids_sql = limited_ids_sql(relation) { |posts| assert_equal repeated.distinct.order(:id).limit(2).to_a, posts }

    assert_match(/DISTINCT/, ids_sql)
    assert_equal ["taggings"], left_joined_tables(ids_sql)
  end

  def test_limited_ids_query_keeps_every_join_when_conditions_reference_one
    relation = Post.eager_load(:comments, :taggings).where(comments: { body: "Thank you for the welcome" }).order(:id).limit(2)

    ids_sql = limited_ids_sql(relation) { |posts| assert_equal [posts(:welcome)], posts }

    assert_equal ["comments", "taggings"], left_joined_tables(ids_sql)
  end

  def test_limited_ids_query_keeps_every_join_when_order_references_one
    relation = Post.eager_load(:comments, :taggings).order(Comment.arel_table[:id].desc, :id).limit(2)

    assert_equal ["comments", "taggings"], left_joined_tables(limited_ids_sql(relation))
  end

  def test_limited_ids_query_keeps_every_join_when_conditions_reference_an_alias
    first_posts = Post.arel_table.alias("first_posts_comments")
    relation = Comment.eager_load(:post, :first_post).where(first_posts[:id].not_eq(nil)).order(:id).limit(2)

    assert_equal ["posts", "posts"], left_joined_tables(limited_ids_sql(relation))
  end

  def test_limited_ids_query_keeps_every_join_with_lock
    relation = Post.eager_load(:comments).order(:id).limit(2).lock

    # PostgreSQL refuses to lock the rows of a `DISTINCT` query.
    assert_equal ["comments"], left_joined_tables(limited_ids_sql(relation))
  end unless current_adapter?(:PostgreSQLAdapter)

  def test_limited_ids_query_keeps_every_join_with_an_inner_join
    relation = Post.joins(:author).eager_load(:comments).order(:id).limit(2)

    ids_sql = limited_ids_sql(relation)

    assert_match(/INNER JOIN/, ids_sql)
    assert_equal ["comments"], left_joined_tables(ids_sql)
  end

  def test_limited_ids_query_leaves_out_an_inner_join_of_an_association_scope
    author = Author.create!(name: "Without categorizations")
    authors = Author.eager_load(:general_categorizations).order(id: :desc)

    ids_sql = limited_ids_sql(authors.limit(1)) { |records| assert_equal [author], records }

    assert_no_match(/JOIN/, ids_sql)
  end

  def test_limited_ids_query_keeps_every_join_with_sql_strings
    posts = Post.eager_load(:comments, :taggings).order(:id).limit(2)

    [
      posts.where("comments.id IS NOT NULL"),
      posts.where("comments.id > ?", 0),
      posts.reorder(Arel.sql("comments.id")),
      posts.joins("INNER JOIN authors ON authors.id = posts.author_id AND comments.id IS NOT NULL"),
    ].each do |relation|
      assert_equal ["comments", "taggings"], left_joined_tables(limited_ids_sql(relation))
    end
  end

  def test_limited_ids_query_leaves_out_unreferenced_joins_with_sql_strings_of_own_columns
    ["title", "posts.title DESC", "title, posts.id DESC", Arel.sql("title").desc].each do |order|
      relation = Post.eager_load(:comments, :taggings).order(order).limit(2)

      assert_no_match(/JOIN/, limited_ids_sql(relation) { |posts| assert_equal Post.order(order).limit(2).to_a, posts })
    end
  end

  def test_limited_ids_query_keeps_every_join_with_orders_it_cannot_tell_the_table_of
    ["ABS(children_count)", "COALESCE(children_count, 0), title", "title, 1", "posts.title, ABS(children_count)"].each do |order|
      relation = Post.eager_load(:comments, :taggings).order(Arel.sql(order)).limit(2)

      assert_equal ["comments", "taggings"], left_joined_tables(limited_ids_sql(relation))
    end
  end

  def test_limited_ids_query_leaves_out_unreferenced_joins_with_conditions_on_own_columns
    posts = Post.eager_load(:comments, :taggings).order(:id).limit(2)

    [
      posts.where(author_id: 1),
      posts.where(author_id: [1, 2]),
      posts.where(author_id: [1, nil]),
      posts.where(author_id: 1..2),
      posts.where(id: 2..),
      posts.where.not(author_id: 1),
      posts.where.not(author_id: 1, title: "x"),
      posts.where(author_id: 1).or(posts.where(title: nil)),
      posts.where(Post.arel_table[:id].between(1..4)),
      posts.where(Post.arel_table[:title].matches("%o%")),
      posts.where(Post.arel_table[:title].lower.matches("%o%")),
      posts.where(Post.arel_table[:id].gteq(Post.arel_table[:author_id])),
    ].each do |relation|
      expected = relation.except(:eager_load).to_a

      assert_empty left_joined_tables(limited_ids_sql(relation) { |records| assert_equal expected, records })
    end
  end

  def test_limited_ids_query_leaves_out_unreferenced_joins_with_composite_primary_key_conditions
    ids = create_cpk_books_with_chapters.map(&:id)
    books = Cpk::Book.eager_load(:chapters).where([:author_id, :id] => ids.last(4)).order(:author_id, :id).limit(2)

    ids_sql = limited_ids_sql(books) { |records| assert_equal ids.last(4).first(2), records.map(&:id) }

    assert_empty left_joined_tables(ids_sql)
  end

  def test_limited_ids_query_keeps_every_join_with_other_conditions_on_own_columns
    comments = Comment.arel_table
    ratings = Rating.where(Rating.arel_table[:comment_id].eq(comments[:id]))
    posts = Post.eager_load(:comments, :taggings).order(:id).limit(2)

    [
      posts.where(Post.arel_table[:id].eq(comments[:post_id])),
      posts.where(Post.arel_table[:id].lt(comments[:id])),
      posts.where(Post.arel_table[:id].in([1, comments[:post_id]])),
      posts.where(Post.arel_table[:id].in(Arel.sql("SELECT comments.post_id"))),
      posts.where(author_id: 1).or(posts.where(comments: { id: 1 })),
      posts.where(ratings.arel.exists),
      posts.where(author_id: Author.where(name: "David").select(:id)),
    ].each do |relation|
      assert_equal ["comments", "taggings"], left_joined_tables(limited_ids_sql(relation))
    end
  end

  def test_limited_ids_query_without_unreferenced_joins_applies_offset
    ids = Post.order(:id).offset(1).limit(3).ids

    assert_equal ids, Post.eager_load(:comments).order(:id).offset(1).limit(3).map(&:id)
    assert_equal 3, Post.eager_load(:comments).order(:id).offset(1).limit(3).count
  end

  private
    def limited_ids_sql(relation)
      records = nil
      sql = capture_sql { records = relation.to_a }
      yield records if block_given?
      sql.first
    end

    def left_joined_tables(sql)
      sql.scan(/LEFT OUTER JOIN [`"]?(\w+)/).flatten
    end

    def create_cpk_books_with_chapters
      [[900, 1], [900, 2], [900, 3], [901, 1], [901, 2], [901, 3]].each_with_index.map do |id, index|
        book = Cpk::Book.create!(id: id)
        2.times { |i| Cpk::Chapter.create!(id: [id.first, 9000 + index * 2 + i], book: book) }
        book
      end
    end

    def find_all_ordered(klass, include = nil)
      klass.order("#{klass.table_name}.#{klass.primary_key}").includes(include).to_a
    end

    # Eager includes of has many and habtm associations aren't necessarily sorted in the same way
    def assert_equal_after_sort(item1, item2, item3 = nil)
      assert_equal(item1.sort { |a, b| a.id <=> b.id }, item2.sort { |a, b| a.id <=> b.id })
      assert_equal(item3.sort { |a, b| a.id <=> b.id }, item2.sort { |a, b| a.id <=> b.id }) if item3
    end
end
