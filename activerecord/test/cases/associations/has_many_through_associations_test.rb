# frozen_string_literal: true

require "cases/helper"
require "support/deprecated_associations_test_helpers"
require "models/post"
require "models/person"
require "models/reference"
require "models/job"
require "models/reader"
require "models/comment"
require "models/rating"
require "models/tag"
require "models/tagging"
require "models/author"
require "models/owner"
require "models/pet"
require "models/pet_treasure"
require "models/toy"
require "models/treasure"
require "models/contract"
require "models/company"
require "models/developer"
require "models/computer"
require "models/subscriber"
require "models/book"
require "models/subscription"
require "models/essay"
require "models/category"
require "models/categorization"
require "models/member"
require "models/member_detail"
require "models/membership"
require "models/club"
require "models/program"
require "models/program_offering"
require "models/enrollment"
require "models/organization"
require "models/user"
require "models/family"
require "models/family_tree"
require "models/section"
require "models/seminar"
require "models/session"
require "models/sharded"
require "models/cpk"
require "models/zine"
require "models/interest"
require "models/human"
require "models/dats"
require "models/ship"
require "models/hardback"

class RedundantJoinAuthor < ActiveRecord::Base
  self.table_name = "authors"

  has_many :scoped_comments, -> { joins(:post).where.not(posts: { id: nil }) }, class_name: "RedundantJoinComment", foreign_key: :author_id
  has_many :commented_post_authors, through: :scoped_comments, source: :post_author
end

class RedundantJoinComment < ActiveRecord::Base
  self.table_name = "comments"

  belongs_to :post
  has_one :post_author, through: :post, source: :author
end

class NestedJoinAuthor < ActiveRecord::Base
  self.table_name = "authors"

  has_many :general_categorizations, -> { joins(:category).where("categories.name": "General") },
    class_name: "NestedJoinCategorization", foreign_key: :author_id
  has_many :sibling_categorizations, through: :general_categorizations, source: :author_categorizations
  has_many :sibling_general_categories, through: :sibling_categorizations, source: :category
end

class NestedJoinCategorization < ActiveRecord::Base
  self.table_name = "categorizations"

  belongs_to :author, class_name: "NestedJoinAuthor", foreign_key: :author_id
  belongs_to :category
  has_many :author_categorizations, through: :author, source: :general_categorizations
end

class SourceTypeAuthor < ActiveRecord::Base
  self.table_name = "authors"

  has_many :general_posts, -> { joins(:categories).where("categories.name": "General") },
    class_name: "Post", foreign_key: :author_id
  has_many :general_taggings, through: :general_posts, source: :taggings
  has_many :posts_of_general_taggings, through: :general_taggings, source: :taggable, source_type: "Post"

  has_many :first_tagged_posts, -> { joins(:taggings).where("taggings.comment": "first") },
    class_name: "Post", foreign_key: :author_id
  has_many :first_taggings, through: :first_tagged_posts, source: :taggings
  has_many :posts_of_first_taggings, through: :first_taggings, source: :taggable, source_type: "Post"

  has_many :posts, foreign_key: :author_id
  has_many :taggings_commented_first, through: :posts, source: :first_taggings
  has_many :posts_of_taggings_commented_first, through: :taggings_commented_first, source: :taggable, source_type: "Post"
end

class CategoryWithThroughCounterCache < Category
  has_many :authors, through: :categorizations, counter_cache: :categorizations_count
end

