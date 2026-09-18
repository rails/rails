# frozen_string_literal: true

require "cases/helper"
require "models/author"
require "models/post"
require "models/comment"

# Applying a `limit` or `offset` in an association's scope to each owner's own
# records takes a `LATERAL` subquery, and so is opt-in. Both loading strategies
# are covered here: `includes` picks between them, so they must agree.
class AssociationScopeLimitTest < ActiveRecord::TestCase
  fixtures :authors, :author_addresses, :posts, :comments

  class QualifiedPost < ActiveRecord::Base
    self.inheritance_column = nil
  end

  class ThroughSourcePost < ActiveRecord::Base
    self.table_name = "posts"
    self.inheritance_column = nil

    has_many :first_comments, -> { order(:id).limit(1) }, class_name: "Comment", foreign_key: :post_id
  end

  class ThroughSourceAuthor < ActiveRecord::Base
    self.table_name = "authors"

    has_many :source_posts, foreign_key: :author_id, class_name: "ThroughSourcePost"
    has_many :late_first_comments, -> { where.not(body: "Thank you for the welcome") },
      through: :source_posts, source: :first_comments
  end

  # A model that does not read every column of its table projects the ones it
  # knows of, and no `select` of the scope's own says otherwise.
  class IgnoredColumnsPost < ActiveRecord::Base
    self.table_name = "posts"
    self.inheritance_column = nil
    self.ignored_columns = %w[title]
  end

  class IgnoredColumnsAuthor < ActiveRecord::Base
    self.table_name = "authors"

    has_many :top_posts, -> { order(:id).limit(2) },
      class_name: "IgnoredColumnsPost", foreign_key: :author_id
    has_many :first_post_by_title, -> { order(IgnoredColumnsPost.arel_table[:title]).limit(1) },
      class_name: "IgnoredColumnsPost", foreign_key: :author_id
  end

  class SmallKeyPost < ActiveRecord::Base
    self.table_name = "posts"
    self.inheritance_column = nil
    attribute :author_id, :integer
  end

  class StiSelectAuthor < ActiveRecord::Base
    self.table_name = "authors"

    has_many :selected_special_posts, -> { select(:id, :author_id).order(:id).limit(2) },
      class_name: "SpecialPost", foreign_key: :author_id
  end

  # A type that compares through an expression of its own, the way one for a
  # column an expression index covers does.
  class LowerString < ActiveRecord::Type::String
    include ActiveRecord::Type::QueryPredicates

    def comparison_expression(expression)
      Arel::Nodes::NamedFunction.new("lower", [expression])
    end
  end

  class LowerTitlePost < ActiveRecord::Base
    self.table_name = "posts"
    self.inheritance_column = nil
    attribute :title, LowerString.new
  end

  class LowerNameAuthor < ActiveRecord::Base
    self.table_name = "authors"
    attribute :name, LowerString.new

    has_many :posts_by_name, -> { order(:id).limit(2) },
      class_name: "LowerTitlePost", primary_key: :name, foreign_key: :title
  end

  # A model kept to some of its columns projects those, and no `select` of
  # the scope's own says otherwise.
  class OnlyColumnsPost < ActiveRecord::Base
    self.table_name = "posts"
    self.inheritance_column = nil
    self.only_columns = %w[author_id title]
  end

  class OnlyColumnsAuthor < ActiveRecord::Base
    self.table_name = "authors"

    has_many :only_columns_posts, -> { order(:title).limit(2) },
      class_name: "OnlyColumnsPost", foreign_key: :author_id
  end

  # A relation of none returns nothing, which it says for itself rather than
  # in the SQL it reads as.
  class NoRecordsPost < ActiveRecord::Base
    self.table_name = "posts"
    self.inheritance_column = nil

    default_scope { none }
  end

  class NoRecordsAuthor < ActiveRecord::Base
    self.table_name = "authors"

    has_many :no_records_posts, -> { unscope(:where).order(:id).limit(2) },
      class_name: "NoRecordsPost", foreign_key: :author_id
  end

  setup do
    @association_scope_applies_limits_per_record = ActiveRecord.association_scope_applies_limits_per_record
    ActiveRecord.association_scope_applies_limits_per_record = true

    # A reason is logged once for each, so let every test see its own.
    ActiveRecord::Associations.instance_variable_get(:@scope_limits_ignored).clear
  end

  teardown do
    ActiveRecord.association_scope_applies_limits_per_record = @association_scope_applies_limits_per_record
  end

  # `eager_load` correlates against a table already in the query, so a LATERAL
  # join is all it needs.
  if ActiveRecord::Base.lease_connection.supports_lateral_joins?
    def test_eager_load_association_with_limit_returns_per_owner_rows
      authors = Author.eager_load(:posts_sorted_by_id_limited).to_a
      assert_predicate authors, :any?

      authors.each do |author|
        expected = author.posts.order(:id).limit(1).to_a
        assert_equal expected, author.posts_sorted_by_id_limited,
          "expected #{author.name} to see its own limited post via eager_load"
      end
    end

    def test_eager_load_association_with_limit_greater_than_one_returns_per_owner_rows
      klass = Class.new(Author) do
        has_many :limited_posts, -> { order(:id).limit(2) }, class_name: "Post", foreign_key: :author_id

        def self.name
          "Author"
        end
      end

      klass.eager_load(:limited_posts).to_a.each do |author|
        expected = author.posts.order(:id).limit(2).to_a
        assert_equal expected, author.limited_posts
      end
    end

    def test_eager_load_association_with_offset_returns_per_owner_rows
      klass = Class.new(Author) do
        has_many :offset_posts, -> { order(:id).offset(1) }, class_name: "Post", foreign_key: :author_id

        def self.name
          "Author"
        end
      end

      klass.eager_load(:offset_posts).to_a.each do |author|
        expected = author.posts.order(:id).offset(1).to_a
        assert_equal expected, author.offset_posts
      end
    end

    # The lateral subquery has to stay joinable, for a nested eager load.
    def test_eager_load_nested_association_under_an_association_with_limit
      authors = Author.eager_load(posts_sorted_by_id_limited: :comments).to_a
      assert_predicate authors, :any?

      authors.each do |author|
        post = author.posts.order(:id).first
        assert_equal [post], author.posts_sorted_by_id_limited
        assert_equal post.comments.sort_by(&:id),
          author.posts_sorted_by_id_limited.first.comments.sort_by(&:id)
      end
    end

    # `fallback_order` is the order an association picks its rows by when the
    # scope has none of its own, which only a limit of its own makes matter.
    def test_eager_load_association_with_limit_honors_the_fallback_order
      klass = Class.new(Author) do
        has_many :latest_post, -> { limit(1) }, class_name: "Post", foreign_key: :author_id,
          fallback_order: { id: :desc }

        def self.name
          "FallbackOrderAuthor"
        end
      end

      authors = klass.eager_load(:latest_post).to_a
      assert_predicate authors, :any?

      authors.each do |author|
        assert_equal author.posts.order(id: :desc).limit(1).to_a, author.latest_post
      end
    end

    def test_eager_load_association_with_limit_honors_an_outer_limit
      authors = Author.eager_load(:posts_sorted_by_id_limited).order(:id).limit(2).to_a

      assert_equal 2, authors.size
      authors.each do |author|
        assert_equal author.posts.order(:id).limit(1).to_a, author.posts_sorted_by_id_limited
      end
    end

    def test_joins_association_with_limit_matches_one_row_per_owner
      assert_equal Author.count, Author.joins(:posts_sorted_by_id_limited).count
    end

    # A subquery can only stand in for the association's table where the
    # scope goes into it whole and comes out under that table's name. Where
    # it cannot, the join is the one it always was.
    # Preloading a through association picks the records in between with a
    # query that joins the source. The limit there belongs to the records in
    # between, which that query does not load, and applying it per record of
    # the owners would pick the source records before the scope filtered them.
    def test_preload_a_through_association_whose_scope_filters_the_source
      applied = ThroughSourceAuthor.preload(:late_first_comments).order(:id)
        .map { |author| author.late_first_comments.map(&:id).sort }
      ignored = ActiveRecord.with(association_scope_applies_limits_per_record: false) do
        ThroughSourceAuthor.preload(:late_first_comments).order(:id)
          .map { |author| author.late_first_comments.map(&:id).sort }
      end

      assert_predicate ignored.flatten, :any?
      assert_equal ignored, applied
    end

    def test_eager_load_falls_back_for_a_limit_on_a_through_association
      klass = Class.new(Author) do
        has_many :top_comments, -> { order(id: :desc).limit(2) }, through: :posts, source: :comments

        def self.name
          "ThroughLimitAuthor"
        end
      end

      assert_falls_back klass.eager_load(:top_comments),
        "the scope of ThroughLimitAuthor#top_comments is on a through association"
    end

    # The limit a link of the chain declares belongs to that link's own
    # records, which the chain does not join the table of either.
    def test_eager_load_falls_back_for_a_limit_on_a_link_of_a_through_association
      assert_falls_back Author.eager_load(:unordered_comments),
        "the scope of Author#unordered_comments is on a through association"
    end

    # The query around the subquery can name any column of the table, and
    # the subquery comes back with the columns the model knows of.
    def test_eager_load_falls_back_for_a_model_that_hides_columns
      assert_falls_back IgnoredColumnsAuthor.eager_load(:top_posts),
        "IgnoredColumnsPost does not read every column of its table"
    end

    # An association joined through another shares its join, which is where
    # the limit of the other would be applied per record. Which of the two
    # is named first picks the one that builds the join, and the limit is
    # left as it was either way.
    def test_eager_load_falls_back_when_another_association_is_joined_through_it
      assert_falls_back Author.eager_load(:posts_sorted_by_id_limited, :unordered_comments),
        "another association is joined through Author#posts_sorted_by_id_limited"

      assert_falls_back Author.eager_load(:unordered_comments, :posts_sorted_by_id_limited),
        "the scope of Author#unordered_comments is on a through association"
    end

    def test_eager_load_falls_back_for_a_select_in_the_scope
      klass = Class.new(Author) do
        has_many :id_only_posts, -> { select(:id).order(:id).limit(2) }, class_name: "Post", foreign_key: :author_id

        def self.name
          "SelectScopeAuthor"
        end
      end

      assert_falls_back klass.eager_load(:id_only_posts),
        "the scope of SelectScopeAuthor#id_only_posts selects columns of its own"
    end

    def test_eager_load_falls_back_for_a_scope_that_joins
      klass = Class.new(Author) do
        has_many :commented_posts, -> { joins(:comments).order(:id).limit(2) }, class_name: "Post", foreign_key: :author_id

        def self.name
          "JoinScopeAuthor"
        end
      end

      assert_falls_back klass.eager_load(:commented_posts),
        "the scope of JoinScopeAuthor#commented_posts joins another table"
    end

    def test_eager_load_falls_back_for_a_scope_with_a_from_clause
      klass = Class.new(Author) do
        has_many :from_posts,
          -> { from("posts INNER JOIN authors ON authors.id = posts.author_id").order(:id).limit(2) },
          class_name: "Post", foreign_key: :author_id

        def self.name
          "FromScopeAuthor"
        end
      end

      assert_falls_back klass.eager_load(:from_posts),
        "the scope of FromScopeAuthor#from_posts reads from a FROM clause of its own"
    end

    # A plain join takes only the scope's `ON` clause, so the lock of a scope
    # has never reached the query here. The subquery leaves it behind as well,
    # and applies the limit per record as it does for any other scope.
    def test_eager_load_leaves_the_lock_of_a_scope_behind
      klass = Class.new(Author) do
        has_many :locked_posts, -> { order(:id).limit(2).lock }, class_name: "Post", foreign_key: :author_id

        def self.name
          "LockScopeAuthor"
        end
      end

      sql = klass.eager_load(:locked_posts).to_sql

      assert_match(/LATERAL/, sql)
      assert_no_match(/FOR UPDATE/, sql)

      klass.eager_load(:locked_posts).to_a.each do |author|
        assert_equal author.posts.order(:id).limit(2).to_a, author.locked_posts
      end
    end

    def test_eager_load_falls_back_for_an_association_joined_under_an_alias
      klass = Class.new(Author) do
        has_many :posts, foreign_key: :author_id, class_name: "Post"
        has_many :aliased_posts, -> { order(:id).limit(2) }, class_name: "Post", foreign_key: :author_id

        def self.name
          "AliasedAuthor"
        end
      end

      assert_falls_back klass.eager_load(:posts, :aliased_posts),
        "AliasedAuthor#aliased_posts is joined under an alias"
    end

    def test_eager_load_falls_back_for_a_schema_qualified_table
      connection = ActiveRecord::Base.lease_connection
      schema = connection.adapter_name == "PostgreSQL" ? "public" : connection.current_database
      QualifiedPost.table_name = "#{schema}.posts"

      klass = Class.new(Author) do
        has_many :qualified_posts, -> { order(:id).limit(2) },
          class_name: "AssociationScopeLimitTest::QualifiedPost", foreign_key: :author_id

        def self.name
          "QualifiedAuthor"
        end
      end

      assert_falls_back klass.eager_load(:qualified_posts),
        "the table of QualifiedAuthor#qualified_posts is schema-qualified"
    end
  end

  # `preload` has no such table, so it builds one out of the owner keys.
  if ActiveRecord::Base.lease_connection.supports_lateral_joins? &&
    ActiveRecord::Base.lease_connection.supports_values_table?
    def test_preload_association_with_limit_returns_per_owner_rows
      authors = Author.preload(:posts_sorted_by_id_limited).to_a
      assert_predicate authors, :any?

      authors.each do |author|
        expected = author.posts.order(:id).limit(1).to_a
        assert_equal expected, author.posts_sorted_by_id_limited,
          "expected #{author.name} to see its own limited post via preload"
      end
    end

    def test_preload_association_with_limit_greater_than_one_returns_per_owner_rows
      authors = Author.all.to_a
      preload_posts(authors, Post.order(:id).limit(2))

      authors.each do |author|
        expected = author.posts.order(:id).limit(2).to_a
        assert_equal expected, author.association(:posts).target
      end
    end

    def test_preload_association_with_offset_and_no_limit_returns_per_owner_rows
      authors = Author.all.to_a
      preload_posts(authors, Post.order(:id).offset(1))

      authors.each do |author|
        expected = author.posts.order(:id).offset(1).to_a
        assert_equal expected, author.association(:posts).target
      end
    end

    def test_preload_association_with_limit_honors_the_scope_order
      authors = Author.all.to_a
      preload_posts(authors, Post.order(id: :desc).limit(2))

      authors.each do |author|
        expected = author.posts.order(id: :desc).limit(2).to_a
        assert_equal expected, author.association(:posts).target
      end
    end

    def test_preload_association_with_limit_honors_a_custom_select
      authors = Author.all.to_a
      preload_posts(authors, Post.select(:id, :author_id, :title).order(:id).limit(2))

      authors.each do |author|
        expected = author.posts.order(:id).limit(2).map(&:id)
        target = author.association(:posts).target
        assert_equal expected, target.map(&:id)
        target.each do |post|
          assert_equal ["id", "author_id", "title"], post.attributes.keys
        end
      end
    end

    def test_preload_association_with_limit_orders_by_a_column_the_select_keeps
      authors = Author.all.to_a
      preload_posts(authors, Post.select(:id, :author_id, :title).order(:title).limit(2))

      authors.each do |author|
        expected = author.posts.order(:title).limit(2).map(&:id)
        assert_equal expected, author.association(:posts).target.map(&:id)
      end
    end

    def test_preload_association_with_limit_does_not_leak_internal_columns
      authors = Author.all.to_a
      preload_posts(authors, Post.order(:id).limit(2))

      posts = authors.flat_map { |author| author.association(:posts).target }
      assert_predicate posts, :any?
      posts.each do |post|
        assert_equal Post.column_names, post.attributes.keys
      end
    end

    # The correlation on the key column must not take the scope's own
    # condition on that column with it.
    def test_preload_association_with_limit_keeps_scope_conditions_on_the_key_column
      authors = Author.all.to_a
      david = authors.find { |author| author.id == authors(:david).id }
      preload_posts(authors, Post.where.not(author_id: david.id).order(:id).limit(2))

      assert_empty david.association(:posts).target
      authors.each do |author|
        expected = author.posts.where.not(author_id: david.id).order(:id).limit(2).to_a
        assert_equal expected, author.association(:posts).target
      end
    end

    # The outer query can only order by what the subquery projects. An order it
    # cannot repeat there still picks the right rows, so it must not be copied
    # out and must not raise.
    # A key the model has no column for -- an attribute alias, say -- leaves
    # the table of owner keys nothing to take its name and type from, so the
    # `limit` goes on being applied to the batch as a whole.
    def test_preload_association_with_limit_falls_back_without_a_key_column
      authors = Author.all.to_a
      columns = Post.columns_hash.except("author_id")

      sql = capture_sql do
        Post.stub(:columns_hash, columns) do
          preload_posts(authors, Post.order(:id).limit(2))
        end
      end.last

      assert_no_match(/__preload_owners/, sql)
      assert_equal Post.order(:id).limit(2).to_a, authors.flat_map { |author| author.association(:posts).target }.uniq
    end

    # Where the scope or the key is not one a `LATERAL` subquery and a table
    # of owner keys can stand in for, the `LIMIT` goes on covering the batch.
    def test_preload_falls_back_for_a_limit_on_a_through_association
      klass = Class.new(Author) do
        has_many :posts, foreign_key: :author_id, class_name: "Post"
        has_many :top_comments, -> { order(id: :desc).limit(2) }, through: :posts, source: :comments

        def self.name
          "ThroughLimitAuthor"
        end
      end

      assert_preload_falls_back "Comment is preloaded through another association" do
        klass.preload(:top_comments).to_a
      end
    end

    # The columns a model is kept to are the ones it projects without a
    # `select`, and the primary key need not be among them.
    def test_preload_falls_back_for_a_model_kept_to_columns_without_the_primary_key
      assert_preload_falls_back "without id" do
        OnlyColumnsAuthor.preload(:only_columns_posts).to_a
      end
    end

    # A record that more than one row of keys reaches comes back once for
    # each, and the primary key is what tells those copies apart.
    def test_preload_falls_back_for_a_select_without_the_primary_key
      assert_preload_falls_back "without id" do
        preload_posts(Author.all.to_a, Post.select(:author_id, :title).order(:title).limit(2))
      end
    end

    # Nothing comes back, so there is nothing to tell apart either.
    def test_preload_an_association_whose_limited_scope_matches_nothing
      authors = Author.all.to_a
      preload_posts(authors, Post.where(title: "nothing matches").order(:id).limit(2))

      assert_predicate authors, :any?
      assert_equal [], authors.flat_map(&:posts)
    end

    def test_preload_falls_back_for_a_select_without_the_key
      assert_preload_falls_back "without author_id" do
        preload_posts(Author.all.to_a, Post.select(:id, :title).order(:id).limit(2))
      end
    end

    def test_preload_an_association_whose_scope_returns_nothing
      authors = NoRecordsAuthor.preload(:no_records_posts).order(:id).to_a

      assert_predicate authors, :any?
      assert_equal [], authors.flat_map(&:no_records_posts)
    end

    # An expression the scope selects can bring a record back row after row,
    # and those rows are the scope's own rather than copies the keys made.
    def test_preload_falls_back_for_a_scope_that_selects_an_expression
      assert_preload_falls_back "selects an expression of its own" do
        preload_posts(Author.all.to_a, Post.select(:id, :author_id, "LOWER(title) AS lower_title").order(:id).limit(2))
      end
    end

    if current_adapter?(:PostgreSQLAdapter)
      def test_preload_a_scope_that_returns_a_record_more_than_once
        authors = Author.order(:id).to_a
        preload_posts(authors, Post.select(:id, :author_id, "unnest(ARRAY[1, 1]) AS copy").order(:id).limit(2))

        assert_equal [[1, 1], [], []], authors.map { |author| author.posts.map(&:id) }
      end
    end

    # A `FROM` clause of the scope's own can bring a record back more than
    # once, and those copies are the scope's own rather than the keys'.
    def test_preload_falls_back_for_a_scope_with_a_from_clause
      assert_preload_falls_back "FROM clause of its own" do
        preload_posts(Author.all.to_a,
          Post.from("posts INNER JOIN comments ON comments.post_id = posts.id").order(:id).limit(2))
      end
    end

    # A `WITH` clause of the scope's own stands in for the table where it
    # goes by its name, and brings a record back as often as it says.
    def test_preload_falls_back_for_a_scope_with_a_with_clause
      assert_preload_falls_back "WITH clause of its own" do
        preload_posts(Author.all.to_a,
          Post.with(posts: Arel.sql("SELECT * FROM posts WHERE id = 1 UNION ALL SELECT * FROM posts WHERE id = 1"))
            .order(:id).limit(2))
      end
    end

    # A scope that is not to apply the limits per record reads differently
    # for what it joins, so it is not a query another can be run as, even
    # where every value of the two is the same.
    def test_preload_tells_apart_a_scope_that_is_not_to_apply_the_limits_per_record
      loader_query = ActiveRecord::Associations::Preloader::Association::LoaderQuery
      plain = loader_query.new(Post.all, "author_id")
      skipped = loader_query.new(Post.all.tap(&:skip_limits_per_record!), "author_id")

      assert_not plain.eql?(skipped)
      assert_not_equal plain.hash, skipped.hash
    end

    def test_preload_falls_back_for_a_scope_that_joins
      assert_preload_falls_back "joins another table" do
        preload_posts(Author.all.to_a, Post.joins(:comments).order(:id).limit(2))
      end
    end

    # The lock goes where the scope goes, which is inside the subquery: there
    # it locks the rows the scope picks for each record, rather than every row
    # the query around it reads.
    def test_preload_a_scope_that_locks_keeps_the_lock_in_the_subquery
      authors = Author.all.to_a
      queries = capture_sql { preload_posts(authors, Post.lock.order(:id).limit(2)) }
      query = queries.find { |sql| sql.include?("__preload_owners") }

      assert_match(/LATERAL/, query)
      assert_match(/FOR UPDATE/, query)
      assert_no_match(/FOR UPDATE\s*\z/, query)

      authors.each do |author|
        assert_equal author.posts.order(:id).limit(2).to_a, author.association(:posts).target
      end
    end

    # A locked query is not one to serve from the query cache, which the query
    # around the subquery is not locked enough to say for itself.
    def test_preload_a_scope_that_locks_is_not_cached
      scope = Post.lock.order(:id).limit(2)

      Post.cache do
        queries = capture_sql do
          2.times { preload_posts(Author.all.to_a, scope) }
        end

        assert_equal 2, queries.count { |sql| sql.include?("__preload_owners") }
      end
    end

    # Nor is it one to run where writes are prevented.
    def test_preload_a_scope_that_locks_is_refused_while_writes_are_prevented
      authors = Author.all.to_a
      scope = Post.lock.order(:id).limit(2)

      ActiveRecord::Base.while_preventing_writes do
        assert_raises(ActiveRecord::ReadOnlyError) { preload_posts(authors, scope) }
      end
    end

    # The subquery goes by the table's own name, and a name of two parts is
    # not one a subquery can be given.
    def test_preload_falls_back_for_a_schema_qualified_table
      connection = ActiveRecord::Base.lease_connection
      schema = connection.adapter_name == "PostgreSQL" ? "public" : connection.current_database
      QualifiedPost.table_name = "#{schema}.posts"

      klass = Class.new(Author) do
        has_many :qualified_posts, -> { order(:id).limit(2) },
          class_name: "AssociationScopeLimitTest::QualifiedPost", foreign_key: :author_id

        def self.name
          "QualifiedAuthor"
        end
      end

      assert_preload_falls_back "QualifiedPost is preloaded from a qualified table name" do
        klass.preload(:qualified_posts).to_a
      end
    end

    def test_preload_falls_back_for_an_array_key_column
      column = Post.columns_hash["author_id"].dup
      column.define_singleton_method(:array?) { true }
      columns = Post.columns_hash.merge("author_id" => column)

      assert_preload_falls_back "preloaded on an array column" do
        Post.stub(:columns_hash, columns) do
          preload_posts(Author.all.to_a, Post.order(:id).limit(2))
        end
      end
    end

    # A key its column cannot hold matches nothing, which the `IN` predicate
    # says on its own and a bind parameter raises over.
    def test_preload_falls_back_for_a_key_outside_its_column_range
      klass = Class.new(Author) do
        has_many :small_posts, -> { order(:id).limit(2) },
          class_name: "AssociationScopeLimitTest::SmallKeyPost", foreign_key: :author_id

        def self.name
          "SmallKeyAuthor"
        end
      end
      # Not a record to save: MySQL would keep the auto-increment counter
      # this key leaves behind.
      author = klass.new(id: 2**33, name: "out of range")

      assert_preload_falls_back "outside its column's range" do
        ActiveRecord::Associations::Preloader.new(
          records: [author], associations: :small_posts
        ).call
      end
      assert_empty author.small_posts
    end

    # Settings the records are built with, rather than queried by, are
    # applied outside the SQL and so have to be carried over.
    def test_preload_association_with_limit_keeps_readonly_and_strict_loading
      authors = Author.all.to_a
      preload_posts(authors, Post.readonly.strict_loading.order(:id).limit(2))

      posts = authors.flat_map { |author| author.association(:posts).target }
      assert_predicate posts, :any?
      assert posts.all?(&:readonly?), "expected the preloaded posts to stay readonly"
      assert posts.all?(&:strict_loading?), "expected the preloaded posts to stay strict loading"
    end

    # `strict_loading` has three states, and an explicit `false` is not the
    # absence of one.
    def test_preload_association_with_limit_keeps_strict_loading_turned_off
      authors = Author.all.to_a

      Post.with(strict_loading_by_default: true) do
        preload_posts(authors, Post.strict_loading(false).order(:id).limit(2))
      end

      posts = authors.flat_map { |author| author.association(:posts).target }
      assert_predicate posts, :any?
      assert posts.none?(&:strict_loading?), "expected the preloaded posts to stay out of strict loading"
    end

    # The scope's own `preload` runs on the records the outer query loads,
    # which is where it ran before there was one.
    def test_preload_association_with_limit_keeps_a_preload_in_the_scope
      authors = Author.all.to_a
      preload_posts(authors, Post.preload(:comments).order(:id).limit(2))

      posts = authors.flat_map { |author| author.association(:posts).target }
      assert_predicate posts, :any?
      assert posts.all? { |post| post.association(:comments).loaded? },
        "expected the scope's own preload to have run"
    end

    # The outer query is the one that runs, so a scope that asked to stay out
    # of the query cache has to keep it out.
    def test_preload_association_with_limit_keeps_skip_query_cache
      scope = Post.order(:id).limit(2).skip_query_cache!

      Post.cache do
        queries = capture_sql do
          2.times { preload_posts(Author.all.to_a, scope) }
        end

        assert_equal 2, queries.count { |sql| sql.include?("__preload_owners") }
      end
    end

    def test_preload_association_with_limit_when_the_order_is_not_projected
      [
        Post.select(:id, :author_id).order(:title).limit(2),
        Post.joins(:comments).order("comments.id").limit(2),
        Post.order("title DESC").limit(2),
      ].each do |scope|
        authors = Author.all.to_a

        assert_nothing_raised { preload_posts(authors, scope) }

        authors.each do |author|
          target = author.association(:posts).target
          assert target.all? { |post| post.author_id == author.id },
            "#{scope.to_sql} gave #{author.name} a post belonging to someone else"
          assert_operator target.size, :<=, 2,
            "#{scope.to_sql} gave #{author.name} more rows than the limit"
        end
      end
    end

    if ActiveRecord::Base.lease_connection.prepared_statements
      # Batches of the same size can then share a prepared statement.
      def test_preload_association_with_limit_passes_owner_keys_as_binds
        authors = Author.all.to_a
        sql = capture_sql { preload_posts(authors, Post.order(:title).limit(2)) }.last

        # Postgres renders binds as $1, $2, ...; normalize them so that their
        # digits are not mistaken for inlined owner keys.
        sql = sql.gsub(/\$\d+/, "?")
        authors.each do |author|
          assert_no_match(/\b#{author.id}\b/, sql,
            "expected owner key #{author.id} to be sent as a bind parameter")
        end
      end
    end

    def test_eager_load_association_with_limit_agrees_with_preload
      preloaded = Author.preload(:posts_sorted_by_id_limited).to_a
      eager_loaded = Author.eager_load(:posts_sorted_by_id_limited).to_a

      assert_equal preloaded.map { |author| author.posts_sorted_by_id_limited.map(&:id) },
        eager_loaded.map { |author| author.posts_sorted_by_id_limited.map(&:id) }
    end

    # The order is repeated outside the subquery, which can only name a
    # column the subquery returns.
    def test_preload_an_association_ordered_by_an_ignored_column
      authors = IgnoredColumnsAuthor.preload(:first_post_by_title).order(:id).to_a

      assert_predicate authors.flat_map(&:first_post_by_title), :any?
      authors.each do |author|
        assert_operator author.first_post_by_title.size, :<=, 1
        author.first_post_by_title.each { |post| assert_equal author.id, post.author_id }
      end
    end

    # A limit the records in between declare picks them for the chain as a
    # whole, which falls back, so the query that loads them must not pick
    # them per owner either.
    def test_preload_a_through_association_whose_link_has_a_limit
      applied = Author.preload(:unordered_comments).order(:id)
        .map { |author| author.unordered_comments.map(&:id).sort }
      ignored = ActiveRecord.with(association_scope_applies_limits_per_record: false) do
        Author.preload(:unordered_comments).order(:id)
          .map { |author| author.unordered_comments.map(&:id).sort }
      end

      assert_predicate ignored.flatten, :any?
      assert_equal ignored, applied
    end

    # The records in between come back under a limit for the chain as a whole,
    # so they are not the ones to leave in the target of the association they
    # are read through: a preload of that association in the same call has a
    # query of its own to run, whichever order the two are asked for in.
    def test_preload_a_through_association_and_the_association_it_reads_through
      expected = Author.preload(:posts_sorted_by_id_limited).order(:id)
        .map { |author| author.posts_sorted_by_id_limited.map(&:id) }

      assert_predicate expected.flatten, :any?

      [
        [:unordered_comments, :posts_sorted_by_id_limited],
        [:posts_sorted_by_id_limited, :unordered_comments],
      ].each do |associations|
        authors = Author.preload(*associations).order(:id)

        assert_equal expected, authors.map { |author| author.posts_sorted_by_id_limited.map(&:id) },
          "expected preload(#{associations.map(&:inspect).join(", ")}) to agree"
      end
    end

    # The relation around the subquery is built on the model, which for a
    # subclass carries a condition on the inheritance column. The scope
    # inside the subquery carries it too, and need not return that column.
    def test_preload_an_association_on_a_subclass_with_a_select
      authors = StiSelectAuthor.preload(:selected_special_posts).order(:id).to_a

      assert_predicate authors.flat_map(&:selected_special_posts), :any?
      authors.each do |author|
        assert_operator author.selected_special_posts.size, :<=, 2
        author.selected_special_posts.each do |post|
          assert_equal author.id, post.author_id
          assert_kind_of SpecialPost, post
        end
      end
    end

    # A key whose type compares through an expression of its own is matched
    # by that expression without the option, and so has to be correlated on
    # it with the option, on both sides: a row the expression reaches takes
    # one of the rows the limit picks, whichever side applies the limit.
    def test_preload_an_association_on_a_key_that_compares_through_an_expression
      author = LowerNameAuthor.create!(name: "lower key")
      LowerTitlePost.create!(title: "LOWER KEY", body: "body")
      first = LowerTitlePost.create!(title: "lower key", body: "body")
      LowerTitlePost.create!(title: "lower key", body: "body")

      applied = LowerNameAuthor.where(id: author.id).preload(:posts_by_name)
        .first.posts_by_name.map(&:id)
      ignored = ActiveRecord.with(association_scope_applies_limits_per_record: false) do
        LowerNameAuthor.where(id: author.id).preload(:posts_by_name)
          .first.posts_by_name.map(&:id)
      end

      assert_equal [first.id], ignored
      assert_equal ignored, applied
    end

    # The keys stand in a row each, and the database may read two of them as
    # equal where Ruby did not. The record both of them reach comes back once
    # for each, and the owner whose key matches it is still given it once.
    def test_preload_an_association_on_keys_the_database_reads_as_equal
      shouting = LowerNameAuthor.create!(name: "LOWER KEY")
      author = LowerNameAuthor.create!(name: "lower key")
      post = LowerTitlePost.create!(title: "lower key", body: "body")

      authors = LowerNameAuthor.where(id: [shouting.id, author.id])
        .preload(:posts_by_name).order(:id).to_a

      assert_equal [[], [post.id]], authors.map { |owner| owner.posts_by_name.map(&:id) }
    end

    # A `references` flips `includes` from one strategy to the other, which
    # must not change what comes back.
    def test_includes_association_with_limit_agrees_with_references
      preloaded = Author.includes(:posts_sorted_by_id_limited).to_a
      eager_loaded = Author.includes(:posts_sorted_by_id_limited)
        .references(:posts_sorted_by_id_limited).to_a

      assert_equal preloaded.map { |author| author.posts_sorted_by_id_limited.map(&:id) },
        eager_loaded.map { |author| author.posts_sorted_by_id_limited.map(&:id) }
    end

  end

  def test_preload_association_with_limit_warns_without_lateral_joins
    log = StringIO.new

    ActiveRecord::Base.with(logger: ActiveSupport::Logger.new(log)) do
      connection = ActiveRecord::Base.lease_connection
      connection.stub(:supports_lateral_joins?, false) do
        connection.stub(:adapter_name, "PreloadFakeDB") do
          Author.preload(:posts_sorted_by_id_limited).to_a
        end
      end
    end

    assert_match "PreloadFakeDB has no LATERAL subquery", log.string
  end

  if RUBY_VERSION >= "4.0"
    # The reasons already said are state of the main Ractor's own, which a
    # worker Ractor cannot read.
    def test_warns_nothing_from_a_ractor
      assert_equal "ok", Ractor.new {
        ActiveRecord::Associations.warn_scope_limits_ignored("RactorFakeDB has no LATERAL subquery to apply it with")
        "ok"
      }.value
    end
  end

  # The option asks for something such a database cannot do, and the scope's
  # `limit` goes on being ignored there, so say so rather than leave it to the
  # rows to tell.
  def test_eager_load_association_with_limit_warns_once_without_lateral_joins
    log = StringIO.new

    ActiveRecord::Base.with(logger: ActiveSupport::Logger.new(log)) do
      connection = ActiveRecord::Base.lease_connection
      connection.stub(:supports_lateral_joins?, false) do
        connection.stub(:adapter_name, "FakeDB") do
          2.times { Author.eager_load(:posts_sorted_by_id_limited).to_a }
        end
      end
    end

    assert_equal 1, log.string.scan("association_scope_applies_limits_per_record").size
    assert_match "FakeDB has no LATERAL subquery", log.string
  end

  private
    def preload_posts(records, scope)
      ActiveRecord::Associations::Preloader.new(
        records: records, associations: :posts, scope: scope
      ).call
    end

    # The query goes back to the one without the option, and the log says why.
    def assert_preload_falls_back(reason, &block)
      log = StringIO.new

      queries = ActiveRecord::Base.with(logger: ActiveSupport::Logger.new(log)) do
        capture_sql(&block)
      end

      assert_no_match(/__preload_owners/, queries.join("\n"))
      assert_match reason, log.string
    end

    # The join goes back to the one without the option, and the log says why.
    def assert_falls_back(relation, reason)
      log = StringIO.new

      sql = ActiveRecord::Base.with(logger: ActiveSupport::Logger.new(log)) do
        relation.to_sql
      end

      assert_no_match(/LATERAL/, sql)
      assert_match reason, log.string
    end
