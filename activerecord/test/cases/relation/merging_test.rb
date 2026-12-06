# frozen_string_literal: true

require "cases/helper"
require "models/author"
require "models/categorization"
require "models/comment"
require "models/developer"
require "models/computer"
require "models/post"
require "models/project"
require "models/rating"

class RelationMergingTest < ActiveRecord::TestCase
  fixtures :developers, :comments, :authors, :author_addresses, :posts, :ratings

  def test_merge_relation_without_values
    relation = Post.where(id: 1).where(id: 1)
    assert_equal Post.where(id: 1).to_sql, relation.merge(Post.all).to_sql

    relation = Post.group(:id).having("id > 0")
    assert_equal relation.to_sql, relation.having("id > 0").merge(Post.all).to_sql

    assert_predicate Post.all.merge(Post.none.only(:order)), :null_relation?
    assert_empty Post.all.merge(Post.none.except(:where))
  end

  def test_merge_in_clause
    david, mary, bob = authors = authors(:david, :mary, :bob)

    david_and_mary = Author.where(id: [david, mary]).order(:id)
    mary_and_bob   = Author.where(id: [mary, bob]).order(:id)

    assert_equal [david, mary], david_and_mary
    assert_equal [mary, bob],   mary_and_bob

    assert_equal [mary], david_and_mary.merge(Author.where(id: mary))
    assert_equal [mary], david_and_mary.merge(Author.rewhere(id: mary))

    assert_equal [bob],  david_and_mary.merge(Author.where(id: bob))
    assert_equal [bob],  david_and_mary.merge(Author.rewhere(id: bob))

    assert_equal [david, bob], mary_and_bob.merge(Author.where(id: [david, bob]))

    assert_equal [mary, bob], david_and_mary.merge(mary_and_bob)
    assert_equal [mary], david_and_mary.and(mary_and_bob)
    assert_equal authors, david_and_mary.or(mary_and_bob)

    assert_equal [david, mary], mary_and_bob.merge(david_and_mary)
    assert_equal [mary], david_and_mary.and(mary_and_bob)
    assert_equal authors, david_and_mary.or(mary_and_bob)

    david_and_bob = Author.where(id: david).or(Author.where(name: "Bob"))

    assert_equal [david], david_and_mary.merge(david_and_bob)
    assert_equal [david], david_and_mary.and(david_and_bob)
    assert_equal authors, david_and_mary.or(david_and_bob)
  end

  def test_merge_between_clause
    david, mary, bob = authors = authors(:david, :mary, :bob)

    david_and_mary = Author.where(id: david.id..mary.id).order(:id)
    mary_and_bob   = Author.where(id: mary.id..bob.id).order(:id)

    assert_equal [david, mary], david_and_mary
    assert_equal [mary, bob],   mary_and_bob

    assert_equal [mary], david_and_mary.merge(Author.where(id: mary))
    assert_equal [mary], david_and_mary.merge(Author.rewhere(id: mary))

    assert_equal [bob], david_and_mary.merge(Author.where(id: bob))
    assert_equal [bob],  david_and_mary.merge(Author.rewhere(id: bob))

    assert_equal [david, bob], mary_and_bob.merge(Author.where(id: [david, bob]))

    assert_equal [mary, bob], david_and_mary.merge(mary_and_bob)
    assert_equal [mary], david_and_mary.and(mary_and_bob)
    assert_equal authors, david_and_mary.or(mary_and_bob)

    assert_equal [david, mary], mary_and_bob.merge(david_and_mary)
    assert_equal [mary], david_and_mary.and(mary_and_bob)
    assert_equal authors, david_and_mary.or(mary_and_bob)

    david_and_bob = Author.where(id: david).or(Author.where(name: "Bob"))

    assert_equal [david], david_and_mary.merge(david_and_bob)
    assert_equal [david], david_and_mary.and(david_and_bob)
    assert_equal authors, david_and_mary.or(david_and_bob)
  end

  def test_merge_or_clause
    david, mary, bob = authors = authors(:david, :mary, :bob)

    david_and_mary = Author.where(id: david).or(Author.where(id: mary)).order(:id)
    mary_and_bob   = Author.where(id: mary).or(Author.where(id: bob)).order(:id)

    assert_equal [david, mary], david_and_mary
    assert_equal [mary, bob],   mary_and_bob

    assert_equal [mary], david_and_mary.merge(Author.where(id: mary))
    assert_equal [mary], david_and_mary.merge(Author.rewhere(id: mary))

    assert_equal [bob], david_and_mary.merge(Author.where(id: bob))
    assert_equal [bob],  david_and_mary.merge(Author.rewhere(id: bob))

    assert_equal [david, bob], mary_and_bob.merge(Author.where(id: [david, bob]))

    assert_equal [mary, bob], david_and_mary.merge(mary_and_bob)
    assert_equal [mary], david_and_mary.and(mary_and_bob)
    assert_equal authors, david_and_mary.or(mary_and_bob)

    assert_equal [david, mary], mary_and_bob.merge(david_and_mary)
    assert_equal [mary], david_and_mary.and(mary_and_bob)
    assert_equal authors, david_and_mary.or(mary_and_bob)

    david_and_bob = Author.where(id: david).or(Author.where(name: "Bob"))

    assert_equal [david], david_and_mary.merge(david_and_bob)
    assert_equal [david], david_and_mary.and(david_and_bob)
    assert_equal authors, david_and_mary.or(david_and_bob)
  end

  def test_merge_not_in_clause
    david, mary, bob = authors(:david, :mary, :bob)

    non_mary_and_bob = Author.where.not(id: [mary, bob])

    assert_equal [david], non_mary_and_bob

    assert_equal [david], Author.where(id: david).merge(non_mary_and_bob)

    assert_equal [david], Author.where(id: mary).merge(non_mary_and_bob)
  end

  def test_merge_not_range_clause
    david, mary, bob = authors(:david, :mary, :bob)

    less_than_bob = Author.where.not(id: bob.id..Float::INFINITY).order(:id)

    assert_equal [david, mary], less_than_bob

    assert_equal [david, mary], Author.where(id: david).merge(less_than_bob)

    assert_equal [david, mary], Author.where(id: mary).merge(less_than_bob)
  end

  def test_merge_doesnt_duplicate_same_clauses
    david, mary, bob = authors(:david, :mary, :bob)

    non_mary_and_bob = Author.where.not(id: [mary, bob])

    author_id = quote_table_name("authors.id")
    assert_queries_match(/WHERE #{Regexp.escape(author_id)} NOT IN \((\?|\W?\w?\d), \g<1>\)\z/) do
      assert_equal [david], non_mary_and_bob.merge(non_mary_and_bob)
    end

    only_david = Author.where("#{author_id} IN (?)", david)

    matcher = if Author.lease_connection.prepared_statements
      if current_adapter?(:PostgreSQLAdapter)
        /WHERE \(#{Regexp.escape(author_id)} IN \(\$1\)\)\z/
      else
        /WHERE \(#{Regexp.escape(author_id)} IN \(\?\)\)\z/
      end
    elsif current_adapter?(:Mysql2Adapter, :TrilogyAdapter)
      /WHERE \(#{Regexp.escape(author_id)} IN \('1'\)\)\z/
    else
      /WHERE \(#{Regexp.escape(author_id)} IN \(1\)\)\z/
    end

    assert_queries_match(matcher) do
      assert_equal [david], only_david.merge(only_david)
    end
  end

  def test_relation_merging
    devs = Developer.where("salary >= 80000").merge(Developer.limit(2)).merge(Developer.order("id ASC").where("id < 3"))
    assert_equal [developers(:david), developers(:jamis)], devs.to_a

    dev_with_count = Developer.limit(1).merge(Developer.order("id DESC")).merge(Developer.select("developers.*"))
    assert_equal [developers(:poor_jamis)], dev_with_count.to_a
  end

  def test_relation_to_sql
    post = Post.first
    sql = post.comments.to_sql
    assert_match(/.?post_id.? = #{post.id}\z/i, sql)
  end

  def test_relation_merging_with_arel_equalities_keeps_last_equality
    salary_attr = Developer.arel_table[:salary]

    devs = Developer.where(salary_attr.eq(80000)).merge(Developer.where(salary_attr.eq(9000)))
    assert_equal [developers(:poor_jamis)], devs.to_a

    devs = Developer.where(salary_attr.eq(80000)).rewhere(salary_attr.eq(9000))
    assert_equal [developers(:poor_jamis)], devs.to_a
  end

  def test_relation_merging_with_arel_equalities_keeps_last_equality_with_non_attribute_left_hand
    salary_attr = Developer.arel_table[:salary]
    abs_salary = Arel::Nodes::NamedFunction.new("abs", [salary_attr])

    devs = Developer.where(abs_salary.eq(80000)).merge(Developer.where(abs_salary.eq(9000)))
    assert_equal [developers(:poor_jamis)], devs.to_a

    devs = Developer.where(abs_salary.eq(80000)).rewhere(abs_salary.eq(9000))
    assert_equal [developers(:poor_jamis)], devs.to_a
  end

  def test_relation_merging_with_eager_load
    relations = []
    relations << Post.order("comments.id DESC").merge(Post.eager_load(:last_comment)).merge(Post.all)
    relations << Post.eager_load(:last_comment).merge(Post.order("comments.id DESC")).merge(Post.all)

    relations.each do |posts|
      post = posts.find { |p| p.id == 1 }
      assert_equal Post.find(1).last_comment, post.last_comment
    end
  end

  def test_relation_merging_with_eager_load_and_merged_left_joins
    no_extra_address = Author.left_joins(:author_address_extra).where(author_address_extra: { id: nil })

    expected = Post.left_joins(:author).merge(no_extra_address).order(:id).to_a
    posts = Post.eager_load(:author).merge(no_extra_address).order(:id)

    assert_not_empty expected
    assert_equal expected, posts.to_a
    assert_predicate posts.first.association(:author), :loaded?
  end

  def test_relation_merging_with_eager_load_and_merged_joins
    rated = Comment.joins(:ratings)

    expected = Post.joins(:comments).merge(rated).distinct.order(:id).to_a
    posts = Post.eager_load(:comments).merge(rated).distinct.order(:id)

    assert_not_empty expected
    assert_equal expected, posts.to_a
  end

  def test_relation_merging_with_joins_and_eager_load_and_merged_left_joins
    no_extra_address = Author.left_joins(:author_address_extra).where(author_address_extra: { id: nil })

    expected = Post.joins(:comments).left_joins(:author).merge(no_extra_address).distinct.order(:id).to_a
    posts = Post.joins(:comments).eager_load(:author).merge(no_extra_address).distinct.order(:id)

    assert_not_empty expected
    assert_equal expected, posts.to_a
  end

  def test_relation_merging_with_locks
    devs = Developer.lock.where("salary >= 80000").order("id DESC").merge(Developer.limit(2))
    assert_predicate devs, :locked?
  end

  def test_relation_merging_with_preload
    [Post.all.merge(Post.preload(:author)), Post.preload(:author).merge(Post.all)].each do |posts|
      assert_queries_count(2) { assert posts.first.author }
    end
  end

  def test_relation_merging_with_joins
    comments = Comment.joins(:post).where(body: "Thank you for the welcome").merge(Post.where(body: "Such a lovely day"))
    assert_equal 1, comments.count
  end

  def test_relation_merging_with_left_outer_joins
    comments = Comment.joins(:post).where(body: "Thank you for the welcome").merge(Post.left_outer_joins(:author).where(body: "Such a lovely day"))

    assert_equal 1, comments.count
  end

  def test_relation_merging_with_skip_query_cache
    assert_true Post.all.merge(Post.all.skip_query_cache!).skip_query_cache_value
  end

  def test_relation_merging_with_association_scope_values
    relation = Post.all.merge(authors(:david).posts_sorted_by_id_limited)
    assert_equal 1, relation.limit_value
    assert_equal 1, relation.to_a.size
  end

  def test_relation_merging_with_table_qualified_columns_does_not_modify_the_other_relation
    [
      Comment.joins(:post).select("posts.title"),
      Comment.joins(:post).distinct_on("posts.title"),
    ].each do |comments|
      assert_no_changes -> { comments.references_values } do
        Post.joins(:comments).merge(comments)
      end
    end
  end

  def test_relation_merging_with_table_qualified_select_of_a_loaded_relation
    comments = Comment.joins(:post).select("posts.title")
    expected = Post.joins(:comments).merge(comments).to_sql
    assert_equal expected, Post.joins(:comments).merge(comments.load).to_sql
  end

  def test_relation_merging_with_table_qualified_select_twice_generates_the_same_query
    comments = Comment.select("comments.body")
    posts = Post.includes(:comments)

    assert_equal posts.merge(comments).to_sql, posts.merge(comments).to_sql
  end

  def test_relation_merging_into_itself_keeps_values_set_after_unscope
    relation = Post.unscope(:limit).limit(1)
    relation.merge!(relation)
    assert_equal 1, relation.limit_value
  end

  def test_relation_merging_into_itself_keeps_order_select_and_where_set_after_unscope
    relation = Post.unscope(:order, :select, :where).order(:id).select(:id).where(title: "Welcome to the weblog")
    order_values = relation.order_values
    relation.merge!(relation)
    assert_equal order_values, relation.order_values
    assert_equal [:id], relation.select_values
    assert_equal [posts(:welcome).id], relation.map(&:id)
  end

  def test_relation_merging_itself_returns_a_new_relation
    relation = Post.unscope(:limit).limit(1)
    merged = relation.merge(relation)
    assert_not_same relation, merged
    assert_equal 1, merged.limit_value
    assert_equal relation.to_sql, merged.to_sql
  end

  def test_relation_merging_its_own_collection_proxy_keeps_values_set_after_unscope
    proxy = authors(:david).posts
    relation = proxy.scope
    relation.unscope!(:limit).limit!(1)
    relation.merge!(proxy)
    assert_equal 1, relation.limit_value
  end

  def test_collection_proxy_merging_into_itself_keeps_values_set_after_unscope
    proxy = authors(:david).posts
    proxy.unscope!(:limit).limit!(1)
    proxy.merge!(proxy)
    assert_equal 1, proxy.limit_value
  end

  def test_relation_merging_with_association
    assert_queries_count(2) do  # one for loading post, and another one merged query
      post = Post.where(body: "Such a lovely day").first
      comments = Comment.where(body: "Thank you for the welcome").merge(post.comments)
      assert_equal 1, comments.count
    end
  end

  test "merge collapses wheres from the LHS only" do
    left = Post.where(title: "omg").where(comments_count: 1)
    right = Post.where(title: "wtf").where(title: "bbq")

    merged = left.merge(right)

    assert_not_includes merged.to_sql, "omg"
    assert_includes merged.to_sql, "wtf"
    assert_includes merged.to_sql, "bbq"
  end

  def test_merging_reorders_bind_params
    post  = Post.first
    right = Post.where(id: 1)
    left  = Post.where(title: post.title)

    merged = left.merge(right)
    assert_equal post, merged.first
  end

  def test_merging_compares_symbols_and_strings_as_equal
    post = PostThatLoadsCommentsInAnAfterSaveHook.create!(title: "First Post", body: "Blah blah blah.")
    assert_equal "First comment!", post.comments.where(body: "First comment!").first_or_create.body
  end

  def test_merging_with_from_clause
    relation = Post.all
    assert_empty relation.from_clause
    relation = relation.merge(Post.from("posts"))
    assert_not_empty relation.from_clause
  end

  def test_merging_with_from_clause_on_different_class
    assert Comment.joins(:post).merge(Post.from("posts")).first
  end

  def test_merging_with_order_with_binds
    relation = Post.all.merge(Post.order([Arel.sql("title LIKE ?"), "%suffix"]))
    assert_equal ["title LIKE '%suffix'"], relation.order_values
  end

  def test_merging_with_order_without_binds
    relation = Post.all.merge(Post.order(Arel.sql("title LIKE '%?'")))
    assert_equal ["title LIKE '%?'"], relation.order_values
  end

  def test_merging_annotations_respects_merge_order
    assert_queries_match(%r{/\* foo \*/ /\* bar \*/}) do
      Post.annotate("foo").merge(Post.annotate("bar")).first
    end
    assert_queries_match(%r{/\* bar \*/ /\* foo \*/}) do
      Post.annotate("bar").merge(Post.annotate("foo")).first
    end
    assert_queries_match(%r{/\* foo \*/ /\* bar \*/ /\* baz \*/ /\* qux \*/}) do
      Post.annotate("foo").annotate("bar").merge(Post.annotate("baz").annotate("qux")).first
    end
  end

  def test_merging_duplicated_annotations
    posts = Post.annotate("foo")
    assert_queries_match(%r{FROM #{Regexp.escape(Post.quoted_table_name)} /\* foo \*/\z}) do
      assert_deprecated(/`ActiveRecord::Relation#uniq!` is deprecated/, ActiveRecord.deprecator) do
        posts.merge(posts).uniq!(:annotate).to_a
      end
    end

    assert_queries_match(%r{FROM #{Regexp.escape(Post.quoted_table_name)} /\* foo \*/\z}) do
      posts.merge(posts).to_a
    end
    assert_queries_match(%r{FROM #{Regexp.escape(Post.quoted_table_name)} /\* foo \*/ /\* bar \*/\z}) do
      Post.annotate("foo").merge(Post.annotate("bar")).merge(posts).to_a
    end
    assert_queries_match(%r{FROM #{Regexp.escape(Post.quoted_table_name)} /\* bar \*/ /\* foo \*/\z}) do
      Post.annotate("bar").merge(Post.annotate("foo")).merge(posts).to_a
    end
  end

  def test_merge_joins_with_an_explicit_alias
    relation = Post.where(author_id: authors(:david).id).merge(Post.joins(author: { _as: :writer }).where(writer: { name: "David" }))

    assert_equal ["writer"], joined_table_names(relation)
    assert_equal Post.where(author_id: authors(:david).id).order(:id).to_a, relation.order(:id).to_a
  end

  def test_merge_joins_with_an_explicit_alias_from_a_relation_of_another_model
    parent = comment_with_a_child_labelled_child
    kids = Comment.joins(children: { _as: :kids }).where(kids: { label: "child" })

    relation = Post.joins(:comments).merge(kids)
    assert_equal ["comments", "kids"], joined_table_names(relation)
    assert_equal [parent.post], relation.to_a

    relation = Post.joins(:comments).merge(Comment.left_joins(children: { _as: :kids }).where(kids: { label: "child" }))
    assert_equal ["comments", "kids"], joined_table_names(relation)
    assert_equal [parent.post], relation.to_a
  end

  def test_merge_an_explicit_alias_that_a_condition_on_the_model_resolves_to_something_else_raises
    {
      Comment.joins(children: { _as: :categorizations }) => /the association 'categorizations' of Post/,
      Comment.joins(children: { _as: :title }) => /a column of Post/,
      Comment.joins(children: { _as: :text }) => /an attribute alias of Post/,
    }.each do |comments, message|
      assert_nothing_raised { comments.to_sql }

      error = assert_raises(ArgumentError) { Post.joins(:comments).merge(comments).to_sql }
      assert_match message, error.message
    end
  end

  def test_merge_joins_with_a_condition_on_the_table_an_explicit_alias_goes_through
    comment = ratings(:normal_comment_rating).comment
    comment.update_columns(label: "child")
    authors = Author.joins(ratings: { _as: :r }).where(r_join: { label: "child" })
    relation = Post.joins(:author).merge(authors)

    assert_equal ["authors", "r_join_2", "r_join", "r"], joined_table_names(relation)
    assert_equal Post.where(author_id: comment.post.author_id).order(:id).to_a, relation.distinct.order(:id).to_a
  end

  def test_merge_an_explicit_alias_whose_name_for_a_through_table_a_condition_on_the_model_resolves_to_something_else_raises
    authors = Author.joins(ratings: { _as: :r })
    post_class = Class.new(Post) do
      has_many :r_join, class_name: "Comment", foreign_key: :post_id
    end

    assert_nothing_raised { authors.to_sql }
    assert_nothing_raised { Post.joins(:author).merge(authors).to_sql }

    error = assert_raises(ArgumentError) { post_class.joins(:author).merge(authors).to_sql }
    assert_match(/'r_join' made from the alias 'r' given with `_as` is the name of the association 'r_join'/, error.message)
  end

  def test_merge_a_condition_on_an_explicit_alias_built_without_the_join_raises
    relation = Comment.joins(children: { _as: :kids }).merge(Comment.where(kids: { label: "child" }))

    error = assert_raises(ArgumentError) { relation.to_sql }
    assert_match(/'kids\.label' was built before 'kids' was joined with `_as`/, error.message)
  end

  def test_merge_the_same_explicit_alias_from_two_relations_of_another_model_raises
    kids = Comment.joins(children: { _as: :kids })
    relation = Post.joins(:comments).merge(kids).merge(kids.where(kids: { label: "child" }))

    error = assert_raises(ArgumentError) { relation.to_sql }
    assert_match(/'kids' is given to more than one join, because more than one of the merged relations joins 'children' as 'kids'/, error.message)
    assert_match(/Chain them into one relation and merge that/, error.message)
  end

  def test_merge_the_same_explicit_alias_from_one_relation_of_another_model_joins_once
    parent = comment_with_a_child_labelled_child
    kids = Comment.joins(children: { _as: :kids })
    relation = Post.joins(:comments).merge(kids.merge(kids.where(kids: { label: "child" })))

    assert_equal ["comments", "kids"], joined_table_names(relation)
    assert_equal [parent.post], relation.to_a
  end

  private
    def joined_table_names(relation)
      relation.arel.join_sources.map { |join| join.left.name }
    end

    def comment_with_a_child_labelled_child
      child = Comment.where.not(parent_id: nil).sole
      child.update_columns(label: "child")
      child.parent
    end
end

class MergingDifferentRelationsTest < ActiveRecord::TestCase
  fixtures :posts, :authors, :author_addresses, :developers

  test "merging where relations" do
    hello_by_bob = Post.where(body: "hello").joins(:author).
      merge(Author.where(name: "Bob")).order("posts.id").pluck("posts.id")

    assert_equal [posts(:misc_by_bob).id,
                  posts(:other_by_bob).id], hello_by_bob
  end

  test "merging order relations" do
    posts_by_author_name = Post.limit(3).joins(:author).
      where.not("authors.name": "David").
      merge(Author.order(:name)).pluck("authors.name")

    assert_equal ["Bob", "Bob", "Mary"], posts_by_author_name

    posts_by_author_name = Post.limit(3).joins(:author).
      where.not("authors.name": "David").
      merge(Author.order("name")).pluck("authors.name")

    assert_equal ["Bob", "Bob", "Mary"], posts_by_author_name
  end

  test "merging order relations (using a hash argument)" do
    posts_by_author_name = Post.limit(4).joins(:author).
      where.not("authors.name": "David").
      merge(Author.order(name: :desc)).pluck("authors.name")

    assert_equal ["Mary", "Mary", "Mary", "Bob"], posts_by_author_name
  end

  test "merging order relations into includes references the merged table" do
    expected = Post.left_joins(:author).order("authors.name", "posts.id").map(&:id)

    assert_equal expected, Post.includes(:author).merge(Author.order(:name)).order(:id).map(&:id)
    assert_equal expected, Post.includes(:author).order(:title).merge(Author.reorder(:name)).order(:id).map(&:id)
    assert_equal expected, Post.includes(:author).merge(Author.order(Author.arel_table[:name])).order(:id).map(&:id)
    aliased = ActiveRecord::Relation.create(Author, table: Author.arel_table.alias("author")).order(:name)
    assert_equal expected, Post.includes(:author).merge(aliased).order(:id).map(&:id)

    assert_empty Post.all.merge(Post.order(:title)).references_values
  end

  test "merging reorder with a fallback order into includes references the merged table" do
    expected = Post.left_joins(:author).order("authors.name", "posts.id").map(&:id)
    scope = Author.reorder(nil).fallback_order(:name, Post.arel_table[:id])

    assert_equal expected, Post.includes(:author).order(:title).merge(scope).map(&:id)
  end

  test "relation merging (using a proc argument)" do
    dev = Developer.where(name: "Jamis").first

    comment_1 = dev.comments.create!(body: "I'm Jamis", post: Post.first)
    rating_1 = comment_1.ratings.create!

    comment_2 = dev.comments.create!(body: "I'm John", post: Post.first)
    comment_2.ratings.create!

    assert_equal dev.ratings, [rating_1]
  end

  test "merging where relation having arel equality with null relation" do
    arel_predicate = Arel::Nodes::NamedFunction.new("ABS", [Post.arel_table[:tags_count]]).eq(0)
    arel_relation = Post.where(arel_predicate)
    relation = arel_relation.merge(arel_relation.none)
    sql = relation.to_sql
    assert_match("AND", sql)
  end

  if ActiveRecord::Base.lease_connection.supports_common_table_expressions?
    test "merging relation with common table expression" do
      posts_with_tags = Post.with(posts_with_tags: Post.where("tags_count > 0")).from("posts_with_tags AS posts")
      posts_with_comments = Post.where("legacy_comments_count > 0")
      relation = posts_with_comments.merge(posts_with_tags).order("posts.id")

      assert_equal [1, 2, 7], relation.pluck(:id)
    end

    test "merging multiple relations with common table expression" do
      posts_with_tags = Post.with(posts_with_tags: Post.where("tags_count > 0"))
      posts_with_comments = Post.with(posts_with_comments: Post.where("legacy_comments_count > 0"))
      relation = posts_with_comments.merge(posts_with_tags)
        .joins("JOIN posts_with_tags pwt ON pwt.id = posts.id JOIN posts_with_comments pwc ON pwc.id = posts.id").order("posts.id")

      assert_equal [1, 2, 7], relation.pluck(:id)
    end

    test "relation merger leaves to database to decide what to do when multiple CTEs with same alias are passed" do
      posts_with_tags = Post.with(popular_posts: Post.where("tags_count > 0"))
      posts_with_comments = Post.with(popular_posts: Post.where("legacy_comments_count > 0"))
      relation = posts_with_tags.merge(posts_with_comments).joins("JOIN popular_posts pp ON pp.id = posts.id")

      assert_raises ActiveRecord::StatementInvalid do
        relation.load
      end
    end
  end
end
