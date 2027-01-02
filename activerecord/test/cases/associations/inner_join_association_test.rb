# frozen_string_literal: true

require "cases/helper"
require "models/post"
require "models/comment"
require "models/author"
require "models/essay"
require "models/category"
require "models/categorization"
require "models/person"
require "models/tagging"
require "models/tag"
require "models/sharded/blog_post"
require "models/sharded/comment"
require "models/friendship"
require "models/reference"
require "models/job"
require "models/item"
require "models/user"

class InnerJoinAssociationTest < ActiveRecord::TestCase
  fixtures :authors, :author_addresses, :author_favorites, :essays, :posts, :comments, :categories, :categories_posts, :categorizations,
           :taggings, :tags, :people, :sharded_comments, :sharded_blog_posts, :items

  def test_construct_finder_sql_applies_aliases_tables_on_association_conditions
    result = Author.joins(:thinking_posts, :welcome_posts).first
    assert_equal authors(:david), result
  end

  def test_construct_finder_sql_does_not_table_name_collide_on_duplicate_associations
    assert_nothing_raised do
      sql = Person.joins(agents: { agents: :agents }).joins(agents: { agents: { primary_contact: :agents } }).to_sql
      assert_match(/agents_people_4/i, sql)
    end
  end

  def test_construct_finder_sql_does_not_table_name_collide_on_duplicate_associations_with_left_outer_joins
    sql = Person.joins(agents: :agents).left_outer_joins(agents: :agents).to_sql
    assert_match(/agents_people_2/i, sql)
    assert_match(/INNER JOIN/i, sql)
    assert_no_match(/agents_people_4/i, sql)
    assert_no_match(/LEFT OUTER JOIN/i, sql)
  end

  def test_construct_finder_sql_does_not_table_name_collide_with_string_joins
    string_join = <<~SQL
      JOIN people agents_people ON agents_people.primary_contact_id = agents_people_2.id AND agents_people.id > agents_people_2.id
    SQL

    expected = people(:susan)
    assert_queries_match(/agents_people_2/i) do
      assert_equal [expected], Person.joins(:agents).joins(string_join)
    end
  end

  def test_construct_finder_sql_does_not_table_name_collide_with_aliased_joins
    agents = Person.arel_table.alias("agents_people")
    agents_2 = Person.arel_table.alias("agents_people_2")
    constraint = agents[:primary_contact_id].eq(agents_2[:id]).and(agents[:id].gt(agents_2[:id]))

    expected = people(:susan)
    assert_queries_match(/agents_people_2/i) do
      assert_equal [expected], Person.joins(:agents).joins(agents.create_join(agents, agents.create_on(constraint)))
    end
  end

  def test_construct_finder_sql_does_not_alias_tables_included_by_the_association_scope
    authors = Author.joins(posts_with_comments_and_categories: :comments).merge(Comment.where(body: "Thank you for the welcome"))
    assert_equal [authors(:david)], authors

    authors = Author.eager_load(posts_with_comments_and_categories: :comments).where(comments: { body: "Thank you for the welcome" })
    assert_equal [authors(:david)], authors

    authors = Author.left_joins(posts_with_comments_and_categories: :comments).where(comments: { body: "Thank you for the welcome" })
    assert_equal [authors(:david)], authors
  end

  def test_user_supplied_joins_order_should_be_preserved
    string_join = <<~SQL
      JOIN people agents_people_2 ON agents_people_2.primary_contact_id = people.id
    SQL
    agents = Person.arel_table.alias("agents_people")
    agents_2 = Person.arel_table.alias("agents_people_2")
    constraint = agents[:primary_contact_id].eq(agents_2[:id]).and(agents[:id].gt(agents_2[:id]))

    expected = people(:susan)
    assert_equal [expected], Person.joins(string_join).joins(agents.create_join(agents, agents.create_on(constraint)))
  end

  def test_deduplicate_joins
    posts = Post.arel_table
    constraint = posts[:author_id].eq(Author.arel_table[:id])

    authors = Author.joins(posts.create_join(posts, posts.create_on(constraint)))
    authors = authors.joins(:author_address).merge(authors.where("posts.type": "SpecialPost"))

    assert_equal [authors(:david)], authors
  end

  def test_eager_load_with_string_joins
    string_join = <<~SQL
      LEFT JOIN people agents_people ON agents_people.primary_contact_id = agents_people_2.id AND agents_people.id > agents_people_2.id
    SQL

    assert_equal 3, Person.eager_load(:agents).joins(string_join).count
  end

  def test_eager_load_with_arel_joins
    agents = Person.arel_table.alias("agents_people")
    agents_2 = Person.arel_table.alias("agents_people_2")
    constraint = agents[:primary_contact_id].eq(agents_2[:id]).and(agents[:id].gt(agents_2[:id]))
    arel_join = agents.create_join(agents, agents.create_on(constraint), Arel::Nodes::OuterJoin)

    assert_equal 3, Person.eager_load(:agents).joins(arel_join).count
  end

  unless current_adapter?(:Mysql2Adapter, :TrilogyAdapter)
    def test_joins_with_an_aliased_function_join
      assert_equal Post.joins(:comments).order(:id).ids, posts_joined_with_function("j").joins(:comments).order(:id).ids
    end

    def test_joins_does_not_table_name_collide_with_an_aliased_function_join
      assert_equal Post.joins(:comments).order(:id).ids, posts_joined_with_function("comments").joins(:comments).order(:id).ids
    end

    def test_includes_with_an_aliased_function_join
      posts = posts_joined_with_function("j").includes(:comments)

      assert_not_predicate posts.references(:j), :eager_loading?
      assert_predicate posts.references(:comments), :eager_loading?
      assert_equal Post.order(:id).ids, posts.references(:comments).order(:id).map(&:id)
    end
  end

  def test_construct_finder_sql_ignores_empty_joins_hash
    sql = Author.joins({}).to_sql
    assert_no_match(/JOIN/i, sql)
  end

  def test_construct_finder_sql_ignores_empty_joins_array
    sql = Author.joins([]).to_sql
    assert_no_match(/JOIN/i, sql)
  end

  def test_join_conditions_added_to_join_clause
    sql = Author.joins(:essays).to_sql
    assert_match(/writer_type.*?=.*?Author/i, sql)
    assert_no_match(/WHERE/i, sql)
  end

  def test_join_association_conditions_support_string_and_arel_expressions
    assert_equal 0, Author.joins(:welcome_posts_with_one_comment).count
    assert_equal 1, Author.joins(:welcome_posts_with_comments).count
  end

  def test_join_conditions_allow_nil_associations
    authors = Author.includes(:essays).where(essays: { id: nil })
    assert_equal 1, authors.count
  end

  def test_join_with_reserved_word
    assert_equal [categories_posts(:technology_welcome)],
      Post::CategoryPost.joins(:group).where("group.id": categories(:technology))
  end

  def test_where_references_association_name_same_as_join_table_name
    user, other_user = User.create!, User.create!
    job = user.jobs_pool.create!
    other_user.jobs_pool.create!

    assert_equal [user], User.joins(:jobs_pool).where(jobs_pool: { id: job.id })
    assert_equal [user], User.joins(:jobs_pool).where("jobs_pool.id": job.id)
    assert_equal [user], User.left_joins(:jobs_pool).where(jobs_pool: { id: job.id })
    assert_equal [user], User.left_joins(:jobs_pool).where("jobs_pool.id": job.id)

    users = User.includes(:jobs_pool).where(jobs_pool: { id: job.id }).to_a
    assert_equal [user], users
    assert_equal [job], users.first.jobs_pool

    users = User.includes(:jobs_pool).where("jobs_pool.id": job.id).to_a
    assert_equal [user], users
    assert_equal [job], users.first.jobs_pool
  end

  def test_find_with_implicit_inner_joins_without_select_does_not_imply_readonly
    authors = Author.joins(:posts)
    assert_not authors.empty?, "expected authors to be non-empty"
    assert authors.none?(&:readonly?), "expected no authors to be readonly"
  end

  def test_find_with_implicit_inner_joins_honors_readonly_with_select
    authors = Author.joins(:posts).select("authors.*").to_a
    assert_not authors.empty?, "expected authors to be non-empty"
    assert authors.all? { |a| !a.readonly? }, "expected no authors to be readonly"
  end

  def test_find_with_implicit_inner_joins_honors_readonly_false
    authors = Author.joins(:posts).readonly(false).to_a
    assert_not authors.empty?, "expected authors to be non-empty"
    assert authors.all? { |a| !a.readonly? }, "expected no authors to be readonly"
  end

  def test_find_with_implicit_inner_joins_does_not_set_associations
    authors = Author.joins(:posts).select("authors.*").to_a
    assert_not authors.empty?, "expected authors to be non-empty"
    assert authors.all? { |a| !a.instance_variable_defined?(:@posts) }, "expected no authors to have the @posts association loaded"
  end

  def test_count_honors_implicit_inner_joins
    real_count = Author.all.to_a.sum { |a| a.posts.count }
    assert_equal real_count, Author.joins(:posts).count, "plain inner join count should match the number of referenced posts records"
  end

  def test_calculate_honors_implicit_inner_joins
    real_count = Author.all.to_a.sum { |a| a.posts.count }
    assert_equal real_count, Author.joins(:posts).calculate(:count, "authors.id"), "plain inner join count should match the number of referenced posts records"
  end

  def test_calculate_honors_implicit_inner_joins_and_distinct_and_conditions
    real_count = Author.all.to_a.select { |a| a.posts.any? { |p| p.title.start_with?("Welcome") } }.length
    authors_with_welcoming_post_titles = Author.all.merge!(joins: :posts, where: "posts.title like 'Welcome%'").distinct.calculate(:count, "authors.id")
    assert_equal real_count, authors_with_welcoming_post_titles, "inner join and conditions should have only returned authors posting titles starting with 'Welcome'"
  end

  def test_find_with_sti_join
    scope = Post.joins(:special_comments).where(id: posts(:sti_comments).id)

    # The join should match SpecialComment and its subclasses only
    assert_empty scope.where("comments.type" => "Comment")
    assert_not_empty scope.where("comments.type" => "SpecialComment")
    assert_not_empty scope.where("comments.type" => "SubSpecialComment")
  end

  def test_find_with_sti_join_keeps_type_condition_when_association_scope_has_a_type_condition
    post = posts(:sti_comments)
    expected = post.special_comments_except_sub.map(&:id).sort

    assert_equal expected, Post.joins(:special_comments_except_sub).where(id: post.id).pluck("comments.id").sort
    assert_equal expected, Post.eager_load(:special_comments_except_sub).find(post.id).special_comments_except_sub.map(&:id).sort
  end

  def test_join_polymorphic_has_one_declared_on_an_abstract_class
    item = items(:dvd)
    tagging = taggings(:godfather)

    assert Item.joins(:tagging).where(items: { id: item.id }, taggings: { id: tagging.id }).exists?
  end

  def test_find_with_conditions_on_reflection
    assert_not_empty posts(:welcome).comments
    assert_predicate Post.joins(:nonexistent_comments).where(id: posts(:welcome).id), :empty? # [sic!]
  end

  def test_find_with_conditions_on_through_reflection
    assert_not_empty posts(:welcome).tags
    assert_empty Post.joins(:misc_tags).where(id: posts(:welcome).id)
  end

  test "the default scope of the target is applied when joining associations" do
    author = Author.create! name: "Jon"
    author.categorizations.create!
    author.categorizations.create! special: true

    assert_equal [author], Author.where(id: author).joins(:special_categorizations)
  end

  test "the default scope of the target is correctly aliased when joining associations" do
    author = Author.create! name: "Jon"
    author.categories.create! name: "Not Special"
    author.special_categories.create! name: "Special"

    categories = author.categories.includes(:special_categorizations).references(:special_categorizations).to_a
    assert_equal 2, categories.size
  end

  test "the correct records are loaded when including an aliased association" do
    author = Author.create! name: "Jon"
    author.categories.create! name: "Not Special"
    author.special_categories.create! name: "Special"

    categories = author.categories.eager_load(:special_categorizations).order(:name).to_a
    assert_equal 0, categories.first.special_categorizations.size
    assert_equal 1, categories.second.special_categorizations.size
  end

  test "joins a belongs_to association with a composite foreign key" do
    first_post_comments = Sharded::Comment.joins(:blog_post).where(blog_post: { title: "My first post in my Blog1!" }).to_a
    expected_blog_post = sharded_blog_posts(:great_post_blog_one)

    assert_not_empty comments
    assert_equal(expected_blog_post.comments.to_a.sort, first_post_comments.sort)
  end

  test "joins a has_many association with a composite foreign key" do
    blog_posts = Sharded::BlogPost.joins(:comments).where(comments: { body: "Your first blog post is great!" }).to_a

    expected_comment = sharded_comments(:unique_comment_blog_post_one)

    assert_not_empty blog_posts
    assert_equal(expected_comment.blog_post, blog_posts.first)
  end

  def test_joins_with_scope_comparing_own_column_with_joined_table
    assert_equal [authors(:david), authors(:bob)], Author.joins(:own_post_categorizations).order(:id).to_a
  end

  def test_joins_with_scope_leaves_out_joins_its_conditions_do_not_reference
    author = Class.new(ActiveRecord::Base) do
      self.table_name = "authors"

      def self.name
        "Author"
      end

      categorizations = Categorization.arel_table

      has_many :categorizations_by_subquery, -> { joins(:post).where(post_id: Post.where(author_id: 1)) },
        class_name: "Categorization", foreign_key: :author_id
      has_many :categorizations_by_owner, -> { joins(:post).where(categorizations[:post_id].gteq(Author.arel_table[:id])) },
        class_name: "Categorization", foreign_key: :author_id
      has_many :categorizations_by_negation, -> { joins(:post).where.not(post_id: 100..200) },
        class_name: "Categorization", foreign_key: :author_id
    end

    [:categorizations_by_subquery, :categorizations_by_owner, :categorizations_by_negation].each do |association|
      relation = author.joins(association)

      assert_equal 1, relation.to_sql.scan("JOIN").size
      assert_not_empty relation.to_a
    end
  end

  def test_joins_with_scope_filtering_on_its_own_outer_joins
    authors(:david).posts_missing_comments.each { |post| post.comments.create!(body: "Now with a comment") }

    expected = Author.order(:id).select { |author| author.posts_with_no_comments_2.any? }.map(&:id)
    assert_not_empty expected
    assert_operator expected.size, :<, Author.joins(:posts).distinct.count

    [
      :posts_with_no_comments,
      :posts_with_no_comments_2,
      :posts_missing_comments,
      :posts_with_no_comments_by_string_joins,
      :posts_with_no_comments_by_arel_joins,
    ].each do |association|
      assert_equal expected, Author.joins(association).distinct.order(:id).pluck(:id), association
    end

    [:posts_with_no_comments, :posts_with_no_comments_2, :posts_missing_comments].each do |association|
      assert_equal expected, Author.where.associated(association).distinct.order(:id).pluck(:id), association
      assert_equal expected, Author.order(:id).pluck(:id) - Author.where.missing(association).pluck(:id), association
    end
  end

  def test_joins_with_scope_filtering_on_its_own_outer_joins_leaves_their_tables_in_reach
    assert_equal Author.joins(:posts_missing_comments).pluck("posts.id").sort,
      Author.joins(:posts_missing_comments).where(comments: { id: nil }).pluck("posts.id").sort

    # The tables count as joined ones, so this does not turn into an `eager_load`.
    assert_not_predicate Author.joins(:posts_missing_comments).includes(:books).references(:comments), :eager_loading?
  end

  def test_joins_with_scope_filtering_on_an_outer_join_with_the_table_of_the_chain
    author = authors(:david)
    expected = author.comments_without_post_author_essays.map(&:id).sort
    assert_not_empty expected

    assert_equal expected, Author.where(id: author).joins(:comments_without_post_author_essays).pluck("comments.id").sort
  end

  def test_joins_with_scope_filtering_on_an_outer_join_with_the_table_of_the_owner
    author = Class.new(ActiveRecord::Base) do
      self.table_name = "authors"

      def self.name
        "Author"
      end

      has_many :posts_joining_essays_of_owner, -> {
        essays = Essay.arel_table
        on = essays.create_on(essays[:writer_id].eq(Author.arel_table[:name]))
        joins(essays.create_join(essays, on, Arel::Nodes::OuterJoin)).where("essays.id": nil)
      }, class_name: "Post", foreign_key: :author_id
    end

    # The owner's table is out of reach in a nested join.
    assert_equal Post.where(author_id: Author.ids).count, author.joins(:posts_joining_essays_of_owner).count
  end

  def test_joins_through_association_reusing_a_join_of_a_scope_with_outer_joins
    author = Class.new(ActiveRecord::Base) do
      self.table_name = "authors"

      def self.name
        "Author"
      end

      has_many :postless_categorizations, -> { joins(:category).where.missing(:post).where.not("categories.name": nil) },
        class_name: "Categorization", foreign_key: :author_id
      has_many :postless_categories, through: :postless_categorizations, source: :category
      has_many :general_postless_categories, -> { where(name: "General") }, through: :postless_categorizations, source: :category
      has_many :postless_categories_by_owner, -> { where("authors.id > 0") }, through: :postless_categorizations, source: :category
    end
    general, technology = categories(:general), categories(:technology)
    Categorization.create!(author_id: 1, category: general)
    Categorization.create!(author_id: 2, category: technology)

    all = [[1, general.id], [2, technology.id]]
    { postless_categories: all, general_postless_categories: all.first(1), postless_categories_by_owner: all }.each do |association, expected|
      relation = author.joins(association)
      assert_equal expected, relation.order("authors.id").pluck("authors.id", "categories.id"), association
      assert_equal 1, relation.to_sql.scan(/JOIN #{Regexp.escape(quote_table_name("categories"))}/).size
      assert_equal Author.count, author.left_joins(association).distinct.count, association
    end
  end

  def test_inner_joins_includes_all_nested_associations
    sql, = capture_sql { Friendship.joins(:friend_favorite_reference_job, :follower_favorite_reference_job).to_a }

    assert_match %r(#{Regexp.escape(quote_table_name("friendships.friend_id"))}), sql
    assert_match %r(#{Regexp.escape(quote_table_name("friendships.follower_id"))}), sql
  end

  def test_joins_filters_by_a_scope_that_ends_in_a_sql_join_with_or
    author = author_with_categorizations(-> {
      joins("INNER JOIN categories ON categories.id = categorizations.category_id OR categories.id = 0")
        .where("categories.name": "General")
    })

    assert_joins_read_scoped_categorizations author, categorizations(:david_welcome_general), categorizations(:mary_thinking_general)
  end

  def test_joins_filters_by_a_scope_that_ends_in_a_sql_join_without_on
    author = author_with_categorizations(-> {
      joins(:category, "INNER JOIN author_favorites USING (author_id)").where("categories.name": "General")
    })

    assert_joins_read_scoped_categorizations author, categorizations(:david_welcome_general)
  end

  def test_joins_filters_by_a_scope_that_ends_in_several_sql_joins
    author = author_with_categorizations(-> {
      joins("INNER JOIN categories ON categories.id = categorizations.category_id CROSS JOIN (SELECT 1 AS one) ones")
        .where("categories.name": "General")
    })

    assert_joins_read_scoped_categorizations author, categorizations(:david_welcome_general), categorizations(:mary_thinking_general)
  end

  def test_joins_filters_by_a_scope_that_ends_in_an_arel_join_on_sql_with_or
    on = Arel::Nodes::On.new(Arel.sql("categories.id = categorizations.category_id OR categories.id = 0"))
    join = Arel::Nodes::InnerJoin.new(Category.arel_table, on)
    author = author_with_categorizations(-> { joins(join).where("categories.name": "General") })

    assert_joins_read_scoped_categorizations author, categorizations(:david_welcome_general), categorizations(:mary_thinking_general)
  end

  def test_joins_filters_by_a_scope_that_ends_in_an_arel_join_without_on
    tag = tags(:general)
    join = Arel::Nodes::CrossJoin.new(Tag.arel_table)
    author = author_with_categorizations(-> {
      joins(:category, join).where("categories.name": "General", "tags.id": tag.id)
    })

    assert_joins_read_scoped_categorizations author, categorizations(:david_welcome_general), categorizations(:mary_thinking_general)
  end

  def test_joins_does_not_change_the_arel_join_that_a_scope_ends_in
    categories = Category.arel_table
    on = Arel::Nodes::On.new(categories[:id].eq(Categorization.arel_table[:category_id]))
    join = Arel::Nodes::InnerJoin.new(categories, on)
    author = author_with_categorizations(-> { joins(join).where("categories.name": "General") })

    assert_joins_read_scoped_categorizations author, categorizations(:david_welcome_general), categorizations(:mary_thinking_general)
    assert_equal Categorization.count, Categorization.joins(join).count
  end

  private
    def author_with_categorizations(scope)
      Class.new(ActiveRecord::Base) do
        self.table_name = "authors"

        def self.name
          "Author"
        end

        has_many :scoped_categorizations, scope, class_name: "Categorization", foreign_key: :author_id
      end
    end

    def assert_joins_read_scoped_categorizations(author, *expected)
      ids = expected.map(&:id)

      assert_equal ids, author.joins(:scoped_categorizations).order("categorizations.id").pluck("categorizations.id")
      assert_equal ids, author.left_joins(:scoped_categorizations).pluck("categorizations.id").compact.sort
      assert_equal ids, author.eager_load(:scoped_categorizations).flat_map(&:scoped_categorizations).map(&:id).sort
      assert_equal ids, author.preload(:scoped_categorizations).flat_map(&:scoped_categorizations).map(&:id).sort
    end

    def posts_joined_with_function(name)
      function = Arel::Nodes::NamedFunction.new("json_each", [Arel.sql(%q('{"a": 1}'))])
      on = Arel::Nodes::On.new(Arel.sql("1 = 1"))

      Post.joins(Arel::Nodes::InnerJoin.new(function.as(name), on))
    end
end