class HasManyThroughAssociationsTest < ActiveRecord::TestCase
  fixtures :posts, :readers, :people, :comments, :authors, :categories, :taggings, :tags,
           :owners, :pets, :toys, :jobs, :references, :companies, :members, :author_addresses,
           :subscribers, :books, :subscriptions, :developers, :categorizations, :essays,
           :categories_posts, :clubs, :memberships, :organizations, :author_favorites,
           :sharded_blog_posts, :sharded_tags, :sharded_blog_posts_tags, :cpk_orders, :cpk_tags,
           :cpk_order_tags

  # Dummies to force column loads so query counts are clean.
  def setup
    Person.create first_name: "gummy"
    Reader.create person_id: 0, post_id: 0
  end

  def test_has_many_through_create_record
    assert books(:awdr).subscribers.create!(nick: "bob")
  end

  def test_create_new_owner_with_counter_cache_and_partial_inserts_disabled
    original_partial_inserts = ActiveRecord::Base.partial_inserts
    ActiveRecord::Base.partial_inserts = false
    category = CategoryWithThroughCounterCache.new(name: "New", authors: [Author.create!(name: "David")])

    assert_equal 1, category.categorizations_count

    category.save!

    assert_equal 1, category.reload.categorizations_count
  ensure
    ActiveRecord::Base.partial_inserts = original_partial_inserts
  end

  def test_marshal_dump
    preloaded = Post.includes(:first_blue_tags).first
    assert_equal preloaded, Marshal.load(Marshal.dump(preloaded))
  end

  def test_through_association_with_joins
    assert_equal [comments(:eager_other_comment1)], authors(:mary).comments.merge(Post.joins(:comments))
  end

  def test_through_association_with_left_joins
    assert_equal [comments(:eager_other_comment1)], authors(:mary).comments.merge(Post.left_joins(:comments))
  end

  def test_has_many_through_with_scope_joining_source_reflection_does_not_add_a_redundant_join
    commenter = RedundantJoinAuthor.create!(name: "commenter")
    post_author = Author.create!(name: "post author")
    post = Post.create!(author: post_author, title: "title", body: "body")
    RedundantJoinComment.create!(author_id: commenter.id, post: post, body: "comment")

    sql = commenter.commented_post_authors.to_sql

    assert_equal 1, sql.scan(/JOIN #{Regexp.escape(quote_table_name("posts"))}/).size
    assert_equal [post_author], commenter.commented_post_authors
  end

  def test_has_many_through_with_scope_joining_source_reflection_does_not_join_the_source_table_again
    sql = authors(:david).general_categories.to_sql

    # The chain joins `categories` as the `FROM` table, so the scope's own join
    # of it only matches the row the query already reads.
    assert_equal 1, sql.scan(/JOIN/).size, sql
    assert_no_match(/JOIN #{Regexp.escape(quote_table_name("categories"))}/, sql)

    assert_equal [categories(:general)], authors(:david).general_categories
  end

  def test_has_many_through_with_scope_hash_joining_source_reflection_does_not_join_the_source_table_again
    sql = authors(:david).hash_categories.to_sql

    # The source association is named as a `Hash` key, so its join goes the
    # same way, and the join nested under it is moved onto the `FROM` table,
    # which is the same row the dropped join read.
    assert_no_match(/JOIN #{Regexp.escape(quote_table_name("categories"))}/, sql)
    assert_match(
      / ON #{Regexp.escape(quote_table_name("categorizations_categories.category_id"))} = #{Regexp.escape(quote_table_name("categories.id"))}/,
      sql
    )

    assert_equal [categories(:general)] * 2, authors(:david).hash_categories
  end

  def test_has_many_through_with_scope_hash_joining_source_reflection_moves_the_joins_nested_under_it
    sql = authors(:david).nested_hash_categories.to_sql

    assert_no_match(/JOIN #{Regexp.escape(quote_table_name("categories"))}/, sql)
    assert_match(/JOIN #{Regexp.escape(quote_table_name("posts"))}/, sql)

    assert_equal [categories(:general)], authors(:david).nested_hash_categories
  end

  def test_has_many_through_with_scope_hash_joining_source_reflection_reads_nested_strings_as_names
    ["posts", ["posts"], [:categorizations, "posts"], [{ posts: "author" }, "categorizations"]].each do |nested|
      author = Class.new(ActiveRecord::Base) do
        def self.name = "Author"

        has_many :welcome_categorizations, -> {
          joins({ category: nested }, "INNER JOIN authors writers ON writers.id = categorizations.author_id")
            .where("posts.title": "Welcome to the weblog").where("writers.name = 'David'")
        }, class_name: "Categorization", foreign_key: :author_id
        has_many :welcome_categories, through: :welcome_categorizations, source: :category
      end.find(authors(:david).id)

      assert_equal [categories(:general)], author.welcome_categories.uniq, nested.inspect
    end
  end

  def test_nested_has_many_through_with_source_type_and_a_scope_that_joins_a_table
    author = SourceTypeAuthor.find(authors(:david).id)
    expected = [posts(:welcome), posts(:thinking)]

    assert_equal expected, author.posts_of_general_taggings.sort_by(&:id)
    assert_equal expected, SourceTypeAuthor.preload(:posts_of_general_taggings).find(author.id).posts_of_general_taggings.sort_by(&:id)
    assert_equal expected, SourceTypeAuthor.eager_load(:posts_of_general_taggings).find(author.id).posts_of_general_taggings.sort_by(&:id)
    assert_equal [author] * 2, SourceTypeAuthor.joins(:posts_of_general_taggings).where(id: author.id)
  end

  def test_nested_has_many_through_with_source_type_and_a_scope_that_joins_the_through_table
    author = SourceTypeAuthor.find(authors(:bob).id)
    # The scope picks the posts by one of their taggings, and all of them are read.
    expected = [posts(:misc_by_bob)] * 3 + [posts(:other_by_bob)]

    assert_equal expected, author.posts_of_first_taggings.sort_by(&:id)
    assert_equal expected, SourceTypeAuthor.preload(:posts_of_first_taggings).find(author.id).posts_of_first_taggings.sort_by(&:id)
    assert_equal expected.uniq, SourceTypeAuthor.eager_load(:posts_of_first_taggings).find(author.id).posts_of_first_taggings.sort_by(&:id)
    assert_equal [author] * 4, SourceTypeAuthor.joins(:posts_of_first_taggings).where(id: author.id)
  end

  def test_nested_has_many_through_with_source_type_applies_the_scope_of_the_source_of_the_through_association
    author = SourceTypeAuthor.find(authors(:mary).id)
    # The tagging of `misc_by_mary` has no comment.
    expected = [posts(:other_by_mary)]

    assert_equal expected, author.posts_of_taggings_commented_first
    assert_equal expected, SourceTypeAuthor.preload(:posts_of_taggings_commented_first).find(author.id).posts_of_taggings_commented_first
    assert_equal expected, SourceTypeAuthor.eager_load(:posts_of_taggings_commented_first).find(author.id).posts_of_taggings_commented_first
    assert_equal [author], SourceTypeAuthor.joins(:posts_of_taggings_commented_first).where(id: author.id)
  end

  def test_has_many_through_with_scope_joining_source_reflection_keeps_the_join_of_a_deeper_link
    author = NestedJoinAuthor.find(authors(:david).id)
    sql = author.sibling_general_categories.to_sql

    # Only the link the `FROM` table is joined to joins `categories` for
    # nothing. The deeper link reads an alias of `categorizations`, so its own
    # join of `categories` picks another row and is kept.
    assert_equal 1, sql.scan(/JOIN #{Regexp.escape(quote_table_name("categories"))}/).size, sql

    assert_equal [categories(:general)], author.sibling_general_categories
  end

  def test_through_association_with_through_scope_and_nested_where
    company = Company.create!(name: "special")
    developer = SpecialDeveloper.create!
    SpecialContract.create!(company: company, special_developer: developer)

    assert_equal [developer], company.special_developers.where.not("contracts.id": nil)
  end

  def test_nested_where_condition_on_a_joined_table_that_is_not_an_association
    company = Company.create!(name: "special")
    developer = SpecialDeveloper.create!
    SpecialContract.create!(company: company, special_developer: developer)

    relation = Company.joins(special_developers: :special_contracts)
      .where(special_developers: { contracts: { company: company } })

    assert_equal [company], relation
  end

  def test_tuple_where_condition_on_a_joined_table_that_is_not_an_association
    company = Company.create!(name: "special")
    developer = SpecialDeveloper.create!
    SpecialContract.create!(company: company, special_developer: developer)

    relation = SpecialDeveloper.joins(:special_contracts)
      .where([:id, "contracts.company"] => [[developer.id, company]])

    assert_equal [developer], relation
  end

  def test_preload_with_nested_association
    posts = Post.where(id: [authors(:david).id, authors(:mary).id]).
      preload(:author, :author_favorites_with_scope).order(:id).to_a

    assert_no_queries do
      posts.each(&:author)
      posts.each(&:author_favorites_with_scope)
      assert_equal 1, posts[0].author_favorites_with_scope.length
    end
  end

  def test_preload_sti_rhs_class
    developers = Developer.includes(:firms).all.to_a
    assert_no_queries do
      developers.each(&:firms)
    end
  end

  def test_preload_sti_middle_relation
    club = Club.create!(name: "Aaron cool banana club")
    member1 = Member.create!(name: "Aaron")
    member2 = Member.create!(name: "Cat")

    SuperMembership.create! club: club, member: member1
    CurrentMembership.create! club: club, member: member2

    club1 = Club.includes(:members).find_by_id club.id
    assert_equal [member1, member2].sort_by(&:id),
                 club1.members.sort_by(&:id)
  end

  def test_preload_multiple_instances_of_the_same_record
    club = Club.create!(name: "Aaron cool banana club")
    Membership.create! club: club, member: Member.create!(name: "Aaron")
    Membership.create! club: club, member: Member.create!(name: "Bob")

    preloaded_clubs = Club.joins(:memberships).preload(:membership).to_a
    assert_no_queries { preloaded_clubs.each(&:membership) }
  end

  def test_ordered_has_many_through
    person_prime = Class.new(ActiveRecord::Base) do
      def self.name; "Person"; end

      has_many :readers
      has_many :posts, -> { order("posts.id DESC") }, through: :readers
    end
    posts = person_prime.includes(:posts).first.posts

    assert_operator posts.length, :>, 1
    posts.each_cons(2) do |left, right|
      assert_operator left.id, :>, right.id
    end
  end

  def test_singleton_has_many_through
    book         = make_model "Book"
    subscription = make_model "Subscription"
    subscriber   = make_model "Subscriber"

    subscriber.primary_key = "nick"
    subscription.belongs_to :book,       anonymous_class: book
    subscription.belongs_to :subscriber, anonymous_class: subscriber

    book.has_many :subscriptions, anonymous_class: subscription
    book.has_many :subscribers, through: :subscriptions, anonymous_class: subscriber

    anonbook = book.first
    namebook = Book.find anonbook.id

    assert_operator anonbook.subscribers.count, :>, 0
    anonbook.subscribers.each do |s|
      assert_instance_of subscriber, s
    end
    assert_equal namebook.subscribers.map(&:id).sort,
                 anonbook.subscribers.map(&:id).sort
  end

  def test_no_pk_join_table_append
    lesson, _, student = make_no_pk_hm_t

    sicp = lesson.new(name: "SICP")
    ben = student.new(name: "Ben Bitdiddle")
    sicp.students << ben
    assert sicp.save!
  end

  def test_no_pk_join_table_delete
    lesson, lesson_student, student = make_no_pk_hm_t

    sicp = lesson.new(name: "SICP")
    ben = student.new(name: "Ben Bitdiddle")
    louis = student.new(name: "Louis Reasoner")
    sicp.students << ben
    sicp.students << louis
    assert sicp.save!

    sicp.students.reload
    assert_operator lesson_student.count, :>=, 2
    assert_no_difference("student.count") do
      assert_difference("lesson_student.count", -2) do
        sicp.students.destroy(*student.all.to_a)
      end
    end
  end

  def test_no_pk_join_model_callbacks
    lesson, lesson_student, student = make_no_pk_hm_t

    after_destroy_called = false
    lesson_student.after_destroy do
      after_destroy_called = true
    end

    sicp = lesson.new(name: "SICP")
    ben = student.new(name: "Ben Bitdiddle")
    sicp.students << ben
    assert sicp.save!

    sicp.students.reload
    sicp.students.destroy(*student.all.to_a)
    assert after_destroy_called, "after destroy should be called"
  end

  def test_pk_is_not_required_for_join
    post  = Post.includes(:scategories).first
    post2 = Post.includes(:categories).first

    assert_operator post.categories.length, :>, 0
    assert_equal post2.categories.sort_by(&:id), post.categories.sort_by(&:id)
  end

  def test_include?
    person = Person.new
    post = Post.new
    person.posts << post
    assert_includes person.posts, post
  end

  def test_associate_existing
    post   = posts(:thinking)
    person = people(:david)

    assert_queries_count(3) do
      post.people << person
    end

    assert_queries_count(1) do
      assert_includes post.people, person
    end

    assert_includes post.reload.people.reload, person
  end

  def test_delete_all_for_with_dependent_option_destroy
    person = people(:david)
    assert_equal 1, person.jobs_with_dependent_destroy.count

    assert_no_difference "Job.count" do
      assert_difference "Reference.count", -1 do
        assert_equal 1, person.reload.jobs_with_dependent_destroy.delete_all
      end
    end
  end

  def test_delete_all_for_with_dependent_option_nullify
    person = people(:david)
    assert_equal 1, person.jobs_with_dependent_nullify.count

    assert_no_difference "Job.count" do
      assert_no_difference "Reference.count" do
        assert_equal 1, person.reload.jobs_with_dependent_nullify.delete_all
      end
    end
  end

  def test_delete_all_for_with_dependent_option_delete_all
    person = people(:david)
    assert_equal 1, person.jobs_with_dependent_delete_all.count

    assert_no_difference "Job.count" do
      assert_difference "Reference.count", -1 do
        assert_equal 1, person.reload.jobs_with_dependent_delete_all.delete_all
      end
    end
  end

  def test_delete_all_on_association_clears_scope
    post = Post.create!(title: "Rails 6", body: "")
    people = post.people
    people.create!(first_name: "Jeb")
    people.delete_all
    assert_nil people.first
  end

  def test_concat
    person = people(:david)
    post   = posts(:thinking)
    result = post.people.concat [person]
    assert_equal 1, post.people.size
    assert_equal 1, post.people.reload.size
    assert_equal post.people, result
  end

  def test_associate_existing_record_twice_should_add_to_target_twice
    post   = posts(:thinking)
    person = people(:david)

    assert_difference "post.people.to_a.count", 2 do
      post.people << person
      post.people << person
    end
  end

  def test_associate_existing_record_twice_should_add_records_twice
    post   = posts(:thinking)
    person = people(:david)

    assert_difference "post.people.count", 2 do
      post.people << person
      post.people << person
    end
  end

  def test_add_two_instance_and_then_deleting
    post   = posts(:thinking)
    person = people(:david)

    post.people << person
    post.people << person

    counts = ["post.people.count", "post.people.to_a.count", "post.readers.count", "post.readers.to_a.count"]
    assert_difference counts, -2 do
      post.people.delete(person)
    end

    assert_not_includes post.people.reload, person
  end

  def test_associating_new
    assert_queries_count(1) { posts(:thinking) }
    new_person = nil # so block binding catches it

    assert_queries_count(0) do
      new_person = Person.new first_name: "bob"
    end

    # Associating new records always saves them
    # Thus, 1 query for the new person record, 1 query for the new join table record
    assert_queries_count(4) do
      posts(:thinking).people << new_person
    end

    assert_queries_count(1) do
      assert_includes posts(:thinking).people, new_person
    end

    assert_includes posts(:thinking).reload.people.reload, new_person
  end

  def test_associate_new_by_building
    assert_queries_count(1) { posts(:thinking) }

    assert_queries_count(0) do
      posts(:thinking).people.build(first_name: "Bob")
      posts(:thinking).people.new(first_name: "Ted")
    end

    # Should only need to load the association once
    assert_queries_count(1) do
      assert_includes posts(:thinking).people.collect(&:first_name), "Bob"
      assert_includes posts(:thinking).people.collect(&:first_name), "Ted"
    end

    # 2 queries for each new record (1 to save the record itself, 1 for the join model)
    #    * 2 new records = 4
    # + 1 query to save the actual post = 5
    assert_queries_count(7) do
      posts(:thinking).body += "-changed"
      posts(:thinking).save
    end

    assert_includes posts(:thinking).reload.people.reload.collect(&:first_name), "Bob"
    assert_includes posts(:thinking).reload.people.reload.collect(&:first_name), "Ted"
  end

  def test_build_then_save_with_has_many_inverse
    post   = posts(:thinking)
    person = post.people.build(first_name: "Bob")
    person.save
    post.reload

    assert_includes post.people, person
  end

  def test_build_then_save_with_has_one_inverse
    post   = posts(:thinking)
    person = post.single_people.build(first_name: "Bob")
    person.save
    post.reload

    assert_includes post.single_people, person
  end

  def test_build_then_remove_then_save
    post = posts(:thinking)
    post.people.build(first_name: "Bob")
    ted = post.people.build(first_name: "Ted")
    post.people.delete(ted)
    post.save!
    post.reload

    assert_equal ["Bob"], post.people.collect(&:first_name)
  end

  def test_both_parent_ids_set_when_saving_new
    post = Post.new(title: "Hello", body: "world")
    person = Person.new(first_name: "Sean")

    post.people = [person]
    post.save

    assert post.id
    assert person.id
    assert_equal post.id, post.readers.first.post_id
    assert_equal person.id, post.readers.first.person_id
  end

  def test_delete_association
    assert_queries_count(2) { posts(:welcome); people(:michael) }

    assert_queries_count(3) do
      posts(:welcome).people.delete(people(:michael))
    end

    assert_queries_count(1) do
      assert_empty posts(:welcome).people
    end

    assert_empty posts(:welcome).reload.people.reload
  end

  def test_destroy_association
    assert_no_difference "Person.count" do
      assert_difference "Reader.count", -1 do
        posts(:welcome).people.destroy(people(:michael))
      end
    end

    assert_empty posts(:welcome).reload.people
    assert_empty posts(:welcome).people.reload
  end

  def test_destroy_all
    assert_no_difference "Person.count" do
      assert_difference "Reader.count", -1 do
        posts(:welcome).people.destroy_all
      end
    end

    assert_empty posts(:welcome).reload.people
    assert_empty posts(:welcome).people.reload
  end

  def test_destroy_all_on_composite_primary_key_model
    tag = cpk_tags(:cpk_tag_loyal_customer)

    assert_not_empty(tag.orders.to_a)

    tag.orders.destroy_all
    assert_empty(tag.orders)
    assert_empty(tag.orders.reload)
  end

  def test_composite_primary_key_join_table
    order = Cpk::Order.create(shop_id: 1, status: "open")
    tag = cpk_tags(:cpk_tag_loyal_customer)

    order_tag = Cpk::OrderTag.create(order_id: order.id_value, tag_id: tag.id, attached_by: "Nikita")

    assert_equal(order, order_tag.order)
    assert_equal(tag, order_tag.tag)
    order_tag.update(attached_reason: "This is our loyal customer")

    order_tag = order.order_tags.find { |order_tag| order_tag.tag_id == tag.id }

    assert_equal("This is our loyal customer", order_tag.attached_reason)
  end

  def test_destroy_all_on_association_clears_scope
    post = Post.create!(title: "Rails 6", body: "")
    people = post.people
    people.create!(first_name: "Jeb")
    people.destroy_all
    assert_nil people.first
  end

  def test_destroy_on_association_clears_scope
    post = Post.create!(title: "Rails 6", body: "")
    people = post.people
    person = people.create!(first_name: "Jeb")
    people.destroy(person)
    assert_nil people.first
  end

  def test_delete_on_association_clears_scope
    post = Post.create!(title: "Rails 6", body: "")
    people = post.people
    person = people.create!(first_name: "Jeb")
    people.delete(person)
    assert_nil people.first
  end

  def test_should_raise_exception_for_destroying_mismatching_records
    assert_no_difference ["Person.count", "Reader.count"] do
      assert_raise(ActiveRecord::AssociationTypeMismatch) { posts(:welcome).people.destroy(posts(:thinking)) }
    end
  end

  def test_delete_through_belongs_to_with_dependent_nullify
    Reference.make_comments = true

    person    = people(:michael)
    job       = jobs(:magician)
    reference = Reference.where(job_id: job.id, person_id: person.id).first

    assert_no_difference ["Job.count", "Reference.count"] do
      assert_difference "person.jobs.count", -1 do
        person.jobs_with_dependent_nullify.delete(job)
      end
    end

    assert_nil reference.reload.job_id
  ensure
    Reference.make_comments = false
  end

  def test_delete_through_belongs_to_with_dependent_delete_all
    Reference.make_comments = true

    person = people(:michael)
    job    = jobs(:magician)

    # Make sure we're not deleting everything
    assert person.jobs.count >= 2

    assert_no_difference "Job.count" do
      assert_difference ["person.jobs.count", "Reference.count"], -1 do
        person.jobs_with_dependent_delete_all.delete(job)
      end
    end

    # Check that the destroy callback on Reference did not run
    assert_nil person.reload.comments
  ensure
    Reference.make_comments = false
  end

  def test_delete_through_belongs_to_with_dependent_destroy
    Reference.make_comments = true

    person = people(:michael)
    job    = jobs(:magician)

    # Make sure we're not deleting everything
    assert person.jobs.count >= 2

    assert_no_difference "Job.count" do
      assert_difference ["person.jobs.count", "Reference.count"], -1 do
        person.jobs_with_dependent_destroy.delete(job)
      end
    end

    # Check that the destroy callback on Reference ran
    assert_equal "Reference destroyed", person.reload.comments
  ensure
    Reference.make_comments = false
  end

  def test_belongs_to_with_dependent_destroy
    person = PersonWithDependentDestroyJobs.find(1)

    # Create a reference which is not linked to a job. This should not be destroyed.
    person.references.create!

    assert_no_difference "Job.count" do
      assert_difference "Reference.count", -person.jobs.count do
        person.destroy
      end
    end
  end

  def test_belongs_to_with_dependent_delete_all
    person = PersonWithDependentDeleteAllJobs.find(1)

    # Create a reference which is not linked to a job. This should not be destroyed.
    person.references.create!

    assert_no_difference "Job.count" do
      assert_difference "Reference.count", -person.jobs.count do
        person.destroy
      end
    end
  end

  def test_belongs_to_with_dependent_nullify
    person = PersonWithDependentNullifyJobs.find(1)

    references = person.references.to_a

    assert_no_difference ["Reference.count", "Job.count"] do
      person.destroy
    end

    references.each do |reference|
      assert_nil reference.reload.job_id
    end
  end

  def test_update_counter_caches_on_delete
    post = posts(:welcome)
    tag  = post.tags.create!(name: "doomed")

    assert_difference ["post.reload.tags_count"], -1 do
      posts(:welcome).tags.delete(tag)
    end
  end

  def test_update_counter_caches_on_delete_with_dependent_destroy
    post = posts(:welcome)
    tag  = post.tags.create!(name: "doomed")
    post.update_columns(tags_with_destroy_count: post.tags.count)

    assert_difference ["post.reload.tags_with_destroy_count"], -1 do
      posts(:welcome).tags_with_destroy.delete(tag)
    end
  end

  def test_update_counter_caches_on_delete_with_dependent_nullify
    post = posts(:welcome)
    tag  = post.tags.create!(name: "doomed")
    post.update_columns(tags_with_nullify_count: post.tags.count)

    assert_no_difference "post.reload.tags_count" do
      assert_difference "post.reload.tags_with_nullify_count", -1 do
        posts(:welcome).tags_with_nullify.delete(tag)
      end
    end
  end

  def test_update_counter_caches_on_replace_association
    post = posts(:welcome)
    tag  = post.tags.create!(name: "doomed")
    tag.tagged_posts << posts(:thinking)

    tag.tagged_posts = []
    post.reload

    assert_equal(post.taggings.count, post.tags_count)
  end

  def test_update_counter_caches_on_destroy
    post = posts(:welcome)
    tag  = post.tags.create!(name: "doomed")

    assert_difference "post.reload.tags_count", -1 do
      tag.tagged_posts.destroy(post)
    end
  end

  def test_size_with_counter_cache_shared_with_the_through_association
    model = Class.new(Post) do
      def self.name = "Post"
      has_many :counted_tags, through: :taggings, source: :tag, counter_cache: :tags_count
    end
    general = tags(:general)
    tags = model.create!(title: "title", body: "body").counted_tags
    assert_no_queries { assert_equal 0, tags.size }

    tags << general
    assert_equal 1, tags.size

    tags.destroy(general)
    assert_equal 0, tags.size
  end

  def test_update_counter_caches_on_destroy_with_indestructible_through_record
    post = posts(:welcome)
    tag  = post.indestructible_tags.create!(name: "doomed")
    post.update_columns(indestructible_tags_count: post.indestructible_tags.count)

    assert_no_difference "post.reload.indestructible_tags_count" do
      posts(:welcome).indestructible_tags.destroy(tag)
    end
  end

  def test_replacing_built_records_of_new_owner_with_counter_cache
    post = Post.new(title: "Tagged", body: "Body")
    post.taggings.build(tag: tags(:general))
    post.tags = [tags(:misc)]
    post.save!

    assert_equal [tags(:misc)], post.reload.tags
    assert_equal 1, post.tags_count
  end

  def test_removing_from_new_owner_with_counter_cache_incremented_in_memory
    author = authors(:david)

    [true, false].each do |partial_inserts|
      Category.with(partial_inserts: partial_inserts) do
        [
          -> (category) { category.authors.clear },
          -> (category) { category.authors.delete(author) },
          -> (category) { category.authors = [] },
        ].each do |remove|
          category = CategoryWithThroughCounterCache.new(name: "New", authors: [author])
          assert_equal 1, category.categorizations_count

          remove.call(category)
          category.save!

          assert_empty category.reload.authors
          assert_equal 0, category.categorizations_count.to_i
        end
      end
    end
  end

  def test_does_not_update_source_counter_cache_on_removing_from_new_owner
    category = categories(:general)
    Category.reset_counters(category.id, :categorizations)
    author = Author.new
    author.categories << category

    assert_no_difference -> { category.reload.categorizations_count } do
      author.categories = []
    end
    assert_empty author.categorizations
  end

  def test_does_not_update_source_counter_cache_on_delete_of_record_not_in_association
    category = categories(:general)
    Category.reset_counters(category.id, :categorizations)
    author = Author.create!(name: "Without categories")

    assert_no_difference -> { category.reload.categorizations_count } do
      author.categories.delete(category)
    end
  end

  def create_author_with_general_twice_and_technology
    author = Author.create!(name: "Author")
    author.categories << categories(:general) << categories(:general) << categories(:technology)
    author
  end

  def test_delete_updates_source_counter_cache_for_each_through_record_of_a_record
    general = categories(:general)
    author = create_author_with_general_twice_and_technology

    assert_difference [-> { Categorization.count }, -> { general.reload.categorizations_count }], -2 do
      author.categories.delete(general)
    end
  end

  def test_delete_several_updates_source_counter_cache_for_each_through_record
    general, technology, cooking = categories(:general, :technology, :cooking)
    Category.reset_counters(cooking.id, :categorizations)
    author = create_author_with_general_twice_and_technology

    assert_difference(
      -> { Categorization.count } => -3,
      -> { general.reload.categorizations_count } => -2,
      -> { technology.reload.categorizations_count } => -1,
      -> { cooking.reload.categorizations_count } => 0
    ) do
      author.categories.delete(general, technology, cooking)
    end
  end

  def test_clear_updates_source_counter_cache_for_each_through_record
    general, technology = categories(:general, :technology)
    author = create_author_with_general_twice_and_technology

    assert_difference(
      -> { Categorization.count } => -3,
      -> { general.reload.categorizations_count } => -2,
      -> { technology.reload.categorizations_count } => -1
    ) do
      author.categories.clear
    end
  end

  def test_replace_updates_source_counter_cache_for_each_through_record
    general, technology = categories(:general, :technology)
    author = create_author_with_general_twice_and_technology

    assert_difference(
      -> { Categorization.count } => -2,
      -> { general.reload.categorizations_count } => -2,
      -> { technology.reload.categorizations_count } => 0
    ) do
      author.categories = [technology]
    end
  end

  def test_nullify_updates_source_counter_cache_for_each_through_record
    author_class = Class.new(Author) do
      def self.name; "Author"; end
      has_many :nullified_categories, through: :categorizations, source: :category, dependent: :nullify
    end
    general, technology = categories(:general, :technology)
    author = author_class.find(create_author_with_general_twice_and_technology.id)

    assert_difference(
      -> { Categorization.count } => 0,
      -> { general.reload.categorizations_count } => -2,
      -> { technology.reload.categorizations_count } => -1
    ) do
      author.nullified_categories.clear
    end
  end

  def test_delete_updates_source_counter_cache_once_for_a_through_record_repeated_by_a_join
    general, technology = categories(:general, :technology)
    Category.reset_counters(technology.id, :categorizations)
    author = Author.create!(name: "Author")
    author.categories << general

    assert_difference(
      -> { Categorization.count } => -1,
      -> { general.reload.categorizations_count } => -1,
      -> { technology.reload.categorizations_count } => 0
    ) do
      author.hash_categories.delete(general, technology)
    end
  end

  class NamedCategorization < ActiveRecord::Base
    self.table_name = "categorizations"
    belongs_to :category, foreign_key: :named_category_name, primary_key: :name, counter_cache: :categorizations_count
  end

  class NamedCategorizationAuthor < ActiveRecord::Base
    self.table_name = "authors"
    has_many :categorizations, class_name: "NamedCategorization", foreign_key: :author_id
    has_many :categories, through: :categorizations
  end

  def test_delete_updates_source_counter_cache_found_by_another_key
    general, technology = categories(:general, :technology)
    author = NamedCategorizationAuthor.create!(name: "Author")
    author.categories << general << general << technology

    assert_difference(
      -> { NamedCategorization.count } => -3,
      -> { general.reload.categorizations_count } => -2,
      -> { technology.reload.categorizations_count } => -1
    ) do
      author.categories.delete(general, technology)
    end
  end

  def test_delete_does_not_update_source_counter_cache_of_another_record_with_the_same_key
    general, technology = categories(:general, :technology)
    author = NamedCategorizationAuthor.create!(name: "Author")
    author.categories << general << technology
    other_general = Category.create!(name: "General")
    Category.reset_counters(other_general.id, :categorizations)

    assert_difference(
      -> { general.reload.categorizations_count } => -1,
      -> { technology.reload.categorizations_count } => -1,
      -> { other_general.reload.categorizations_count } => 0
    ) do
      author.categories.delete(general, technology)
    end
  end

  if current_adapter?(:Mysql2Adapter, :TrilogyAdapter)
    def test_delete_updates_source_counter_cache_found_by_a_case_insensitive_key
      general, technology = categories(:general, :technology)
      author = NamedCategorizationAuthor.create!(name: "Author")
      author.categories << general << technology
      author.categorizations.find_by!(named_category_name: "General").update!(named_category_name: "general")

      assert_difference [-> { general.reload.categorizations_count }, -> { technology.reload.categorizations_count }], -1 do
        author.categories.delete(general, technology)
      end
    end
  end

  def test_updates_source_counter_cache_on_delete_from_new_owner_with_id
    category = categories(:general)
    Category.reset_counters(category.id, :categorizations)
    author = Author.create!(name: "With category")
    author.categories << category

    assert_difference [-> { Categorization.count }, -> { category.reload.categorizations_count }], -1 do
      Author.new(id: author.id).categories.delete(category)
    end
  end

  def test_replace_association
    assert_queries_count(4) { posts(:welcome); people(:david); people(:michael); posts(:welcome).people.reload }

    # 1 query to delete the existing reader (michael)
    # 1 query to associate the new reader (david)
    assert_queries_count(4) do
      posts(:welcome).people = [people(:david)]
    end

    assert_no_queries do
      assert_includes posts(:welcome).people, people(:david)
      assert_not_includes posts(:welcome).people, people(:michael)
    end

    assert_includes posts(:welcome).reload.people.reload, people(:david)
    assert_not_includes posts(:welcome).reload.people.reload, people(:michael)
  end

  def test_replace_association_with_duplicates
    post   = posts(:thinking)
    person = people(:david)

    assert_difference "post.people.count", 2 do
      post.people = [person]
      post.people = [person, person]
    end
  end

  def test_replace_order_is_preserved
    posts(:welcome).people.clear
    posts(:welcome).people = [people(:david), people(:michael)]
    assert_equal [people(:david).id, people(:michael).id], posts(:welcome).readers.order("id").map(&:person_id)

    # Test the inverse order in case the first success was a coincidence
    posts(:welcome).people.clear
    posts(:welcome).people = [people(:michael), people(:david)]
    assert_equal [people(:michael).id, people(:david).id], posts(:welcome).readers.order("id").map(&:person_id)
  end

  def test_replace_by_id_order_is_preserved
    posts(:welcome).people.clear
    posts(:welcome).person_ids = [people(:david).id, people(:michael).id]
    assert_equal [people(:david).id, people(:michael).id], posts(:welcome).readers.order("id").map(&:person_id)

    # Test the inverse order in case the first success was a coincidence
    posts(:welcome).people.clear
    posts(:welcome).person_ids = [people(:michael).id, people(:david).id]
    assert_equal [people(:michael).id, people(:david).id], posts(:welcome).readers.order("id").map(&:person_id)
  end

  def test_associate_with_create
    assert_queries_count(1) { posts(:thinking) }

    # 1 query for the new record, 1 for the join table record
    # No need to update the actual collection yet!
    assert_queries_count(4) do
      posts(:thinking).people.create(first_name: "Jeb")
    end

    # *Now* we actually need the collection so it's loaded
    assert_queries_count(1) do
      assert_includes posts(:thinking).people.collect(&:first_name), "Jeb"
    end

    assert_includes posts(:thinking).reload.people.reload.collect(&:first_name), "Jeb"
  end

  def test_through_record_is_built_when_created_with_where
    assert_difference("posts(:thinking).readers.count", 1) do
      posts(:thinking).people.where(readers: { skimmer: true }).create(first_name: "Jeb")
    end
    reader = posts(:thinking).readers.last
    assert_true reader.skimmer
  end

  def test_through_record_does_not_receive_array_where_values_when_created_with_where
    assert_difference("posts(:thinking).readers.count", 1) do
      posts(:thinking).people.where(readers: { skimmer: [true, false] }).create(first_name: "Jeb")
    end
    reader = posts(:thinking).readers.last
    assert_equal false, reader.skimmer
  end

  class ArrayWherePost < ActiveRecord::Base
    self.table_name = "posts"
    self.inheritance_column = nil

    has_many :skimming_readers, -> { where(skimmer: [true, false]) }, class_name: "::Reader", foreign_key: :post_id
    has_many :skimming_people, through: :skimming_readers, source: :person, class_name: "::Person"

    has_many :readers, class_name: "::Reader", foreign_key: :post_id
    has_many :people_with_skimmer_set, -> { where(readers: { skimmer: [true, false] }) }, through: :readers, source: :person

    has_many :second_readers, -> { order(:id).offset(1).limit(1) }, class_name: "::Reader", foreign_key: :post_id, limits_per_record: true
    has_many :second_people_with_skimmer_set, -> { where(readers: { skimmer: [true, false] }) }, through: :second_readers, source: :person

    has_many :offset_readers, -> { order(:id).offset(1).limit(1) }, class_name: "::Reader", foreign_key: :post_id, limits_per_record: false
    has_many :offset_people_with_skimmer_set, -> { where(readers: { skimmer: [true, false] }) }, through: :offset_readers, source: :person

    has_many :skimmers, -> { where(::Reader.arel_table[:skimmer].eq(true).and(::Reader.arel_table[:skimmer])) }, through: :readers, source: :person
  end

  class JoinConditionPost < ActiveRecord::Base
    self.table_name = "posts"
    self.inheritance_column = nil

    has_many :readers, class_name: "::Reader", foreign_key: :post_id

    first_post_id = ::Reader.arel_table[:first_post_id]
    SCOPES = {
      with_nil_in_list: -> { where(readers: { first_post_id: [1, nil] }) },
      with_range: -> { where(readers: { first_post_id: 1..2 }) },
      with_beginless_range: -> { where(readers: { first_post_id: ..2 }) },
      with_not: -> { where.not(readers: { first_post_id: 3 }) },
      with_not_in_list: -> { where.not(readers: { first_post_id: [3, 4] }) },
      with_or: -> { where(readers: { first_post_id: 1 }).or(where(readers: { first_post_id: 2 })) },
      with_target_condition: -> { where(first_post_id.lt(3).and(::Person.arel_table[:id].not_eq(nil))) },
    }.freeze
    SCOPES.each do |name, scope|
      has_many :"people_#{name}", scope, through: :readers, source: :person
    end
  end

  class ArrayWherePerson < ActiveRecord::Base
    self.table_name = "people"

    belongs_to :number1_fan, class_name: name
    has_many :agents, class_name: name, foreign_key: :primary_contact_id
    has_many :fans_with_gender, -> { where(gender: ["M", "F"]) }, through: :agents, source: :number1_fan
  end

  def test_through_record_does_not_receive_array_where_values_from_through_scope
    post = ArrayWherePost.find(posts(:thinking).id)
    person = people(:david)
    post.skimming_people << person

    reader = Reader.where(post_id: post.id, person_id: person.id).last
    assert_not_nil reader
    assert_equal false, reader.skimmer
  end

  def test_delete_keeps_through_records_outside_array_where_values
    post = ArrayWherePost.create!(title: "title", body: "body")
    person = people(:david)
    post.readers.create!(person: person, skimmer: true)
    other_reader = post.readers.create!(person: person, skimmer: nil)

    post.people_with_skimmer_set.delete(person)

    assert_equal [other_reader], post.readers.reload
  end

  JoinConditionPost::SCOPES.each_key do |name|
    define_method(:"test_delete_keeps_through_records_outside_the_scope_#{name}") do
      post = JoinConditionPost.create!(title: "title", body: "body")
      person = people(:david)
      post.readers.create!(person: person, first_post_id: 1)
      other_reader = post.readers.create!(person: person, first_post_id: 3)

      assert_equal [person], post.association(:"people_#{name}").reader
      post.association(:"people_#{name}").reader.delete(person)

      assert_equal [other_reader], post.readers.reload
    end
  end

  def test_delete_with_array_where_values_through_an_offset
    post = ArrayWherePost.create!(title: "title", body: "body")
    person = people(:david)
    first_reader = post.readers.create!(person: person, skimmer: nil)
    post.readers.create!(person: person, skimmer: true)

    assert_equal [person], post.second_people_with_skimmer_set
    post.second_people_with_skimmer_set.delete(person)

    assert_equal [first_reader], post.readers.reload
  end

  def test_delete_with_array_where_values_through_an_offset_not_per_record
    post = ArrayWherePost.create!(title: "title", body: "body")
    person = people(:david)
    post.readers.create!(person: person, skimmer: true)
    other_reader = post.readers.create!(person: person, skimmer: nil)

    post.offset_people_with_skimmer_set.delete(person)

    assert_includes post.readers.reload, other_reader
  end

  def test_delete_with_array_where_values_on_the_target_of_a_self_join
    person = ArrayWherePerson.create!(first_name: "person")
    fan = ArrayWherePerson.create!(first_name: "fan", gender: "F")
    agent = person.agents.create!(first_name: "agent", number1_fan: fan)

    assert_equal [fan], person.fans_with_gender
    person.fans_with_gender.delete(fan)

    assert_not ArrayWherePerson.exists?(agent.id)
    assert ArrayWherePerson.exists?(fan.id)
  end

  def test_delete_with_an_attribute_as_a_condition_in_the_scope
    post = ArrayWherePost.create!(title: "title", body: "body")
    person = people(:david)
    post.readers.create!(person: person, skimmer: true)
    other_reader = post.readers.create!(person: person, skimmer: false)

    post.skimmers.delete(person)

    assert_equal [other_reader], post.readers.reload
  end

  class LimitedThroughPerson < ActiveRecord::Base
    self.table_name = "people"

    with_options class_name: "::Reference", foreign_key: :person_id do
      has_many :references
      has_many :first_references, -> { order(:id).limit(2) }, limits_per_record: true
      has_many :second_references, -> { order(:id).offset(1).limit(1) }, limits_per_record: true
      has_one :last_reference, -> { order(id: :desc) }, limits_per_record: true
    end

    with_options source: :job do
      has_many :first_jobs, through: :first_references
      has_many :first_jobs_destroy, through: :first_references, dependent: :destroy
      has_many :first_jobs_nullify, through: :first_references, dependent: :nullify
      has_many :second_jobs, through: :second_references
      has_many :last_jobs, through: :last_reference
    end
  end

  def create_limited_through_person
    person = LimitedThroughPerson.create!(first_name: "person")
    person.references.create!([{ job: jobs(:unicyclist) }, { job: jobs(:magician) }, { job: jobs(:unicyclist) }])
    person
  end

  def test_delete_keeps_a_through_record_the_limit_does_not_pick
    person = create_limited_through_person

    person.first_jobs.delete(jobs(:unicyclist))

    assert_equal [jobs(:magician).id, jobs(:unicyclist).id], person.references.order(:id).pluck(:job_id)
  end

  def test_destroy_keeps_a_through_record_the_limit_does_not_pick
    person = create_limited_through_person

    person.first_jobs.destroy(jobs(:unicyclist))

    assert_equal [jobs(:magician).id, jobs(:unicyclist).id], person.references.order(:id).pluck(:job_id)
  end

  def test_replace_keeps_a_through_record_the_limit_does_not_pick
    person = create_limited_through_person

    person.first_jobs = [jobs(:magician)]

    assert_equal [jobs(:magician).id, jobs(:unicyclist).id], person.references.order(:id).pluck(:job_id)
  end

  def test_delete_with_dependent_destroy_keeps_a_through_record_the_limit_does_not_pick
    person = create_limited_through_person

    person.first_jobs_destroy.delete(jobs(:unicyclist))

    assert_equal [jobs(:magician).id, jobs(:unicyclist).id], person.references.order(:id).pluck(:job_id)
  end

  def test_destroy_with_dependent_destroy_keeps_a_through_record_the_limit_does_not_pick
    person = create_limited_through_person

    person.first_jobs_destroy.destroy(jobs(:unicyclist))

    assert_equal [jobs(:magician).id, jobs(:unicyclist).id], person.references.order(:id).pluck(:job_id)
  end

  def test_replace_with_dependent_destroy_keeps_a_through_record_the_limit_does_not_pick
    person = create_limited_through_person

    person.first_jobs_destroy = [jobs(:magician)]

    assert_equal [jobs(:magician).id, jobs(:unicyclist).id], person.references.order(:id).pluck(:job_id)
  end

  def test_delete_with_dependent_nullify_keeps_a_through_record_the_limit_does_not_pick
    person = create_limited_through_person

    person.first_jobs_nullify.delete(jobs(:unicyclist))

    assert_equal [nil, jobs(:magician).id, jobs(:unicyclist).id], person.references.order(:id).pluck(:job_id)
  end

  def test_destroy_with_dependent_nullify_keeps_a_through_record_the_limit_does_not_pick
    person = create_limited_through_person

    person.first_jobs_nullify.destroy(jobs(:unicyclist))

    assert_equal [jobs(:magician).id, jobs(:unicyclist).id], person.references.order(:id).pluck(:job_id)
  end

  def test_replace_with_dependent_nullify_keeps_a_through_record_the_limit_does_not_pick
    person = create_limited_through_person

    person.first_jobs_nullify = [jobs(:magician)]

    assert_equal [nil, jobs(:magician).id, jobs(:unicyclist).id], person.references.order(:id).pluck(:job_id)
  end

  def test_delete_through_an_offset_deletes_the_through_record_it_picks
    person = create_limited_through_person

    person.second_jobs.delete(jobs(:unicyclist))
    assert_equal 3, person.references.count

    person.second_jobs.delete(jobs(:magician))
    assert_equal [jobs(:unicyclist).id] * 2, person.references.pluck(:job_id)
  end

  def test_delete_through_a_has_one_deletes_the_through_record_its_order_picks
    person = create_limited_through_person

    person.last_jobs.delete(jobs(:magician))
    assert_equal 3, person.references.count

    person.last_jobs.delete(jobs(:unicyclist))
    assert_equal [jobs(:unicyclist).id, jobs(:magician).id], person.references.order(:id).pluck(:job_id)
  end

  class LimitedThroughOrder < Cpk::Order
    has_many :first_books, -> { order(:id).limit(2) }, class_name: "Cpk::Book", foreign_key: [:shop_id, :order_id],
      limits_per_record: true
    has_many :first_authors, through: :first_books, source: :author
  end

  def test_delete_through_a_limit_on_a_composite_primary_key
    order = LimitedThroughOrder.create!(id: [1, 2_000])
    author, other_author = Cpk::Author.create!(name: "a"), Cpk::Author.create!(name: "b")
    order.books.create!(id: [author.id, 2_001])
    order.books.create!(id: [other_author.id, 2_002])
    order.books.create!(id: [author.id, 2_003])

    order.first_authors.delete(author)

    assert_equal [2_002, 2_003], order.books.reload.map(&:id_value).sort
  end

  def test_associate_with_create_and_no_options
    peeps = posts(:thinking).people.count
    posts(:thinking).people.create(first_name: "foo")
    assert_equal peeps + 1, posts(:thinking).people.count
  end

  def test_associate_with_create_with_through_having_conditions
    impatient_people = posts(:thinking).impatient_people.count
    posts(:thinking).impatient_people.create!(first_name: "foo")
    assert_equal impatient_people + 1, posts(:thinking).impatient_people.count
  end

  def test_associate_with_create_exclamation_and_no_options
    peeps = posts(:thinking).people.count
    posts(:thinking).people.create!(first_name: "foo")
    assert_equal peeps + 1, posts(:thinking).people.count
  end

  def test_create_on_new_record
    p = Post.new

    error = assert_raises(ActiveRecord::RecordNotSaved) { p.people.create(first_name: "mew") }
    assert_equal "You cannot call create unless the parent is saved", error.message

    error = assert_raises(ActiveRecord::RecordNotSaved) { p.people.create!(first_name: "snow") }
    assert_equal "You cannot call create unless the parent is saved", error.message
  end

  def test_associate_with_create_and_invalid_options
    firm = companies(:first_firm)
    assert_no_difference("firm.developers.count") { assert_nothing_raised { firm.developers.create(name: "0") } }
  end

  def test_associate_with_create_and_valid_options
    firm = companies(:first_firm)
    assert_difference("firm.developers.count", 1) { firm.developers.create(name: "developer") }
  end

  def test_associate_with_create_bang_and_invalid_options
    firm = companies(:first_firm)
    assert_no_difference("firm.developers.count") { assert_raises(ActiveRecord::RecordInvalid) { firm.developers.create!(name: "0") } }
  end

  def test_associate_with_create_bang_and_valid_options
    firm = companies(:first_firm)
    assert_difference("firm.developers.count", 1) { firm.developers.create!(name: "developer") }
  end

  def test_push_with_invalid_record
    firm = companies(:first_firm)
    assert_raises(ActiveRecord::RecordInvalid) { firm.developers << Developer.new(name: "0") }
  end

  def test_push_with_invalid_join_record
    repair_validations(Contract) do
      Contract.validate { |r| r.errors.add(:base, "Invalid Contract") }

      firm = companies(:first_firm)
      lifo = Developer.new(name: "lifo")
      assert_raises(ActiveRecord::RecordInvalid) do
        assert_deprecated(ActiveRecord.deprecator) { firm.developers << lifo }
      end

      lifo = Developer.create!(name: "lifo")
      assert_raises(ActiveRecord::RecordInvalid) do
        assert_deprecated(ActiveRecord.deprecator) { firm.developers << lifo }
      end
    end
  end

  def test_clear_associations
    assert_queries_count(2) { posts(:welcome); posts(:welcome).people.reload }

    assert_queries_count(1) do
      posts(:welcome).people.clear
    end

    assert_no_queries do
      assert_empty posts(:welcome).people
    end

    assert_empty posts(:welcome).reload.people.reload
  end

  def test_association_callback_ordering
    Post.reset_log
    log = Post.log
    post = posts(:thinking)

    post.people_with_callbacks << people(:michael)
    assert_equal [
      [:added, :before, "Michael"],
      [:added, :after, "Michael"]
    ], log.last(2)

    post.people_with_callbacks.push(people(:david), Person.create!(first_name: "Bob"), Person.new(first_name: "Lary"))
    assert_equal [
      [:added, :before, "David"],
      [:added, :after, "David"],
      [:added, :before, "Bob"],
      [:added, :after, "Bob"],
      [:added, :before, "Lary"],
      [:added, :after, "Lary"]
    ], log.last(6)

    post.people_with_callbacks.build(first_name: "Ted")
    assert_equal [
      [:added, :before, "Ted"],
      [:added, :after, "Ted"]
    ], log.last(2)

    post.people_with_callbacks.create(first_name: "Sam")
    assert_equal [
      [:added, :before, "Sam"],
      [:added, :after, "Sam"]
    ], log.last(2)

    post.people_with_callbacks = [people(:michael), people(:david), Person.new(first_name: "Julian"), Person.create!(first_name: "Roger")]
    assert_equal((%w(Ted Bob Sam Lary) * 2).sort, log[-12..-5].collect(&:last).sort)
    assert_equal [
      [:added, :before, "Julian"],
      [:added, :after, "Julian"],
      [:added, :before, "Roger"],
      [:added, :after, "Roger"]
    ], log.last(4)

    post.people_with_callbacks.build { |person| person.first_name = "Ted" }
    assert_equal [
      [:added, :before, "Ted"],
      [:added, :after, "Ted"]
    ], log.last(2)

    post.people_with_callbacks.create { |person| person.first_name = "Sam" }
    assert_equal [
      [:added, :before, "Sam"],
      [:added, :after, "Sam"]
    ], log.last(2)
  end

  def test_dynamic_find_should_respect_association_include
    # SQL error in sort clause if :include is not included
    # due to Unknown column 'comments.id'
    assert Person.find(1).posts_with_comments_sorted_by_comment_id.find_by_title("Welcome to the weblog")
  end

  def test_count_with_include_should_alias_join_table
    assert_equal 2, people(:michael).posts.includes(:readers).count
  end

  def test_inner_join_with_quoted_table_name
    assert_equal 2, people(:michael).jobs.size
  end

  def test_get_ids
    assert_equal [posts(:welcome).id, posts(:authorless).id].sort, people(:michael).post_ids.sort
  end

  def test_get_ids_for_has_many_through_with_conditions_should_not_preload
    Tagging.create!(taggable_type: "Post", taggable_id: posts(:welcome).id, tag: tags(:misc))
    assert_not_called(ActiveRecord::Associations::Preloader, :new) do
      posts(:welcome).misc_tag_ids
    end
  end

  def test_get_ids_for_loaded_associations
    person = people(:michael)
    person.posts.reload
    assert_no_queries do
      person.post_ids
      person.post_ids
    end
  end

  def test_get_ids_for_unloaded_associations_does_not_load_them
    person = people(:michael)
    assert_not_predicate person.posts, :loaded?
    assert_equal [posts(:welcome).id, posts(:authorless).id].sort, person.post_ids.sort
    assert_not_predicate person.posts, :loaded?
  end

  def test_association_proxy_transaction_method_starts_transaction_in_association_class
    assert_called(Tag, :transaction) do
      Post.first.tags.transaction do
        # nothing
      end
    end
  end

  def test_has_many_through_uses_the_through_model_to_create_transactions
    post   = posts(:thinking)
    person = people(:david)
    other_person = people(:michael)

    assert_called(Reader, :transaction) do
      post.people = [person, other_person]
    end
  end

  def test_has_many_association_through_a_belongs_to_association_where_the_association_doesnt_exist
    post = Post.create!(title: "TITLE", body: "BODY")
    assert_equal [], post.author_favorites
  end

  def test_has_many_association_through_a_belongs_to_association
    author = authors(:mary)
    post = Post.create!(author: author, title: "TITLE", body: "BODY")
    author.author_favorites.create(favorite_author_id: 1)
    author.author_favorites.create(favorite_author_id: 2)
    author.author_favorites.create(favorite_author_id: 3)
    assert_equal_unordered post.author.author_favorites, post.author_favorites
  end

  def test_merge_join_association_with_has_many_through_association_proxy
    author = authors(:mary)
    assert_nothing_raised { author.comments.ratings.to_sql }
  end

  def test_has_many_association_through_a_has_many_association_with_nonstandard_primary_keys
    assert_equal 2, owners(:blackbeard).toys.count
  end

  def test_find_on_has_many_association_collection_with_include_and_conditions
    post_with_no_comments = people(:michael).posts_with_no_comments.first
    assert_equal post_with_no_comments, posts(:authorless)
  end

  def test_has_many_through_has_one_reflection
    assert_equal [comments(:eager_sti_on_associations_vs_comment)], authors(:david).very_special_comments
  end

  def test_modifying_has_many_through_has_one_reflection_should_raise
    [
      lambda { authors(:david).very_special_comments = [VerySpecialComment.create!(body: "Gorp!", post_id: 1011), VerySpecialComment.create!(body: "Eep!", post_id: 1012)] },
      lambda { authors(:david).very_special_comments << VerySpecialComment.create!(body: "Hoohah!", post_id: 1013) },
      lambda { authors(:david).very_special_comments.delete(authors(:david).very_special_comments.first) },
    ].each { |block| assert_raise(ActiveRecord::HasManyThroughCantAssociateThroughHasOneOrManyReflection, &block) }
  end

  def test_has_many_association_through_a_has_many_association_to_self
    sarah = Person.create!(first_name: "Sarah", primary_contact_id: people(:susan).id, gender: "F", number1_fan_id: 1)
    john = Person.create!(first_name: "John", primary_contact_id: sarah.id, gender: "M", number1_fan_id: 1)
    assert_equal sarah.agents, [john]
    assert_equal people(:susan).agents.flat_map(&:agents).sort, people(:susan).agents_of_agents.sort
  end

  def test_associate_existing_with_nonstandard_primary_key_on_belongs_to
    Categorization.create(author: authors(:mary), named_category_name: categories(:general).name)
    assert_equal categories(:general), authors(:mary).named_categories.first
  end

  def test_collection_build_with_nonstandard_primary_key_on_belongs_to
    author   = authors(:mary)
    category = author.named_categories.build(name: "Primary")
    author.save
    assert Categorization.exists?(author_id: author.id, named_category_name: category.name)
    assert_includes author.named_categories.reload, category
  end

  def test_collection_create_with_nonstandard_primary_key_on_belongs_to
    author   = authors(:mary)
    category = author.named_categories.create(name: "Primary")
    assert Categorization.exists?(author_id: author.id, named_category_name: category.name)
    assert_includes author.named_categories.reload, category
  end

  def test_collection_exists
    author   = authors(:mary)
    category = Category.create!(author_ids: [author.id], name: "Primary")
    assert category.authors.exists?(id: author.id)
    assert category.reload.authors.exists?(id: author.id)
  end

  def test_collection_delete_with_nonstandard_primary_key_on_belongs_to
    author   = authors(:mary)
    category = author.named_categories.create(name: "Primary")
    author.named_categories.delete(category)
    assert_not Categorization.exists?(author_id: author.id, named_category_name: category.name)
    assert_empty author.named_categories.reload
  end

  def test_deleting_an_unsaved_through_target_preserves_other_join_records
    post = Post.new(title: "Unsaved through", body: "Unsaved through")
    first = Tag.new(name: "First unsaved tag")
    second = Tag.new(name: "Second unsaved tag")

    post.tags.concat(first, second)
    assert_equal [first, second], post.taggings.map(&:tag)

    post.tags.delete(first)

    assert_equal [second], post.taggings.map(&:tag)
  end

  def test_deleting_through_an_sti_source_type_updates_the_loaded_through_records
    author = Author.create!(name: "STI source type author")
    author.books.load
    hardback = BestHardback.create!
    author.best_hardbacks << hardback
    join = author.books.find { |book| book.format_record == hardback }

    author.best_hardbacks.delete(hardback)

    assert_not Book.exists?(join.id)
    assert_not_includes author.books, join
  end

  class ShipLink < ActiveRecord::Base
    self.table_name = "sponsors"

    belongs_to :ship, foreign_key: :club_id, primary_key: :pirate_id, optional: true
  end

  class ShipLinkPost < ActiveRecord::Base
    self.table_name = "posts"
    self.inheritance_column = nil

    has_many :ship_links,
      class_name: "HasManyThroughAssociationsTest::ShipLink",
      foreign_key: :sponsorable_id
    has_many :ships, through: :ship_links
  end

  class StringPirateIdShip < Ship
    attribute :pirate_id, :string
  end

  def test_deleting_through_records_compares_keys_by_the_deleted_record_class
    post = ShipLinkPost.create!(title: "Typed through", body: "Typed through")
    ship = StringPirateIdShip.create!(pirate_id: 9_000_841, name: "String key ship")
    link = ShipLink.create!(sponsorable_id: post.id, club_id: ship.pirate_id)
    post.ship_links.load

    post.ships.delete(ship)

    assert_not ShipLink.exists?(link.id)
    assert_empty post.ship_links
  end

  def test_collection_singular_ids_getter_with_string_primary_keys
    book = books(:awdr)
    assert_equal 2, book.subscriber_ids.size
    assert_equal [subscribers(:first).nick, subscribers(:second).nick].sort, book.subscriber_ids.sort
  end

  def test_collection_singular_ids_setter
    company = companies(:rails_core)
    dev = Developer.first

    company.developer_ids = [dev.id]
    assert_equal [dev], company.developers
  end

  def test_collection_singular_ids_setter_with_required_type_cast
    company = companies(:rails_core)
    dev = Developer.first

    company.developer_ids = [dev.id.to_s]
    assert_equal [dev], company.developers
  end

  def test_collection_singular_ids_setter_with_string_primary_keys
    assert_nothing_raised do
      book = books(:awdr)
      book.subscriber_ids = [subscribers(:second).nick]
      assert_equal [subscribers(:second)], book.subscribers.reload

      book.subscriber_ids = []
      assert_equal [], book.subscribers.reload
    end
  end

  def test_collection_singular_ids_setter_raises_exception_when_invalid_ids_set
    company = companies(:rails_core)
    ids = [Developer.first.id, -9999]
    e = assert_raises(ActiveRecord::RecordNotFound) { company.developer_ids = ids }
    msg = "Couldn't find all Developers with 'id': (1, -9999) (found 1 results, but was looking for 2). Couldn't find Developer with id -9999."
    assert_equal(msg, e.message)
  end

  def test_collection_singular_ids_through_setter_raises_exception_when_invalid_ids_set
    author = authors(:david)
    ids = [categories(:general).name, "Unknown"]
    e = assert_raises(ActiveRecord::RecordNotFound) { author.essay_category_ids = ids }
    msg = %{Couldn't find all Categories with 'name': ("General", "Unknown") (found 1 results, but was looking for 2). Couldn't find Category with name "Unknown".}
    assert_equal msg, e.message
  end

  def test_build_a_model_from_hm_through_association_with_where_clause
    assert_nothing_raised { books(:awdr).subscribers.where(nick: "marklazz").build }
  end

  def test_attributes_are_being_set_when_initialized_from_hm_through_association_with_where_clause
    new_subscriber = books(:awdr).subscribers.where(nick: "marklazz").build
    assert_equal "marklazz", new_subscriber.nick
  end

  def test_attributes_are_being_set_when_initialized_from_hm_through_association_with_multiple_where_clauses
    new_subscriber = books(:awdr).subscribers.where(nick: "marklazz").where(name: "Marcelo Giorgi").build
    assert_equal "marklazz", new_subscriber.nick
    assert_equal "Marcelo Giorgi", new_subscriber.name
  end

  def test_include_method_in_association_through_should_return_true_for_instance_added_with_build
    person = Person.new
    reference = person.references.build
    job = reference.build_job
    assert_includes person.jobs, job
  end

  def test_include_method_in_association_through_should_return_true_for_instance_added_with_nested_builds
    author = Author.new
    post = author.posts.build
    comment = post.comments.build
    assert_includes author.comments, comment
  end

  def test_through_association_includes_records_built_through_unpersisted_parent
    person = Person.new
    job = person.references.build.build_job

    author = Author.new
    comment = author.posts.build.comments.build

    assert_no_queries do
      assert_equal [job], person.jobs
      assert_equal [comment], author.comments
      assert_equal comment, author.comments.first
      assert_equal 1, author.comments.size
      assert_not_empty author.comments
      assert_includes author.comments, comment
    end
  end

  def test_has_many_through_reads_persisted_target_through_new_record
    person = people(:michael)
    post = Post.new(title: "t", body: "b")
    post.readers.build(person: person)

    assert_equal [person], post.people
    assert_includes post.people, person
    assert_equal [person.id], post.person_ids
  end

  def test_has_many_through_loads_source_records_of_new_records_in_one_query
    people = [people(:michael), people(:david), people(:susan)]
    post = Post.new
    people.each { |person| post.readers.build(person_id: person.id) }

    assert_queries_count(1) { assert_equal people, post.people.to_a }
    assert_no_queries { assert_equal people, post.people.to_a }
  end

  def test_has_many_through_loads_only_missing_source_records_of_new_records
    changed = Reader.new(person: people(:michael))
    changed.person_id = people(:david).id
    built = Person.new
    post = Post.new
    post.readers << changed
    post.readers.build(person: built)
    2.times { post.readers.build(person_id: people(:susan).id) }
    post.readers.build(person_id: people(:michael).id)

    assert_equal [people(:david), built, people(:susan), people(:susan), people(:michael)], post.people.to_a
    assert_same built, post.people.second
  end

  def test_has_many_through_loads_polymorphic_source_records_of_new_records_in_one_query
    posts = [posts(:welcome), posts(:thinking)]
    tag = Tag.new
    posts.each { |post| tag.taggings.build(taggable_id: post.id, taggable_type: "Post") }

    assert_queries_count(1) { assert_equal posts, tag.tagged_posts.to_a }
  end

  def test_has_many_through_does_not_load_source_records_of_strict_loading_new_records
    post = Post.new
    [people(:michael), people(:david)].each do |person|
      post.readers.build(person_id: person.id).strict_loading!
    end

    assert_raises(ActiveRecord::StrictLoadingViolationError) { post.people.to_a }
  end

  def test_has_many_through_counts_target_through_new_records_before_it_is_read
    person = people(:michael)
    build_post = -> { Post.new.tap { |post| post.readers.build(person: person) } }

    assert_equal 1, build_post.call.people.size
    assert_not_empty build_post.call.people
    assert_includes build_post.call.people, person
    assert_equal [person.id], build_post.call.person_ids
  end

  def test_has_many_through_reads_records_built_after_it_was_read
    post = Post.new
    assert_empty post.people.to_a

    person = post.readers.build.build_person
    assert_equal [person], post.people
  end

  def test_has_many_through_reads_records_inserted_after_an_empty_read_on_new_owner
    reads = [-> { _1.people.empty? }, -> { _1.people.include?(people(:michael)) }, -> { _1.person_ids }]
    reads << -> { _1.people.pluck(:first_name) } << -> { _1.people.ids }
    reads << -> { _1.people.one? } << -> { _1.people.many? } << -> { _1.people.pick(:first_name) }
    reads << -> { _1.people.cache_key } << -> { _1.people.find_each { } }

    reads.each do |read|
      post = Post.new(title: "t", body: "b")
      read.call(post)
      post.save!
      Reader.insert!({ post_id: post.id, person_id: people(:michael).id })

      assert_equal [people(:michael)], post.people
    end
  end

  def test_has_many_through_reads_records_inserted_after_checking_built_records_on_new_owner
    [-> { _1.size }, -> { _1.empty? }, -> { _1.include?(people(:michael)) }].each do |read|
      post = Post.new(title: "t", body: "b")
      built = post.people.build(first_name: "Built")
      read.call(post.people)
      post.save!
      Reader.insert!({ post_id: post.id, person_id: people(:michael).id })

      assert_equal [built, people(:michael)].to_set, post.people.to_set
    end
  end

  def test_has_many_through_keeps_through_records_built_after_it_was_loaded_on_new_owner
    post = Post.new(title: "t", body: "b")
    assert_empty post.people.to_a
    post.readers.build(person: people(:michael))
    assert_not_empty post.people
    post.save!

    assert_equal [people(:michael)], post.people
  end

  def test_has_many_through_keeps_built_records_when_read_while_the_new_owner_is_saved
    post_class = Class.new(ActiveRecord::Base) do
      self.table_name = "posts"
      def self.name = "Post"
      after_create { categories.to_a }
      has_and_belongs_to_many :categories
    end

    [:before, :after].each do |read|
      post = post_class.new(title: "t", body: "b")
      post.categories.to_a if read == :before
      built = post.categories.build(name: "Built")
      built.save!
      post.categories.to_a if read == :after
      post.save!

      assert_equal [built], post.reload.categories, "read #{read} build"
    end

    [-> { _1.one? { true } }, -> { _1.one?(Category) }, -> { _1.many? { true } }].each do |read|
      post = post_class.new(title: "t", body: "b")
      read.call(post.categories)
      built = post.categories.build(name: "Built")
      built.save!
      post.save!

      assert_equal [built], post.reload.categories
    end

    post = post_class.new(title: "t", body: "b")
    built = post.categories.build(name: "Built")
    assert_equal ["Built"], post.categories.pluck(:name)
    built.save!
    post.save!

    assert_equal [built], post.reload.categories
  end

  def test_has_many_through_does_not_read_source_records_of_cleared_foreign_keys
    post = Post.new
    reader = post.readers.build(person: people(:michael))
    reader.person_id = nil

    assert_empty post.people.to_a
    assert_nil reader.person
  end

  def test_has_many_through_does_not_read_source_records_of_cleared_foreign_types
    tag = Tag.new
    tagging = tag.taggings.build(taggable: posts(:welcome))
    tagging.taggable_type = nil

    assert_empty tag.tagged_posts
  end

  def test_has_many_through_does_not_read_through_records_of_cleared_foreign_keys
    organization = organizations(:nsa)
    organization.member_details.create!
    detail = MemberDetail.new(organization: organization)
    detail.organization_id = nil

    assert_empty detail.organization_member_details
  end

  def test_has_many_through_reads_nested_source_records_by_the_current_foreign_key
    post_class = Class.new(Post) do
      def self.name = "Post"
      has_many :author_taggings, through: :categorizations, source: :post_taggings
    end
    post = post_class.new
    categorization = post.categorizations.build(author_id: authors(:david).id)
    assert_not_empty post.author_taggings
    categorization.author_id = nil

    assert_empty post.author_taggings
  end

  def test_has_many_through_does_not_keep_the_scope_of_a_changed_foreign_key
    post = Post.new
    reader = post.readers.build(person_id: people(:michael).id)

    Person.all.scoping do
      assert_equal [people(:michael)], post.people.to_a
      reader.person_id = people(:david).id
      assert_equal [people(:david)], post.people.to_a
    end
  end

  def test_has_many_through_does_not_load_the_source_association_of_new_records
    author_class = Class.new(Author) do
      def self.name = "Author"
      has_many :post_taggings, through: :posts, source: :tagging
    end
    author = author_class.new(name: "Jane")
    post = author.posts.build(title: "t", body: "b")
    comment = post.comments.build(body: "built")
    assert_equal [comment], author.comments
    assert_empty author.post_taggings
    author.save!
    Comment.insert!({ post_id: post.id, body: "inserted" })
    tagging = Tagging.create!(tag: tags(:general), taggable_id: post.id, taggable_type: "Post")

    assert_equal ["built", "inserted"], post.comments.map(&:body).sort
    assert_equal tagging, post.tagging
  end

  def test_nested_has_many_through_does_not_load_the_through_association_of_new_owner
    author = Author.new(name: "Jane")
    assert_empty author.tagging_tags
    author.save!
    author.posts.create!(title: "t", body: "b").taggings.create!(tag: tags(:general))

    assert_equal [tags(:general)], author.taggings.map(&:tag)
  end

  def test_has_many_through_does_not_repeat_added_records_in_memory
    post = Post.new
    built = post.readers.build.build_person
    added = Person.new
    post.people << added

    assert_equal [added, built], post.people
  end

  def test_nested_has_many_through_reads_target_through_new_records
    author = Author.new
    tag = author.posts.build.taggings.build.build_tag

    assert_equal [tag], author.tags
    assert_equal [tag], author.tagging_tags
  end

  def test_has_many_through_does_not_read_target_through_new_records_when_scoped
    author = Author.new
    author.posts.build.comments.build

    assert_empty author.ordered_uniq_comments.to_a
  end

  def test_has_many_through_reads_only_records_of_the_source_type_through_new_records
    tag = Tag.new
    post = Post.new
    tag.taggings.build(taggable: post)
    tag.taggings.build(taggable: Author.new)

    assert_equal [post], tag.tagged_posts
  end

  def test_has_many_through_read_through_new_records_is_saved_once_with_owner
    person = people(:michael)
    post = Post.new(title: "t", body: "b")
    post.readers.build(person: person)
    assert_equal [person], post.people

    added = people(:david)
    post.people << added

    assert_difference -> { Reader.count }, 2 do
      post.save!
    end
    assert_equal [person, added].sort_by(&:id), post.reload.people.sort_by(&:id)
  end

  def test_has_many_through_has_many_read_through_new_records_is_saved_with_owner
    author = Author.new(name: "a")
    comment = author.posts.build(title: "t", body: "b").comments.build(body: "c")
    assert_equal [comment], author.comments

    assert_difference -> { Comment.count }, 1 do
      author.save!
    end
    assert_equal [comment], author.comments
  end

  def test_has_many_through_replace_keeps_records_read_through_new_records
    person = people(:michael)
    post = Post.new(title: "t", body: "b")
    post.readers.build(person: person)

    post.people = [person]

    assert_equal [person], post.people
    assert_difference -> { Reader.count }, 1 do
      post.save!
    end
  end

  def test_has_many_through_replace_removes_records_read_through_new_records
    post = Post.new(title: "t", body: "b")
    post.readers.build(person: people(:michael))
    post.readers.build(person: Person.new(first_name: "New"))

    post.people = [people(:david)]

    assert_equal [people(:david)], post.people
    assert_equal [people(:david)], post.readers.map(&:person)
  end

  [:destroy_all, :delete_all, :clear].each do |method|
    define_method("test_has_many_through_#{method}_removes_records_read_through_new_records") do
      person = people(:michael)
      post = Post.new(title: "t", body: "b")
      post.readers.build(person: person)

      assert_no_difference -> { Person.count } do
        post.people.public_send(method)
      end

      assert_empty post.people
      assert_empty post.readers
    end
  end

  def test_nested_has_many_through_replace_raises_for_records_read_through_new_records
    author = Author.new
    tag = author.posts.build.taggings.build.build_tag

    assert_raises(ActiveRecord::HasManyThroughNestedAssociationsAreReadonly) { author.tags = [] }
    assert_equal [tag], author.tags
  end

  def test_through_association_readonly_should_be_false
    assert_false people(:michael).posts.first.readonly?
    assert_false people(:michael).posts.to_a.first.readonly?
  end

  def test_can_update_through_association
    assert_nothing_raised do
      people(:michael).posts.first.update!(title: "Can write")
    end
  end

  def test_has_many_through_with_source_scope
    expected = [readers(:michael_welcome).becomes(LazyReader)]
    assert_equal expected, Author.first.lazy_readers_skimmers_or_not
    assert_equal expected, Author.preload(:lazy_readers_skimmers_or_not).first.lazy_readers_skimmers_or_not
    assert_equal expected, Author.eager_load(:lazy_readers_skimmers_or_not).first.lazy_readers_skimmers_or_not
  end

  def test_has_many_through_with_through_scope_with_includes
    expected = [readers(:bob_welcome).becomes(LazyReader)]
    assert_equal expected, Author.last.lazy_readers_skimmers_or_not_2
    assert_equal expected, Author.preload(:lazy_readers_skimmers_or_not_2).last.lazy_readers_skimmers_or_not_2
    assert_equal expected, Author.eager_load(:lazy_readers_skimmers_or_not_2).last.lazy_readers_skimmers_or_not_2
  end

  def test_has_many_through_with_through_scope_with_joins
    expected = [readers(:bob_welcome).becomes(LazyReader)]
    assert_equal expected, Author.last.lazy_readers_skimmers_or_not_3
    assert_equal expected, Author.preload(:lazy_readers_skimmers_or_not_3).last.lazy_readers_skimmers_or_not_3
    assert_equal expected, Author.eager_load(:lazy_readers_skimmers_or_not_3).last.lazy_readers_skimmers_or_not_3
  end

  def test_has_many_through_with_source_scope_merging_a_relation_of_joined_model
    expected = [essays(:david_modest_proposal)]
    assert_equal expected, categorizations(:david_welcome_general).general_essays
    assert_equal expected, Categorization.preload(:general_essays).find(1).general_essays
    assert_equal expected, Categorization.eager_load(:general_essays).find(1).general_essays
  end

  def test_has_many_through_with_source_scope_referencing_joined_table_in_sql_string
    expected = [essays(:david_modest_proposal)]
    assert_equal expected, categorizations(:david_welcome_general).general_essays_by_sql
    assert_equal expected, Categorization.preload(:general_essays_by_sql).find(1).general_essays_by_sql
    assert_equal expected, Categorization.eager_load(:general_essays_by_sql).find(1).general_essays_by_sql
  end

  def test_has_many_through_with_through_scope_comparing_own_column_with_joined_table
    expected = [categories(:general)]
    assert_equal expected, authors(:david).own_post_categories
    assert_equal expected, Author.preload(:own_post_categories).find(1).own_post_categories
    assert_equal expected, Author.eager_load(:own_post_categories).find(1).own_post_categories
    assert_equal [authors(:david), authors(:bob)], Author.joins(:own_post_categories).order(:id).to_a

    assert_empty authors(:mary).own_post_categories
  end

  def test_has_many_through_with_source_scope_comparing_own_column_with_joined_table
    expected = [categorizations(:david_welcome_general)]
    assert_equal expected, author_addresses(:david_address).own_post_categorizations
    assert_equal expected, AuthorAddress.preload(:own_post_categorizations).find(1).own_post_categorizations
    assert_equal expected, AuthorAddress.eager_load(:own_post_categorizations).find(1).own_post_categorizations

    assert_empty author_addresses(:mary_address).own_post_categorizations
  end

  def test_duplicated_has_many_through_with_through_scope_with_joins
    Categorization.create!(author: authors(:david), post: posts(:thinking), category: categories(:technology))

    expected = [categorizations(:david_welcome_general)]
    assert_equal expected, Author.preload(:general_posts, :general_categorizations).first.general_categorizations
    assert_equal expected, Author.eager_load(:general_posts, :general_categorizations).first.general_categorizations

    expected = [posts(:welcome)]
    assert_equal expected, Author.preload(:general_categorizations, :general_posts).first.general_posts
    assert_equal expected, Author.eager_load(:general_categorizations, :general_posts).first.general_posts
  end

  def test_association_scope_cant_remove_source_type_condition
    tag, post = tag_with_a_post_tagged_as_another_type

    assert_equal [post], tag.tagged_posts_unscoping_source_type.to_a
    assert_equal [post], Tag.preload(:tagged_posts_unscoping_source_type).find(tag.id).tagged_posts_unscoping_source_type
    assert_equal [post], Tag.eager_load(:tagged_posts_unscoping_source_type).find(tag.id).tagged_posts_unscoping_source_type
    assert_equal 1, Tag.joins(:tagged_posts_unscoping_source_type).where(id: tag.id).count
    assert_equal [post], tag.tagged_posts_unscoping_source_type_without_joins.to_a
  end

  def test_association_scope_cant_replace_source_type_condition
    tag, _post = tag_with_a_post_tagged_as_another_type

    assert_empty tag.tagged_posts_rewhering_source_type
    assert_empty Tag.preload(:tagged_posts_rewhering_source_type).find(tag.id).tagged_posts_rewhering_source_type
    assert_empty Tag.eager_load(:tagged_posts_rewhering_source_type).find(tag.id).tagged_posts_rewhering_source_type
    assert_equal 0, Tag.joins(:tagged_posts_rewhering_source_type).where(id: tag.id).count
  end

  def test_association_scope_removing_source_type_condition_is_deprecated_when_association_scope_keeps_source_type_condition_is_false
    tag, post, other_post = tag_with_a_post_tagged_as_another_type

    message = /removes or replaces the `source_type:` condition on `taggings.taggable_type` of the `Tag#tagged_posts_unscoping_source_type` association/
    ActiveRecord.with(association_scope_keeps_source_type_condition: false) do
      assert_deprecated(message, ActiveRecord.deprecator) do
        assert_equal [post, other_post], Tag.find(tag.id).tagged_posts_unscoping_source_type.sort_by(&:id)
      end

      # The other ways of loading the association have always kept it.
      assert_not_deprecated(ActiveRecord.deprecator) do
        assert_equal [post], Tag.preload(:tagged_posts_unscoping_source_type).find(tag.id).tagged_posts_unscoping_source_type
        assert_equal [post], Tag.eager_load(:tagged_posts_unscoping_source_type).find(tag.id).tagged_posts_unscoping_source_type
        assert_equal 1, Tag.joins(:tagged_posts_unscoping_source_type).where(id: tag.id).count
        assert_equal [post], Tag.find(tag.id).tagged_posts_unscoping_source_type_without_joins.to_a
      end
    end
  end

  def test_association_scope_narrowing_or_widening_source_type_condition_is_not_deprecated
    tag = Tag.create!(name: "Tag")
    post = Post.create!(title: "Tagged", body: "Post")
    named_post = NamedPost.create!(title: "Named", body: "Post")
    Tagging.create!(tag: tag, taggable: post)
    Tagging.create!(tag: tag, taggable: named_post)

    [true, false].each do |keeps|
      ActiveRecord.with(association_scope_keeps_source_type_condition: keeps) do
        assert_not_deprecated(ActiveRecord.deprecator) do
          assert_equal [post, named_post], Tag.find(tag.id).tagged_posts_widening_source_type.sort_by(&:id)
          assert_equal [named_post], Tag.find(tag.id).tagged_posts_narrowing_source_type.to_a
        end
      end
    end
  end

  def test_has_many_through_with_through_scope_with_joins_on_source_table
    david, mary = authors(:david), authors(:mary)
    expected = [categories(:general)]

    assert_equal expected, david.general_categories
    assert_equal expected, Author.preload(:general_categories).find(david.id).general_categories
    assert_equal expected, Author.eager_load(:general_categories).find(david.id).general_categories

    expected = [david, mary]
    assert_equal expected, Author.joins(:general_categories).order(:id).to_a
    assert_equal expected, Author.left_joins(:general_categories).where.not(categories: { id: nil }).order(:id).to_a

    # The through scope joins the same table as the source association, so that
    # join is reused instead of the table being joined a second time.
    quoted_categories = Regexp.escape(quote_table_name("categories"))
    quoted_categories_name = Regexp.escape(quote_table_name("categories.name"))

    [Author.eager_load(:general_categories).to_sql, Author.joins(:general_categories).to_sql].each do |sql|
      assert_equal 1, sql.scan(/JOIN #{quoted_categories}/).size, sql
      assert_match(/ ON .* #{quoted_categories_name} = /, sql)
    end
  end

  def test_has_many_through_with_through_scope_with_joins_on_source_table_keeps_own_scope
    david, mary = authors(:david), authors(:mary)
    expected = [categories(:general)]

    assert_equal expected, mary.general_typed_categories
    assert_equal expected, Author.preload(:general_typed_categories).find(mary.id).general_typed_categories
    assert_equal expected, Author.eager_load(:general_typed_categories).find(mary.id).general_typed_categories

    expected = [david, mary]
    assert_equal expected, Author.joins(:general_typed_categories).order(:id).to_a
    assert_equal expected, Author.left_joins(:general_typed_categories).where.not(categories: { id: nil }).order(:id).to_a
  end

  def test_has_many_through_with_through_scope_with_hash_joins_on_source_table
    david, mary = authors(:david), authors(:mary)
    expected = [categories(:general)] * 2

    assert_equal expected, david.hash_categories
    assert_equal expected, Author.preload(:hash_categories).find(david.id).hash_categories
    assert_equal expected.uniq, Author.eager_load(:hash_categories).find(david.id).hash_categories

    expected = [david, david, mary, mary]
    assert_equal expected, Author.joins(:hash_categories).order(:id).to_a
    assert_equal expected, Author.left_joins(:hash_categories).where.not(categories: { id: nil }).order(:id).to_a

    # The `Hash` form names the source association as a key, so that join is
    # reused the same way, and the join nested under it reads the table it
    # claimed rather than an alias that is no longer there.
    quoted_categories = Regexp.escape(quote_table_name("categories"))
    quoted_nested_join = Regexp.escape(
      "#{quote_table_name("categorizations_categories.category_id")} = #{quote_table_name("categories.id")}"
    )

    [Author.eager_load(:hash_categories).to_sql, Author.joins(:hash_categories).to_sql].each do |sql|
      assert_equal 1, sql.scan(/JOIN #{quoted_categories}/).size, sql
      assert_match(/ ON #{quoted_nested_join}/, sql)
    end
  end


  def test_has_many_through_with_through_scope_with_hash_joins_on_source_table_keeps_nested_conditions_in_scope
    david = authors(:david)
    expected = [categories(:general)]

    assert_equal expected, david.nested_hash_categories
    assert_equal expected, Author.preload(:nested_hash_categories).find(david.id).nested_hash_categories
    assert_equal expected, Author.eager_load(:nested_hash_categories).find(david.id).nested_hash_categories

    expected = [david, authors(:mary), authors(:bob)]
    assert_equal expected, Author.joins(:nested_hash_categories).order(:id).to_a
    assert_equal expected, Author.left_joins(:nested_hash_categories).where.not(categories: { id: nil }).order(:id).to_a

    # The scope's condition is on the table of the join nested under the source
    # association, which is joined after the one that is reused, so it has to go
    # on that join rather than on the one the next link takes over.
    quoted_categories = Regexp.escape(quote_table_name("categories"))
    quoted_posts_title = Regexp.escape(quote_table_name("posts.title"))

    [Author.eager_load(:nested_hash_categories).to_sql, Author.joins(:nested_hash_categories).to_sql].each do |sql|
      assert_equal 1, sql.scan(/JOIN #{quoted_categories}/).size, sql
      assert_match(/JOIN #{Regexp.escape(quote_table_name("posts"))} ON .* #{quoted_posts_title} = /, sql)
    end
  end

  def test_has_many_through_with_through_scope_with_joins_on_source_table_keeps_type_condition
    mary = authors(:mary)
    expected = [categories(:sti_test)]

    assert_equal expected, mary.special_typed_categories
    assert_equal expected, Author.preload(:special_typed_categories).find(mary.id).special_typed_categories
    assert_equal expected, Author.eager_load(:special_typed_categories).find(mary.id).special_typed_categories

    assert_equal [mary], Author.joins(:special_typed_categories).order(:id).to_a
    assert_equal [mary], Author.left_joins(:special_typed_categories).where.not(categories: { id: nil }).order(:id).to_a
  end

  def test_has_many_through_with_through_scope_with_joins_on_source_table_keeps_later_conditions_in_scope
    david = authors(:david)
    expected = [categories(:general)]

    assert_equal expected, david.posted_categories
    assert_equal expected, Author.preload(:posted_categories).find(david.id).posted_categories
    assert_equal expected, Author.eager_load(:posted_categories).find(david.id).posted_categories

    assert_equal [david], Author.joins(:posted_categories).order(:id).to_a
    assert_equal [david], Author.left_joins(:posted_categories).where.not(categories: { id: nil }).order(:id).to_a

    # The scope joins another table after the one that is reused, and its
    # condition is on that table, so the condition goes on the join of that
    # table rather than on the one the next link takes over.
    quoted_posts = Regexp.escape(quote_table_name("posts"))
    quoted_posts_title = Regexp.escape(quote_table_name("posts.title"))

    [Author.eager_load(:posted_categories).to_sql, Author.joins(:posted_categories).to_sql].each do |sql|
      assert_equal 1, sql.scan(/JOIN #{Regexp.escape(quote_table_name("categories"))}/).size, sql
      assert_match(/JOIN #{quoted_posts} ON .* #{quoted_posts_title} = /, sql)
    end
  end

  def test_has_many_through_polymorphic_with_rewhere
    message = /conditions tying the records to the owner on `taggings.taggable_type` of the `TaggedPost#(tags|taggings)` association/
    ActiveRecord.with(association_scope_keeps_owner_conditions: false) do
      post = TaggedPost.create!(title: "Tagged", body: "Post")
      tag = assert_deprecated(message, ActiveRecord.deprecator) { post.tags.create!(name: "Tag") }
      assert_deprecated(message, ActiveRecord.deprecator) do
        assert_equal [tag], post.tags.reload.to_a
      end
      assert_deprecated(message, ActiveRecord.deprecator) do
        assert_equal [tag], TaggedPost.preload(:tags).last.tags
      end
      assert_deprecated(message, ActiveRecord.deprecator) do
        assert_equal [tag], TaggedPost.eager_load(:tags).last.tags
      end
    end
  end

  def test_has_many_through_polymorphic_with_rewhere_keeps_the_polymorphic_type
    post = TaggedPost.create!(title: "Tagged", body: "Post")
    tag = Tag.create!(name: "Tag")
    Tagging.create!(taggable: post, tag: tag).update_columns(taggable_type: "TaggedPost")

    assert_empty post.tags
    assert_empty TaggedPost.preload(:tags).find(post.id).tags
    assert_empty TaggedPost.eager_load(:tags).find(post.id).tags
  end

  def test_has_many_through_polymorphic_with_primary_key_option
    assert_equal [categories(:general)], authors(:david).essay_categories

    authors = Author.joins(:essay_categories).where("categories.id" => categories(:general).id)
    assert_equal authors(:david), authors.first

    assert_equal [owners(:blackbeard)], authors(:david).essay_owners

    authors = Author.joins(:essay_owners).where("owners.name = 'blackbeard'")
    assert_equal authors(:david), authors.first
  end

  def test_has_many_through_with_primary_key_option
    assert_equal [categories(:general)], authors(:david).essay_categories_2

    authors = Author.joins(:essay_categories_2).where("categories.id" => categories(:general).id)
    assert_equal authors(:david), authors.first
  end

  def test_size_of_through_association_should_increase_correctly_when_has_many_association_is_added
    post = posts(:thinking)
    readers = post.readers.size
    post.people << people(:michael)
    assert_equal readers + 1, post.readers.size
  end

  def test_has_many_through_with_default_scope_on_join_model
    assert_equal posts(:welcome).comments.order("id").to_a, authors(:david).comments_on_first_posts
  end

  def test_create_has_many_through_with_default_scope_on_join_model
    category = authors(:david).special_categories.create(name: "Foo")
    assert_equal 1, category.categorizations.where(special: true).count
  end

  def test_joining_has_many_through_with_distinct
    mary = Author.joins(:unique_categorized_posts).where(id: authors(:mary).id).first
    assert_equal 1, mary.unique_categorized_posts.length
    assert_equal 1, mary.unique_categorized_post_ids.length
  end

  def test_joining_has_many_through_belongs_to
    posts = Post.joins(:author_categorizations).order("posts.id").
                 where("categorizations.id" => categorizations(:mary_thinking_sti).id)

    assert_equal [posts(:eager_other), posts(:misc_by_mary), posts(:other_by_mary)], posts
  end

  def test_select_chosen_fields_only
    author = authors(:david)
    assert_equal ["body", "id"].sort, author.comments.select("comments.body").first.attributes.keys.sort
  end

  def test_get_has_many_through_belongs_to_ids_with_conditions
    assert_equal [categories(:general).id], authors(:mary).categories_like_general_ids
  end

  def test_get_collection_singular_ids_on_has_many_through_with_conditions_and_include
    person = Person.first
    assert_equal person.posts_with_no_comment_ids, person.posts_with_no_comments.map(&:id)
  end

  def test_count_has_many_through_with_named_scope
    assert_equal 2, authors(:mary).categories.count
    assert_equal 1, authors(:mary).categories.general.count
  end

  def test_has_many_through_belongs_to_should_update_when_the_through_foreign_key_changes
    post = posts(:eager_other)

    post.author_categorizations
    proxy = post.send(:association_instance_get, :author_categorizations)

    assert_not_predicate proxy, :stale_target?
    assert_equal authors(:mary).categorizations.sort_by(&:id), post.author_categorizations.sort_by(&:id)

    post.author_id = authors(:david).id

    assert_predicate proxy, :stale_target?
    assert_equal authors(:david).categorizations.sort_by(&:id), post.author_categorizations.sort_by(&:id)
  end

  def test_create_with_conditions_hash_on_through_association
    member = members(:groucho)
    club   = member.clubs.create!

    assert_true club.reload.membership.favorite
  end

  def test_deleting_from_has_many_through_a_belongs_to_should_not_try_to_update_counter
    post    = posts(:welcome)
    address = author_addresses(:david_address)

    assert_includes post.author_addresses, address
    post.author_addresses.delete(address)
    assert_nil post[:author_count]
  end

  def test_primary_key_option_on_source
    post     = posts(:welcome)
    category = categories(:general)
    Categorization.create!(post_id: post.id, named_category_name: category.name)

    assert_equal [category], post.named_categories
    assert_equal [category.name], post.named_category_ids # checks when target loaded
    assert_equal [category.name], post.reload.named_category_ids # checks when target no loaded
  end

  def test_create_should_not_raise_exception_when_join_record_has_errors
    repair_validations(Categorization) do
      Categorization.validate { |r| r.errors.add(:base, "Invalid Categorization") }
      assert_nothing_raised do
        Category.create(name: "Fishing", authors: [Author.first])
      end
    end
  end

  def test_assign_array_to_new_record_builds_join_records
    c = Category.new(name: "Fishing", authors: [Author.first])
    assert_equal 1, c.categorizations.size
  end

  def test_create_bang_should_raise_exception_when_join_record_has_errors
    repair_validations(Categorization) do
      Categorization.validate { |r| r.errors.add(:base, "Invalid Categorization") }
      assert_raises(ActiveRecord::RecordInvalid) do
        Category.create!(name: "Fishing", authors: [Author.first])
      end
    end
  end

  def test_save_bang_should_raise_exception_when_join_record_has_errors
    repair_validations(Categorization) do
      Categorization.validate { |r| r.errors.add(:base, "Invalid Categorization") }
      c = Category.new(name: "Fishing", authors: [Author.first])
      assert_raises(ActiveRecord::RecordInvalid) do
        c.save!
      end
    end
  end

  def test_save_returns_falsy_when_join_record_has_errors
    repair_validations(Categorization) do
      Categorization.validate { |r| r.errors.add(:base, "Invalid Categorization") }
      c = Category.new(name: "Fishing", authors: [Author.first])
      assert_not c.save
    end
  end

  def test_preloading_empty_through_association_via_joins
    person = Person.create!(first_name: "Gaga")
    person = Person.where(id: person.id).where("readers.id = 1 or 1=1").references(:readers).includes(:posts).to_a.first

    assert_predicate person.posts, :loaded?, "person.posts should be loaded"
    assert_equal [], person.posts
  end

  class StiRoute < ActiveRecord::Base
    self.table_name = "companies"
  end

  class CustomerRoute < StiRoute
  end

  class BranchRoute < StiRoute
    has_many :customer_routes,
      class_name: "HasManyThroughAssociationsTest::CustomerRoute",
      foreign_key: :client_of
  end

  class Offer < ActiveRecord::Base
    self.table_name = "accounts"

    belongs_to :branch_route,
      class_name: "HasManyThroughAssociationsTest::BranchRoute",
      foreign_key: :firm_id
    has_many :customer_routes, through: :branch_route
  end

  def test_preloading_has_many_through_with_sti_associations_sharing_a_table
    branch_route = BranchRoute.create!
    customer_route = CustomerRoute.create!(client_of: branch_route.id)
    offer = Offer.create!(branch_route: branch_route)

    preloaded_offer = Offer.preload(:customer_routes).find(offer.id)

    assert_no_queries { assert_equal [customer_route], preloaded_offer.customer_routes.to_a }
  end

  def test_preloading_empty_through_with_polymorphic_source_association
    owner = Owner.create!(name: "Rainbow Unicat")
    pet = Pet.create!(owner: owner)
    person = Person.create!(first_name: "Gaga")
    treasure = Treasure.create!(looter: person)
    non_looted_treasure = Treasure.create!()
    PetTreasure.create!(pet: pet, treasure: treasure, rainbow_color: "Ultra violet indigo")
    PetTreasure.create!(pet: pet, treasure: non_looted_treasure, rainbow_color: "Ultra violet indigo")

    assert_equal [person], Owner.where(name: "Rainbow Unicat").includes(pets: :persons).first.persons.to_a
  end

  def test_explicitly_joining_join_table
    assert_equal owners(:blackbeard).toys, owners(:blackbeard).toys.with_pet
  end

  def test_has_many_through_with_polymorphic_source
    post = tags(:general).tagged_posts.create! title: "foo", body: "bar"
    assert_equal [tags(:general)], post.reload.tags
  end

  def test_has_many_through_with_polymorhic_join_model
    zine = Zine.create!

    assert_nothing_raised { zine.polymorphic_humans.build.save! }

    assert_equal 1, zine.polymorphic_humans.count
    assert_equal 1, zine.interests.count
  end

  def test_has_many_through_obeys_order_on_through_association
    owner = owners(:blackbeard)
    assert_includes owner.toys.to_sql, "pets.name desc"
    assert_equal ["parrot", "bulbul"], owner.toys.map { |r| r.pet.name }
  end

  def test_has_many_through_associations_sum_on_columns
    post1 = Post.create(title: "active", body: "sample")
    post2 = Post.create(title: "inactive", body: "sample")

    person1 = Person.create(first_name: "aaron", followers_count: 1)
    person2 = Person.create(first_name: "schmit", followers_count: 2)
    person3 = Person.create(first_name: "bill", followers_count: 3)
    person4 = Person.create(first_name: "cal", followers_count: 4)

    Reader.create(post_id: post1.id, person_id: person1.id)
    Reader.create(post_id: post1.id, person_id: person2.id)
    Reader.create(post_id: post1.id, person_id: person3.id)
    Reader.create(post_id: post1.id, person_id: person4.id)

    Reader.create(post_id: post2.id, person_id: person1.id)
    Reader.create(post_id: post2.id, person_id: person2.id)
    Reader.create(post_id: post2.id, person_id: person3.id)
    Reader.create(post_id: post2.id, person_id: person4.id)

    active_persons = Person.joins(:readers).joins(:posts).distinct(true).where("posts.title" => "active")

    assert_equal 10, active_persons.map(&:followers_count).reduce(:+)
    assert_equal 10, active_persons.sum(:followers_count)
    assert_equal active_persons.sum(:followers_count), active_persons.map(&:followers_count).reduce(:+)
  end

  def test_has_many_through_associations_on_new_records_use_null_relations
    person = Person.new

    assert_no_queries do
      assert_equal [], person.posts
      assert_equal [], person.posts.where(body: "omg")
      assert_equal [], person.posts.pluck(:body)
      assert_equal 0,  person.posts.sum(:tags_count)
      assert_equal 0,  person.posts.count
    end
  end

  def test_has_many_through_with_default_scope_on_the_target
    person = people(:michael)
    assert_equal [posts(:thinking).id], person.first_posts.map(&:id)

    readers(:michael_authorless).update(first_post_id: 1)
    assert_equal [posts(:thinking).id], person.reload.first_posts.map(&:id)
  end

  def test_has_many_through_with_includes_in_through_association_scope
    assert_not_empty posts(:welcome).author_address_extra_with_address
  end

  def test_insert_records_via_has_many_through_association_with_scope
    club = Club.create!
    member = Member.create!
    Membership.create!(club: club, member: member)

    club.favorites << member
    assert_equal [member], club.favorites

    club.reload
    assert_equal [member], club.favorites
  end

  def test_insert_records_via_has_many_through_association_with_scope_and_association_name_different_from_the_joining_table_name
    club = Club.create!
    member = Member.create!
    Membership.create!(club: club, member: member)

    club.custom_favorites << member
    assert_equal [member], club.custom_favorites

    club.reload
    assert_equal [member], club.custom_favorites
  end

  def test_has_many_through_unscope_default_scope
    post = Post.create!(title: "Beaches", body: "I like beaches!")
    Reader.create! person: people(:david), post: post
    LazyReader.create! person: people(:susan), post: post

    assert_equal 2, post.people.to_a.size
    assert_equal 1, post.lazy_people.to_a.size

    assert_equal 2, post.lazy_readers_unscope_skimmers.to_a.size
    assert_equal 2, post.lazy_people_unscope_skimmers.to_a.size
  end

  def test_has_many_through_unscope_respects_join_model_default_scope
    author = authors(:david)

    active_post = PostWithWhereDefaultScope.create!(
      author: author,
      title: "test post",
      body: "this is an active post"
    )
    deleted_post = PostWithWhereDefaultScope.create!(
      author: author,
      title: "test post 2",
      body: "this is a deleted post",
      deleted_at: Time.now
    )

    CommentOnPostWithWhereDefaultScope.create!(body: "hi!", post: active_post)
    CommentOnPostWithWhereDefaultScope.create!(body: "hi!", post: active_post, deleted_at: Time.now)
    CommentOnPostWithWhereDefaultScope.create!(body: "hi!", post: deleted_post, deleted_at: Time.now)

    assert_equal 2, author.comments_on_posts_with_where_default_scope.count
  end

  def test_has_many_through_applies_join_model_default_scope_to_aliased_table
    root = CommentOnPostWithWhereDefaultScope.create!(post_id: 1, body: "root")
    child = CommentOnPostWithWhereDefaultScope.create!(post_id: 1, body: "child", parent: root)
    deleted_child = CommentOnPostWithWhereDefaultScope.create!(post_id: 1, body: "deleted child", parent: root, deleted_at: Time.now)
    grandchild = CommentOnPostWithWhereDefaultScope.create!(post_id: 1, body: "grandchild", parent: child)
    CommentOnPostWithWhereDefaultScope.create!(post_id: 1, body: "grandchild of deleted child", parent: deleted_child)

    assert_equal [grandchild], root.grandchildren.to_a
  end

  def test_has_many_through_add_with_sti_middle_relation
    club = SuperClub.create!(name: "Fight Club")
    member = Member.create!(name: "Tyler Durden")

    club.members << member
    assert_equal 1, SuperMembership.where(member_id: member.id, club_id: club.id).count
  end

  def test_build_for_has_many_through_association
    organization = organizations(:nsa)
    author = organization.author
    post_direct = author.posts.build
    post_through = organization.posts.build
    assert_equal post_direct.author_id, post_through.author_id
  end

  def test_build_through_singular_association_uses_the_source_primary_key
    firm = make_model "Firm"
    client = make_model "Client"
    account = make_model "Account"
    firm.table_name = client.table_name = "companies"
    firm.inheritance_column = client.inheritance_column = nil
    account.table_name = "accounts"

    firm.has_many :named_clients, anonymous_class: client, primary_key: :name, foreign_key: :firm_name, inverse_of: :named_firm
    client.belongs_to :named_firm, anonymous_class: firm, primary_key: :name, foreign_key: :firm_name, inverse_of: :named_clients
    account.belongs_to :firm, anonymous_class: firm
    account.has_many :named_clients, through: :firm, anonymous_class: client

    acme = firm.create!(name: "Acme")
    owner = account.create!(firm: acme, credit_limit: 10)

    built = owner.named_clients.build(name: "Built")
    assert_equal "Acme", built.firm_name

    built.save!
    assert_equal [built], acme.named_clients.reload
  end

  class AliasedKeyComment < ActiveRecord::Base
    self.table_name = "comments"
    self.inheritance_column = nil

    alias_attribute :link_key, :post_id
    alias_attribute :link_type, :author_type
  end

  class AliasedKeyPost < ActiveRecord::Base
    self.table_name = "posts"
    self.inheritance_column = nil

    alias_attribute :link_key, :author_id
    alias_attribute :link_type, :type
    has_many :keyed_comments,
      class_name: "HasManyThroughAssociationsTest::AliasedKeyComment",
      foreign_key: :link_key
    has_many :polymorphic_keyed_comments,
      as: :commentable,
      class_name: "HasManyThroughAssociationsTest::AliasedKeyComment",
      foreign_key: :link_key,
      foreign_type: :link_type
  end

  class AliasedKeyAuthor < ActiveRecord::Base
    self.table_name = "authors"

    has_many :keyed_posts,
      class_name: "HasManyThroughAssociationsTest::AliasedKeyPost",
      foreign_key: :author_id
    has_many :keyed_comments, through: :keyed_posts
    has_many :polymorphic_keyed_comments, through: :keyed_posts
  end

  def test_has_many_through_has_many_access_paths_agree_on_the_destination_class_aliases
    owner = AliasedKeyAuthor.create!(name: "Aliased through")
    post = AliasedKeyPost.create!(author_id: owner.id, title: "Aliased through", body: "Aliased through")
    comment = AliasedKeyComment.create!(post_id: post.id, author_id: -1, body: "Aliased through comment")
    polymorphic_comment = AliasedKeyComment.create!(
      post_id: post.id, author_type: AliasedKeyPost.polymorphic_name, body: "Polymorphic through comment"
    )

    assert_equal [comment, polymorphic_comment], owner.keyed_comments.order(:id).to_a
    assert_equal [comment, polymorphic_comment], AliasedKeyAuthor.where(id: owner.id).preload(:keyed_comments).first.keyed_comments.sort_by(&:id)
    assert_equal [owner.id], AliasedKeyAuthor.joins(:keyed_comments).where(comments: { id: comment.id }).pluck(:id)

    assert_equal [polymorphic_comment], owner.polymorphic_keyed_comments.to_a
    assert_equal [polymorphic_comment], AliasedKeyAuthor.preload(:polymorphic_keyed_comments).find(owner.id).polymorphic_keyed_comments
    assert_equal [owner.id], AliasedKeyAuthor.joins(:polymorphic_keyed_comments).where(comments: { id: polymorphic_comment.id }).pluck(:id)
    assert_equal [polymorphic_comment], AliasedKeyAuthor.eager_load(:polymorphic_keyed_comments).find(owner.id).polymorphic_keyed_comments
  end

  def test_has_many_through_with_scope_that_should_not_be_fully_merged
    Club.has_many :distinct_memberships, -> { distinct }, class_name: "Membership"
    Club.has_many :special_favorites, through: :distinct_memberships, source: :member

    assert_nil Club.new.special_favorites.distinct_value
  end

  def test_has_many_through_do_not_cache_association_reader_if_the_though_method_has_default_scopes
    club = Club.create!
    member = Member.create!
    other_member = Member.create!
    TenantMembership.create!(member: member, club: club)
    TenantMembership.create!(member: other_member, club: club)

    TenantMembership.current_member = member
    assert_equal [member], club.tenant_members

    TenantMembership.current_member = other_member
    assert_equal [other_member], Club.find(club.id).tenant_members
  ensure
    TenantMembership.current_member = nil
  end

  def test_has_many_through_do_not_cache_association_reader_if_the_through_model_inherits_the_source_association
    club = Club.create!
    member = Member.create!
    other_member = Member.create!
    TenantMembership.create!(member: member, club: club)
    TenantMembership.create!(member: other_member, club: club)

    TenantMembership.current_member = member
    assert_equal [member.id], club.tenant_simple_members.map(&:id)

    TenantMembership.current_member = other_member
    assert_equal [other_member.id], Club.find(club.id).tenant_simple_members.map(&:id)
  ensure
    TenantMembership.current_member = nil
  end

  def test_has_many_through_do_not_cache_association_reader_if_the_though_model_has_a_default_scope_method
    member = Member.create!
    favorite_club = Club.create!
    other_club = Club.create!
    MembershipWithDefaultScopeMethod.create!(member: member, club: favorite_club, favorite: true)
    MembershipWithDefaultScopeMethod.create!(member: member, club: other_club, favorite: false)

    MembershipWithDefaultScopeMethod.current_favorite = true
    assert_equal [favorite_club], member.clubs_with_default_scope_method

    MembershipWithDefaultScopeMethod.current_favorite = false
    assert_equal [other_club], Member.find(member.id).clubs_with_default_scope_method
  ensure
    MembershipWithDefaultScopeMethod.current_favorite = nil
  end

  def test_has_many_through_with_scope_that_has_joined_same_table_with_parent_relation
    assert_equal authors(:david), Author.joins(:comments_for_first_author).take
  end

  def test_has_many_through_with_left_joined_same_table_with_through_table
    assert_equal [comments(:eager_other_comment1)], authors(:mary).comments.left_joins(:post)
  end

  def test_has_many_through_with_unscope_should_affect_to_through_scope
    assert_equal [comments(:eager_other_comment1)], authors(:mary).unordered_comments
  end

  def test_has_many_through_with_scope_should_accept_string_and_hash_join
    assert_equal authors(:david), Author.joins({ comments_for_first_author: :post }, "inner join posts posts_alias on authors.id = posts_alias.author_id").eager_load(:categories).take
  end

  def test_has_many_through_with_scope_should_respect_table_alias
    family = Family.create!
    users = 3.times.map { User.create! }
    FamilyTree.create!(member: users[0], family: family)
    FamilyTree.create!(member: users[1], family: family)
    FamilyTree.create!(member: users[2], family: family, token: "wat")

    assert_equal 2, users[0].family_members.to_a.size
    assert_equal 0, users[2].family_members.to_a.size
  end

  def test_through_scope_is_affected_by_unscoping
    author = authors(:david)

    expected = author.comments.to_a
    FirstPost.unscoped do
      assert_equal expected.sort_by(&:id), author.comments_on_first_posts.sort_by(&:id)
    end
  end

  def test_through_scope_isnt_affected_by_scoping
    author = authors(:david)

    expected = author.comments_on_first_posts.to_a
    FirstPost.where(id: 2).scoping do
      author.comments_on_first_posts.reset
      assert_equal expected.sort_by(&:id), author.comments_on_first_posts.sort_by(&:id)
    end
  end

  def test_incorrectly_ordered_through_associations
    assert_raises(ActiveRecord::HasManyThroughOrderError) do
      DeveloperWithIncorrectlyOrderedHasManyThrough.create(
        companies: [Company.create]
      )
    end
  end

  def test_has_many_through_update_ids_with_conditions
    author = Author.create!(name: "Bill")
    category = categories(:general)

    author.update(
      special_categories_with_condition_ids: [category.id],
      nonspecial_categories_with_condition_ids: [category.id]
    )

    assert_equal [category.id], author.special_categories_with_condition_ids
    assert_equal [category.id], author.nonspecial_categories_with_condition_ids

    author.update(nonspecial_categories_with_condition_ids: [])
    author.reload

    assert_equal [category.id], author.special_categories_with_condition_ids
    assert_equal [], author.nonspecial_categories_with_condition_ids
  end

  def test_has_many_through_from_same_parent_to_same_child_creates_join_models
    club = Club.new(name: "Awesome Rails Club")
    member = club.simple_members.build(name: "Jane Doe")

    program = Program.new(name: "Learn Ruby on Rails")
    program.members << member

    club.programs << program

    club.save!

    assert_equal(1, program.enrollments.size)
    assert_equal(1, club.simple_memberships.size)
  end

  def test_single_has_many_through_association_with_unpersisted_parent_instance
    post_with_single_has_many_through = Class.new(Post) do
      def self.name; "PostWithSingleHasManyThrough"; end
      has_many :subscriptions, through: :author
    end
    post = post_with_single_has_many_through.new

    post.author = authors(:mary)
    book1 = Book.create!(name: "essays on single has many through associations 1")
    post.author.books << book1
    subscription1 = Subscription.first
    book1.subscriptions << subscription1
    assert_equal [subscription1], post.subscriptions.to_a

    post.author = authors(:bob)
    book2 = Book.create!(name: "essays on single has many through associations 2")
    post.author.books << book2
    subscription2 = Subscription.second
    book2.subscriptions << subscription2
    assert_equal [subscription2], post.subscriptions.to_a
  end

  def test_nested_has_many_through_association_with_unpersisted_parent_instance
    post_with_nested_has_many_through = Class.new(Post) do
      def self.name; "PostWithNestedHasManyThrough"; end
      has_many :books, through: :author
      has_many :subscriptions, through: :books
    end
    post = post_with_nested_has_many_through.new

    post.author = authors(:mary)
    book1 = Book.create!(name: "essays on nested has many through associations 1")
    post.author.books << book1
    subscription1 = Subscription.first
    book1.subscriptions << subscription1
    assert_equal [subscription1], post.subscriptions.to_a

    post.author = authors(:bob)
    book2 = Book.create!(name: "essays on nested has many through associations 2")
    post.author.books << book2
    subscription2 = Subscription.second
    book2.subscriptions << subscription2
    assert_equal [subscription2], post.subscriptions.to_a
  end

  def test_child_is_visible_to_join_model_in_add_association_callbacks
    [:before_add, :after_add].each do |callback_name|
      sentient_treasure = Class.new(Treasure) do
        def self.name; "SentientTreasure"; end

        has_many :pet_treasures, foreign_key: :treasure_id, callback_name => :check_pet!
        has_many :pets, through: :pet_treasures

        def check_pet!(added)
          raise "No pet!" if added.pet.nil?
        end
      end

      treasure = sentient_treasure.new
      assert_nothing_raised { treasure.pets << pets(:mochi) }
    end
  end

  def test_circular_autosave_association_correctly_saves_multiple_records
    cs180 = Seminar.new(name: "CS180")
    fall = Session.new(name: "Fall")
    sections = [
      cs180.sections.build(short_name: "A"),
      cs180.sections.build(short_name: "B"),
    ]
    fall.sections << sections
    fall.save!
    fall.reload
    assert_equal sections, fall.sections.sort_by(&:id)
  end

  def test_post_has_many_tags_through_association_with_composite_query_constraints
    blog_post = sharded_blog_posts(:great_post_blog_one)
    expected_tag_ids = Sharded::BlogPostTag.where(blog_post_id: blog_post.id, blog_id: blog_post.blog_id).pluck(:tag_id)
    tag_ids = []
    sql = capture_sql do
      tag_ids = blog_post.tags.to_a.map(&:id)
    end.first

    quoted_tags_blog_id = Regexp.escape(quote_table_name("sharded_tags.blog_id"))
    quoted_posts_tags_blog_id = Regexp.escape(quote_table_name("sharded_blog_posts_tags.blog_id"))
    assert_match(/.* ON.* #{quoted_tags_blog_id} = #{quoted_posts_tags_blog_id} .* WHERE/, sql)
    assert_match(/.* WHERE #{quoted_posts_tags_blog_id} = .*/, sql)

    assert_not_empty(tag_ids)
    assert_equal(expected_tag_ids.sort, tag_ids.sort)
  end

  def test_tags_has_manu_posts_through_association_with_composite_query_constraints
    tag = sharded_tags(:short_read_blog_one)
    expected_blog_post_ids = Sharded::BlogPostTag.where(tag_id: tag.id, blog_id: tag.blog_id).pluck(:blog_post_id)
    blog_post_ids = []
    sql = capture_sql do
      blog_post_ids = tag.blog_posts.to_a.map(&:id)
    end.first

    quoted_blog_posts_blog_id = Regexp.escape(quote_table_name("sharded_blog_posts.blog_id"))
    quoted_posts_tags_blog_id = Regexp.escape(quote_table_name("sharded_blog_posts_tags.blog_id"))
    assert_match(/.* ON.* #{quoted_blog_posts_blog_id} = #{quoted_posts_tags_blog_id} .* WHERE/, sql)
    assert_match(/.* WHERE #{quoted_posts_tags_blog_id} = .*/, sql)

    assert_not_empty(blog_post_ids)
    assert_equal(expected_blog_post_ids.sort, blog_post_ids.sort)
  end

  def test_loading_cpk_association_with_unpersisted_owner
    order = Cpk::Order.create!(shop_id: 1)
    book = Cpk::BookWithOrderAgreements.new(id: [1, 2], order: order)
    order_agreement = Cpk::OrderAgreement.create!(order: order)

    assert_equal([order_agreement], book.order_agreements.to_a)
  end

  def test_cpk_stale_target
    order = Cpk::Order.create!(shop_id: 1)
    book = Cpk::BookWithOrderAgreements.create!(id: [1, 2], order: order)
    Cpk::OrderAgreement.create!(order: order)

    book.order_agreements.load
    book.order = Cpk::Order.new

    assert_predicate(book.association(:order_agreements), :stale_target?)
  end

  def test_cpk_association_build_through_singular
    order = Cpk::OrderWithSingularBookChapters.create!(id: [1, 2])
    book = order.create_book!(id: [3, 4])
    chapter = order.chapters.build

    assert_equal(chapter.book, book)
  end

  def test_delete_all_nullify_on_through_with_composite_source_foreign_key
    author = Cpk::Author.create!(name: "author")
    order = Cpk::Order.create!(id: [9999, 30001], status: "open")
    book = Cpk::Book.create!(id: [author.id, 30001], title: "Book", order: order)

    assert_equal 1, author.orders.count

    author.orders.delete_all(:nullify)

    book.reload
    assert_nil book.shop_id
    assert_nil book.order_id
  end

  def test_ids_reader_with_composite_primary_key_on_source
    blog = Sharded::Blog.create!
    post = Sharded::BlogPost.create!(blog_id: blog.id)
    comment = Sharded::Comment.create!(blog_id: blog.id, blog_post_id: post.id)

    ids = blog.comments_via_post_ids

    assert_kind_of Array, ids
    assert_equal [[comment.blog_id, comment.id]], ids
  end

  private
    # A tag with a post tagged as a `Post` and another one tagged as an
    # `Author`, which the `source_type: "Post"` condition leaves out.
    def tag_with_a_post_tagged_as_another_type
      tag = Tag.create!(name: "Tag")
      post = Post.create!(title: "Tagged", body: "Post")
      other_post = Post.create!(title: "Other", body: "Post")
      Tagging.create!(tag: tag, taggable: post)
      Tagging.create!(tag: tag, taggable: other_post).update_columns(taggable_type: "Author")
      [tag, post, other_post]
    end

    def make_model(name)
      Class.new(ActiveRecord::Base) { define_singleton_method(:name) { name } }
    end

    def make_no_pk_hm_t
      lesson = make_model "Lesson"
      student = make_model "Student"

      lesson_student = make_model "LessonStudent"
      lesson_student.table_name = "lessons_students"

      lesson_student.belongs_to :lesson, anonymous_class: lesson
      lesson_student.belongs_to :student, anonymous_class: student
      lesson.has_many :lesson_students, anonymous_class: lesson_student
      lesson.has_many :students, through: :lesson_students, anonymous_class: student
      [lesson, lesson_student, student]
    end
end

class DeprecatedHasManyThroughAssociationsTest < ActiveRecord::TestCase
  include DeprecatedAssociationsTestHelpers

  fixtures :authors, :author_addresses

  setup do
    @model = DATS::Author
    @author = @model.first
  end

  test "the has_many itself is deprecated" do
    assert_not_deprecated_association(:comments) do
      @author.comments
    end

    assert_deprecated_association(:deprecated_has_many_through, context: context_for_method(:deprecated_has_many_through)) do
      @author.deprecated_has_many_through
    end
  end

  test "the through association is deprecated" do
    assert_deprecated_association(:deprecated_posts, context: context_for_through(:deprecated_through)) do
      @author.deprecated_through
    end
  end

  test "the source association is deprecated" do
    assert_deprecated_association(:deprecated_comments, model: DATS::Post, context: context_for_through(:deprecated_source)) do
      @author.deprecated_source
    end
  end

  test "all deprecated" do
    assert_deprecated_association(:deprecated_all, context: context_for_method(:deprecated_all)) do
      @author.deprecated_all
    end

    assert_deprecated_association(:deprecated_posts, context: context_for_through(:deprecated_all)) do
      @author.deprecated_all
    end

    assert_deprecated_association(:deprecated_comments, model: DATS::Post, context: context_for_through(:deprecated_all)) do
      @author.deprecated_all
    end
  end

  test "deprecated nested association" do
    assert_deprecated_association(:deprecated_author_favorites, context: context_for_through(:deprecated_nested)) do
      @author.deprecated_nested.uniq
    end
  end
end