end

if ActiveRecord::Base.lease_connection.supports_lateral_joins? &&
    ActiveRecord::Base.lease_connection.supports_values_table?
  class AssociationScopeLimitNarrowKeyTest < ActiveRecord::TestCase
    self.use_transactional_tests = false

    class NarrowKeyOwner < ActiveRecord::Base
      self.table_name = "narrow_key_owners"

      has_many :narrow_key_items, -> { order(:id).limit(2) }, foreign_key: :owner_id
    end

    class NarrowKeyItem < ActiveRecord::Base
      self.table_name = "narrow_key_items"
    end

    setup do
      @connection = ActiveRecord::Base.lease_connection
      @connection.create_table(:narrow_key_owners, id: false, force: true) do |t|
        t.decimal :id, precision: 10, scale: 0, primary_key: true
      end
      @connection.create_table(:narrow_key_items, force: true) do |t|
        t.decimal :owner_id, precision: 3, scale: 0
      end
      NarrowKeyOwner.reset_column_information
      NarrowKeyItem.reset_column_information

      NarrowKeyOwner.create!(id: 1000)
      NarrowKeyOwner.create!(id: 999)
      NarrowKeyItem.create!(owner_id: 999)
    end

    teardown do
      @connection.drop_table(:narrow_key_owners, if_exists: true)
      @connection.drop_table(:narrow_key_items, if_exists: true)
    end

    # A key the column has no room for matches none of its rows, which the
    # query says for itself rather than raising on the key or cutting it down
    # to a key of another record.
    def test_preload_an_association_on_a_key_the_column_has_no_room_for
      ActiveRecord.with(association_scope_applies_limits_per_record: true) do
        owners = NarrowKeyOwner.preload(:narrow_key_items).order(id: :desc).to_a

        assert_equal [1000, 999], owners.map { |owner| owner.id.to_i }
        assert_equal [[], [999]], owners.map { |owner| owner.narrow_key_items.map { |item| item.owner_id.to_i } }
      end
    end
  end

  class AssociationScopeLimitOwnersTableTest < ActiveRecord::TestCase
    self.use_transactional_tests = false

    class PreloadOwnersTableOwner < ActiveRecord::Base
      self.table_name = "preload_owners_table_owners"

      has_many :items, -> { order(:id).limit(1) }, class_name: "AssociationScopeLimitOwnersTableTest::Item",
        foreign_key: :owner_id
    end

    class Item < ActiveRecord::Base
      self.table_name = "__preload_owners"
    end

    setup do
      @connection = ActiveRecord::Base.lease_connection
      @connection.create_table(:preload_owners_table_owners, force: true)
      @connection.create_table(:__preload_owners, force: true) do |t|
        t.integer :owner_id
      end
      PreloadOwnersTableOwner.reset_column_information
      Item.reset_column_information

      owner = PreloadOwnersTableOwner.create!
      2.times { Item.create!(owner_id: owner.id) }
    end

    teardown do
      @connection.drop_table(:__preload_owners, if_exists: true)
      @connection.drop_table(:preload_owners_table_owners, if_exists: true)
    end

    # The keys go by a name of their own, which the query cannot also read
    # the records themselves from.
    def test_preload_falls_back_for_a_table_named_like_the_keys
      log = StringIO.new

      ActiveRecord.with(association_scope_applies_limits_per_record: true) do
        owners = ActiveRecord::Base.with(logger: ActiveSupport::Logger.new(log)) do
          PreloadOwnersTableOwner.preload(:items).to_a
        end

        assert_equal [1], owners.map { |owner| owner.items.size }
      end

      assert_match "is preloaded from a table named __preload_owners", log.string
    end
  end
