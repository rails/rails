# frozen_string_literal: true

require "cases/helper"
require "models/author"
require "models/comment"
require "models/post"

# As long as a query doesn't refer to a joined table, `eager_load` must not change its
# answer. The first half of this file runs operations on many shapes of a relation, with
# and without `eager_load`, and compares the answers and the number of queries.
#
# EXTRA_QUERIES lists where a `has_many` takes one query more. If one is saved, remove it.
#
# The second half has written-out answers, for where they differ on purpose, for queries
# that do refer to a joined table, and for known bugs.
class EagerLoadEquivalenceTest < ActiveRecord::TestCase
  fixtures :author_addresses, :authors

  # Rows that tie have no order, so with a limit there is always an order without ties.
  RECORDS = {
    "all"                 => -> posts { posts },
    "where"               => -> posts { posts.where(tags_count: 10..20) },
    "where in SQL"        => -> posts { posts.where("posts.tags_count < 30") },
    "order"               => -> posts { posts.order(:title, :id) },
    "order in SQL"        => -> posts { posts.order(Arel.sql("posts.tags_count + 1 DESC"), :id) },
    "joins"               => -> posts { posts.joins(:author) },
  }.freeze

  LIMITED_RECORDS = {
    "limit"               => -> posts { posts.order(:tags_count, :id).limit(3) },
    "offset"              => -> posts { posts.order(:tags_count, :id).offset(1).limit(3) },
    "limit(0)"            => -> posts { posts.order(:id).limit(0) },
    "order in SQL, limit" => -> posts { posts.order(Arel.sql("posts.tags_count + 1 DESC"), :id).limit(3) },
    "joins, limit"        => -> posts { posts.joins(:author).order(:id).offset(1).limit(2) },
  }.freeze

  READ_ONLY_RECORDS = {
    "from"                => -> posts { posts.from(Post.where("id > 1"), :posts) },
    "from, limit"         => -> posts { posts.from(Post.where("id > 1"), :posts).order(:id).limit(2) },
    "select"              => -> posts { posts.select(:id, :author_id) },
    "distinct"            => -> posts { posts.distinct },
    "distinct, limit"     => -> posts { posts.distinct.order(:id).limit(3) },
    "distinct select"     => -> posts { posts.select(:id, :author_id).distinct },
  }.freeze

  READS = {
    "to_a"                => -> posts { posts.map(&:id) },
    "first"               => -> posts { posts.first&.id },
    "last"                => -> posts { posts.last&.id },
    "find_by"             => -> posts { posts.find_by(title: "b")&.id },
    "ids"                 => -> posts { posts.ids },
    "pick"                => -> posts { posts.order(:id).pick(:id, :title) },
    "count(:all)"         => -> posts { posts.count(:all) },
    "count(:id)"          => -> posts { posts.count(:id) },
    "size"                => -> posts { posts.size },
    "exists?"             => -> posts { posts.exists? },
    "exists?(title: 'c')" => -> posts { posts.exists?(title: "c") },
    "one?"                => -> posts { posts.one? },
    "many?"               => -> posts { posts.many? },
    "cache_version"       => -> posts { posts.cache_version(:deleted_at) },
    "where(id: posts)"    => -> posts { Post.where(id: posts.reselect(:id)).order(:id).ids },
  }.freeze

  BATCHES = {
    "find_each"           => -> posts { posts.find_each(batch_size: 2).map(&:id) },
    "in_batches"          => -> posts { posts.in_batches(of: 2).flat_map(&:ids) },
  }.freeze

  WRITES = {
    "update_all"          => -> posts { [posts.update_all(body: "new"), Post.where(body: "new").order(:id).ids] },
    "delete_all"          => -> posts { [posts.delete_all, Post.order(:id).ids] },
  }.freeze

  # With a `has_many`, these use a value for each joined row.
  VALUES = {
    "pluck"               => -> posts { posts.pluck(:id, :title) },
    "sum"                 => -> posts { posts.sum(:tags_count) },
    "average"             => -> posts { posts.average(:tags_count) },
  }.freeze

  GROUPS = {
    "group"               => -> posts { posts.group(:author_id) },
    "group in SQL"        => -> posts { posts.group("posts.title") },
    "group, where"        => -> posts { posts.where(tags_count: 10..20).group(:author_id, :title) },
    "group, joins"        => -> posts { posts.joins(:author).group(:title) },
    "group, having"       => -> posts { posts.group(:title).having("MAX(posts.tags_count) > 10") },
    "group, limit"        => -> posts { posts.group(:title).order(:title).offset(1).limit(1) },
  }.freeze

  AGGREGATES = {
    "count"                      => -> posts { posts.count },
    "minimum"                    => -> posts { posts.minimum(:tags_count) },
    "maximum"                    => -> posts { posts.maximum(:tags_count) },
    "distinct.sum"               => -> posts { posts.distinct.sum(:tags_count) },
    "distinct.average"           => -> posts { posts.distinct.average(:tags_count) },
    "distinct.count(:author_id)" => -> posts { posts.distinct.count(:author_id) },
  }.freeze

  TITLES = {
    "all"                 => -> posts { posts },
    "where"               => -> posts { posts.where(tags_count: 10..20) },
    "order"               => -> posts { posts.order(:title) },
    "joins"               => -> posts { posts.joins(:author) },
    "from"                => -> posts { posts.from(Post.where("id > 1"), :posts) },
  }.freeze

  LIMITED_TITLES = {
    "limit"               => -> posts { posts.order(:title).limit(2) },
    "offset"              => -> posts { posts.order(:title).offset(1).limit(2) },
    "limit(0)"            => -> posts { posts.order(:title).limit(0) },
    "joins, limit"        => -> posts { posts.joins(:author).order(:title).limit(2) },
  }.freeze

  # Posts share titles, so the answer changes if DISTINCT is lost.
  DISTINCT_TITLES = {
    "distinct.pluck(:title)"        => -> posts { posts.distinct.pluck(:title) },
    "distinct.pluck in SQL"         => -> posts { posts.distinct.pluck("posts.title") },
    "distinct.pick(:title)"         => -> posts { posts.distinct.order(:title).pick(:title) },
    "distinct.count(:title)"        => -> posts { posts.distinct.count(:title) },
    "select(:title).distinct.count" => -> posts { posts.select(:title).distinct.count },
    "where(title: distinct)"        => -> posts { Post.where(title: posts.select(:title).distinct).order(:id).ids },
    "where(title: distinct in SQL)" => -> posts { Post.where(title: posts.select("posts.title").distinct).order(:id).ids },
  }.freeze

  # The count leaves out a NULL in the last column.
  DISTINCT_COLUMNS = {
    "select of columns, distinct.count" => -> posts { posts.select(:id, :title, :author_id).distinct.count },
  }.freeze

  ALL_RECORDS = { **RECORDS, **LIMITED_RECORDS, **READ_ONLY_RECORDS }.freeze

  COMPARED = [
    [READS,            ALL_RECORDS,                      [:author, :comments]],
    [BATCHES,          ALL_RECORDS,                      [:author, :comments]],
    [WRITES,           { **RECORDS, **LIMITED_RECORDS }, [:author, :comments]],
    [VALUES,           { **RECORDS, **LIMITED_RECORDS }, [:author]],
    [AGGREGATES,       { **RECORDS, **GROUPS },          [:author, :comments]],
    [DISTINCT_COLUMNS, TITLES,                           [:author, :comments]],
    [DISTINCT_TITLES,  TITLES,                           [:author, :comments]],
    # See test_limit_with_a_has_many_counts_records for the other association.
    [DISTINCT_TITLES,  LIMITED_TITLES,                   [:author]],
  ].freeze

  EXTRA_QUERIES = {
    "to_a"                  => ["limit", "offset", "order in SQL, limit", "joins, limit", "from, limit", "distinct, limit"],
    "first"                 => ALL_RECORDS.keys - ["limit(0)"],
    "last"                  => ALL_RECORDS.keys - ["limit(0)"],
    "find_by"               => ALL_RECORDS.keys - ["offset", "joins, limit"],
    "pick"                  => ["joins, limit"],
    "ids"                   => ["order in SQL, limit", "from, limit"],
    "count(:all)"           => ["joins, limit", "from, limit"],
    "count(:id)"            => ["joins, limit", "from, limit"],
    "size"                  => ["joins, limit", "from, limit"],
    "one?"                  => ["where in SQL", "joins", "joins, limit", "from", "from, limit", "distinct select"],
    "many?"                 => ["where in SQL", "joins", "joins, limit", "from", "from, limit", "distinct select"],
    "cache_version"         => ["order in SQL, limit", "joins, limit", "from, limit"],
    "where(id: posts)"      => ["order in SQL, limit", "joins, limit", "from, limit"],
    "update_all"            => ["order in SQL, limit", "joins, limit"],
    "delete_all"            => ["order in SQL, limit", "joins, limit"],
    "distinct.pick(:title)" => ["joins", "from"],
  }.freeze

  # SQLite and MariaDB pick a value where a query leaves it open. The others reject it.
  REJECTS_AMBIGUOUS_QUERIES = current_adapter?(:PostgreSQLAdapter) ||
    (current_adapter?(:Mysql2Adapter, :TrilogyAdapter) && !ActiveRecord::Base.lease_connection.mariadb?)

  setup do
    Comment.delete_all
    Post.delete_all

    day = Time.utc(2026, 1, 1)
    Post.insert_all!([
      { id: 1, author_id: 1,   title: "a", tags_count: 10, deleted_at: day, body: "old" },
      { id: 2, author_id: 1,   title: "a", tags_count: 10, deleted_at: day, body: "old" },
      { id: 3, author_id: 2,   title: "b", tags_count: 20, deleted_at: day + 1.day, body: "old" },
      { id: 4, author_id: 2,   title: "c", tags_count: 20, deleted_at: nil, body: "old" },
      { id: 5, author_id: nil, title: "c", tags_count: 30, deleted_at: day, body: "old" },
    ])
    # The fourth post has no comments.
    Comment.insert_all!([3, 1, 2, 1, 3, 3, 5].map.with_index(1) { |post_id, id| { id: id, post_id: post_id, body: "" } })
  end

  COMPARED.each do |operations, shapes, associations|
    associations.product(operations.to_a) do |association, (name, operation)|
      limited = " with a limit" if shapes == LIMITED_TITLES

      test "#{name}#{limited} is the same with eager_load of #{association}" do
        problems = shapes.filter_map do |shape, build|
          compare(association, name, operation, shape, build)
        end

        problems.empty? ? pass : flunk(problems.join("\n"))
      end
    end
  end

  def test_queries_of_batches
    # With a has_many, each batch of records reads its ids first.
    { Post.all => [3, 7], Post.eager_load(:author) => [3, 6], Post.eager_load(:comments) => [6, 6] }.each do |posts, counts|
      assert_equal counts, BATCHES.values.map { |operation| run_operation(posts, operation).last.size }
    end
  end

  # Different on purpose

  def test_pluck_sum_and_average_with_a_has_many_use_every_joined_row
    posts = Post.eager_load(:comments)

    assert_equal [1, 1, 2, 3, 3, 3, 4, 5], posts.pluck(:id).sort
    assert_equal [90, 140], [Post.sum(:tags_count), posts.sum(:tags_count)]
    assert_equal [18, 17.5], [Post.average(:tags_count), posts.average(:tags_count)]
  end

  def test_count_of_a_column_counts_distinct_values
    assert_equal 5, Post.count(:title)
    assert_equal 3, Post.eager_load(:author).count(:title)
    assert_equal 3, Post.eager_load(:comments).count(:title)
  end

  def test_limit_with_a_has_many_counts_records
    # Without the has_many, the limit is of the one row of an aggregate, or of distinct titles.
    {
      -> posts { posts.order(:tags_count, :id).limit(3).maximum(:tags_count) }           => [30, 20],
      -> posts { posts.order(:tags_count, :id).offset(2).limit(2).minimum(:tags_count) } => [nil, 20],
      -> posts { posts.distinct.order(:title).limit(2).pluck(:title) }                   => [["a", "b"], ["a"]],
      -> posts { posts.distinct.order(:title).limit(2).count(:title) }                   => [2, 1],
      -> posts { posts.distinct.order(:title).offset(1).pick(:title) }                   => ["b", "a"],
      -> posts { Post.where(title: posts.select(:title).distinct.order(:title).limit(2)).order(:id).ids } => [[1, 2, 3], [1, 2]],
      -> posts { Post.where(title: posts.select("posts.title").distinct.order(:title).limit(2)).order(:id).ids } => [[1, 2, 3], [1, 2]],
    }.each do |operation, answers|
      assert_equal answers, [operation.call(Post.all), operation.call(Post.eager_load(:comments))], operation.source_location.inspect
    end
  end

  if REJECTS_AMBIGUOUS_QUERIES
    def test_distinct_pick_with_an_order_that_is_not_selected_is_rejected
      [Post.all, Post.eager_load(:author), Post.eager_load(:comments)].each do |posts|
        answer, _ = run_operation(posts.order(Arel.sql("posts.tags_count + 1 DESC")), DISTINCT_TITLES["distinct.pick(:title)"])

        assert_kind_of ActiveRecord::StatementInvalid, answer
      end
    end
  end

  # Queries that need the joined rows

  def test_columns_of_a_joined_table
    posts = Post.eager_load(:comments)

    assert_equal [1, 2, 3, 4, 5, 6, 7], posts.distinct.pluck("comments.id").compact.sort
    assert_equal 3, posts.where(id: 2).pick("comments.id")
    assert_equal 7, posts.count("comments.id")
    assert_equal 7, posts.maximum("comments.id")
    assert_equal 28, posts.distinct.sum("comments.id")
    assert_equal [1, 2, 3, 5], Post.where(id: posts.select("comments.post_id")).order(:id).ids
  end

  def test_condition_on_a_joined_table
    posts = Post.eager_load(:comments).where("comments.id > 4")

    assert_answers posts,
      "to_a" => [3, 5], "ids" => [3, 5], "count(:all)" => 2, "count(:id)" => 2, "size" => 2, "many?" => true,
      "exists?" => true, "pick" => [3, "b"], "where(id: posts)" => [3, 5], "cache_version" => "2-20260102000000000000",
      "find_each" => [3, 5], "in_batches" => [3, 5], "update_all" => [2, [3, 5]], "delete_all" => [2, [1, 2, 4]],
      "minimum" => 20, "maximum" => 30, "distinct.sum" => 50, "distinct.count(:author_id)" => 1,
      "distinct.pluck(:title)" => ["b", "c"], "distinct.count(:title)" => 2, "where(title: distinct)" => [3, 4, 5]
  end

  def test_order_on_a_joined_table
    posts = Post.eager_load(:comments).where.not(id: 4).order("comments.id DESC")

    assert_answers posts,
      # In the reversed order, the third post is first, as it has the oldest comment too.
      "to_a" => [5, 3, 1, 2], "ids" => [5, 3, 1, 2], "first" => 5, "last" => 3, "count(:all)" => 4

    # Without window functions, the limit is of the joined rows.
    return unless Post.lease_connection.supports_window_functions?

    assert_answers posts.offset(1).limit(2),
      "to_a" => [3, 1], "ids" => [3, 1], "first" => 3, "last" => 1, "count(:all)" => 2, "exists?(title: 'c')" => false,
      "where(id: posts)" => [1, 3], "cache_version" => "2-20260102000000000000", "maximum" => 20, "update_all" => [2, [1, 3]]
  end

  def test_group_by_a_joined_table
    posts = Post.eager_load(:comments).where("comments.id > 4").group("comments.id")

    assert_equal({ 5 => 20, 6 => 20, 7 => 30 }, posts.maximum(:tags_count))
    assert_equal({ 5 => 1, 6 => 1, 7 => 1 }, posts.count)
    assert_equal({ nil => 1, 1 => 1, 2 => 1, 3 => 1, 4 => 1, 5 => 1, 6 => 1, 7 => 1 }, Post.eager_load(:comments).group("comments.id").count)
    assert_equal({ 1 => 10, 3 => 20 }, Post.eager_load(:comments).group(:id).having("COUNT(comments.id) > 1").maximum(:tags_count))
  end

  def test_joins_and_from_that_repeat_records
    [:author, :comments].each do |association|
      posts = Post.eager_load(association)

      [posts.joins(:comments), posts.from(Post.joins(:comments), :posts)].each do |repeated|
        assert_answers repeated,
          "to_a" => [1, 2, 3, 5], "ids" => [1, 2, 3, 5], "count(:all)" => 4, "size" => 4, "maximum" => 30,
          "cache_version" => "4-20260102000000000000", "distinct.pluck(:title)" => ["a", "b", "c"]
      end
    end
  end

  # Move an answer to the test it belongs to once it is right.
  def test_answers_that_are_wrong_today
    # Loading selects the primary key too, so it doesn't merge the first two posts.
    distinct_select = Post.eager_load(:author).select("UPPER(posts.title)", :author_id, :deleted_at).distinct.order(:author_id).limit(10)

    {
      "cache_version before and after loading" =>
        [distinct_select.spawn.load, distinct_select].map { |posts| run_operation(posts, READS["cache_version"]).first },
    }.each do |name, (right, today)|
      assert_not_equal right, today, "#{name} is right now, move it to the test it belongs to"
    end
  end

  private
    def compare(association, name, operation, shape, build)
      without, with = build.call(Post.all), build.call(Post.eager_load(association))
      expected, queries = run_operation(without, operation)
      answer, eager_queries = run_operation(with, operation)

      expected, answer = sort_unordered(expected, without), sort_unordered(answer, with)

      count = queries.size
      count += 1 if association == :comments && EXTRA_QUERIES[name]&.include?(shape)

      if answer != expected
        problem = "has another answer"
      elsif eager_queries.size != count && !BATCHES.key?(name)
        problem = "should take #{count} queries, see EXTRA_QUERIES"
      end

      <<~MESSAGE if problem
        #{name} on "#{shape}" with eager_load(:#{association}) #{problem}
        Without eager_load: #{expected.inspect}
          #{queries.join("\n  ")}
        With eager_load: #{answer.inspect}
          #{eager_queries.join("\n  ")}
      MESSAGE
    end

    def assert_answers(posts, expected)
      operations = COMPARED.map(&:first).reduce(:merge)

      expected.each do |name, answer|
        actual, queries = run_operation(posts.spawn, operations.fetch(name))
        actual = sort_unordered(actual, posts)
        answer = sort_unordered(answer, posts)

        assert_equal answer, actual, "#{name}\n#{queries.join("\n")}"
      end
    end

    def sort_unordered(answer, posts)
      answer.is_a?(Array) && posts.order_values.empty? ? answer.sort_by(&:to_s) : answer
    end

    # Returns the answer, or the error of the database, and the queries.
    def run_operation(posts, operation)
      answer = queries = nil

      Post.transaction(requires_new: true) do
        Post.lease_connection.materialize_transactions
        queries = capture_sql do
          answer = Post.with(collection_cache_versioning: true) { operation.call(posts) }
        rescue ActiveRecord::StatementInvalid => error
          answer = error
        end
        raise ActiveRecord::Rollback
      end

      [answer, queries]
    end
end
