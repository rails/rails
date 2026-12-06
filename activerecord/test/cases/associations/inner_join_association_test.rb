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
  fixtures :authors, :author_addresses, :essays, :posts, :comments, :categories, :categories_posts, :categorizations,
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
    end

    [:categorizations_by_subquery, :categorizations_by_owner].each do |association|
      relation = author.joins(association)

      assert_equal 1, relation.to_sql.scan("JOIN").size
      assert_not_empty relation.to_a
    end
  end

  def test_inner_joins_includes_all_nested_associations
    sql, = capture_sql { Friendship.joins(:friend_favorite_reference_job, :follower_favorite_reference_job).to_a }

    assert_match %r(#{Regexp.escape(quote_table_name("friendships.friend_id"))}), sql
    assert_match %r(#{Regexp.escape(quote_table_name("friendships.follower_id"))}), sql
  end

  def test_joins_alias_a_table_joined_again_by_the_association_and_the_parent_table
    assert_equal ["agents_people"], joined_table_names(Person.joins(:agents))
    assert_equal ["agents_people", "agents_people_2"], joined_table_names(Person.joins(agents: :agents))
  end

  def test_joins_alias_of_two_associations_to_one_table_depends_on_their_order
    assert_equal ["authors", "author_with_posts_posts"], joined_table_names(Post.joins(:author, :author_with_posts))
    assert_equal ["authors", "authors_posts"], joined_table_names(Post.joins(:author_with_posts, :author))
  end

  def test_joins_alias_a_table_joined_again_by_the_association_name_a_condition_refers_to
    posts = Post.joins(:author, :author_with_posts).where(author_with_posts: { name: "David" })

    assert_equal ["authors", "author_with_posts"], joined_table_names(posts)
  end

  def test_joins_with_an_explicit_alias
    relation = Person.joins(primary_contact: { _as: :boss }).where(boss: { first_name: "David" })

    assert_equal ["boss"], joined_table_names(relation)
    assert_equal [people(:michael), people(:susan)], relation.order(:id).to_a
  end

  def test_joins_with_explicit_aliases_on_nested_associations
    relation = Person.joins(primary_contact: { _as: :boss, primary_contact: { _as: :grand_boss } })
      .where(boss: { first_name: "David" }, grand_boss: { first_name: "Susan" })

    assert_equal ["boss", "grand_boss"], joined_table_names(relation)
    assert_equal [people(:michael), people(:susan)], relation.order(:id).to_a
  end

  def test_joins_the_same_association_twice_with_explicit_aliases
    conditions = { t1: { name: "Misc" }, t2: { name: "Blue" } }

    relation = Post.joins(tags: { _as: :t1 }).joins(tags: { _as: :t2 }).where(conditions).distinct
    assert_equal ["t1_join", "t1", "t2_join", "t2"], joined_table_names(relation)
    assert_equal [posts(:misc_by_bob)], relation.to_a

    relation = Post.joins({ tags: { _as: :t1 } }, { tags: { _as: :t2 } }).where(conditions).distinct
    assert_equal ["t1_join", "t1", "t2_join", "t2"], joined_table_names(relation)
    assert_equal [posts(:misc_by_bob)], relation.to_a
  end

  def test_joins_with_an_explicit_alias_does_not_rename_the_other_joins
    assert_equal ["agents_people", "a"], joined_table_names(Person.joins(:agents, agents: { _as: :a }))
    assert_equal ["authors", "writer"], joined_table_names(Post.joins(:author, author: { _as: :writer }))
  end

  def test_explicit_alias_does_not_depend_on_the_other_joins
    aliased = { author_with_posts: { _as: :writer } }

    assert_equal ["writer"], joined_table_names(Post.joins(aliased))

    [
      Post.joins(:author, aliased),
      Post.joins(aliased, :author),
      Post.joins(:author).left_joins(aliased),
      Post.left_joins(:author).joins(aliased),
      Post.joins(:author).merge(Post.joins(aliased)),
      Post.joins(aliased).where.associated(:author),
    ].each do |relation|
      assert_equal ["authors", "writer"], joined_table_names(relation).sort
    end
  end

  def test_explicit_alias_takes_the_name_another_join_would_be_aliased_as_by_a_condition
    aliased = { author_address: { _as: :author_with_posts } }
    conditions = { author_with_posts: { id: 1 } }

    relation = Author.joins(posts: :author_with_posts).joins(aliased).where(conditions)
    assert_equal ["posts", "author_with_posts_posts", "author_with_posts"], joined_table_names(relation)

    relation = Author.joins(aliased).joins(posts: :author_with_posts).where(conditions)
    assert_equal ["author_with_posts", "posts", "author_with_posts_posts"], joined_table_names(relation)
  end

  def test_joins_nested_associations_under_an_explicit_alias
    hash_form = Post.joins(author: { _as: :writer, posts: :comments })
    array_form = Post.joins(author: [{ _as: :writer }, { posts: :comments }])

    assert_equal ["writer", "posts_authors", "comments"], joined_table_names(hash_form)
    assert_equal hash_form.to_sql, array_form.to_sql
    assert_equal Post.joins(author: { posts: :comments }).count, hash_form.count
  end

  def test_joins_with_an_explicit_alias_given_as_strings
    relation = Person.joins("primary_contact" => { "_as" => "boss" }).where(boss: { first_name: "David" })

    assert_equal ["boss"], joined_table_names(relation)
    assert_equal [people(:michael), people(:susan)], relation.order(:id).to_a
  end

  def test_joins_with_an_explicit_alias_for_an_association_given_as_its_reflection
    author = Post.reflect_on_association(:author)
    relation = Post.joins(author => { _as: :writer }).where(writer: { name: "David" })

    assert_equal ["writer"], joined_table_names(relation)
    assert_equal Post.where(author_id: authors(:david).id).order(:id).to_a, relation.order(:id).to_a

    error = assert_raises(ArgumentError) { Post.joins(author => { _as: "Writer" }).to_sql }
    assert_match(/Invalid table alias "Writer" for the association 'author'/, error.message)

    error = assert_raises(ArgumentError) { Post.joins(author => [{ _as: :writer }, { _as: :other }]).to_sql }
    assert_match(/`_as` is given more than once for the association 'author'/, error.message)
  end

  def test_joins_an_association_by_its_name_and_as_its_reflection_with_the_same_explicit_alias_raises
    author = Post.reflect_on_association(:author)

    # As without an alias, the name and the reflection make two joins.
    assert_equal ["authors", "authors_posts"], joined_table_names(Post.joins(:author).joins(author => {}))

    error = assert_raises(ArgumentError) do
      Post.joins(author: { _as: :writer }).joins(author => { _as: :writer }).to_sql
    end
    assert_match(/'writer' is given to more than one join/, error.message)
  end

  def test_joins_with_an_explicit_alias_does_not_modify_its_arguments
    hash_form = { primary_contact: { _as: :boss }.freeze }.freeze
    array_form = { primary_contact: [{ _as: :boss }.freeze, :agents].freeze }.freeze

    [hash_form, array_form].each do |joins|
      relation = Person.joins(joins).where(boss: { first_name: "David" })

      assert_includes joined_table_names(relation), "boss"
      assert_equal relation.to_sql, relation.spawn.to_sql
      assert_equal relation.to_sql, Person.joins(joins).where(boss: { first_name: "David" }).to_sql
    end

    assert_equal({ primary_contact: { _as: :boss } }, hash_form)
    assert_equal({ primary_contact: [{ _as: :boss }, :agents] }, array_form)
  end

  def test_joins_the_same_association_with_the_same_explicit_alias_makes_one_join
    relation = Person.joins(primary_contact: { _as: :boss }).joins(primary_contact: { _as: "boss" })
    assert_equal ["boss"], joined_table_names(relation)

    relation = Person.joins(primary_contact: { _as: :boss }).left_joins(primary_contact: { _as: :boss })
    assert_equal ["boss"], joined_table_names(relation)
    assert_equal 3, relation.count
  end

  def test_joins_with_an_explicit_alias_name_the_tables_a_through_association_goes_through
    assert_equal ["t_join", "t"], joined_table_names(Post.joins(tags: { _as: :t }))
    assert_equal ["t_join_2", "t_join", "t"], joined_table_names(Author.joins(tags: { _as: :t }))
    assert_equal ["taggings", "t_join", "t"], joined_table_names(Post.joins(:taggings, tags: { _as: :t }))
  end

  def test_joins_a_has_and_belongs_to_many_association_with_an_explicit_alias
    relation = Post.joins(categories: { _as: :cats }).where(cats: { name: "General" })
    expected = Post.joins(:categories).where(categories: { name: "General" }).order(:id).to_a

    assert_equal ["cats_join", "cats"], joined_table_names(relation)
    assert_not_empty expected
    assert_equal expected, relation.order(:id).to_a
  end

  def test_where_on_the_join_table_of_a_has_and_belongs_to_many_association_with_an_explicit_alias
    general = categories(:general)
    relation = Post.joins(categories: { _as: :cats }).where(cats_join: { category_id: general.id })
    expected = Post.joins(:categories).where(categories: { id: general.id }).order(:id).to_a

    assert_not_empty expected
    assert_equal expected, relation.order(:id).to_a
  end

  def test_where_on_the_table_a_through_association_with_a_source_type_and_an_explicit_alias_goes_through
    welcome = posts(:welcome)
    relation = Tag.joins(tagged_posts: { _as: :tp }).where(tp_join: { taggable_id: welcome.id })
    expected = Tag.joins(:taggings).where(taggings: { taggable_type: "Post", taggable_id: welcome.id }).order(:id).to_a

    assert_equal ["tp_join", "tp"], joined_table_names(relation)
    assert_not_empty expected
    assert_equal expected, relation.order(:id).to_a
  end

  def test_where_on_the_table_a_nested_through_association_with_an_explicit_alias_goes_through
    tagging = taggings(:welcome_general)
    relation = Author.joins(posts: { tags: { _as: :t } }).where(t_join: { id: tagging.id })

    assert_equal ["posts", "t_join", "t"], joined_table_names(relation)
    assert_equal [posts(:welcome).author], relation.to_a
    assert_equal relation.to_sql, Author.joins(posts: { tags: { _as: :t } }).where(posts: { t_join: { id: tagging.id } }).to_sql
  end

  def test_joins_with_an_explicit_alias_apply_the_association_scope_to_the_alias
    relation = Author.joins(thinking_posts: { _as: :thoughts })

    assert_equal ["thoughts"], joined_table_names(relation)
    assert_includes unquoted_sql(relation), "thoughts.title = 'So I was thinking'"
    assert_equal [authors(:david)], relation.to_a
  end

  def test_joins_with_an_explicit_alias_on_an_association_with_joins_in_its_scope
    relation = Author.joins(general_categorizations: { _as: :general })
    expected = Author.joins(:general_categorizations).order(:id).to_a

    assert_equal ["general", "categories"], joined_table_names(relation)
    assert_not_empty expected
    assert_equal expected, relation.order(:id).to_a
  end

  def test_joins_an_association_with_an_explicit_alias_in_its_scope
    relation = Author.joins(:posts_with_aliased_special_comments)
    assert_equal ["posts", "aliased_comments"], joined_table_names(relation)
    assert_equal [authors(:david), authors(:mary)], relation.distinct.order(:id).to_a

    relation = Author.joins(posts_with_aliased_special_comments: { _as: :aliased_posts })
    assert_equal ["aliased_posts", "aliased_comments"], joined_table_names(relation)

    error = assert_raises(ArgumentError) do
      Author.joins(:posts_with_aliased_special_comments, posts_with_aliased_special_comments: { _as: :aliased_posts }).to_sql
    end
    assert_match(/'aliased_comments' is given to more than one join/, error.message)
  end

  def test_association_name_does_not_refer_to_a_join_with_an_explicit_alias
    # The condition is on a table named "children", which only another join
    # can provide. Without one, the database rejects the query.
    relation = Comment.joins(children: { _as: :kids }).where(children: { label: "child" })
    assert_equal ["kids"], joined_table_names(relation)
    assert_includes unquoted_sql(relation), "children.label = 1"

    relation = Comment.joins(:children, children: { _as: :kids }).where(children: { label: "child" })
    assert_equal ["children", "kids"], joined_table_names(relation)
    assert_includes unquoted_sql(relation), "children.label = 1"
    assert_nothing_raised { relation.to_a }
  end

  def test_explicit_alias_with_calculations_and_finders
    relation = Person.joins(primary_contact: { _as: :boss }).where(boss: { first_name: "David" })

    assert_equal 2, relation.count
    assert_predicate relation, :exists?
    assert_equal [people(:michael).id, people(:susan).id], relation.order(:id).ids
    assert_equal ["David", "David"], relation.pluck("boss.first_name")
    assert_equal [people(:michael), people(:susan)], relation.find_each.sort_by(&:id)
    assert_equal people(:michael), relation.order(:id).first
  end

  def test_explicit_alias_with_update_all
    relation = Person.joins(primary_contact: { _as: :boss }).where(boss: { first_name: "David" })

    assert_equal 2, relation.update_all(gender: "N")
    assert_equal [people(:michael), people(:susan)], Person.where(gender: "N").order(:id).to_a
  end

  def test_explicit_alias_with_delete_all
    relation = Person.joins(primary_contact: { _as: :boss }).where(boss: { first_name: "David" })
    deleted = [people(:michael).id, people(:susan).id]

    assert_equal 2, relation.delete_all
    assert_empty Person.where(id: deleted)
  end

  def test_explicit_alias_is_removed_by_unscope
    relation = Person.joins(primary_contact: { _as: :boss }).left_joins(agents: { _as: :staff })

    assert_equal ["staff"], joined_table_names(relation.unscope(:joins))
    assert_equal ["boss"], joined_table_names(relation.unscope(:left_joins))
  end

  def test_where_associated_and_missing_join_the_association_next_to_its_explicit_alias
    relation = Post.joins(author: { _as: :writer })

    assert_equal ["writer", "authors"], joined_table_names(relation.where.associated(:author))
    assert_equal Post.where.associated(:author).count, relation.where.associated(:author).count

    assert_equal ["writer", "authors"], joined_table_names(relation.where.missing(:author))
    assert_empty relation.where.missing(:author)
  end

  def test_where_associated_and_missing_match_the_association_with_a_subquery_next_to_its_explicit_alias
    relation = Post.joins(author: { _as: :writer }).where(writer: { name: "David" })
    expected = Post.where(author_id: authors(:david).id).order(:id).to_a

    ActiveRecord.with(where_association_uses_subquery: true) do
      associated = relation.where.associated(:author)

      assert_equal ["writer"], joined_table_names(associated)
      assert_equal expected, associated.order(:id).to_a

      assert_equal ["writer"], joined_table_names(relation.where.missing(:author))
      assert_empty relation.where.missing(:author)
    end
  end

  def test_explicit_alias_can_be_the_alias_of_a_table_in_the_subquery_of_where_associated
    relation = Person.joins(primary_contact: { _as: :primary_contacts_people })
      .where(primary_contacts_people: { first_name: "Susan" })

    ActiveRecord.with(where_association_uses_subquery: true) do
      associated = relation.where.associated(:primary_contact)

      # The subquery gives its own table the same name.
      assert_equal 2, unquoted_sql(associated).scan(/people (?:AS )?primary_contacts_people/).size
      assert_equal ["primary_contacts_people"], joined_table_names(associated)
      assert_equal [people(:david)], associated.to_a
    end
  end

  def test_explicit_alias_in_a_condition_does_not_eager_load_the_included_associations
    relation = Post.includes(:comments).joins(author: { _as: :writer }).where(writer: { name: "David" })

    assert_not_predicate relation, :eager_loading?
    assert_equal ["writer"], joined_table_names(relation)
    assert_equal Post.where(author_id: authors(:david).id).order(:id).to_a, relation.order(:id).to_a
  end

  def test_explicit_alias_is_found_with_an_included_instance_dependent_association
    # The scope of `posts_with_signature` cannot be eager loaded, so the
    # alias has to be found without building the join of what is included.
    relation = Author.includes(:posts_with_signature).joins(posts: { _as: :written })
      .where(written: { title: "Welcome to the weblog" })

    assert_not_predicate relation, :eager_loading?
    assert_equal [authors(:david)], relation.to_a
    assert_equal [authors(:david)], relation.order(written: { id: :desc }).to_a
  end

  if ActiveRecord::Base.lease_connection.supports_lateral_joins?
    def test_explicit_alias_names_the_lateral_subquery_of_an_association_with_limits_per_record
      model = Class.new(Author) do
        has_many :latest_posts, -> { order(id: :desc).limit(2) }, class_name: "Post", foreign_key: :author_id,
          limits_per_record: true
        has_many :latest_comments, -> { order(id: :desc).limit(2) }, through: :posts, source: :comments,
          limits_per_record: true

        def self.name
          "Author"
        end
      end

      posts = model.joins(latest_posts: { _as: :recent })
      expected = Author.order(:id).flat_map do |author|
        Post.where(author_id: author.id).order(id: :desc).limit(2).map { |post| [author.id, post.id] }
      end

      assert_match(/LATERAL/, posts.to_sql)
      assert_equal ["recent"], joined_table_names(posts)
      assert_equal expected, posts.order(:id, recent: { id: :desc }).pluck(:id, "recent.id")
      assert_equal [authors(:david).id], posts.where(recent: { title: "sti me" }).ids

      comments = model.joins(latest_comments: { _as: :recent })
      expected = Author.order(:id).flat_map do |author|
        Comment.where(post_id: Post.where(author_id: author.id)).order(id: :desc).limit(2).map { |comment| [author.id, comment.id] }
      end

      assert_match(/LATERAL/, comments.to_sql)
      assert_equal expected, comments.order(:id, recent: { id: :desc }).pluck(:id, "recent.id")
    end
  end

  def test_eager_load_joins_the_association_next_to_its_explicit_alias
    david = authors(:david)
    relation = Post.joins(author: { _as: :writer }).eager_load(:author).where(writer: { name: "David" })
    posts = assert_queries_count(1) { relation.order(:id).to_a }

    assert_not_empty posts
    assert_no_queries { assert_equal [david], posts.map(&:author).uniq }
  end

  def test_explicit_alias_given_to_two_joins_raises
    error = assert_raises(ArgumentError) do
      Post.joins(author: { _as: :other }, comments: { _as: :other }).to_sql
    end
    assert_match(/'other' is given to more than one join/, error.message)

    error = assert_raises(ArgumentError) do
      Post.joins(author: { _as: :other }).left_joins(comments: { _as: :other }).to_sql
    end
    assert_match(/'other' is given to more than one join/, error.message)
  end

  def test_explicit_alias_that_is_the_name_of_a_table_another_explicit_alias_goes_through_raises
    [
      Post.joins(tags: { _as: :t }, author: { _as: :t_join }),
      Post.joins(author: { _as: :t_join }, tags: { _as: :t }),
      Post.joins(author: { _as: :t_join }).left_joins(tags: { _as: :t }),
    ].each do |relation|
      error = assert_raises(ArgumentError) { relation.to_sql }
      assert_match(/'t_join' is given to more than one join: it is also the name made from the alias 't' /, error.message)
      assert_match(/for a table that the association 'tags' goes through/, error.message)
    end
  end

  def test_explicit_alias_that_is_a_table_of_the_query_raises
    people = Person.arel_table
    boss = people.alias("boss")
    arel_join = people.create_join(boss, people.create_on(boss[:id].eq(people[:primary_contact_id])))
    aliased = { primary_contact: { _as: :boss } }

    [
      Person.joins(primary_contact: { _as: :people }),
      Comment.joins(post: :taggings, children: { _as: :taggings }),
      Comment.joins({ children: { _as: :taggings } }, { post: :taggings }),
      Person.joins(aliased).joins("INNER JOIN people boss ON boss.id = people.primary_contact_id"),
      Person.joins(aliased).joins("INNER JOIN people AS boss ON boss.id = people.primary_contact_id"),
      Person.joins(aliased).joins(arel_join),
      Person.from(Person.all, :boss).joins(aliased),
    ].each do |relation|
      error = assert_raises(ArgumentError) { relation.to_sql }
      assert_match(/The table alias '\w+'/, error.message)
    end
  end

  def test_explicit_alias_whose_name_for_a_through_table_is_the_name_given_to_from_raises
    error = assert_raises(ArgumentError) do
      Post.from(Post.all, :t_join).joins(tags: { _as: :t }).to_sql
    end
    assert_match(/'t_join' made from an alias given with `_as` is also the name given to `from`/, error.message)

    error = assert_raises(ArgumentError) do
      Post.from(Post.all, :t).joins(tags: { _as: :t }).to_sql
    end
    assert_match(/'t' given with `_as` is also the name given to `from`/, error.message)
  end

  def test_explicit_alias_that_is_an_automatic_alias_raises
    [
      Person.joins(:agents, primary_contact: { _as: :agents_people }),
      Person.joins({ primary_contact: { _as: :agents_people } }, :agents),
      Person.joins(agents: :agents).joins(primary_contact: { _as: :agents_people_2 }),
    ].each do |relation|
      error = assert_raises(ArgumentError) { relation.to_sql }
      assert_match(/is also the name of another joined table/, error.message)
    end
  end

  def test_explicit_alias_whose_name_for_a_through_table_is_a_table_of_the_query_raises
    assert_equal ["taggings", "taggings_posts_join", "tags"], joined_table_names(Post.joins(:taggings, :tags))

    error = assert_raises(ArgumentError) do
      Post.joins(:taggings, :tags).joins(categories: { _as: :taggings_posts }).to_sql
    end
    assert_match(/'taggings_posts_join' made from the alias 'taggings_posts' given with `_as` is also the name of another joined table/, error.message)

    [
      Post.joins(tags: { _as: :t }).joins("INNER JOIN taggings t_join ON t_join.taggable_id = posts.id"),
      Post.joins(tags: { _as: :t }).joins("INNER JOIN taggings AS t_join ON t_join.taggable_id = posts.id"),
    ].each do |relation|
      error = assert_raises(ArgumentError) { relation.to_sql }
      assert_match(/'t_join' made from the alias 't' is already the name of a table in the query/, error.message)
    end

    error = assert_raises(ArgumentError) { Post.joins(tags: { _as: :posts }).to_sql }
    assert_match(/'posts' is already the name of a table in the query/, error.message)
  end

  def test_explicit_alias_that_a_condition_resolves_to_something_else_raises
    {
      Post.joins(author: { _as: :comments }) => /the association 'comments' of Post/,
      Comment.joins(children: { _as: :posts }) => /the association 'post' of Comment/,
      Author.joins(posts: { author: { _as: :posts } }) => /the association 'posts' of Author/,
      Post.joins(author: { _as: :title }) => /a column of Post/,
      Post.joins(author: { _as: :text }) => /an attribute alias of Post/,
    }.each do |relation, message|
      error = assert_raises(ArgumentError) { relation.to_sql }
      assert_match message, error.message
    end
  end

  def test_explicit_alias_whose_name_for_a_through_table_a_condition_resolves_to_something_else_raises
    post_class = Class.new(Post) do
      has_many :t_join, class_name: "Tagging", foreign_key: :taggable_id
      alias_attribute :w_join, :title

      # No table of the schema has a column with such a name.
      def self.columns_hash
        super.merge("c_join" => super.fetch("title"))
      end
    end

    assert_equal ["t_join", "t"], joined_table_names(Post.joins(tags: { _as: :t }))

    error = assert_raises(ArgumentError) { post_class.joins(tags: { _as: :t }).to_sql }
    assert_match(/'t_join' made from the alias 't' given with `_as` is the name of the association 't_join'/, error.message)

    error = assert_raises(ArgumentError) { post_class.joins(tags: { _as: :w }).to_sql }
    assert_match(/'w_join' made from the alias 'w' given with `_as` is the name of an attribute alias/, error.message)

    error = assert_raises(ArgumentError) { post_class.joins(tags: { _as: :c }).to_sql }
    assert_match(/'c_join' made from the alias 'c' given with `_as` is the name of a column/, error.message)
  end

  def test_explicit_alias_can_be_the_name_of_the_association_it_is_given_to
    relation = Post.joins(author: { _as: :author }).where(author: { name: "David" })

    assert_equal ["author"], joined_table_names(relation)
    assert_equal Post.where(author_id: authors(:david).id).order(:id).to_a, relation.order(:id).to_a
  end

  def test_explicit_alias_with_an_invalid_format_raises
    ["Boss", "1boss", "bo-ss", "bo ss", "bo.ss", "", nil, 1, [:boss]].each do |alias_name|
      error = assert_raises(ArgumentError) do
        Person.joins(primary_contact: { _as: alias_name }).to_sql
      end
      assert_match(/Invalid table alias #{Regexp.escape(alias_name.inspect)}/, error.message)
    end
  end

  def test_explicit_alias_longer_than_the_database_allows_raises
    length = ActiveRecord::Base.lease_connection.table_alias_length

    assert_equal ["a" * length], joined_table_names(Person.joins(primary_contact: { _as: "a" * length }))

    error = assert_raises(ArgumentError) do
      Person.joins(primary_contact: { _as: "a" * (length + 1) }).to_sql
    end
    assert_match(/is longer than the #{length} characters/, error.message)

    error = assert_raises(ArgumentError) do
      Post.joins(tags: { _as: "a" * length }).to_sql
    end
    assert_match(/'a+_join' made from the alias 'a+' is longer than the #{length} characters/, error.message)
  end

  def test_explicit_alias_outside_the_hash_of_an_association_raises
    [
      -> { Person.joins(:primary_contact, _as: :boss).to_sql },
      -> { Person.joins(_as: :boss).to_sql },
      -> { Person.joins(primary_contact: [[{ _as: :boss }]]).to_sql },
    ].each do |block|
      error = assert_raises(ArgumentError, &block)
      assert_match(/`_as` must be given in the hash of the association it names/, error.message)
    end
  end

  def test_explicit_alias_given_twice_for_an_association_raises
    [
      -> { Person.joins(primary_contact: [{ _as: :boss }, { _as: :chief }]).to_sql },
      -> { Person.joins(primary_contact: { :_as => :boss, "_as" => :chief }).to_sql },
    ].each do |block|
      error = assert_raises(ArgumentError, &block)
      assert_match(/`_as` is given more than once for the association 'primary_contact'/, error.message)
    end
  end

  def test_explicit_alias_for_an_unknown_association_raises
    assert_raises(ActiveRecord::ConfigurationError) do
      Person.joins(nonexistent: { _as: :boss }).to_sql
    end
  end

  def test_explicit_alias_is_not_supported_by_includes_preload_and_eager_load
    [:includes, :preload, :eager_load].each do |method_name|
      error = assert_raises(ArgumentError) { Post.public_send(method_name, author: { _as: :writer }) }
      assert_match(/`_as` is only supported by `joins` and `left_outer_joins`, not by `#{method_name}`/, error.message)

      assert_raises(ArgumentError) { Post.public_send(method_name, :comments, author: [{ posts: { _as: :other_posts } }]) }
    end
  end

  private
    def posts_joined_with_function(name)
      function = Arel::Nodes::NamedFunction.new("json_each", [Arel.sql(%q('{"a": 1}'))])
      on = Arel::Nodes::On.new(Arel.sql("1 = 1"))

      Post.joins(Arel::Nodes::InnerJoin.new(function.as(name), on))
    end

    def joined_table_names(relation)
      relation.arel.join_sources.map { |join| join.left.name }
    end

    def unquoted_sql(relation)
      relation.to_sql.delete("\"`")
    end
end
