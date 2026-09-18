# frozen_string_literal: true

require "cases/helper"
require "models/author"
require "models/post"
require "models/comment"

# Applying a `limit` or `offset` in an association's scope to each owner's own
# records takes a `LATERAL` subquery, and so is opt-in.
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

  # Only adapters with a LATERAL join give each owner its own rows.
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