end

if ActiveRecord::Base.lease_connection.adapter_name == "PostgreSQL"
  class AssociationScopeLimitDomainKeyTest < ActiveRecord::TestCase
    self.use_transactional_tests = false

    class DomainKeyOwner < ActiveRecord::Base
      self.table_name = "domain_key_owners"

      has_many :domain_key_items, -> { order(:id).limit(2) }, foreign_key: :owner_id
    end

    class DomainKeyItem < ActiveRecord::Base
      self.table_name = "domain_key_items"
    end

    class CodeKeyOwner < ActiveRecord::Base
      self.table_name = "code_key_owners"

      has_many :code_key_items, -> { order(:id).limit(2) },
        foreign_key: :owner_code, primary_key: :code
    end

    class CodeKeyItem < ActiveRecord::Base
      self.table_name = "code_key_items"
    end

    setup do
      @connection = ActiveRecord::Base.lease_connection
      @connection.execute("DROP DOMAIN IF EXISTS positive_integer, owner_key, owner_code CASCADE")
      @connection.execute("CREATE DOMAIN positive_integer AS integer CHECK (VALUE > 0)")
      # A domain of a domain: the one it is built on is not the type either.
      @connection.execute("CREATE DOMAIN owner_key AS positive_integer")
      @connection.execute("CREATE DOMAIN owner_code AS character(3)")
      @connection.create_table(:domain_key_owners, force: true)
      @connection.create_table(:domain_key_items, force: true) do |t|
        t.column :owner_id, :owner_key
      end
      @connection.create_table(:code_key_owners, force: true) do |t|
        t.column :code, :owner_code
      end
      @connection.create_table(:code_key_items, force: true) do |t|
        t.column :owner_code, :owner_code
      end
      [DomainKeyOwner, DomainKeyItem, CodeKeyOwner, CodeKeyItem].each(&:reset_column_information)

      DomainKeyOwner.create!(id: -1)
      DomainKeyOwner.create!(id: 5)
      DomainKeyItem.create!(owner_id: 5)

      CodeKeyOwner.create!(code: "ABC")
      CodeKeyItem.create!(owner_code: "ABC")
    end

    teardown do
      [:code_key_items, :code_key_owners, :domain_key_items, :domain_key_owners].each do |table|
        @connection.drop_table(table, if_exists: true)
      end
      @connection.execute("DROP DOMAIN IF EXISTS positive_integer, owner_key, owner_code CASCADE")
    end

    # A key a domain would not take matches none of its column's rows, which
    # the query says for itself rather than raising on the key.
    def test_preload_an_association_on_a_key_the_domain_would_not_take
      ActiveRecord.with(association_scope_applies_limits_per_record: true) do
        owners = DomainKeyOwner.preload(:domain_key_items).order(:id).to_a

        assert_equal [-1, 5], owners.map(&:id)
        assert_equal [[], [5]], owners.map { |owner| owner.domain_key_items.map(&:owner_id) }
      end
    end

    # `character` without the room in it is one character, which the keys
    # would be cut short to, so a domain built on it keeps its own.
    def test_preload_an_association_on_a_key_of_a_domain_of_a_character_type
      ActiveRecord.with(association_scope_applies_limits_per_record: true) do
        owners = CodeKeyOwner.preload(:code_key_items).order(:id).to_a

        assert_equal [["ABC"]], owners.map { |owner| owner.code_key_items.map(&:owner_code) }
      end
    end
  end
end
