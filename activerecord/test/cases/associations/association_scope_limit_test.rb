# frozen_string_literal: true

require "cases/helper"
require "models/author"
require "models/post"
require "models/comment"
require "models/category"
require "models/categorization"
require "models/tag"
require "models/tagging"

# Applying a `limit` or `offset` in an association's scope to each owner's own
# records takes a `LATERAL` subquery, and so is opt-in per association. Both
# loading strategies are covered here: `includes` picks between them, so they
# must agree.
class AssociationScopeLimitTest < ActiveRecord::TestCase
  fixtures :authors, :author_addresses, :posts, :comments, :categories, :categorizations, :tags, :taggings

  # The option is declared on the association, so the shared associations of
  # `Author` are declared again here with it.
  class LimitedAuthor < Author
    has_many :posts_sorted_by_id_limited, -> { order("posts.id").limit(1) },
      class_name: "Post", foreign_key: :author_id, limits_per_record: true
    has_many :unordered_comments, -> { unscope(:order).distinct },
      through: :posts_sorted_by_id_limited, source: :comments, limits_per_record: true
    has_many :plain_unordered_comments, -> { unscope(:order).distinct },
      through: :posts_sorted_by_id_limited, source: :comments

    def self.name
      "LimitedAuthor"
    end
  end

  class ThroughJoinsAuthor < Author
    has_many :first_general_posts, -> { order(:id).limit(1) },
      through: :general_categorizations, source: :post, limits_per_record: true

    def self.name
      "ThroughJoinsAuthor"
    end
  end

  class HintedAuthor < Author
    has_many :hinted_posts,
      -> { order(:id).limit(1).optimizer_hints("MAX_EXECUTION_TIME(5000)", "NO_INDEX_MERGE(posts)") },
      class_name: "Post", foreign_key: :author_id, limits_per_record: true
    has_many :hinted_comments, through: :hinted_posts, source: :comments

    def self.name
      "HintedAuthor"
    end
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
      through: :source_posts, source: :first_comments, limits_per_record: true
    has_many :plain_late_first_comments, -> { where.not(body: "Thank you for the welcome") },
      through: :source_posts, source: :first_comments
  end

  # The option is the source association's, which picks the records it reads
  # for each record in between, whatever reads through them.
  class SourceLimitedPost < ActiveRecord::Base
    self.table_name = "posts"
    self.inheritance_column = nil

    has_many :comments, class_name: "Comment", foreign_key: :post_id
    has_many :first_comments, -> { order(:id).limit(1) }, class_name: "Comment",
      foreign_key: :post_id, limits_per_record: true
  end

  class SourceLimitedAuthor < ActiveRecord::Base
    self.table_name = "authors"

    has_many :source_posts, foreign_key: :author_id, class_name: "SourceLimitedPost"
    has_many :first_comments, through: :source_posts, source: :first_comments
    has_many :asked_first_comments, through: :source_posts, source: :first_comments,
      limits_per_record: true
    has_many :late_first_comments, -> { where.not(body: "Thank you for the welcome") },
      through: :source_posts, source: :first_comments
  end

  # A link that reads one record of its owner's leaves the records in between
  # one apiece, where the chain the subquery joins reads every one of them, as
  # loading the association does.
  class OneRecordPost < ActiveRecord::Base
    self.table_name = "posts"
    self.inheritance_column = nil

    has_many :comments, class_name: "Comment", foreign_key: :post_id
  end

  class OneRecordAuthor < ActiveRecord::Base
    self.table_name = "authors"

    has_one :first_post, -> { order(:id) }, class_name: "OneRecordPost", foreign_key: :author_id,
      limits_per_record: true
    has_many :top_comments, -> { order(id: :desc).limit(2) }, through: :first_post, source: :comments,
      limits_per_record: true
  end

  class ReplyComment < ActiveRecord::Base
    self.table_name = "comments"
    self.inheritance_column = nil

    has_many :replies, class_name: "ReplyComment", foreign_key: :parent_id
    has_many :last_reply, -> { order(id: :desc).limit(1) }, class_name: "ReplyComment", foreign_key: :parent_id,
      limits_per_record: true
    has_many :last_nested_reply, -> { order(id: :desc).limit(1) }, through: :replies, source: :replies,
      limits_per_record: true
    has_many :last_reply_by_sql, -> { order("comments.id DESC").limit(1) }, class_name: "ReplyComment",
      foreign_key: :parent_id, limits_per_record: true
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
      class_name: "IgnoredColumnsPost", foreign_key: :author_id, limits_per_record: true
    has_many :first_post_by_title, -> { order(IgnoredColumnsPost.arel_table[:title]).limit(1) },
      class_name: "IgnoredColumnsPost", foreign_key: :author_id, limits_per_record: true
  end

  class StiSelectAuthor < ActiveRecord::Base
    self.table_name = "authors"

    has_many :selected_special_posts, -> { select(:id, :author_id).order(:id).limit(2) },
      class_name: "SpecialPost", foreign_key: :author_id, limits_per_record: true
    has_many :special_post_titles, -> { select(:title).order(:id).limit(2) },
      class_name: "SpecialPost", foreign_key: :author_id, limits_per_record: true
  end

  class SelectExpressionAuthor < ActiveRecord::Base
    self.table_name = "authors"

    has_many :longest_posts, -> { select("posts.*, LENGTH(posts.title) AS length").order("length DESC").limit(2) },
      class_name: "Post", foreign_key: :author_id, limits_per_record: true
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
      class_name: "LowerTitlePost", primary_key: :name, foreign_key: :title, limits_per_record: true
    has_many :plain_posts_by_name, -> { order(:id).limit(2) },
      class_name: "LowerTitlePost", primary_key: :name, foreign_key: :title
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
      class_name: "NoRecordsPost", foreign_key: :author_id, limits_per_record: true
  end

  # A link that reads through links of its own picks its records for their
  # owners, which a chain reading through it cannot reach back to.
  class DeepLimitedAuthor < ActiveRecord::Base
    self.table_name = "authors"

    has_many :posts, foreign_key: :author_id, class_name: "Post"
    has_many :first_comment, -> { order(:id).limit(1) }, through: :posts, source: :comments,
      limits_per_record: true
    has_many :first_comment_posts, through: :first_comment, source: :post,
      limits_per_record: true

    def self.name
      "DeepLimitedAuthor"
    end
  end

  setup do
    # A reason is logged once for each, so let every test see its own.
    ActiveRecord::Associations.instance_variable_get(:@scope_limits_ignored).clear
  end

  # The option is the link's own, so a chain through it reaches no further than
  # the records it picks, whatever the association reading through it declares.
  def test_a_limit_on_a_link_stops_a_chain_at_the_records_it_picks
    author = LimitedAuthor.order(:id).detect { |it| it.posts_sorted_by_id_limited.any? }
    assert_not_nil author
    expected = Comment.where(post_id: author.posts_sorted_by_id_limited.map(&:id)).ids.sort
    assert_not_equal expected, Comment.where(post_id: Post.where(author_id: author.id)).ids.sort

    assert_equal expected, author.unordered_comments.map(&:id).sort
    assert_equal expected, author.plain_unordered_comments.map(&:id).sort
  end

  # A global hint is read in a top-level `SELECT` alone, which MySQL warns
  # about in a subquery: the one picking the records keeps the local ones.
  def test_the_query_that_picks_the_records_leaves_a_global_hint_behind
    sql = HintedAuthor.find(authors(:david).id).hinted_comments.to_sql
    assert_match(/IN \(SELECT/, sql)
    assert_no_match(/MAX_EXECUTION_TIME/, sql)

    _global, local = ActiveRecord::Base.adapter_class.partition_optimizer_hints(["NO_INDEX_MERGE(posts)"])
    if local.empty?
      assert_no_match(/NO_INDEX_MERGE/, sql)
    else
      assert_match(/NO_INDEX_MERGE\(posts\)/, sql)
    end
  end

  connection = ActiveRecord::Base.lease_connection

  # Picking the records of each record in between takes a `LATERAL` subquery
  # or a window function, as the joins that read them do.
  if connection.supports_lateral_joins? || connection.supports_window_functions?
    # The option is read off the source association, which picks the records it
    # reads for each record in between, whatever reads through them declares.
    def test_a_limit_on_the_source_picks_the_records_of_each_record_in_between
      author = SourceLimitedAuthor.order(:id).detect { |it| it.source_posts.many? }
      assert_not_nil author
      expected = author.source_posts.flat_map { |post| post.first_comments.map(&:id) }.sort
      assert_not_equal expected, Comment.where(post_id: author.source_posts.map(&:id)).ids.sort

      assert_equal expected, author.first_comments.map(&:id).sort
      assert_equal expected, author.asked_first_comments.map(&:id).sort
    end

    # The subquery a join reads is no top-level `SELECT` of its own either.
    def test_the_subquery_a_join_reads_leaves_a_global_hint_behind
      sql = HintedAuthor.eager_load(:hinted_comments).to_sql
      assert_no_match(/MAX_EXECUTION_TIME/, sql)
    end

    # The scope of the chain is in the query that picks them, as it is in the
    # join, so the source picks among the records the chain reads.
    def test_a_limit_on_the_source_picks_among_the_records_the_chain_reads
      author = SourceLimitedAuthor.order(:id).detect { |it| it.source_posts.many? }
      expected = author.source_posts.flat_map do |post|
        post.comments.where.not(body: "Thank you for the welcome").order(:id).limit(1).ids
      end.sort

      assert_predicate expected, :any?
      assert_not_equal expected, author.first_comments.map(&:id).sort
      assert_equal expected, author.late_first_comments.map(&:id).sort
    end
  end

  # `eager_load` correlates against a table already in the query, so a LATERAL
  # join is all it needs.
  if ActiveRecord::Base.lease_connection.supports_lateral_joins?
    # A join reads every column of the table it stands in for, so the subquery
    # in its place leaves a select of columns behind the way the join does.
    def test_eager_load_leaves_a_select_of_columns_behind
      authors = StiSelectAuthor.eager_load(:selected_special_posts).order(:id).to_a
      posts = authors.flat_map(&:selected_special_posts)

      assert_predicate posts, :any?
      authors.each do |author|
        assert_equal SpecialPost.where(author_id: author.id).order(:id).limit(2).ids,
          author.selected_special_posts.map(&:id)
      end
      assert_equal Post.column_names.sort, posts.first.attributes.keys.sort
    end

    # One that names an expression stays in the subquery, where the scope's
    # own `ORDER BY` reads the name it gives.
    def test_eager_load_an_association_ordered_by_a_select_expression
      authors = SelectExpressionAuthor.eager_load(:longest_posts).order(:id).to_a

      assert_predicate authors.flat_map(&:longest_posts), :any?
      authors.each do |author|
        expected = SelectExpressionAuthor.find(author.id).longest_posts.map(&:id)
        assert_equal expected, author.longest_posts.map(&:id)
      end
    end

    def test_eager_load_association_with_limit_returns_per_owner_rows
      authors = LimitedAuthor.eager_load(:posts_sorted_by_id_limited).to_a
      assert_predicate authors, :any?

      authors.each do |author|
        expected = author.posts.order(:id).limit(1).to_a
        assert_equal expected, author.posts_sorted_by_id_limited,
          "expected #{author.name} to see its own limited post via eager_load"
      end
    end

    def test_eager_load_through_a_scope_with_joins_and_limit_returns_per_owner_rows
      author = ThroughJoinsAuthor.create!(name: "Without categorizations")

      expected = ThroughJoinsAuthor.order(:id).map { |a| [a, a.first_general_posts.to_a] }
      actual = ThroughJoinsAuthor.eager_load(:first_general_posts).order(:id).map { |a| [a, a.first_general_posts.to_a] }

      assert_equal expected, actual
      assert_equal [author, []], actual.last
      assert_equal [posts(:welcome)], actual.first.last
    end

    def test_eager_load_association_with_limit_greater_than_one_returns_per_owner_rows
      klass = Class.new(Author) do
        has_many :limited_posts, -> { order(:id).limit(2) }, class_name: "Post", foreign_key: :author_id,
          limits_per_record: true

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
        has_many :offset_posts, -> { order(:id).offset(1) }, class_name: "Post", foreign_key: :author_id,
          limits_per_record: true

        def self.name
          "Author"
        end
      end

      klass.eager_load(:offset_posts).to_a.each do |author|
        expected = author.posts.order(:id).offset(1).to_a
        assert_equal expected, author.offset_posts
      end
    end

    # A join does not keep the order a subquery of its own reads in: the rows
    # it picks are numbered for the query around it to order by.
    def test_eager_load_orders_by_the_numbers_of_the_rows_the_subquery_picks
      klass = Class.new(Author) do
        has_many :offset_posts, -> { order(:id).offset(1) }, class_name: "Post", foreign_key: :author_id,
          limits_per_record: true

        def self.name
          "Author"
        end
      end

      sql = klass.eager_load(:offset_posts).to_sql
      assert_match(/ROW_NUMBER\(\) OVER \(ORDER BY/i, sql)
      assert_match(/ORDER BY .*__row_number/i, sql)

      # One row comes back for each owner where the limit is one, and the
      # numbers are no use to the query around it.
      assert_no_match(/__row_number/i, LimitedAuthor.eager_load(:posts_sorted_by_id_limited).to_sql)
    end

    # The lateral subquery has to stay joinable, for a nested eager load.
    def test_eager_load_nested_association_under_an_association_with_limit
      authors = LimitedAuthor.eager_load(posts_sorted_by_id_limited: :comments).to_a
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
          fallback_order: { id: :desc }, limits_per_record: true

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
      authors = LimitedAuthor.eager_load(:posts_sorted_by_id_limited).order(:id).limit(2).to_a

      assert_equal 2, authors.size
      authors.each do |author|
        assert_equal author.posts.order(:id).limit(1).to_a, author.posts_sorted_by_id_limited
      end
    end

    def test_joins_association_with_limit_matches_one_row_per_owner
      assert_equal Author.count, LimitedAuthor.joins(:posts_sorted_by_id_limited).count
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
      ignored = ThroughSourceAuthor.preload(:plain_late_first_comments).order(:id)
        .map { |author| author.plain_late_first_comments.map(&:id).sort }

      assert_predicate ignored.flatten, :any?
      assert_equal ignored, applied
    end

    # The links of a chain are joined to the owner's table, which is outside
    # the subquery, so they are taken into it and the whole chain is correlated
    # to the owner, picking the records loading the association picks.
    def test_eager_load_a_limit_on_a_through_association
      klass = Class.new(Author) do
        has_many :top_comments, -> { order(id: :desc).limit(2) }, through: :posts, source: :comments,
          limits_per_record: true

        def self.name
          "ThroughLimitAuthor"
        end
      end

      authors = klass.eager_load(:top_comments).to_a
      assert_predicate authors, :any?

      authors.each do |author|
        assert_equal klass.find(author.id).top_comments.to_a, author.top_comments
      end
    end

    # `eager_load` orders an association's records by the query's own order, not
    # by the scope's, so compare which records it reads, not the order of them.
    def test_eager_load_a_limit_on_a_through_association_along_with_its_link
      klass = through_limit_author
      ids = ->(author) { [author.posts.map(&:id).sort, author.top_comments.map(&:id).sort] }
      expected = klass.order(:id).map(&ids)

      [[:posts, :top_comments], [:top_comments, :posts]].each do |names|
        authors = klass.order(:id).eager_load(*names).to_a
        assert_equal expected, authors.map(&ids), names.inspect
      end
    end

    def test_joins_a_limit_on_a_through_association_matches_the_rows_it_picks
      klass = Class.new(Author) do
        has_many :top_comments, -> { order(id: :desc).limit(2) }, through: :posts, source: :comments,
          limits_per_record: true

        def self.name
          "ThroughLimitAuthor"
        end
      end

      expected = klass.all.sum { |author| author.top_comments.size }
      assert_predicate expected, :positive?
      assert_equal expected, klass.joins(:top_comments).count
    end

    # The records in between are loaded one apiece for a link that reads one
    # record of its owner's, but the chain taken into the subquery reads every
    # one of them, so the records it picks are matched to the owners directly.
    def test_eager_load_a_limit_on_a_through_association_read_through_one_record
      authors = OneRecordAuthor.eager_load(:top_comments).order(:id).to_a
      assert_predicate authors.flat_map(&:top_comments), :any?

      authors.each do |author|
        expected = OneRecordAuthor.find(author.id).top_comments.map(&:id)
        assert_equal expected.sort, author.top_comments.map(&:id).sort
      end
    end

    # A limit of a link of the chain picks the records in between for each
    # owner, and the chain reaches no further than the ones it picks.
    def test_eager_load_a_limit_on_a_link_of_a_through_association
      authors = LimitedAuthor.eager_load(:unordered_comments).order(:id).to_a
      assert_predicate authors.flat_map(&:unordered_comments), :any?

      authors.each do |author|
        picked = LimitedAuthor.find(author.id).posts_sorted_by_id_limited.map(&:id)
        assert_equal Comment.where(post_id: picked).ids.sort, author.unordered_comments.map(&:id).sort
      end
    end

    # The link nests the joins of its scope, and the subquery takes it in whole.
    def test_eager_load_a_limit_on_a_through_association_whose_link_filters_on_its_own_outer_joins
      klass = Class.new(Author) do
        has_many :top_tagging, -> { order(id: :desc).limit(1) }, through: :posts_missing_comments, source: :taggings,
          limits_per_record: true

        def self.name
          "OuterJoinLinkAuthor"
        end
      end

      expected = klass.order(:id).map { |author| author.top_tagging.map(&:id) }
      assert_includes expected, []
      assert_predicate expected.flatten, :any?

      authors = klass.eager_load(:top_tagging).order(:id).to_a
      assert_equal expected, authors.map { |author| author.top_tagging.map(&:id) }
    end

    # The source association picks its records for each record in between, so
    # its subquery is correlated to the row the join around it reads, and the
    # chain goes on being joined outside it.
    def test_eager_load_a_limit_on_the_source_of_a_through_association
      expected = SourceLimitedAuthor.order(:id).map { |it| it.first_comments.map(&:id).sort }
      assert_predicate expected.flatten, :any?

      authors = SourceLimitedAuthor.eager_load(:first_comments).order(:id).to_a
      assert_equal expected, authors.map { |it| it.first_comments.map(&:id).sort }
    end

    # A limit of the source association that leaves itself out of the option is
    # merged into the same scope, but it picks the records of a record in
    # between, which loading the association leaves behind.
    def test_eager_load_falls_back_for_a_limit_on_the_source_of_a_through_association
      assert_falls_back ThroughSourceAuthor.eager_load(:late_first_comments),
        "the limit of AssociationScopeLimitTest::ThroughSourceAuthor#late_first_comments is on a link of its chain"
    end

    # A link further in picks its records for a record in between, which the
    # chain cannot reach back to, so the join reads through every one of them.
    def test_eager_load_falls_back_for_a_limit_on_a_link_further_in
      # A join reads a record of a `belongs_to` source once, where loading the
      # association reads it for each record in between.
      expected = DeepLimitedAuthor.order(:id).map { |it| it.first_comment_posts.map(&:id).uniq.sort }
      picked = DeepLimitedAuthor.order(:id).map { |it| it.first_comment.map(&:post_id).uniq.sort }

      assert_predicate expected.flatten, :any?
      assert_not_equal picked, expected

      assert_falls_back DeepLimitedAuthor.eager_load(:first_comment_posts),
        "the limit of DeepLimitedAuthor#first_comment_posts is on a link of its chain"

      authors = DeepLimitedAuthor.eager_load(:first_comment_posts).order(:id).to_a
      assert_equal expected, authors.map { |it| it.first_comment_posts.map(&:id).sort }
    end

    # A subquery keeps only the records its limit picks, which an association
    # reading through this one is not to read, so the two take a join each and
    # the records of both are the ones loading them gives.
    def test_eager_load_an_association_another_is_joined_through
      [[:posts_sorted_by_id_limited, :unordered_comments],
       [:unordered_comments, :posts_sorted_by_id_limited]].each do |names|
        authors = LimitedAuthor.eager_load(*names).order(:id).to_a
        assert_predicate authors, :any?

        authors.each do |author|
          loaded = LimitedAuthor.find(author.id)
          assert_equal loaded.posts_sorted_by_id_limited, author.posts_sorted_by_id_limited, names.inspect
          assert_equal loaded.unordered_comments.sort_by(&:id),
            author.unordered_comments.sort_by(&:id), names.inspect
        end
      end
    end

    def test_eager_load_an_association_another_is_joined_through_keeps_the_subquery
      sql = LimitedAuthor.eager_load(:posts_sorted_by_id_limited, :unordered_comments).to_sql

      # The link read through takes a subquery of its own, under an alias.
      assert_equal 2, sql.scan("LATERAL").size, sql
      quoted = LimitedAuthor.lease_connection.method(:quote_table_name)
      assert_includes sql, ") #{quoted.("posts_sorted_by_id_limiteds_authors_join")} ON"
    end

    # SQL of the scope's own names the table as the association's own, so the
    # subquery reads it under that name, whatever the join calls it outside.
    def test_eager_load_a_lateral_subquery_reads_its_table_unaliased
      sql = LimitedAuthor.eager_load(:unordered_comments, :posts_sorted_by_id_limited).to_sql
      quoted = LimitedAuthor.lease_connection.method(:quote_table_name)
      posts = quoted.("posts")

      assert_includes sql, "LATERAL (SELECT #{posts}.* FROM #{posts} WHERE"
      assert_includes sql, "ORDER BY posts.id"

      # Outside it the join goes on reading the table under its own name.
      assert_includes sql, ") #{quoted.("posts_sorted_by_id_limiteds_authors")} ON"
    end

    # The subquery names the table of the owners to correlate to it, so it cannot
    # read that same table under the same name.
    def test_eager_load_a_limit_on_a_self_referential_association
      parents = Array.new(2) { ReplyComment.create!(post_id: 1, body: "Parent") }
      parents.each do |parent|
        2.times do
          reply = parent.replies.create!(post_id: 1, body: "Reply")
          reply.replies.create!(post_id: 1, body: "Nested reply")
        end
      end

      [:last_reply, :last_nested_reply].each do |name|
        comments = ReplyComment.where(id: parents).eager_load(name).to_a
        assert_equal parents.size, comments.size

        comments.each do |comment|
          expected = ReplyComment.find(comment.id).public_send(name).to_a
          assert_equal 1, expected.size
          assert_equal expected, comment.public_send(name), name.inspect
        end

        assert_equal parents.size, ReplyComment.where(id: parents).joins(name).count, name.inspect
      end
    end

    # Joined under another name, the owners leave the table's own to the subquery.
    def test_eager_load_a_limit_on_a_nested_self_referential_association_ordered_by_sql
      parent = ReplyComment.create!(post_id: 1, body: "Parent")
      reply = parent.replies.create!(post_id: 1, body: "Reply")
      nested_replies = Array.new(3) { |i| reply.replies.create!(post_id: 1, body: "Nested reply #{i}") }

      comment = ReplyComment.where(id: parent).eager_load(replies: :last_reply_by_sql).first

      assert_equal [nested_replies.last], comment.replies.first.last_reply_by_sql.to_a
    end

    # A plain join takes only the scope's `ON` clause, so the lock of a scope
    # has never reached the query here. The subquery leaves it behind as well,
    # and applies the limit per record as it does for any other scope.
    def test_eager_load_leaves_the_lock_of_a_scope_behind
      klass = Class.new(Author) do
        has_many :locked_posts, -> { order(:id).limit(2).lock }, class_name: "Post", foreign_key: :author_id,
          limits_per_record: true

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
  end

  # `preload` has no such table, so it builds one out of the owner keys.
  if ActiveRecord::Base.lease_connection.supports_lateral_joins? &&
    ActiveRecord::Base.lease_connection.supports_values_table?
    def test_preload_association_with_limit_returns_per_owner_rows
      authors = LimitedAuthor.preload(:posts_sorted_by_id_limited).to_a
      assert_predicate authors, :any?

      authors.each do |author|
        expected = author.posts.order(:id).limit(1).to_a
        assert_equal expected, author.posts_sorted_by_id_limited,
          "expected #{author.name} to see its own limited post via preload"
      end
    end

    def test_preload_association_with_limit_greater_than_one_returns_per_owner_rows
      authors = preload_posts(Post.order(:id).limit(2))

      authors.each do |author|
        expected = author.posts.order(:id).limit(2).to_a
        assert_equal expected, author.association(:limited_posts).target
      end
    end

    def test_preload_association_with_offset_and_no_limit_returns_per_owner_rows
      authors = preload_posts(Post.order(:id).offset(1))

      authors.each do |author|
        expected = author.posts.order(:id).offset(1).to_a
        assert_equal expected, author.association(:limited_posts).target
      end
    end

    def test_preload_association_with_limit_honors_the_scope_order
      authors = preload_posts(Post.order(id: :desc).limit(2))

      authors.each do |author|
        expected = author.posts.order(id: :desc).limit(2).to_a
        assert_equal expected, author.association(:limited_posts).target
      end
    end

    def test_preload_association_with_limit_honors_a_custom_select
      authors = preload_posts(Post.select(:id, :author_id, :title).order(:id).limit(2))

      authors.each do |author|
        expected = author.posts.order(:id).limit(2).map(&:id)
        target = author.association(:limited_posts).target
        assert_equal expected, target.map(&:id)
        target.each do |post|
          assert_equal ["id", "author_id", "title"], post.attributes.keys
        end
      end
    end

    def test_preload_association_with_limit_orders_by_a_column_the_select_keeps
      authors = preload_posts(Post.select(:id, :author_id, :title).order(:title).limit(2))

      authors.each do |author|
        expected = author.posts.order(:title).limit(2).map(&:id)
        assert_equal expected, author.association(:limited_posts).target.map(&:id)
      end
    end

    def test_preload_association_with_limit_does_not_leak_internal_columns
      authors = preload_posts(Post.order(:id).limit(2))

      posts = authors.flat_map { |author| author.association(:limited_posts).target }
      assert_predicate posts, :any?
      posts.each do |post|
        assert_equal Post.column_names, post.attributes.keys
      end
    end

    # The correlation on the key column must not take the scope's own
    # condition on that column with it.
    def test_preload_association_with_limit_keeps_scope_conditions_on_the_key_column
      david_id = authors(:david).id
      authors = preload_posts(Post.where.not(author_id: david_id).order(:id).limit(2))
      david = authors.find { |author| author.id == david_id }

      assert_empty david.association(:limited_posts).target
      authors.each do |author|
        expected = author.posts.where.not(author_id: david.id).order(:id).limit(2).to_a
        assert_equal expected, author.association(:limited_posts).target
      end
    end

    # The keys of the query are the records in between, so the subquery is
    # correlated to the owners at the end of the chain instead, through the
    # links it reads them by, and the records still come back under the key
    # of the record in between that the owner reaches them through.
    def test_preload_a_limit_on_a_through_association
      klass = through_limit_author

      authors = klass.preload(:top_comments).order(:id).to_a
      assert_predicate authors, :any?

      authors.each do |author|
        assert_equal klass.find(author.id).top_comments.to_a, author.top_comments
      end
    end

    def test_preload_a_limit_on_a_through_association_runs_one_query_for_the_source
      klass = through_limit_author

      queries = capture_sql { klass.preload(:top_comments).to_a }
      assert_equal 1, queries.count { |sql| sql.include?("__preload_owners") }
    end

    # The records in between are read under the owners' limit, which is not
    # what the association means on one of them, so none are left to reuse.
    def test_preload_a_limit_on_a_through_association_leaves_the_middle_records_alone
      klass = through_limit_author
      author = klass.preload(:top_comments).order(:id).first

      author.posts.each do |post|
        assert_not_predicate post.association(:comments), :loaded?
      end
    end

    # A link that reads one record of its owner's leaves the records in between
    # one apiece, so the records the subquery picks from across the chain are
    # not all under a key those have: the query names the owner of each row.
    def test_preload_a_limit_on_a_through_association_read_through_one_record
      authors = OneRecordAuthor.preload(:top_comments).order(:id).to_a
      assert_predicate authors.flat_map(&:top_comments), :any?

      authors.each do |author|
        assert_equal OneRecordAuthor.find(author.id).top_comments.to_a, author.top_comments
      end
    end

    # Where the scope or the key is not one a `LATERAL` subquery and a table
    # of owner keys can stand in for, the `LIMIT` goes on covering the batch.
    # A `belongs_to` source reads one record back under a key several of an
    # owner's records in between share, so the query names the owner each row
    # came back for.
    def test_preload_a_through_association_whose_source_is_a_belongs_to
      klass = belongs_to_source_author

      authors = klass.preload(:commented_posts).order(:id).to_a
      assert_predicate authors, :any?

      authors.each do |author|
        assert_equal klass.find(author.id).commented_posts, author.commented_posts
      end
    end

    def test_preload_a_through_association_whose_source_is_a_belongs_to_reads_the_records_in_one_query
      klass = belongs_to_source_author

      queries = capture_sql { klass.preload(:commented_posts).to_a }

      # The authors, their posts, the comments, then the posts those are on.
      assert_equal 4, queries.size, queries.inspect
      assert_equal 1, queries.count { |sql| sql.include?("__preload_owners") }
    end

    # The rows are the ones the limit picks either way, and a join reads a row
    # it has read once, as it does for any association with records to repeat.
    def test_eager_load_a_through_association_whose_source_is_a_belongs_to
      klass = belongs_to_source_author

      authors = klass.eager_load(:commented_posts).order(:id).to_a
      assert_predicate authors, :any?

      authors.each do |author|
        assert_equal klass.find(author.id).commented_posts.uniq, author.commented_posts
      end
    end

    # The limit is the link's own, which the query in between applies to each
    # owner's records, leaving the chain the ones it picks to read through.
    def test_preload_a_limit_on_a_link_of_a_through_association
      authors = LimitedAuthor.preload(:unordered_comments).order(:id).to_a
      assert_predicate authors.flat_map(&:unordered_comments), :any?

      authors.each do |author|
        picked = LimitedAuthor.find(author.id).posts_sorted_by_id_limited.map(&:id)
        assert_equal Comment.where(post_id: picked).ids.sort, author.unordered_comments.map(&:id).sort
      end
    end

    # The query in between is the one that picks them, for each of the owners.
    def test_preload_a_limit_on_a_link_reads_the_records_in_between_per_owner
      queries = capture_sql { LimitedAuthor.preload(:unordered_comments).to_a }

      assert_equal 1, queries.count { |sql| sql.include?("__preload_owners") }
    end

    # The query that loads the source is the one that picks them, for each of
    # the records in between it loads them for.
    def test_preload_a_limit_on_the_source_of_a_through_association
      expected = SourceLimitedAuthor.order(:id).map { |it| it.first_comments.map(&:id).sort }
      assert_predicate expected.flatten, :any?

      queries = capture_sql do
        authors = SourceLimitedAuthor.preload(:first_comments).order(:id).to_a
        assert_equal expected, authors.map { |it| it.first_comments.map(&:id).sort }
      end

      assert_equal 1, queries.count { |sql| sql.include?("__preload_owners") }
    end

    # Nothing comes back, so there is nothing to tell apart either.
    def test_preload_an_association_whose_limited_scope_matches_nothing
      authors = preload_posts(Post.where(title: "nothing matches").order(:id).limit(2))

      assert_predicate authors, :any?
      assert_equal [], authors.flat_map(&:limited_posts)
    end

    def test_preload_an_association_whose_scope_returns_nothing
      authors = NoRecordsAuthor.preload(:no_records_posts).order(:id).to_a

      assert_predicate authors, :any?
      assert_equal [], authors.flat_map(&:no_records_posts)
    end

    if current_adapter?(:PostgreSQLAdapter)
      # A row the keys brought back a second time is a copy to drop, and the
      # attributes it comes back with are what tells it from a row of its own.
      # A scope that returns a record twice returns rows nothing tells apart.
      def test_preload_a_scope_that_returns_a_record_more_than_once
        authors = preload_posts(Post.select(:id, :author_id, "unnest(ARRAY[1, 1]) AS copy").order(:id).limit(2))
          .sort_by(&:id)

        assert_equal [[1], [7], [8]], authors.map { |author| author.limited_posts.map(&:id) }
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

    # The lock goes where the scope goes, which is inside the subquery: there
    # it locks the rows the scope picks for each record, rather than every row
    # the query around it reads.
    def test_preload_a_scope_that_locks_keeps_the_lock_in_the_subquery
      authors = nil
      queries = capture_sql { authors = preload_posts(Post.lock.order(:id).limit(2)) }
      query = queries.find { |sql| sql.include?("__preload_owners") }

      assert_match(/LATERAL/, query)
      assert_match(/FOR UPDATE/, query)
      assert_no_match(/FOR UPDATE\s*\z/, query)

      authors.each do |author|
        assert_equal author.posts.order(:id).limit(2).to_a, author.association(:limited_posts).target
      end
    end

    # A locked query is not one to serve from the query cache, which the query
    # around the subquery is not locked enough to say for itself.
    def test_preload_a_scope_that_locks_is_not_cached
      scope = Post.lock.order(:id).limit(2)

      Post.cache do
        queries = capture_sql do
          2.times { preload_posts(scope) }
        end

        assert_equal 2, queries.count { |sql| sql.include?("__preload_owners") }
      end
    end

    # Nor is it one to run where writes are prevented.
    def test_preload_a_scope_that_locks_is_refused_while_writes_are_prevented
      scope = Post.lock.order(:id).limit(2)

      ActiveRecord::Base.while_preventing_writes do
        assert_raises(ActiveRecord::ReadOnlyError) { preload_posts(scope) }
      end
    end

    # Settings the records are built with, rather than queried by, are
    # applied outside the SQL and so have to be carried over.
    def test_preload_association_with_limit_keeps_readonly_and_strict_loading
      authors = preload_posts(Post.readonly.strict_loading.order(:id).limit(2))

      posts = authors.flat_map { |author| author.association(:limited_posts).target }
      assert_predicate posts, :any?
      assert posts.all?(&:readonly?), "expected the preloaded posts to stay readonly"
      assert posts.all?(&:strict_loading?), "expected the preloaded posts to stay strict loading"
    end

    # `strict_loading` has three states, and an explicit `false` is not the
    # absence of one.
    def test_preload_association_with_limit_keeps_strict_loading_turned_off
      authors = Post.with(strict_loading_by_default: true) do
        preload_posts(Post.strict_loading(false).order(:id).limit(2))
      end

      posts = authors.flat_map { |author| author.association(:limited_posts).target }
      assert_predicate posts, :any?
      assert posts.none?(&:strict_loading?), "expected the preloaded posts to stay out of strict loading"
    end

    # The scope's own `preload` runs on the records the outer query loads,
    # which is where it ran before there was one.
    def test_preload_association_with_limit_keeps_a_preload_in_the_scope
      authors = preload_posts(Post.preload(:comments).order(:id).limit(2))

      posts = authors.flat_map { |author| author.association(:limited_posts).target }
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
          2.times { preload_posts(scope) }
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
        authors = nil

        assert_nothing_raised { authors = preload_posts(scope) }

        authors.each do |author|
          target = author.association(:limited_posts).target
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
        authors = nil
        sql = capture_sql { authors = preload_posts(Post.order(:title).limit(2)) }.last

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
      preloaded = LimitedAuthor.preload(:posts_sorted_by_id_limited).to_a
      eager_loaded = LimitedAuthor.eager_load(:posts_sorted_by_id_limited).to_a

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

    # A limit the records in between declare picks them for each owner only
    # where they take the option: without it one limit covers the batch, and
    # the preload reads records the association does not read on its own.
    def test_preload_a_through_association_whose_link_has_a_limit
      applied = LimitedAuthor.preload(:unordered_comments).order(:id)
        .map { |author| author.unordered_comments.map(&:id).sort }
      ignored = Author.preload(:unordered_comments).order(:id)
        .map { |author| author.unordered_comments.map(&:id).sort }
      expected = LimitedAuthor.order(:id).map { |author| author.unordered_comments.map(&:id).sort }

      assert_predicate expected.flatten, :any?
      assert_equal expected, applied
      assert_not_equal expected, ignored
    end

    # The records in between come back under a limit for the chain as a whole,
    # so they are not the ones to leave in the target of the association they
    # are read through: a preload of that association in the same call has a
    # query of its own to run, whichever order the two are asked for in.
    def test_preload_a_through_association_and_the_association_it_reads_through
      expected = LimitedAuthor.preload(:posts_sorted_by_id_limited).order(:id)
        .map { |author| author.posts_sorted_by_id_limited.map(&:id) }

      assert_predicate expected.flatten, :any?

      [
        [:unordered_comments, :posts_sorted_by_id_limited],
        [:posts_sorted_by_id_limited, :unordered_comments],
      ].each do |associations|
        authors = LimitedAuthor.preload(*associations).order(:id)

        assert_equal expected, authors.map { |author| author.posts_sorted_by_id_limited.map(&:id) },
          "expected preload(#{associations.map(&:inspect).join(", ")}) to agree"
      end
    end

    # The relation around the subquery is built on the model, which for a
    # subclass carries a condition on the inheritance column. The scope
    # inside the subquery carries it too, and need not return that column.
    # A `select` that leaves the key out reads records no owner can claim, so
    # the query reads it beside them and keeps it out of the records.
    def test_preload_an_association_with_a_select_without_the_key
      authors = StiSelectAuthor.preload(:special_post_titles).order(:id).to_a
      posts = authors.flat_map(&:special_post_titles)

      assert_predicate posts, :any?
      authors.each do |author|
        assert_equal SpecialPost.where(author_id: author.id).order(:id).limit(2).pluck(:title),
          author.special_post_titles.map(&:title)
      end
      assert_raises(ActiveModel::MissingAttributeError) { posts.first.author_id }
    end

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
      ignored = LowerNameAuthor.where(id: author.id).preload(:plain_posts_by_name)
        .first.plain_posts_by_name.map(&:id)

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
      preloaded = LimitedAuthor.includes(:posts_sorted_by_id_limited).to_a
      eager_loaded = LimitedAuthor.includes(:posts_sorted_by_id_limited)
        .references(:posts_sorted_by_id_limited).to_a

      assert_equal preloaded.map { |author| author.posts_sorted_by_id_limited.map(&:id) },
        eager_loaded.map { |author| author.posts_sorted_by_id_limited.map(&:id) }
    end
  end

  def test_preload_association_with_limit_warns_without_lateral_joins
    log = StringIO.new

    ActiveRecord::Base.with(logger: ActiveSupport::Logger.new(log)) do
      without_partitioning do |connection|
        connection.stub(:adapter_name, "PreloadFakeDB") do
          LimitedAuthor.preload(:posts_sorted_by_id_limited).to_a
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
      without_partitioning do |connection|
        connection.stub(:adapter_name, "FakeDB") do
          2.times { LimitedAuthor.eager_load(:posts_sorted_by_id_limited).to_a }
        end
      end
    end

    assert_equal 1, log.string.scan("is declared with limits_per_record").size
    assert_match "FakeDB has no LATERAL subquery", log.string
  end

  private
    # Neither a LATERAL subquery nor a window function to apply the limit with.
    def without_partitioning
      connection = ActiveRecord::Base.lease_connection
      connection.stub(:supports_lateral_joins?, false) do
        connection.stub(:supports_window_functions?, false) do
          yield connection
        end
      end
    end

    # The option is declared on the association, so each scope under test
    # gets an association of its own to carry it.
    def preload_posts(scope, limits_per_record: true)
      klass = Class.new(Author) do
        has_many :limited_posts, -> { scope }, class_name: "Post", foreign_key: :author_id,
          limits_per_record: limits_per_record

        def self.name
          "Author"
        end
      end

      klass.preload(:limited_posts).to_a
    end

    # The query goes back to the one without the option, and the log says why.
    def belongs_to_source_author
      Class.new(Author) do
        has_many :commented_posts, -> { order(id: :desc).limit(2) },
          through: :comments, source: :post, limits_per_record: true

        def self.name
          "BelongsToSourceAuthor"
        end
      end
    end

    def through_limit_author
      Class.new(Author) do
        has_many :posts, foreign_key: :author_id, class_name: "Post"
        has_many :top_comments, -> { order(id: :desc).limit(2) }, through: :posts, source: :comments,
          limits_per_record: true

        def self.name
          "ThroughLimitAuthor"
        end
      end
    end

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

# Without a LATERAL subquery to run the scope once per owner, a window function
# numbers each owner's rows and the query keeps the ones the limit picks. The
# databases that have one are read here with it turned off, so that they cover
# the window function too.
# The option says which associations the limit is applied per record for. The
# global setting says so for every one that does not leave it off.
class AssociationScopeLimitGlobalTest < ActiveRecord::TestCase
  fixtures :authors, :author_addresses, :posts

  class GlobalAuthor < ActiveRecord::Base
    self.table_name = "authors"

    has_many :latest_posts, -> { order(id: :desc).limit(2) }, class_name: "Post",
      foreign_key: :author_id
    has_many :batch_posts, -> { order(id: :desc).limit(2) }, class_name: "Post",
      foreign_key: :author_id, limits_per_record: false
  end

  # A model of its own, since assigning the attribute leaves the model reading
  # what it was assigned rather than what the application is set to.
  class ModelAuthor < ActiveRecord::Base
    self.table_name = "authors"

    has_many :latest_posts, -> { order(id: :desc).limit(2) }, class_name: "Post",
      foreign_key: :author_id
  end

  def test_the_setting_is_off_by_default
    assert_not ActiveRecord::Base.limits_per_record_by_default
    assert_not_predicate GlobalAuthor.reflect_on_association(:latest_posts), :limits_per_record?
  end

  # One that says `false` leaves the limit to the query that loads them all,
  # whether the limit can be applied per record or not.
  def test_an_association_that_turns_the_option_off_leaves_the_setting_behind
    with_limits_per_record do
      assert_not_predicate GlobalAuthor.reflect_on_association(:batch_posts), :limits_per_record?

      authors = GlobalAuthor.preload(:batch_posts).order(:id).to_a
      assert_equal 2, authors.sum { |author| author.batch_posts.size }
    end
  end

  connection = ActiveRecord::Base.lease_connection

  # What the setting asks for takes a `LATERAL` subquery or a window function.
  if connection.supports_window_functions? ||
    connection.supports_lateral_joins? && connection.supports_values_table?
    # A model says so for the associations it declares, which the rest of the
    # application is left out of.
    def test_a_model_takes_a_setting_of_its_own
      ModelAuthor.with(limits_per_record_by_default: true) do
        assert_predicate ModelAuthor.reflect_on_association(:latest_posts), :limits_per_record?
        assert_not ActiveRecord::Base.limits_per_record_by_default

        authors = ModelAuthor.preload(:latest_posts).order(:id).to_a
        authors.each { |author| assert_operator author.latest_posts.size, :<=, 2 }
        assert_operator authors.sum { |author| author.latest_posts.size }, :>, 2
      end
    end

    def test_an_association_that_leaves_the_option_out_takes_the_setting
      with_limits_per_record do
        assert_predicate GlobalAuthor.reflect_on_association(:latest_posts), :limits_per_record?

        authors = GlobalAuthor.preload(:latest_posts).order(:id).to_a
        assert_predicate authors, :any?
        authors.each do |author|
          assert_equal Post.where(author_id: author.id).order(id: :desc).limit(2).ids,
            author.latest_posts.map(&:id)
        end
      end
    end

    def test_an_association_that_leaves_the_option_out_takes_the_setting_in_an_eager_load
      with_limits_per_record do
        authors = GlobalAuthor.eager_load(:latest_posts).order(:id).to_a

        assert_predicate authors, :any?
        authors.each do |author|
          assert_equal Post.where(author_id: author.id).order(id: :desc).limit(2).ids,
            author.latest_posts.map(&:id)
        end
      end
    end
  end

  private
    def with_limits_per_record(&block)
      ActiveRecord::Base.with(limits_per_record_by_default: true, &block)
    end
end

# A `has_one` takes the option too, where the scope's `limit` and `offset`
# count within one record's own associated records rather than the batch.
class AssociationScopeLimitSingularTest < ActiveRecord::TestCase
  fixtures :authors, :author_addresses, :posts, :comments

  class SingularPost < ActiveRecord::Base
    self.table_name = "posts"
    self.inheritance_column = nil

    has_one :first_comment, -> { order(:id) }, class_name: "Comment", foreign_key: :post_id,
      limits_per_record: true
    has_one :second_comment, -> { order(:id).offset(1) }, class_name: "Comment",
      foreign_key: :post_id, limits_per_record: true
    has_one :limited_comment, -> { order(:id).limit(2) }, class_name: "Comment",
      foreign_key: :post_id, limits_per_record: true
    has_one :any_comment, class_name: "Comment", foreign_key: :post_id, limits_per_record: true
  end

  class SingularAuthor < ActiveRecord::Base
    self.table_name = "authors"

    has_one :latest_post, -> { order(id: :desc).limit(1) }, class_name: "Post",
      foreign_key: :author_id, limits_per_record: true
    has_one :second_latest_post, -> { order(id: :desc).offset(1) }, class_name: "Post",
      foreign_key: :author_id, limits_per_record: true
    has_one :batch_latest_post, -> { order(id: :desc).limit(1) }, class_name: "Post",
      foreign_key: :author_id
    has_one :newest_post, -> { order(id: :desc) }, class_name: "Post",
      foreign_key: :author_id, limits_per_record: true
    has_one :any_post, class_name: "Post", foreign_key: :author_id, limits_per_record: true
    has_one :fallback_newest_post, -> { fallback_order(id: :desc) }, class_name: "Post",
      foreign_key: :author_id, limits_per_record: true
    has_one :first_post, -> { order(:id) }, class_name: "Post", foreign_key: :author_id,
      limits_per_record: true
    has_one :latest_comment, -> { order(id: :desc).limit(1) }, through: :first_post,
      source: :comments, limits_per_record: true
    has_one :second_comment, -> { order(:id).offset(1) }, through: :first_post,
      source: :comments, limits_per_record: true
    has_one :newest_comment, -> { order(id: :desc) }, through: :first_post,
      source: :comments, limits_per_record: true
    has_many :first_post_comments, through: :first_post, source: :comments
    has_many :singular_posts, class_name: "AssociationScopeLimitSingularTest::SingularPost",
      foreign_key: :author_id
    has_many :post_first_comments, through: :singular_posts, source: :first_comment
    has_many :post_second_comments, through: :singular_posts, source: :second_comment
    has_many :post_limited_comments, through: :singular_posts, source: :limited_comment
    has_many :post_any_comments, through: :singular_posts, source: :any_comment
    belongs_to :ordered_address, -> { order(:id) }, class_name: "AuthorAddress",
      foreign_key: :author_address_id

    def self.name
      "SingularAuthor"
    end
  end

  # Without the option the limit covers the query that loads them all, which
  # leaves every owner but the first with nothing.
  def test_an_association_without_the_option_leaves_the_limit_to_the_batch
    authors = SingularAuthor.preload(:batch_latest_post).order(:id).to_a

    assert_operator authors.size, :>, 1
    assert_equal 1, authors.count(&:batch_latest_post)
  end

  # One with no order picks none of its owner's records in particular, so it
  # is joined the way it was rather than read by a subquery.
  def test_an_association_without_an_order_is_joined_as_before
    assert_no_match(/ROW_NUMBER|LATERAL/, SingularAuthor.eager_load(:any_post).to_sql)
  end

  # A `belongs_to` matches a key, so an order picks nothing a limit could
  # keep: it is joined the way it was too.
  def test_a_belongs_to_with_an_order_is_joined_as_before
    ActiveRecord::Base.with(limits_per_record_by_default: true) do
      assert_no_match(/ROW_NUMBER|LATERAL/, SingularAuthor.eager_load(:ordered_address).to_sql)
    end
  end

  connection = ActiveRecord::Base.lease_connection

  # What the option asks for takes a `LATERAL` subquery or a window function.
  if connection.supports_window_functions? ||
    connection.supports_lateral_joins? && connection.supports_values_table?
    def test_preload_keeps_the_record_the_limit_picks_for_each_owner
      assert_limits_per_record :preload, :latest_post
    end

    def test_preload_keeps_the_record_the_offset_leaves_for_each_owner
      assert_limits_per_record :preload, :second_latest_post
    end

    def test_eager_load_keeps_the_record_the_limit_picks_for_each_owner
      assert_limits_per_record :eager_load, :latest_post
    end

    def test_eager_load_keeps_the_record_the_offset_leaves_for_each_owner
      assert_limits_per_record :eager_load, :second_latest_post
    end

    # An offset without a limit still reads one record of a `has_one`. Without
    # a `LIMIT` of one, the join can keep another of the owner's rows.
    def test_eager_load_limits_a_has_one_scope_that_only_has_an_offset
      sql = SingularAuthor.eager_load(:second_latest_post).to_sql

      if ActiveRecord::Base.lease_connection.supports_lateral_joins?
        assert_match(/LIMIT 1/i, sql)
      end

      SingularAuthor.order(:id).each do |author|
        expected = Post.where(author_id: author.id).order(id: :desc).offset(1).first
        loaded = SingularAuthor.eager_load(:second_latest_post).find(author.id)

        assert_equal expected, loaded.second_latest_post
      end

      authors = SingularAuthor.order(:id)
      assert_equal authors.pluck(:id), authors.eager_load(:second_latest_post).pluck(:id)
    end

    # A `has_one` reads one of the records its scope orders, which is a limit
    # of one: the join applies it rather than taking the row it reads first.
    def test_preload_keeps_the_record_the_order_picks_for_each_owner
      assert_limits_per_record :preload, :newest_post
    end

    def test_eager_load_keeps_the_record_the_order_picks_for_each_owner
      assert_limits_per_record :eager_load, :newest_post
    end

    # An order the scope falls back to picks the record as one of its own does.
    def test_a_fallback_order_picks_the_record_for_each_owner
      [:preload, :eager_load].each do |strategy|
        authors = SingularAuthor.public_send(strategy, :fallback_newest_post, :newest_post).order(:id).to_a
        assert_predicate authors.filter_map(&:fallback_newest_post), :any?

        authors.each do |author|
          assert_equal author.newest_post, author.fallback_newest_post, strategy.inspect
        end
      end
    end

    # The query reads one record for each owner, rather than every one it
    # orders for the first of each to be kept.
    def test_preload_reads_one_record_for_each_owner
      queries = capture_sql { SingularAuthor.preload(:newest_post).order(:id).to_a }
      assert_match(/ROW_NUMBER|LATERAL/, queries.join("\n"))
    end

    # Where the database can do neither, nothing the scope asked for is left
    # out, so the records are read as they were and nothing is said about it.
    def test_preload_reads_them_all_without_partitioning
      expected = SingularAuthor.preload(:newest_post).order(:id).map { |it| it.newest_post&.id }
      assert_predicate expected.compact, :any?

      ActiveRecord::Associations.instance_variable_get(:@scope_limits_ignored).clear
      log = StringIO.new
      authors = nil

      queries = ActiveRecord::Base.with(logger: ActiveSupport::Logger.new(log)) do
        without_partitioning do
          capture_sql { authors = SingularAuthor.preload(:newest_post).order(:id).to_a }
        end
      end

      assert_no_match(/ROW_NUMBER|LATERAL/, queries.join("\n"))
      assert_no_match(/limits_per_record/, log.string)
      assert_equal expected, authors.map { |it| it.newest_post&.id }
    end

    # Nothing is limited here: a `has_one` in between reads one of its owner's
    # records, which the chain itself reaches no further than.
    def test_a_chain_through_a_record_in_between_stops_at_it
      author = SingularAuthor.order(:id).detect { |it| it.first_post&.comments&.many? }
      assert_not_nil author
      expected = author.first_post.comments.map(&:id).sort
      assert_not_equal expected, Comment.where(post_id: Post.where(author_id: author.id)).map(&:id).sort

      [:preload, :eager_load].each do |strategy|
        loaded = SingularAuthor.public_send(strategy, :first_post_comments).find(author.id)
        assert_equal expected, loaded.first_post_comments.map(&:id).sort, strategy.inspect
      end
      assert_equal expected, author.first_post_comments.map(&:id).sort
    end

    if connection.supports_window_functions? ||
      connection.supports_lateral_joins? && connection.supports_values_table?
      # The chain reaches no further than the record the link's order picks, so
      # the query in between reads that one for each owner, as preloading the
      # link on its own does.
      def test_preload_reads_one_record_in_between_for_each_owner
        expected = SingularAuthor.order(:id).map { |it| it.first_post_comments.map(&:id).sort }
        assert_predicate expected.flatten, :any?

        queries = capture_sql do
          authors = SingularAuthor.preload(:first_post_comments).order(:id).to_a
          assert_equal expected, authors.map { |it| it.first_post_comments.map(&:id).sort }
        end

        # One query reads them, whichever way the database picks one per owner.
        assert_equal 1, queries.count { |sql| sql.match?(/ROW_NUMBER|__preload_owners/) }
      end
    end

    def test_a_has_one_source_reads_one_record_of_each_record_in_between
      author = SingularAuthor.order(:id).detect { |it| it.singular_posts.many? }
      assert_not_nil author
      expected = author.singular_posts.filter_map { |post| post.first_comment&.id }.sort
      assert_not_equal expected, Comment.where(post_id: author.singular_posts.map(&:id)).ids.sort

      assert_equal expected, author.post_first_comments.map(&:id).sort
      [:preload, :eager_load].each do |strategy|
        loaded = SingularAuthor.public_send(strategy, :post_first_comments).find(author.id)
        assert_equal expected, loaded.post_first_comments.map(&:id).sort, strategy.inspect
      end
    end

    def test_a_has_one_source_reads_the_record_its_offset_leaves
      author = SingularAuthor.order(:id).detect { |it| it.singular_posts.many? }
      expected = author.singular_posts.filter_map { |post| post.second_comment&.id }.sort
      assert_predicate expected, :any?

      assert_equal expected, author.post_second_comments.map(&:id).sort
      [:preload, :eager_load].each do |strategy|
        loaded = SingularAuthor.public_send(strategy, :post_second_comments).find(author.id)
        assert_equal expected, loaded.post_second_comments.map(&:id).sort, strategy.inspect
      end
    end

    def test_a_has_one_source_reads_one_record_whatever_its_limit
      author = SingularAuthor.order(:id).detect { |it| it.singular_posts.many? }
      expected = author.singular_posts.filter_map { |post| post.limited_comment&.id }.sort
      assert_predicate expected, :any?

      assert_equal expected, author.post_limited_comments.map(&:id).sort
      [:preload, :eager_load].each do |strategy|
        loaded = SingularAuthor.public_send(strategy, :post_limited_comments).find(author.id)
        assert_equal expected, loaded.post_limited_comments.map(&:id).sort, strategy.inspect
      end
    end

    def test_preload_reads_one_record_of_a_has_one_source_for_each_record_in_between
      queries = capture_sql { SingularAuthor.preload(:post_first_comments).order(:id).to_a }

      assert_equal 1, queries.count { |sql| sql.match?(/ROW_NUMBER|__preload_owners/) }
    end

    # Without an order it reads whichever record the join reaches, so there is
    # none for a query of its own to pick.
    def test_a_has_one_source_without_an_order_picks_no_record
      author = SingularAuthor.order(:id).first

      assert_no_match(/_picked|ROW_NUMBER|LATERAL/, author.post_any_comments.to_sql)
      assert_no_match(/ROW_NUMBER|LATERAL/, SingularAuthor.eager_load(:post_any_comments).to_sql)
    end

    # A `has_one` in between reads one of its owner's records, which the chain
    # reaches no further than, whichever strategy reads it.
    def test_a_limit_through_a_record_in_between_stops_at_it
      [:preload, :eager_load].each do |strategy|
        authors = SingularAuthor.public_send(strategy, :latest_comment).order(:id).to_a
        expected = authors.map { |author| [author.id, SingularAuthor.find(author.id).latest_comment&.id] }
        assert_predicate expected.filter_map(&:last), :any?

        assert_equal expected, authors.map { |author| [author.id, author.latest_comment&.id] },
          strategy.inspect
      end
    end

    def test_eager_load_with_an_offset_through_a_record_in_between_reads_one_row_for_each_owner
      posts(:welcome).comments.create!(body: "Third")
      authors = SingularAuthor.order(:id)
      assert_equal authors.ids, authors.eager_load(:second_comment).pluck(:id)

      expected = authors.map { |author| [author.id, author.second_comment&.id] }
      assert_predicate expected.filter_map(&:last), :any?
      loaded = authors.eager_load(:second_comment).map { |author| [author.id, author.second_comment&.id] }
      assert_equal expected, loaded
    end

    def test_eager_load_with_an_order_through_a_record_in_between_reads_one_row_for_each_owner
      posts(:welcome).comments.create!(body: "Newest")
      authors = SingularAuthor.order(:id)
      assert_equal authors.ids, authors.eager_load(:newest_comment).pluck(:id)
      assert_equal authors.limit(2).ids, authors.eager_load(:newest_comment).limit(2).map(&:id)

      expected = authors.map { |author| [author.id, author.newest_comment&.id] }
      assert_predicate expected.filter_map(&:last), :any?
      loaded = authors.eager_load(:newest_comment).map { |author| [author.id, author.newest_comment&.id] }
      assert_equal expected, loaded
    end
  end

  private
    # Neither a LATERAL subquery nor a window function to apply the limit with.
    def without_partitioning(&block)
      connection = ActiveRecord::Base.lease_connection
      connection.stub(:supports_lateral_joins?, false) do
        connection.stub(:supports_window_functions?, false, &block)
      end
    end

    # Loading the association on its own is what it means for one owner.
    def assert_limits_per_record(strategy, name)
      authors = SingularAuthor.public_send(strategy, name).order(:id).to_a
      assert_predicate authors, :any?

      expected = authors.map { |author| SingularAuthor.find(author.id).public_send(name) }
      assert_predicate expected.compact, :any?

      authors.each_with_index do |author, index|
        assert_equal expected[index], author.public_send(name), name.inspect
      end
    end
end

class AssociationScopeLimitSourceTypeTest < ActiveRecord::TestCase
  fixtures :authors, :author_addresses, :posts, :tags, :taggings

  class TypedTag < ActiveRecord::Base
    self.table_name = "tags"

    has_one :latest_tagging, -> { order(id: :desc) }, class_name: "Tagging", foreign_key: :tag_id,
      limits_per_record: true
    has_many :latest_tagged_posts, through: :latest_tagging, source: :taggable, source_type: "Post"
    has_many :latest_taggings, -> { order(id: :desc).limit(4) }, class_name: "Tagging",
      foreign_key: :tag_id, limits_per_record: true
    has_many :latest_taggings_posts, through: :latest_taggings, source: :taggable,
      source_type: "Post"

    {
      "Post" => "post",
      ["Post", "Item"] => "post_or_item"
    }.each do |types, name|
      has_one :"latest_#{name}_tagging", -> { where(taggable_type: types).order(id: :desc) },
        class_name: "Tagging", foreign_key: :tag_id, limits_per_record: true
      has_many :"latest_#{name}_tagging_posts", through: :"latest_#{name}_tagging",
        source: :taggable, source_type: "Post"
      has_many :"latest_#{name}_taggings", -> { where(taggable_type: types).order(id: :desc).limit(2) },
        class_name: "Tagging", foreign_key: :tag_id, limits_per_record: true
      has_many :"latest_#{name}_taggings_posts", through: :"latest_#{name}_taggings",
        source: :taggable, source_type: "Post"
    end

    has_one :latest_tagging_with_owner, ->(_tag) { order(id: :desc) }, class_name: "Tagging",
      foreign_key: :tag_id, limits_per_record: true
    has_many :latest_tagging_with_owner_posts, through: :latest_tagging_with_owner,
      source: :taggable, source_type: "Post"
  end

  class TypedAuthor < ActiveRecord::Base
    self.table_name = "authors"

    has_one :post, foreign_key: :author_id
    has_one :ordered_tagging, through: :post, source: :ordered_taggings, limits_per_record: true
    has_many :ordered_tagging_posts, through: :ordered_tagging, source: :taggable, source_type: "Post"
  end

  # Only a link that reads its owner's records by a key of its own picks one.
  def test_a_has_one_through_link_is_joined_the_way_the_association_reads_it
    author = TypedAuthor.find(authors(:bob).id)

    assert_equal author.ordered_tagging_posts.map(&:id).sort,
      TypedAuthor.joins(:ordered_tagging_posts).where(id: author.id).pluck("posts.id").sort
  end

  connection = ActiveRecord::Base.lease_connection

  # What the option asks for takes a `LATERAL` subquery or a window function.
  if connection.supports_window_functions? ||
    connection.supports_lateral_joins? && connection.supports_values_table?
    # The link reads the first of all its records, of the `source_type` or not.
    def test_a_has_one_link_is_read_before_the_source_type_is_applied
      expected = TypedTag.order(:id).map do |tag|
        [tag.latest_tagging].compact.select { |tagging| tagging.taggable_type == "Post" }.map(&:taggable_id)
      end
      assert_includes expected, []
      assert_predicate expected.flatten, :any?

      assert_source_type_applied_last expected, :latest_tagged_posts
    end

    def test_a_limited_link_is_read_before_the_source_type_is_applied
      expected = TypedTag.order(:id).map do |tag|
        tag.latest_taggings.select { |tagging| tagging.taggable_type == "Post" }.map(&:taggable_id).uniq.sort
      end
      of_the_type = TypedTag.order(:id).map do |tag|
        Tagging.where(tag_id: tag.id, taggable_type: "Post").order(id: :desc).limit(4).pluck(:taggable_id).uniq.sort
      end
      assert_not_equal of_the_type, expected

      assert_source_type_applied_last expected, :latest_taggings_posts
    end

    def test_a_link_keeps_its_own_condition_on_the_type_of_the_source
      first, second, third = posts(:welcome, :thinking, :authorless).map(&:id)
      TypedTag.where.not(id: create_tag("Post" => first).id).delete_all
      create_tag({ "Post" => first }, { "Post" => second }, { "Post" => third }, { "Item" => 1 }, { "Other" => 1 })

      assert_source_type_applied_last [[first], [third]], :latest_post_tagging_posts
      assert_source_type_applied_last [[first], [second, third].sort], :latest_post_taggings_posts
      assert_source_type_applied_last [[first], []], :latest_post_or_item_tagging_posts
      assert_source_type_applied_last [[first], [third]], :latest_post_or_item_taggings_posts
    end

    def test_a_has_one_link_whose_scope_takes_the_owner_is_read_before_the_source_type_is_applied
      post_id = posts(:welcome).id
      TypedTag.where.not(id: create_tag("Post" => post_id).id).delete_all
      create_tag({ "Post" => post_id }, { "Item" => 1 })

      assert_source_type_applied_last [[post_id], []], :latest_tagging_with_owner_posts
    end
  end

  private
    def create_tag(*taggables)
      TypedTag.create!(name: "typed").tap do |tag|
        taggables.each do |taggable|
          type, id = taggable.first
          Tagging.insert!({ tag_id: tag.id, taggable_type: type, taggable_id: id })
        end
      end
    end

    # A join reads a record once, however many of the link's records lead to it.
    def assert_source_type_applied_last(expected, name)
      assert_equal expected, TypedTag.order(:id).map { |tag| tag.public_send(name).map(&:id).uniq.sort }
      [:preload, :eager_load].each do |strategy|
        tags = TypedTag.public_send(strategy, name).order(:id).to_a
        assert_equal expected, tags.map { |tag| tag.public_send(name).map(&:id).uniq.sort }, strategy.inspect
      end
    end
end

class AssociationScopeLimitRowNumberTest < ActiveRecord::TestCase
  fixtures :authors, :author_addresses, :posts, :comments

  class NumberedAuthor < ActiveRecord::Base
    self.table_name = "authors"

    has_many :posts, foreign_key: :author_id, class_name: "Post"
    has_many :latest_posts, -> { order(id: :desc).limit(2) }, class_name: "Post",
      foreign_key: :author_id, limits_per_record: true
    has_many :later_posts, -> { order(:id).offset(1) }, class_name: "Post",
      foreign_key: :author_id, limits_per_record: true
    has_many :latest_plain_posts, -> { where(type: "Post").order(id: :desc).limit(2) },
      class_name: "Post", foreign_key: :author_id, limits_per_record: true
    has_many :latest_distinct_posts, -> { distinct.order(id: :desc).limit(2) }, class_name: "Post",
      foreign_key: :author_id, limits_per_record: true
    has_many :grouped_posts, -> { joins(:comments).group("posts.id").order(id: :desc).limit(2) },
      class_name: "Post", foreign_key: :author_id, limits_per_record: true
    has_many :distinct_posts_by_sql, -> { distinct.order("posts.id DESC").limit(2) },
      class_name: "Post", foreign_key: :author_id, limits_per_record: true
    has_many :grouped_distinct_posts, -> { joins(:comments).distinct.group("posts.id").order(id: :desc).limit(2) },
      class_name: "Post", foreign_key: :author_id, limits_per_record: true
    has_many :latest_locked_posts, -> { order(id: :desc).limit(2).lock }, class_name: "Post",
      foreign_key: :author_id, limits_per_record: true
    has_many :latest_post, -> { order(id: :desc).limit(1) }, class_name: "Post",
      foreign_key: :author_id, limits_per_record: true
    has_many :latest_titles, -> { select(:title, Post.arel_table[:body], "posts.type").order(id: :desc).limit(2) },
      class_name: "Post", foreign_key: :author_id, limits_per_record: true
    has_many :longest_posts, -> { select("posts.*, LENGTH(posts.title) AS length").order("length DESC").limit(2) },
      class_name: "Post", foreign_key: :author_id, limits_per_record: true
    has_many :latest_comments, -> { order(id: :desc).limit(2) }, through: :posts, source: :comments,
      limits_per_record: true
    has_many :distinct_comments, -> { distinct.order(id: :desc).limit(2) }, through: :posts,
      source: :comments, limits_per_record: true
    has_many :comments, through: :posts
    has_many :commented_posts, -> { order(id: :desc).limit(2) }, through: :comments, source: :post,
      limits_per_record: true
    has_one :first_post, -> { order(:id) }, class_name: "Post", foreign_key: :author_id,
      limits_per_record: true
    has_many :first_post_comments, -> { order(id: :desc).limit(2) }, through: :first_post,
      source: :comments, limits_per_record: true

    def self.name
      "NumberedAuthor"
    end
  end

  # A limit of a link of the chain that takes the option, which picks the
  # records in between for each owner, and of one that leaves itself out.
  class LinkNumberedAuthor < ActiveRecord::Base
    self.table_name = "authors"

    has_many :latest_posts, -> { order(id: :desc).limit(2) }, class_name: "Post",
      foreign_key: :author_id, limits_per_record: true
    has_many :link_comments, through: :latest_posts, source: :comments

    def self.name
      "LinkNumberedAuthor"
    end
  end

  # The source association picks the records it reads for each record in
  # between, which a number for each of them picks as well.
  class NumberedSourcePost < ActiveRecord::Base
    self.table_name = "posts"
    self.inheritance_column = nil

    has_many :first_comments, -> { order(:id).limit(1) }, class_name: "Comment",
      foreign_key: :post_id, limits_per_record: true
  end

  class SourceNumberedAuthor < ActiveRecord::Base
    self.table_name = "authors"

    has_many :source_posts, foreign_key: :author_id,
      class_name: "AssociationScopeLimitRowNumberTest::NumberedSourcePost"
    has_many :first_comments, through: :source_posts, source: :first_comments

    def self.name
      "SourceNumberedAuthor"
    end
  end

  # A limit of a link of the chain, which loading the association leaves behind.
  class LinkLimitedAuthor < ActiveRecord::Base
    self.table_name = "authors"

    has_many :latest_posts, -> { order(id: :desc).limit(2) }, class_name: "Post", foreign_key: :author_id
    has_many :link_comments, through: :latest_posts, source: :comments, limits_per_record: true

    def self.name
      "LinkLimitedAuthor"
    end
  end

  setup do
    # A reason is logged once for each, so let every test see its own.
    ActiveRecord::Associations.instance_variable_get(:@scope_limits_ignored).clear
  end

  if ActiveRecord::Base.lease_connection.supports_window_functions?
    def test_preload_keeps_the_rows_the_limit_picks_for_each_owner
      assert_limits_per_record :preloaded, :latest_posts
    end

    def test_preload_keeps_the_rows_the_offset_leaves_for_each_owner
      assert_limits_per_record :preloaded, :later_posts
    end

    # The scope's own conditions belong in the subquery, where the rows it
    # leaves out are not numbered.
    def test_preload_numbers_only_the_rows_the_scope_keeps
      assert_limits_per_record :preloaded, :latest_plain_posts
    end

    def test_preload_reads_the_records_in_one_query
      queries = capture_sql { preloaded(:latest_posts) }
      posts = queries.grep(/FROM .posts./)

      assert_equal 1, posts.size, queries.inspect
      assert_match(/ROW_NUMBER\(\) OVER/, posts.first)
    end

    # The number says which rows to keep, so the records are built without it.
    def test_preload_leaves_the_number_out_of_the_records
      posts = preloaded(:latest_posts).flat_map(&:latest_posts)

      assert_predicate posts, :any?
      assert_equal Post.column_names.sort, posts.first.attributes.keys.sort
    end

    def test_eager_load_keeps_the_rows_the_limit_picks_for_each_owner
      assert_limits_per_record :eager_loaded, :latest_posts
    end

    def test_eager_load_keeps_the_rows_the_offset_leaves_for_each_owner
      assert_limits_per_record :eager_loaded, :later_posts
    end

    def test_eager_load_numbers_only_the_rows_the_scope_keeps
      assert_limits_per_record :eager_loaded, :latest_plain_posts
    end

    # A join reads the rows of a subquery in an order of its own, so the query
    # around it asks for the one they were numbered in.
    def test_eager_load_orders_an_owners_rows_by_the_numbers
      sql = without_lateral_joins { NumberedAuthor.eager_load(:latest_posts).order(:id).to_sql }

      assert_match(/ORDER BY \W?authors\W?\.\W?id\W? ASC, \W?posts\W?\.\W?__row_number\W? ASC\z/, sql)
    end

    # One of an owner's rows has nothing to be ordered against.
    def test_eager_load_leaves_the_order_alone_for_a_limit_of_one
      sql = without_lateral_joins { NumberedAuthor.eager_load(:latest_post).order(:id).to_sql }

      assert_match(/ORDER BY \W?authors\W?\.\W?id\W? ASC\z/, sql)
    end

    # A join reads every column of the table it stands in for, so the subquery
    # in its place leaves a select of columns behind the way the join does.
    def test_eager_load_leaves_a_select_of_columns_behind
      authors = eager_loaded(:latest_titles)
      posts = authors.flat_map(&:latest_titles)

      assert_predicate posts, :any?
      authors.each do |author|
        assert_equal NumberedAuthor.find(author.id).latest_posts.map(&:id),
          author.latest_titles.map(&:id)
      end
      assert_equal Post.column_names.sort, posts.first.attributes.keys.sort
    end

    # A `select` that leaves the key out reads records no owner can claim, so
    # the query reads it beside them and keeps it out of the records.
    def test_preload_an_association_with_a_select_without_the_key
      authors = preloaded(:latest_titles)
      posts = authors.flat_map(&:latest_titles)

      assert_predicate posts, :any?
      authors.each do |author|
        assert_equal Post.where(author_id: author.id).order(id: :desc).limit(2).pluck(:title),
          author.latest_titles.map(&:title)
      end
      assert_raises(ActiveModel::MissingAttributeError) { posts.first.author_id }
    end

    # One that names an expression stays in the subquery, where the scope's
    # own `ORDER BY` reads the name it gives, which the numbers beside it
    # cannot: nothing has given them yet.
    def test_falls_back_for_a_select_that_names_an_expression
      assert_falls_back { eager_loaded(:longest_posts) }
    end

    # Which owners a limit of the query's own keeps is read by a query that
    # keeps one row of each, which cannot order by a column it does not keep.
    def test_eager_load_under_a_limit_of_the_querys_own
      authors = without_lateral_joins { NumberedAuthor.eager_load(:latest_posts).order(:id).limit(2).to_a }

      assert_equal 2, authors.size
      authors.each do |author|
        assert_equal NumberedAuthor.find(author.id).latest_posts.to_a, author.latest_posts.to_a
      end
    end

    # Which owners a `DISTINCT ON` keeps is read by a query of its own too,
    # which the numbers of the join come along into.
    def test_eager_load_under_a_distinct_on_of_the_querys_own
      authors = without_lateral_joins do
        NumberedAuthor.eager_load(:latest_posts).distinct_on(:id).order(:id).to_a
      end

      assert_predicate authors, :any?
      authors.each do |author|
        assert_equal NumberedAuthor.find(author.id).latest_posts.to_a, author.latest_posts.to_a
      end
    end

    # A `references` flips `includes` from one strategy to the other, which
    # must not change what comes back.
    def test_includes_agrees_whichever_strategy_it_picks
      preloaded, eager_loaded = without_lateral_joins do
        [NumberedAuthor.includes(:latest_posts).order(:id).to_a,
         NumberedAuthor.includes(:latest_posts).references(:latest_posts).order(:id).to_a]
      end

      assert_equal preloaded.map { |author| author.latest_posts.map(&:id) },
        eager_loaded.map { |author| author.latest_posts.map(&:id) }
    end

    # The rows of a chain are keyed by the records in between, so the last link
    # is read beside them for the number to partition by the owners.
    def test_preload_keeps_the_rows_the_limit_picks_through_a_chain
      assert_limits_per_record :preloaded, :latest_comments
    end

    def test_eager_load_keeps_the_rows_the_limit_picks_through_a_chain
      assert_limits_per_record :eager_loaded, :latest_comments
    end

    # A link that reads one record of its owner's leaves the records in between
    # one apiece, so the keys those records have number the rows per owner as
    # they are, without the chain to correlate them by.
    def test_preload_keeps_the_rows_the_limit_picks_through_one_record
      assert_limits_per_record :preloaded, :first_post_comments
    end

    def test_eager_load_keeps_the_rows_the_limit_picks_through_one_record
      assert_limits_per_record :eager_loaded, :first_post_comments
    end

    # A `belongs_to` source reads one record under a key several of the records
    # in between share, so the query reads the key that says whose it is.
    def test_preload_keeps_the_rows_the_limit_picks_through_a_belongs_to_source
      assert_limits_per_record :preloaded, :commented_posts
    end

    # A join reads such a record once, where loading the association reads it
    # for each record in between, as a `LATERAL` subquery does here too.
    def test_eager_load_keeps_the_rows_the_limit_picks_through_a_belongs_to_source
      assert_limits_per_record :eager_loaded, :commented_posts, unique: true
    end

    # The limit is a link's own, which numbers the records in between for each
    # owner, and the chain reaches no further than the ones it picks.
    def test_a_limit_on_a_link_of_a_chain_picks_the_records_in_between
      [:preload, :eager_load].each do |strategy|
        authors = without_lateral_joins do
          LinkNumberedAuthor.public_send(strategy, :link_comments).order(:id).to_a
        end
        assert_predicate authors.flat_map(&:link_comments), :any?

        authors.each do |author|
          expected = LinkNumberedAuthor.find(author.id).link_comments.map(&:id).sort
          assert_equal expected, author.link_comments.map(&:id).sort, strategy.inspect
        end
      end
    end

    # An aggregate reads one row of many, which no number of the join's tells
    # apart: a count does not order by them.
    def test_count_a_join_that_numbers_the_rows_it_picks
      expected = NumberedAuthor.all.sum { |author| author.latest_posts.size }
      assert_predicate expected, :positive?

      assert_equal expected, without_lateral_joins { NumberedAuthor.joins(:latest_posts).count }
    end

    # The source association picks its records for each record in between, so
    # the rows are numbered for each of them rather than for the owner.
    def test_a_limit_on_the_source_picks_the_records_of_each_record_in_between
      [:preload, :eager_load].each do |strategy|
        authors = without_lateral_joins do
          SourceNumberedAuthor.public_send(strategy, :first_comments).order(:id).to_a
        end
        assert_predicate authors.flat_map(&:first_comments), :any?

        authors.each do |author|
          expected = SourceNumberedAuthor.find(author.id).first_comments.map(&:id).sort
          assert_equal expected, author.first_comments.map(&:id).sort, strategy.inspect
        end
      end
    end

    # The limit is a link's own, which left itself out: loading the association
    # leaves it behind, and no number can pick the owners' records by it.
    def test_falls_back_for_a_limit_on_a_link_of_a_chain
      assert_falls_back { without_lateral_joins { LinkLimitedAuthor.preload(:link_comments).to_a } }
      assert_falls_back { without_lateral_joins { LinkLimitedAuthor.eager_load(:link_comments).to_a } }
    end

    # A `DISTINCT` rolls the rows up after the numbers are given out, so the
    # scope groups by the columns it reads instead, which comes first.
    def test_preload_keeps_the_rows_the_limit_picks_of_a_distinct_scope
      assert_limits_per_record :preloaded, :latest_distinct_posts
    end

    def test_eager_load_keeps_the_rows_the_limit_picks_of_a_distinct_scope
      assert_limits_per_record :eager_loaded, :latest_distinct_posts
    end

    def test_preload_keeps_the_rows_a_distinct_scope_picks_through_a_chain
      assert_limits_per_record :preloaded, :distinct_comments
    end

    def test_eager_load_keeps_the_rows_a_distinct_scope_picks_through_a_chain
      assert_limits_per_record :eager_loaded, :distinct_comments
    end

    # A group of the scope's own covers every owner the query reads for, so
    # the keys the rows are numbered by group them too.
    def test_preload_keeps_the_rows_the_limit_picks_of_a_grouped_scope
      assert_limits_per_record :preloaded, :grouped_posts
    end

    def test_eager_load_keeps_the_rows_the_limit_picks_of_a_grouped_scope
      assert_limits_per_record :eager_loaded, :grouped_posts
    end

    # A group orders by what it rolls up to, which only an order that names
    # a column of the scope's own table is read as.
    def test_falls_back_for_a_distinct_scope_ordered_by_sql
      assert_falls_back { preloaded(:distinct_posts_by_sql) }
      assert_falls_back { eager_loaded(:distinct_posts_by_sql) }
    end

    # A group of the scope's own rolls up the rows its `DISTINCT` would, so
    # no group of the columns it reads stands in for that one.
    def test_falls_back_for_a_distinct_scope_that_groups
      assert_falls_back { preloaded(:grouped_distinct_posts) }
      assert_falls_back { eager_loaded(:grouped_distinct_posts) }
    end

    # The rows a lock holds are the ones the query reads, which are every row
    # that is numbered rather than the ones the limit keeps.
    def test_preload_falls_back_for_a_scope_that_locks
      NumberedAuthor.transaction { assert_falls_back { preloaded(:latest_locked_posts) } }
    end
  end

  # The option asks for something the database cannot do either way.
  def test_falls_back_without_window_functions
    ActiveRecord::Base.lease_connection.stub(:supports_window_functions?, false) do
      assert_falls_back { preloaded(:latest_posts) }
      assert_falls_back { eager_loaded(:latest_posts) }
    end
  end

  private
    # Every database reads these the way one without a LATERAL subquery does.
    def without_lateral_joins(&block)
      ActiveRecord::Base.lease_connection.stub(:supports_lateral_joins?, false, &block)
    end

    def preloaded(name)
      without_lateral_joins { NumberedAuthor.preload(name).order(:id).to_a }
    end

    def eager_loaded(name)
      without_lateral_joins { NumberedAuthor.eager_load(name).order(:id).to_a }
    end

    # Loading the association on its own is what it means for one owner.
    def assert_limits_per_record(strategy, name, unique: false)
      authors = send(strategy, name)
      assert_predicate authors, :any?

      expected = authors.map do |author|
        records = NumberedAuthor.find(author.id).public_send(name).to_a
        unique ? records.uniq : records
      end
      assert_predicate expected.flatten, :any?

      authors.each_with_index do |author, index|
        assert_equal expected[index], author.public_send(name).to_a, name.inspect
      end
    end

    def assert_falls_back(&block)
      # A reason is said once, and both strategies have the same one to say.
      ActiveRecord::Associations.instance_variable_get(:@scope_limits_ignored).clear
      log = StringIO.new

      queries = ActiveRecord::Base.with(logger: ActiveSupport::Logger.new(log)) do
        capture_sql(&block)
      end

      assert_no_match(/ROW_NUMBER/, queries.join("\n"))
      assert_match "is declared with limits_per_record", log.string
    end
end

if ActiveRecord::Base.lease_connection.supports_lateral_joins? &&
    ActiveRecord::Base.lease_connection.supports_values_table?
  class AssociationScopeLimitNarrowKeyTest < ActiveRecord::TestCase
    self.use_transactional_tests = false

    class NarrowKeyOwner < ActiveRecord::Base
      self.table_name = "narrow_key_owners"

      has_many :narrow_key_items, -> { order(:id).limit(2) }, foreign_key: :owner_id,
        limits_per_record: true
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
      owners = NarrowKeyOwner.preload(:narrow_key_items).order(id: :desc).to_a

      assert_equal [1000, 999], owners.map { |owner| owner.id.to_i }
      assert_equal [[], [999]], owners.map { |owner| owner.narrow_key_items.map { |item| item.owner_id.to_i } }
    end
  end
end

if ActiveRecord::Base.lease_connection.adapter_name == "PostgreSQL"
  class AssociationScopeLimitCharacterKeyTest < ActiveRecord::TestCase
    self.use_transactional_tests = false

    class CodeKeyOwner < ActiveRecord::Base
      self.table_name = "code_key_owners"

      has_many :code_key_items, -> { order(:id).limit(2) },
        foreign_key: :owner_code, primary_key: :code, limits_per_record: true
    end

    class CodeKeyItem < ActiveRecord::Base
      self.table_name = "code_key_items"
    end

    setup do
      @connection = ActiveRecord::Base.lease_connection
      @connection.create_table(:code_key_owners, force: true) do |t|
        t.column :code, "character(3)"
      end
      @connection.create_table(:code_key_items, force: true) do |t|
        t.column :owner_code, "character(3)"
      end
      [CodeKeyOwner, CodeKeyItem].each(&:reset_column_information)

      CodeKeyOwner.create!(code: "ABC")
      CodeKeyItem.create!(owner_code: "ABC")
    end

    teardown do
      [:code_key_items, :code_key_owners].each do |table|
        @connection.drop_table(table, if_exists: true)
      end
    end

    # `character` without a modifier is one character, which the keys would
    # be cut short to, so the parentheses of that type are kept.
    def test_preload_an_association_on_a_key_of_a_character_type
      owners = CodeKeyOwner.preload(:code_key_items).order(:id).to_a

      assert_equal [["ABC"]], owners.map { |owner| owner.code_key_items.map(&:owner_code) }
    end
  end
end

# The records a link of a chain reads are picked by a subquery, and the row
# of the join is matched to them by the key it is read by: a composite key is
# matched as the row its columns make.
class AssociationScopeLimitCompositeKeyTest < ActiveRecord::TestCase
  class Chapter < ActiveRecord::Base
    self.table_name = "cpk_chapters"
    self.primary_key = [:author_id, :id]
  end

  class Book < ActiveRecord::Base
    self.table_name = "cpk_books"
    self.primary_key = [:author_id, :id]

    has_many :chapters, class_name: "AssociationScopeLimitCompositeKeyTest::Chapter",
      foreign_key: [:author_id, :book_id]
    has_many :first_chapter, -> { order(:id).limit(1) }, foreign_key: [:author_id, :book_id],
      class_name: "AssociationScopeLimitCompositeKeyTest::Chapter", limits_per_record: true
  end

  class Author < ActiveRecord::Base
    self.table_name = "cpk_authors"

    has_many :first_book, -> { order(:id).limit(1) }, foreign_key: :author_id,
      class_name: "AssociationScopeLimitCompositeKeyTest::Book", limits_per_record: true
    has_many :first_book_chapters, through: :first_book, source: :chapters
    has_many :last_first_book_chapter, -> { order(id: :desc).limit(1) }, through: :first_book,
      source: :chapters, limits_per_record: true
    has_many :last_book, -> { order(id: :desc).limit(1) }, foreign_key: :author_id,
      class_name: "AssociationScopeLimitCompositeKeyTest::Book", limits_per_record: true
    has_many :first_last_book_chapter, -> { order(:id).limit(1) }, through: :last_book,
      source: :chapters, limits_per_record: true

    has_one :earliest_book, -> { order(:id) }, foreign_key: :author_id,
      class_name: "AssociationScopeLimitCompositeKeyTest::Book", limits_per_record: true
    has_many :earliest_book_chapters, through: :earliest_book, source: :chapters

    has_many :books, foreign_key: :author_id,
      class_name: "AssociationScopeLimitCompositeKeyTest::Book"
    has_many :first_chapters, through: :books, source: :first_chapter
  end

  setup do
    @author = Author.create!(name: "A composite author")
    [1, 2].each do |book|
      Book.create!(id: [@author.id, book], title: "Book #{book}")
      [1, 2].each do |chapter|
        Chapter.create!(id: [@author.id, book * 10 + chapter], book_id: book, title: "Chapter #{book}.#{chapter}")
      end
    end
    @first_books_chapters = [[@author.id, 11], [@author.id, 12]]
    @first_chapter_of_each_book = [[@author.id, 11], [@author.id, 21]]
  end

  # The link's limit picks the book the chain reaches no further than, the one
  # the composite key of the row the join reads is matched to.
  def test_a_limit_on_a_link_read_by_a_composite_key_stops_a_chain_at_the_books_it_picks
    assert_equal @first_books_chapters, @author.first_book_chapters.map(&:id).sort
  end

  # A `has_one` link reads one book of its owner's, matched the same way.
  def test_a_has_one_link_read_by_a_composite_key_stops_a_chain_at_the_book_it_reads
    assert_equal @first_books_chapters, @author.earliest_book_chapters.map(&:id).sort
  end

  connection = ActiveRecord::Base.lease_connection

  # Picking the records of each record in between takes a `LATERAL` subquery
  # or a window function, as the joins that read them do.
  if connection.supports_lateral_joins? || connection.supports_window_functions?
    # The limit is the source's own, which picks a chapter of every book, each
    # matched by the composite key it is read by.
    def test_a_limit_on_the_source_read_by_a_composite_key_picks_a_chapter_of_each_book
      assert_equal @first_chapter_of_each_book, @author.first_chapters.map(&:id).sort
    end
  end

  if connection.supports_window_functions? ||
    connection.supports_lateral_joins? && connection.supports_values_table?
    def test_preload_and_eager_load_agree_through_a_link_with_a_limit
      assert_strategies_agree :first_book_chapters, @first_books_chapters
    end

    def test_preload_and_eager_load_agree_through_a_has_one_link
      assert_strategies_agree :earliest_book_chapters, @first_books_chapters
    end

    def test_preload_and_eager_load_agree_with_a_limit_through_a_link_with_a_limit
      assert_strategies_agree :last_first_book_chapter, [[@author.id, 12]]
      assert_strategies_agree :first_last_book_chapter, [[@author.id, 21]]
    end

    def test_preload_and_eager_load_agree_through_a_source_with_a_limit
      assert_strategies_agree :first_chapters, @first_chapter_of_each_book
    end
  end

  private
    # The other strategies read the records loading the association reads.
    def assert_strategies_agree(name, expected)
      [:preload, :eager_load].each do |strategy|
        author = Author.public_send(strategy, name).find(@author.id)
        assert_equal expected, author.public_send(name).map(&:id).sort, strategy.inspect
      end
    end
end

class AssociationScopeLimitThroughLimitedLinkTest < ActiveRecord::TestCase
  class Comment < ActiveRecord::Base
    self.table_name = "comments"
    self.inheritance_column = nil

    has_many :replies, class_name: "AssociationScopeLimitThroughLimitedLinkTest::Comment", foreign_key: :parent_id
  end

  class Post < ActiveRecord::Base
    self.table_name = "posts"
    self.inheritance_column = nil

    has_many :comments, class_name: "AssociationScopeLimitThroughLimitedLinkTest::Comment"
  end

  class Author < ActiveRecord::Base
    self.table_name = "authors"

    with_options class_name: "AssociationScopeLimitThroughLimitedLinkTest::Post", limits_per_record: true do
      has_many :last_posts, -> { order(id: :desc).limit(2) }
      has_many :later_posts, -> { order(:id).offset(1) }
      has_one :last_post, -> { order(id: :desc) }
      has_one :second_last_post, -> { order(id: :desc).offset(1) }
      has_many :last_posts_with_owner, ->(_author) { order(id: :desc).limit(2) }
      has_many :last_posts_by_owner, ->(author) { order(id: :desc).limit(author.name.size) }
    end

    [:last_posts, :later_posts, :last_post, :second_last_post, :last_posts_with_owner, :last_posts_by_owner].each do |link|
      has_many :"#{link}_comments", through: link, source: :comments
      has_many :"#{link}_first_comments", -> { order(:id).limit(3) }, through: link,
        source: :comments, limits_per_record: true
      has_many :"#{link}_later_comments", -> { order(:id).offset(1) }, through: link,
        source: :comments, limits_per_record: true
      has_many :"#{link}_first_replies", -> { order(:id).limit(3) }, through: :"#{link}_comments",
        source: :replies, limits_per_record: true
    end
  end

  setup do
    @authors = { "ab" => [2, 2, 2], "c" => [1, 0, 3], "de" => [4], "f" => [] }.map do |name, counts|
      Author.create!(name: name).tap do |author|
        counts.each do |count|
          post = Post.create!(author_id: author.id, title: "A post", body: "A body")
          comments = Array.new(count) { Comment.create!(post_id: post.id, body: "A comment") }
          comments.each { |comment| 2.times { comment.replies.create!(post_id: 0, body: "A reply") } }
        end
      end
    end
  end

  connection = ActiveRecord::Base.lease_connection

  if connection.supports_window_functions? ||
    connection.supports_lateral_joins? && connection.supports_values_table?
    def test_a_limit_of_a_link_whose_scope_takes_the_owner
      assert_reads(:last_posts_with_owner_comments) { |author| comment_ids(author, :last_posts_with_owner) }
    end

    # A join has no owner to read the limit of.
    def test_a_limit_that_a_link_reads_off_the_owner
      assert_reads(:last_posts_by_owner_comments, eager_load: false) { |author| comment_ids(author, :last_posts_by_owner) }
      assert_reads(:last_posts_by_owner_first_comments, eager_load: false) do |author|
        comment_ids(author, :last_posts_by_owner).first(3)
      end
    end

    [:last_posts, :later_posts, :last_post, :second_last_post, :last_posts_with_owner].each do |link|
      define_method(:"test_a_limit_through_#{link}_picks_among_the_records_the_link_leads_to") do
        assert_reads(:"#{link}_first_comments") { |author| comment_ids(author, link).first(3) }
        assert_reads(:"#{link}_later_comments") { |author| comment_ids(author, link).drop(1) }
      end

      define_method(:"test_a_limit_further_out_than_#{link}_picks_among_the_records_the_link_leads_to") do
        assert_reads(:"#{link}_first_replies") do |author|
          Comment.where(parent_id: comment_ids(author, link)).ids.sort.first(3)
        end
      end
    end
  end

  private
    def comment_ids(author, link)
      Array(author.public_send(link)).flat_map { |post| post.comments.ids }.sort
    end

    def assert_reads(name, eager_load: true, &block)
      authors = Author.where(id: @authors).order(:id)
      expected = authors.map(&block)
      assert_predicate expected.flatten, :any?

      read = -> relation { relation.map { |author| author.public_send(name).map(&:id).sort } }
      assert_equal expected, read.(authors), "reader"

      connection = ActiveRecord::Base.lease_connection
      laterals = [connection.supports_lateral_joins?]
      laterals |= [false] if connection.supports_window_functions?
      laterals.each do |lateral|
        connection.stub(:supports_lateral_joins?, lateral) do
          assert_equal expected, read.(authors.preload(name)), "preload, lateral: #{lateral}"
          assert_equal expected, read.(authors.eager_load(name)), "eager_load, lateral: #{lateral}" if eager_load
        end
      end
    end
end

# A link of a chain can read its records through a source that picks them for
# each record in between, and the chain reaches no further than those.
class AssociationScopeLimitThroughLimitedSourceTest < ActiveRecord::TestCase
  class Comment < ActiveRecord::Base
    self.table_name = "comments"
    self.inheritance_column = nil

    belongs_to :post, class_name: "AssociationScopeLimitThroughLimitedSourceTest::Post"
    belongs_to :origin, polymorphic: true
    has_many :replies, class_name: "AssociationScopeLimitThroughLimitedSourceTest::Comment", foreign_key: :parent_id
  end

  class Post < ActiveRecord::Base
    self.table_name = "posts"
    self.inheritance_column = nil

    with_options class_name: "AssociationScopeLimitThroughLimitedSourceTest::Comment", limits_per_record: true do
      has_many :last_comments, -> { order(id: :desc).limit(2) }
      has_many :later_comments, -> { order(:id).offset(1) }
      has_one :last_comment, -> { order(id: :desc) }
      has_many :last_titled_comments, -> { joins(:post).where("posts.title": "A post").order(id: :desc).limit(2) }
    end
    has_many :last_comments_replies, through: :last_comments, source: :replies
  end

  class Author < ActiveRecord::Base
    self.table_name = "authors"

    has_many :posts, class_name: "AssociationScopeLimitThroughLimitedSourceTest::Post"

    [:last_comments, :later_comments, :last_comment, :last_titled_comments].each do |source|
      has_many source, through: :posts, source: source
      has_many :"#{source}_replies", through: source, source: :replies
      has_many :"#{source}_nested_replies", through: :"#{source}_replies", source: :replies
      has_many :"#{source}_first_replies", -> { order(:id).limit(3) }, through: source,
        source: :replies, limits_per_record: true
      has_many :"#{source}_origins", through: source, source: :origin,
        source_type: "AssociationScopeLimitThroughLimitedSourceTest::Post"
    end

    has_many :last_bodied_comments, -> { where(body: "A comment") }, through: :posts, source: :last_comments
    has_many :last_bodied_comments_replies, through: :last_bodied_comments, source: :replies
    has_many :replies_of_last_comments, through: :posts, source: :last_comments_replies
  end

  setup do
    @authors = { "a" => [3, 1, 4], "b" => [2, 0], "c" => [] }.map do |name, counts|
      Author.create!(name: name).tap do |author|
        counts.each do |count|
          post = author.posts.create!(title: "A post", body: "A body")
          count.times do |index|
            origin = Post.create!(title: "An origin", body: "A body")
            comment = Comment.create!(post_id: post.id, body: index == count - 1 ? "Another" : "A comment",
              origin_id: origin.id, origin_type: index == count - 1 && count > 1 ? "Other" : Post.name)
            2.times do
              reply = comment.replies.create!(post_id: post.id, body: "A reply")
              reply.update_columns(post_id: 0)
              reply.replies.create!(post_id: 0, body: "A nested reply")
            end
          end
        end
      end
    end
  end

  connection = ActiveRecord::Base.lease_connection

  if connection.supports_window_functions? ||
    connection.supports_lateral_joins? && connection.supports_values_table?
    [:last_comments, :later_comments, :last_comment, :last_titled_comments].each do |source|
      define_method(:"test_a_chain_through_#{source}_of_each_post_reads_the_records_they_lead_to") do
        assert_reads(:"#{source}_replies") { |author| reply_ids(comments(author, source)) }
        assert_reads(:"#{source}_nested_replies") { |author| reply_ids(reply_ids(comments(author, source))) }
      end

      define_method(:"test_a_limit_through_#{source}_of_each_post_picks_among_the_records_they_lead_to") do
        assert_reads(:"#{source}_first_replies") { |author| reply_ids(comments(author, source)).first(3) }
      end

      define_method(:"test_#{source}_of_each_post_are_picked_before_the_source_type_is_applied") do
        assert_reads(:"#{source}_origins") do |author|
          comments(author, source).select { |comment| comment.origin_type == Post.name }.map(&:origin_id).sort
        end
      end
    end

    def test_a_link_with_conditions_picks_among_the_records_that_meet_them
      assert_reads(:last_bodied_comments_replies) do |author|
        reply_ids(author.posts.flat_map { |post| Comment.where(post_id: post.id, body: "A comment").last(2) })
      end
    end

    def test_a_source_that_reads_through_a_limited_link
      assert_reads(:replies_of_last_comments) { |author| reply_ids(comments(author, :last_comments)) }
    end

    def test_eager_load_along_with_the_links_of_the_chain
      names = [:posts, :last_comments, :last_comments_replies, :last_comment_replies]
      expected = names.index_with { |name| @authors.map { |author| author.public_send(name).ids.sort } }

      each_join_strategy do |lateral|
        authors = Author.where(id: @authors).eager_load(*names).order(:id).to_a
        names.each do |name|
          assert_equal expected[name], authors.map { |author| author.public_send(name).map(&:id).sort },
            "#{name}, lateral: #{lateral}"
        end
      end
    end
  end

  private
    def comments(author, source)
      author.posts.flat_map { |post| Array(post.public_send(source)) }
    end

    def reply_ids(comments)
      Comment.where(parent_id: comments).ids.sort
    end

    def each_join_strategy
      connection = ActiveRecord::Base.lease_connection
      laterals = [connection.supports_lateral_joins?]
      laterals |= [false] if connection.supports_window_functions?
      laterals.each do |lateral|
        connection.stub(:supports_lateral_joins?, lateral) { yield lateral }
      end
    end

    def assert_reads(name, &block)
      authors = Author.where(id: @authors).order(:id)
      expected = authors.map(&block)
      assert_predicate expected.flatten, :any?
      table = Author.reflect_on_association(name).klass.arel_table

      read = -> relation { relation.map { |author| author.public_send(name).map(&:id).sort } }
      each_join_strategy do |lateral|
        assert_equal expected, read.(authors), "reader, lateral: #{lateral}"
        assert_equal expected, read.(authors.preload(name)), "preload, lateral: #{lateral}"
        assert_equal expected, read.(authors.eager_load(name)), "eager_load, lateral: #{lateral}"
        assert_equal expected, authors.map { |author| Author.joins(name).where(id: author.id).pluck(table[:id]).sort },
          "joins, lateral: #{lateral}"
      end
    end
end

# A `through` association is preloaded in a query for each step, where the one
# that loads the source is joined out to the owners for a limit on the chain.
class AssociationScopeLimitPreloadThroughTest < ActiveRecord::TestCase
  class Tag < ActiveRecord::Base
    self.table_name = "tags"
  end

  class Tagging < ActiveRecord::Base
    self.table_name = "taggings"

    belongs_to :tag, class_name: "AssociationScopeLimitPreloadThroughTest::Tag"
  end

  class Comment < ActiveRecord::Base
    self.table_name = "comments"
    self.inheritance_column = nil

    belongs_to :origin, polymorphic: true
    has_many :taggings, class_name: "AssociationScopeLimitPreloadThroughTest::Tagging", foreign_key: :taggable_id
    has_many :tags, through: :taggings, source: :tag
    has_many :last_taggings, -> { order(id: :desc).limit(1) }, limits_per_record: true,
      class_name: "AssociationScopeLimitPreloadThroughTest::Tagging", foreign_key: :taggable_id
    has_many :selected_taggings, -> { select(:id, :tag_id) },
      class_name: "AssociationScopeLimitPreloadThroughTest::Tagging", foreign_key: :taggable_id
    has_many :first_tags, -> { order("tags.id").limit(1) }, through: :taggings, source: :tag, limits_per_record: true
  end

  class Post < ActiveRecord::Base
    self.table_name = "posts"
    self.inheritance_column = nil

    with_options class_name: "AssociationScopeLimitPreloadThroughTest::Comment" do
      has_many :comments
      has_many :last_comments, -> { order(id: :desc).limit(2) }, limits_per_record: true
      has_one :last_comment, -> { order(id: :desc) }, limits_per_record: true
    end
    has_many :taggings, through: :comments, source: :taggings
    has_many :good_taggings, -> { where("comments.body": "Good") }, through: :comments, source: :taggings
    has_many :last_comments_taggings, through: :last_comments, source: :taggings
    has_many :last_comment_taggings, through: :last_comment, source: :taggings
    has_many :tags, through: :comments, source: :tags
    has_many :tags_through_taggings, through: :taggings, source: :tag

    [:last_comments, :last_comment].each do |link|
      has_many :"good_taggings_of_#{link}", -> { where("comments.body": "Good") }, through: link, source: :taggings
      has_many :"included_good_taggings_of_#{link}", -> { includes(:tag).where("comments.body": "Good") },
        through: link, source: :taggings
      has_many :"good_tags_of_#{link}", -> { where("comments.body": "Good") }, through: link, source: :tags
    end
    has_many :sorted_taggings_of_last_comments, -> { order("comments.id DESC", "taggings.id DESC") },
      through: :last_comments, source: :taggings
    has_many :good_origins_of_last_comments, -> { where("comments.body": "Good") }, through: :last_comments,
      source: :origin, source_type: "AssociationScopeLimitPreloadThroughTest::Tag"
    has_many :good_last_taggings, -> { where("comments.body": "Good") }, through: :comments, source: :last_taggings
    has_many :good_selected_taggings_of_last_comments, -> { where("comments.body": "Good") },
      through: :last_comments, source: :selected_taggings
  end

  class Author < ActiveRecord::Base
    self.table_name = "authors"

    with_options class_name: "AssociationScopeLimitPreloadThroughTest::Post" do
      has_many :posts
      has_many :last_posts, -> { order(id: :desc).limit(1) }, limits_per_record: true
      has_one :last_post, -> { order(id: :desc) }, limits_per_record: true
    end

    [:posts, :last_posts, :last_post].each do |link|
      [:taggings, :good_taggings, :last_comments_taggings, :last_comment_taggings].each do |source|
        has_many :"#{source}_of_#{link}", -> { order("taggings.id").limit(2) },
          through: link, source: source, limits_per_record: true
      end

      [:tags, :tags_through_taggings].each do |source|
        has_many :"#{source}_of_#{link}", -> { order("tags.id").limit(3) },
          through: link, source: source, limits_per_record: true
      end
    end

    has_many :comments, through: :posts, source: :comments
    has_many :tags_of_comments, -> { order("tags.id").limit(3) },
      through: :comments, source: :tags, limits_per_record: true

    [:last_comments, :last_comment].each do |link|
      has_many link, through: :posts, source: link
      has_many :"good_taggings_of_#{link}", -> { where("comments.body": "Good") }, through: link, source: :taggings
      has_many :"good_tags_of_#{link}", -> { where("comments.body": "Good") }, through: link, source: :tags
      has_many :"popular_taggings_of_#{link}", -> { where("posts.title": "Popular") }, through: link, source: :taggings
    end
    has_many :popular_last_taggings, -> { where("posts.title": "Popular") }, through: :comments, source: :last_taggings
    has_many :good_taggings_of_last_posts_comments, through: :last_posts, source: :good_taggings
    has_many :popular_taggings_of_last_posts, -> { where("posts.title": "Popular") }, through: :last_posts, source: :taggings
    has_many :popular_taggings_of_last_post, -> { where("posts.title": "Popular") }, through: :last_post, source: :taggings
  end

  setup do
    tags = Array.new(3) { |index| Tag.create!(name: "Tag #{index}") }

    @authors = { "a" => [[2, 1, 2], [1, 3, 0]], "b" => [[0, 2], [2, 2, 1]], "c" => [[], [0]], "d" => [] }.map do |name, posts|
      Author.create!(name: name).tap do |author|
        posts.each_with_index do |comments, index|
          title = name == "b" && index == 1 ? "Plain" : "Popular"
          post = Post.create!(author_id: author.id, title: title, body: "A body")
          comments.each_with_index do |count, index|
            comment = Comment.create!(post_id: post.id, body: index.odd? ? "Good" : "Bad",
              origin_id: tags[index].id, origin_type: index == 1 && count > 2 ? "Other" : Tag.name)
            count.times { |i| comment.taggings.create!(tag_id: tags[(index + i) % 3].id) }
          end
        end
      end
    end
  end

  connection = ActiveRecord::Base.lease_connection

  if connection.supports_window_functions? ||
    connection.supports_lateral_joins? && connection.supports_values_table?
    { posts: :to_a, last_posts: ->(posts) { posts.last(1) }, last_post: ->(posts) { posts.last(1) } }.each do |link, pick|
      define_method(:"test_a_limit_through_#{link}_picks_among_the_records_of_a_nested_source") do
        assert_reads(:"taggings_of_#{link}") { |author| taggings(comments(author, &pick)).first(2) }
        assert_reads(:"good_taggings_of_#{link}") do |author|
          taggings(comments(author, &pick).select { |comment| comment.body == "Good" }).first(2)
        end
      end

      define_method(:"test_a_limit_through_#{link}_picks_among_the_records_of_a_nested_source_with_a_limited_link") do
        assert_reads(:"last_comments_taggings_of_#{link}") do |author|
          taggings(comments(author, last: 2, &pick)).first(2)
        end
        assert_reads(:"last_comment_taggings_of_#{link}") do |author|
          taggings(comments(author, last: 1, &pick)).first(2)
        end
      end

      define_method(:"test_a_limit_through_#{link}_picks_among_the_records_of_a_nested_belongs_to_source") do
        [:tags, :tags_through_taggings].each do |source|
          assert_reads(:"#{source}_of_#{link}") do |author|
            tags(comments(author, &pick)).first(3)
          end
        end
      end
    end

    def test_a_limit_through_a_nested_link_picks_among_the_records_of_a_nested_source
      assert_reads(:tags_of_comments) do |author|
        tags(comments(author, &:to_a)).first(3)
      end
    end

    { last_comments: 2, last_comment: 1 }.each do |link, last|
      define_method(:"test_conditions_on_#{link}_of_a_post_apply_to_the_records_it_picks") do
        posts = Post.where(author_id: @authors).order(:id)
        good = -> post { good_comments(Comment.where(post_id: post.id).order(:id).last(last)) }

        assert_reads(:"good_taggings_of_#{link}", posts) { |post| taggings(good.(post)) }
        assert_reads(:"included_good_taggings_of_#{link}", posts) { |post| taggings(good.(post)) }
        assert_reads(:"good_tags_of_#{link}", posts) { |post| tags(good.(post)) }
      end

      define_method(:"test_conditions_on_#{link}_of_each_post_apply_to_the_records_it_picks") do
        assert_reads(:"good_taggings_of_#{link}") { |author| taggings(good_comments(comments(author, last: last, &:to_a))) }
        assert_reads(:"good_tags_of_#{link}") { |author| tags(good_comments(comments(author, last: last, &:to_a))) }
        assert_reads(:"popular_taggings_of_#{link}") do |author|
          taggings(comments(author, last: last) { |posts| posts.select { |post| post.title == "Popular" } })
        end
      end
    end

    def test_conditions_of_a_nested_source_apply_to_the_records_of_a_limited_link
      assert_reads(:good_taggings_of_last_posts_comments) do |author|
        taggings(good_comments(comments(author) { |posts| posts.last(1) }))
      end
    end

    def test_conditions_on_a_limited_link_of_a_nested_source_apply_to_the_records_it_picks
      [:popular_taggings_of_last_posts, :popular_taggings_of_last_post].each do |name|
        assert_reads(name) do |author|
          taggings(comments(author) { |posts| posts.last(1).select { |post| post.title == "Popular" } })
        end
      end
    end

    def test_conditions_on_a_limited_link_apply_along_with_a_source_type
      assert_reads(:good_origins_of_last_comments, Post.where(author_id: @authors).order(:id)) do |post|
        good_comments(Comment.where(post_id: post.id).order(:id).last(2))
          .select { |comment| comment.origin_type == Tag.name }.map(&:origin_id)
      end
    end

    def test_conditions_on_a_link_apply_along_with_a_limit_on_the_source
      assert_reads(:good_last_taggings, Post.where(author_id: @authors).order(:id)) do |post|
        good_comments(Comment.where(post_id: post.id)).filter_map { |comment| taggings(comment).last }.sort
      end
      assert_reads(:popular_last_taggings) do |author|
        comments(author) { |posts| posts.select { |post| post.title == "Popular" } }
          .filter_map { |comment| taggings(comment).last }.sort
      end
    end

    def test_conditions_on_a_limited_link_apply_along_with_a_select_on_the_source
      assert_reads(:good_selected_taggings_of_last_comments, Post.where(author_id: @authors).order(:id)) do |post|
        taggings(good_comments(Comment.where(post_id: post.id).order(:id).last(2)))
      end
    end

    def test_preload_conditions_on_a_link_reads_nothing_where_no_record_matches
      Tagging.delete_all
      posts = Post.where(author_id: @authors)

      assert_preloads_nothing(:good_taggings_of_last_comments, posts)
      assert_preloads_nothing(:good_selected_taggings_of_last_comments, posts)
      assert_preloads_nothing(:good_last_taggings, posts)
    end

    def test_preload_a_limit_through_a_belongs_to_source_reads_nothing_where_no_record_matches
      Tag.delete_all
      assert_preloads_nothing(:first_tags, Comment.where(post_id: Post.where(author_id: @authors)))
    end

    def test_preload_orders_by_a_limited_link
      posts = Post.where(author_id: @authors).order(:id)
      expected = posts.map do |post|
        Comment.where(post_id: post.id).order(:id).last(2).flat_map { |comment| taggings(comment) }.reverse
      end

      assert_equal expected, posts.map { |post| post.sorted_taggings_of_last_comments.map(&:id) }
      assert_equal expected, posts.preload(:sorted_taggings_of_last_comments).map { |post| post.sorted_taggings_of_last_comments.map(&:id) }
    end

    def test_preload_conditions_on_a_limited_link_loads_what_the_scope_includes
      posts = Post.where(author_id: @authors).preload(:included_good_taggings_of_last_comments)
      taggings = posts.flat_map { |post| post.included_good_taggings_of_last_comments.to_a }

      assert_predicate taggings, :any?
      assert taggings.all? { |tagging| tagging.association(:tag).loaded? }
    end

    def test_preload_a_limit_leaves_the_records_of_a_nested_source_alone
      authors = Author.where(id: @authors).preload(:taggings_of_posts).to_a
      posts = authors.flat_map { |author| author.posts.to_a }
      assert_predicate posts, :any?
      assert_predicate posts.select { |post| post.association(:taggings).loaded? }, :empty?
    end

    def test_preload_a_limit_reads_all_the_records_of_a_loaded_nested_source
      expected = Author.where(id: @authors).order(:id).map { |author| author.taggings_of_posts.map(&:id) }
      authors = Author.where(id: @authors).order(:id).preload(posts: :taggings).to_a
      ActiveRecord::Associations::Preloader.new(records: authors, associations: :taggings_of_posts).call

      assert_equal expected, authors.map { |author| author.taggings_of_posts.map(&:id) }
    end
  end

  private
    def comments(author, last: nil, &pick)
      pick.(Post.where(author_id: author.id).order(:id).to_a).flat_map do |post|
        comments = Comment.where(post_id: post.id).order(:id).to_a
        last ? comments.last(last) : comments
      end
    end

    def good_comments(comments)
      comments.select { |comment| comment.body == "Good" }
    end

    def taggings(comments)
      Tagging.where(taggable_id: comments).order(:id).ids
    end

    def tags(comments)
      Tagging.where(taggable_id: comments).pluck(:tag_id).sort
    end

    def assert_preloads_nothing(name, owners)
      assert_predicate owners, :any?

      with_and_without_lateral do |lateral|
        owners.preload(name).each do |owner|
          assert_predicate owner.association(name), :loaded?
          assert_empty owner.public_send(name), "#{name} preload, lateral: #{lateral}"
        end
      end
    end

    def assert_reads(name, owners = Author.where(id: @authors).order(:id), &block)
      expected = owners.map(&block)
      assert_predicate expected.flatten, :any?

      read = -> relation { relation.map { |owner| owner.public_send(name).map(&:id).sort } }
      with_and_without_lateral do |lateral|
        assert_equal expected, read.(owners), "#{name} reader, lateral: #{lateral}"
        assert_equal expected, read.(owners.preload(name)), "#{name} preload, lateral: #{lateral}"
      end
    end

    def with_and_without_lateral
      connection = ActiveRecord::Base.lease_connection
      laterals = [connection.supports_lateral_joins?]
      laterals |= [false] if connection.supports_window_functions?
      laterals.each do |lateral|
        connection.stub(:supports_lateral_joins?, lateral) { yield lateral }
      end
    end
end

# A subquery stands in for the table it picks the records of, under an alias
# that carries no schema of its own, so a qualified name loses it there.
class AssociationScopeLimitQualifiedNameTest < ActiveRecord::TestCase
  fixtures :authors, :author_addresses, :posts, :comments

  # SQLite reads no table of a schema's of its own.
  if current_adapter?(:PostgreSQLAdapter, :Mysql2Adapter, :TrilogyAdapter)
    SCHEMA = if current_adapter?(:PostgreSQLAdapter)
      "public"
    else
      ActiveRecord::Base.connection_db_config.database
    end

    class QualifiedComment < ActiveRecord::Base
      self.table_name = "#{SCHEMA}.comments"
      self.inheritance_column = nil
    end

    class QualifiedPost < ActiveRecord::Base
      self.table_name = "#{SCHEMA}.posts"
      self.inheritance_column = nil

      has_many :comments, class_name: "AssociationScopeLimitQualifiedNameTest::QualifiedComment",
        foreign_key: :post_id
    end

    class QualifiedAuthor < ActiveRecord::Base
      self.table_name = "#{SCHEMA}.authors"

      has_many :first_posts, -> { order(:id).limit(1) },
        class_name: "AssociationScopeLimitQualifiedNameTest::QualifiedPost",
        foreign_key: :author_id, limits_per_record: true
      has_many :first_comments, through: :first_posts, source: :comments
    end

    setup do
      @expected = QualifiedAuthor.order(:id).to_a.map do |author|
        post = QualifiedPost.where(author_id: author.id).order(:id).first
        post ? post.comments.ids.sort : []
      end
      assert_predicate @expected.flatten, :any?
    end

    connection = ActiveRecord::Base.lease_connection

    # Naming the subquery after the table is what a `LATERAL` subquery and a
    # window function do: without either, no subquery stands in for one.
    if connection.supports_lateral_joins? || connection.supports_window_functions?
      def test_a_qualified_name_is_left_out_of_the_name_a_subquery_goes_by
        assert_equal @expected, read(:first_comments)
        assert_equal @expected, read(:first_comments, :eager_load)
      end
    end

    if connection.supports_window_functions? ||
      connection.supports_lateral_joins? && connection.supports_values_table?
      def test_a_preload_leaves_a_qualified_name_out_of_the_name_as_well
        assert_equal @expected, read(:first_comments, :preload)
      end
    end

    if connection.supports_window_functions?
      def test_a_qualified_name_is_left_out_where_the_rows_are_numbered
        without_lateral_joins do
          [:preload, :eager_load].each do |strategy|
            assert_equal @expected, read(:first_comments, strategy), strategy.inspect
          end
        end
      end
    end

    private
      def read(name, strategy = nil)
        scope = strategy ? QualifiedAuthor.public_send(strategy, name) : QualifiedAuthor.all
        scope.order(:id).to_a.map { |author| author.public_send(name).map(&:id).sort }
      end

      def without_lateral_joins(&block)
        ActiveRecord::Base.lease_connection.stub(:supports_lateral_joins?, false, &block)
      end
  end
end

class AssociationScopeLimitJoinsTest < ActiveRecord::TestCase
  fixtures :authors, :author_addresses, :posts, :comments, :categories, :categorizations

  class JoinsPost < ActiveRecord::Base
    self.table_name = "posts"
    self.inheritance_column = nil

    has_many :comments, foreign_key: :post_id
    has_many :last_comments, -> { joins(:post).where("posts.id > 0").order(id: :desc).limit(1) },
      foreign_key: :post_id, class_name: "Comment", limits_per_record: true
    has_many :last_positive_comments, -> { where("comments.id > 0").order(id: :desc).limit(1) },
      foreign_key: :post_id, class_name: "Comment", limits_per_record: true
    has_many :positive_comments, -> { where("comments.id > 0") }, foreign_key: :post_id, class_name: "Comment"
    has_many :categorizations, foreign_key: :post_id
    has_many :named_categorizations, -> { joins(:category).where("categories.name": ["General", "Technology"]) },
      foreign_key: :post_id, class_name: "Categorization"
    has_many :included_categorizations, -> { includes(:category).where("categories.name": "General") },
      foreign_key: :post_id, class_name: "Categorization"
  end

  class JoinsAuthor < ActiveRecord::Base
    self.table_name = "authors"

    has_many :posts, class_name: "AssociationScopeLimitJoinsTest::JoinsPost", foreign_key: :author_id
    has_many :post_last_comments, through: :posts, source: :last_comments
    has_many :post_last_positive_comments, through: :posts, source: :last_positive_comments
    has_many :post_last_early_comments, -> { where(id: ..8).order(:id) },
      through: :posts, source: :last_positive_comments
    has_many :post_last_comments_by_post, -> { order("posts.id") },
      through: :posts, source: :last_positive_comments
    has_many :last_positive_comment, -> { order(id: :desc).limit(1) },
      through: :posts, source: :positive_comments, limits_per_record: true
    has_many :last_comment_on_other_posts, -> { where.not("posts.id": 5).order(id: :desc).limit(1) },
      through: :posts, source: :comments, limits_per_record: true
    has_many :last_named_categorization, -> { order(id: :desc).limit(1) },
      through: :posts, source: :named_categorizations, limits_per_record: true
    has_many :last_included_categorization, -> { order(id: :desc).limit(1) },
      through: :posts, source: :included_categorizations, limits_per_record: true

    has_many :later_posts, ->(author) { where("posts.id > ?", author.id) },
      class_name: "AssociationScopeLimitJoinsTest::JoinsPost", foreign_key: :author_id
    has_many :last_positive_comment_on_later_posts, -> { order(id: :desc).limit(1) },
      through: :later_posts, source: :positive_comments, limits_per_record: true

    has_one :last_commented_post, -> { joins(comments: :post).order(id: :desc) },
      class_name: "AssociationScopeLimitJoinsTest::JoinsPost", foreign_key: :author_id, limits_per_record: true
    has_many :last_commented_post_comments, through: :last_commented_post, source: :comments
  end

  class LinkJoinsAuthor < Author
    has_many :first_general_posts, -> { order(:id).limit(1) },
      through: :general_categorizations, source: :post, limits_per_record: true
    has_many :first_general_categories, -> { order(:id).limit(1) },
      through: :general_categorizations, source: :category, limits_per_record: true
    has_many :last_general_post_comments, -> { order(id: :desc).limit(1) },
      through: :general_posts, source: :comments, limits_per_record: true
    has_many :first_written_join_posts, -> { joins("INNER JOIN categories ON categories.id = 1").order(:id).limit(1) },
      through: :general_categorizations, source: :post, limits_per_record: true

    has_many :included_categorizations, -> { includes(:category).where("categories.name": "General") },
      class_name: "Categorization", foreign_key: :author_id
    has_many :first_included_posts, -> { order(:id).limit(1) },
      through: :included_categorizations, source: :post, limits_per_record: true

    has_many :uncategorized_posts, -> { left_joins(:categorizations).where("categorizations.id": nil) },
      class_name: "Post", foreign_key: :author_id
    has_many :first_uncategorized_post_comments, -> { order(:id).limit(1) },
      through: :uncategorized_posts, source: :comments, limits_per_record: true

    has_many :later_posts, -> { where("posts.id > 1") }, class_name: "Post", foreign_key: :author_id
    has_many :first_later_post_comments, -> { order(:id).limit(1) },
      through: :later_posts, source: :comments, limits_per_record: true

    def self.name
      "LinkJoinsAuthor"
    end
  end

  if ActiveRecord::Base.lease_connection.supports_window_functions?
    def test_a_scope_joining_the_table_of_its_owner
      expected = JoinsPost.order(:id).map { |post| Comment.where(post_id: post.id).order(id: :desc).limit(1).ids }

      assert_reads expected, JoinsPost, :last_comments
    end

    def test_a_source_scope_joining_the_table_in_between
      assert_reads last_comment_ids, JoinsAuthor, :post_last_comments
    end

    def test_a_source_scope_with_conditions
      assert_reads last_comment_ids, JoinsAuthor, :post_last_positive_comments
      assert_reads last_comment_ids(Comment.where(id: ..8)), JoinsAuthor, :post_last_early_comments
    end

    def test_a_limit_on_a_through_association_whose_source_scope_has_conditions
      assert_reads last_id_per_author(Comment.all), JoinsAuthor, :last_positive_comment
    end

    def test_a_limit_on_a_through_association_whose_source_scope_joins_a_table_with_conditions
      categories = Category.where(name: ["General", "Technology"])

      assert_reads last_id_per_author(Categorization.where(category_id: categories.ids)), JoinsAuthor, :last_named_categorization
    end

    def test_a_limit_on_a_through_association_with_conditions_on_the_table_in_between
      assert_reads last_id_per_author(Comment.where.not(post_id: 5)), JoinsAuthor, :last_comment_on_other_posts
    end

    def test_a_link_scope_joining_its_own_table
      expected = JoinsAuthor.order(:id).map do |author|
        post_ids = JoinsPost.where(author_id: author.id).ids
        Comment.where(post_id: Comment.where(post_id: post_ids).maximum(:post_id)).ids.sort
      end

      assert_reads expected, JoinsAuthor, :last_commented_post_comments
    end

    def test_preload_through_a_link_scope_with_a_condition_on_a_table_it_joins
      assert_preloads [[1], [2], []], :first_general_posts
      assert_preloads [[1], [2], []], :first_included_posts
      assert_preloads [[5], [11], []], :first_uncategorized_post_comments
    end

    def test_preload_through_a_link_scope_joining_the_table_of_the_source
      assert_preloads [[1], [1], []], :first_general_categories
    end

    def test_preload_through_a_link_scope_with_a_condition_on_a_table_it_joins_further_in
      assert_preloads [[2], [3], []], :last_general_post_comments
    end

    def test_preload_a_scope_that_writes_a_join_of_a_table_a_link_scope_joins
      assert_preloads [[1], [2], [8]], :first_written_join_posts
    end

    def test_preload_through_a_link_scope_with_a_condition_on_its_own_table
      assert_preloads [[3], [11], []], :first_later_post_comments
    end
  end

  # The query that loads the source can't read the table that orders it here.
  def test_preload_a_source_scope_with_conditions_ordered_by_the_table_in_between
    assert_nothing_raised { JoinsAuthor.preload(:post_last_comments_by_post).to_a }
  end

  # The query that loads the source can't eager load the table of the conditions.
  def test_preload_a_limit_on_a_through_association_whose_source_scope_includes_a_table_with_conditions
    assert_nothing_raised { JoinsAuthor.preload(:last_included_categorization).to_a }
  end

  # The query that loads the source reads the links for all of the owners.
  def test_preload_a_limit_on_a_through_association_whose_link_scope_takes_the_owner
    assert_nothing_raised { JoinsAuthor.preload(:last_positive_comment_on_later_posts).to_a }
  end

  private
    def last_id_per_author(records)
      JoinsAuthor.order(:id).map { |author| [records.where(post_id: JoinsPost.where(author_id: author.id).ids).maximum(:id)].compact }
    end

    def last_comment_ids(comments = Comment.all)
      JoinsAuthor.order(:id).map do |author|
        JoinsPost.where(author_id: author.id).filter_map { |post| comments.where(post_id: post.id).maximum(:id) }.sort
      end
    end

    def assert_preloads(expected, name)
      read = -> relation { relation.order(:id).map { |author| author.public_send(name).map(&:id) } }

      assert_equal expected, read.(LinkJoinsAuthor.all), "reader"

      connection = ActiveRecord::Base.lease_connection
      [true, false].each do |lateral|
        connection.stub(:supports_lateral_joins?, lateral && connection.supports_lateral_joins?) do
          assert_equal expected, read.(LinkJoinsAuthor.preload(name)), "preload, lateral: #{lateral}"
        end
      end
    end

    def assert_reads(expected, model, name)
      assert_predicate expected.flatten, :many?

      read = -> relation { relation.order(:id).map { |record| record.public_send(name).map(&:id).sort } }

      [true, false].each do |lateral|
        connection = ActiveRecord::Base.lease_connection
        connection.stub(:supports_lateral_joins?, lateral && connection.supports_lateral_joins?) do
          assert_equal expected, read.(model.all), "reader, lateral: #{lateral}"
          assert_equal expected, read.(model.preload(name)), "preload, lateral: #{lateral}"
          assert_equal expected, read.(model.eager_load(name)), "eager_load, lateral: #{lateral}"
        end
      end
    end
end

# A limited `:through` association loaded beside its link keeps its `limit` for
# the owner rather than for each record in between.
class AssociationScopeLimitBesideLinkTest < ActiveRecord::TestCase
  fixtures :authors, :posts, :comments

  class BesideLinkAuthor < ActiveRecord::Base
    self.table_name = "authors"

    has_many :posts, class_name: "AssociationScopeLimitBesideLinkTest::BesideLinkPost", foreign_key: :author_id
    has_many :top_comments, -> { order(id: :desc).limit(2) }, through: :posts, source: :comments,
      limits_per_record: true

    def self.name
      "BesideLinkAuthor"
    end
  end

  class BesideLinkPost < ActiveRecord::Base
    self.table_name = "posts"
    self.inheritance_column = nil

    has_many :comments, class_name: "AssociationScopeLimitBesideLinkTest::BesideLinkComment", foreign_key: :post_id

    def self.name
      "BesideLinkPost"
    end
  end

  class BesideLinkComment < ActiveRecord::Base
    self.table_name = "comments"
    self.inheritance_column = nil

    def self.name
      "BesideLinkComment"
    end
  end

  connection = ActiveRecord::Base.lease_connection
  if connection.supports_lateral_joins? || connection.supports_window_functions?
    def test_eager_load_a_limited_through_association_beside_its_link
      author = BesideLinkAuthor.create!(name: "a")
      2.times do
        post = BesideLinkPost.create!(author_id: author.id, title: "A post", body: "A body")
        3.times { BesideLinkComment.create!(post_id: post.id, body: "A comment") }
      end
      expected = author.top_comments.ids.sort

      [["posts", "top_comments"], ["top_comments", "posts"]].each do |names|
        loaded = BesideLinkAuthor.where(id: author.id).eager_load(*names).sole
        assert_equal expected, loaded.top_comments.ids.sort, names.inspect
      end
    end
  end
end
