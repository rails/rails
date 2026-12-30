# frozen_string_literal: true

require "cases/helper"
require "models/author"
require "models/comment"
require "models/post"

class OptimizerHintsTest < ActiveRecord::AbstractMysqlTestCase
  if supports_optimizer_hints?
    fixtures :authors, :author_addresses, :posts, :comments

    class PostWithWelcomes < ActiveRecord::Base
      self.table_name = "posts"
      self.inheritance_column = nil

      has_many :welcomes, -> { where(id: Comment.where(body: "Thank you for the welcome").select(:id)) }, class_name: "Comment", foreign_key: :post_id
      has_many :special_comments, foreign_key: :post_id
    end

    class AuthorWithCommentedPosts < ActiveRecord::Base
      self.table_name = "authors"

      welcome = -> { where(body: "Thank you for the welcome") }
      has_many :associated_posts, -> { where.associated(:comments, &welcome) }, class_name: "Post", foreign_key: :author_id
      has_many :missing_posts, -> { where.missing(:comments, &welcome) }, class_name: "Post", foreign_key: :author_id
      has_many :posts_by_id, -> { where(id: Comment.instance_exec(&welcome).select(:post_id)) }, class_name: "Post", foreign_key: :author_id
      has_many :hinted_posts, -> { where(id: Comment.instance_exec(&welcome).select(:post_id).optimizer_hints("SEMIJOIN(FIRSTMATCH)")) },
        class_name: "Post", foreign_key: :author_id
      has_many :welcomed_posts, -> { joins(:welcomes).left_joins(:special_comments).where(special_comments: { id: nil }) },
        class_name: "OptimizerHintsTest::PostWithWelcomes", foreign_key: :author_id
      has_many :limited_posts, -> { where(id: Comment.instance_exec(&welcome).select(:post_id).limit(1)) }, class_name: "Post", foreign_key: :author_id
    end

    def test_optimizer_hints
      assert_queries_match(%r{\ASELECT /\*\+ NO_RANGE_OPTIMIZATION\(posts index_posts_on_author_id\) \*/}) do
        posts = Post.optimizer_hints("NO_RANGE_OPTIMIZATION(posts index_posts_on_author_id)")
        posts = posts.select(:id).where(author_id: [0, 1])
        assert_includes posts.explain.inspect, "index_posts_on_author_id"
      end
    end

    def test_optimizer_hints_with_count_subquery
      assert_queries_match(%r{\ASELECT COUNT\(count_column\) FROM \(SELECT /\*\+ NO_RANGE_OPTIMIZATION\(posts index_posts_on_author_id\) \*/}) do
        posts = Post.optimizer_hints("NO_RANGE_OPTIMIZATION(posts index_posts_on_author_id)")
        posts = posts.select(:id).where(author_id: [0, 1]).limit(5)
        assert_equal 5, posts.count
      end
    end

    def test_global_optimizer_hints_with_count_subquery
      expected = %r{\ASELECT /\*\+ MAX_EXECUTION_TIME\(50000\) \*/ COUNT\(count_column\) FROM \(SELECT /\*\+ NO_RANGE_OPTIMIZATION\(posts index_posts_on_author_id\) \*/}
      assert_queries_match(expected) do
        posts = Post.optimizer_hints("MAX_EXECUTION_TIME(50000)", "NO_RANGE_OPTIMIZATION(posts index_posts_on_author_id)")
        posts = posts.select(:id).where(author_id: [0, 1]).limit(5)
        assert_equal 5, posts.count
        assert_empty Post.lease_connection.select_rows("SHOW WARNINGS")
      end
    end

    def test_global_optimizer_hints_in_one_string_with_count_subquery
      expected = %r{\ASELECT /\*\+ MAX_EXECUTION_TIME\(50000\) \*/ COUNT\(count_column\) FROM \(SELECT /\*\+ NO_RANGE_OPTIMIZATION\(posts index_posts_on_author_id\) NO_ICP\(posts\) \*/}
      assert_queries_match(expected) do
        posts = Post.optimizer_hints("/*+ NO_RANGE_OPTIMIZATION(posts index_posts_on_author_id) MAX_EXECUTION_TIME(50000) NO_ICP(posts) */")
        posts = posts.select(:id).where(author_id: [0, 1]).limit(5)
        assert_equal 5, posts.count
        assert_empty Post.lease_connection.select_rows("SHOW WARNINGS")
      end
    end

    def test_set_var_optimizer_hint_with_count_subquery
      skip "SET_VAR hint requires MySQL 8.0.3 or later" if Post.lease_connection.database_version < "8.0.3"

      expected = %r{\ASELECT /\*\+ SET_VAR\(optimizer_switch = 'mrr=on'\) \*/ COUNT\(count_column\) FROM \(SELECT /\*\+ NO_ICP\(posts\) \*/}
      assert_queries_match(expected) do
        posts = Post.optimizer_hints("/*+ SET_VAR(optimizer_switch = 'mrr=on') NO_ICP(posts) */")
        posts = posts.select(:id).where(author_id: [0, 1]).limit(5)
        assert_equal 5, posts.count
        assert_empty Post.lease_connection.select_rows("SHOW WARNINGS")
      end
    end

    def test_optimizer_hints_in_where_associated_block
      assert_queries_match(%r{EXISTS \(SELECT /\*\+ NO_SEMIJOIN\(\) \*/ 1 FROM `comments`}) do
        posts = Post.where.associated(:comments) { where(body: "Thank you for the welcome").optimizer_hints("NO_SEMIJOIN()") }
        assert_equal [posts(:welcome)], posts.to_a
      end
    end

    def test_optimizer_hints_in_where_missing_block
      assert_queries_match(%r{EXISTS \(SELECT /\*\+ NO_SEMIJOIN\(\) \*/ 1 FROM `comments`}) do
        posts = Post.where.missing(:comments) { where(body: "Thank you for the welcome").optimizer_hints("NO_SEMIJOIN()") }
        assert_equal Post.count - 1, posts.to_a.size
      end
    end

    def test_global_optimizer_hints_in_where_associated_block
      assert_queries_match(%r{EXISTS \(SELECT /\*\+ NO_SEMIJOIN\(\) \*/ 1 FROM `comments`}) do
        posts = Post.where.associated(:comments) { optimizer_hints("MAX_EXECUTION_TIME(50000)", "NO_SEMIJOIN()") }
        assert_not_empty posts.to_a
        assert_empty Post.lease_connection.select_rows("SHOW WARNINGS")
      end
    end

    def test_in_subquery_in_on_clause_of_outer_join_does_not_become_a_semijoin
      assert_eager_loads_like_preload(:posts_by_id, %r{IN \(SELECT /\*\+ NO_SEMIJOIN\(\) \*/ })
    end

    def test_in_subquery_in_on_clause_of_inner_join_nested_in_outer_join_does_not_become_a_semijoin
      assert_eager_loads_like_preload(:welcomed_posts, %r{LEFT OUTER JOIN \(.* INNER JOIN .* IN \(SELECT /\*\+ NO_SEMIJOIN\(\) \*/ })

      assert_no_match(%r{/\*\+}, AuthorWithCommentedPosts.joins(:welcomed_posts).to_sql)
    end

    def test_in_subquery_in_deeply_nested_inner_joins_does_not_become_a_semijoin
      authors, posts, comments = [Author, Post, Comment].map(&:arel_table)
      nest = ->(table, *joins) { Arel::Nodes::Grouping.new(Arel::Nodes::JoinSource.new(table, joins)) }
      in_subquery = ->(table) { Arel::Nodes::On.new(table[:id].in(Comment.select(:post_id).arel)) }

      inner = nest.(posts, Arel::Nodes::InnerJoin.new(comments, in_subquery.(comments)))
      others = nest.(posts.alias("others"), Arel::Nodes::InnerJoin.new(comments.alias("replies"), in_subquery.(comments.alias("replies"))))
      nested = nest.(inner, Arel::Nodes::InnerJoin.new(others, in_subquery.(posts)))

      { Arel::Nodes::OuterJoin => 3, Arel::Nodes::InnerJoin => 0 }.each do |join_type, count|
        arel = authors.project(Arel.star)
        arel.join_sources << join_type.new(nested, Arel::Nodes::On.new(posts[:author_id].eq(authors[:id])))

        # Compiling it again shows that the nodes were not changed.
        2.times { assert_equal count, arel.to_sql.scan("/*+ NO_SEMIJOIN() */").size }
      end
    end

    def test_in_subquery_in_on_clause_of_outer_join_keeps_its_own_semijoin_hint
      assert_eager_loads_like_preload(:hinted_posts, %r{IN \(SELECT /\*\+ SEMIJOIN\(FIRSTMATCH\) \*/ })
    end

    def test_other_subqueries_get_no_hint
      [:missing_posts, :limited_posts].each do |name|
        assert_eager_loads_like_preload(name, %r{\A(?!.*/\*\+)})
      end

      assert_no_match(%r{/\*\+}, AuthorWithCommentedPosts.left_joins(:associated_posts).to_sql)
      assert_no_match(%r{/\*\+}, AuthorWithCommentedPosts.joins(:posts_by_id).to_sql)
      assert_no_match(%r{/\*\+}, Post.left_joins(:author).where(id: Comment.select(:post_id)).to_sql)
    end

    def test_optimizer_hints_is_sanitized
      assert_queries_match(%r{\ASELECT /\*\+ NO_RANGE_OPTIMIZATION\(posts index_posts_on_author_id\) \*/}) do
        posts = Post.optimizer_hints("/*+ NO_RANGE_OPTIMIZATION(posts index_posts_on_author_id) */")
        posts = posts.select(:id).where(author_id: [0, 1])
        assert_includes posts.explain.inspect, "index_posts_on_author_id"
      end

      assert_queries_match(%r{\ASELECT /\*\+ \*\* // `posts`\.\*, // \*\* \*/}) do
        posts = Post.optimizer_hints("**// `posts`.*, //**")
        posts = posts.select(:id).where(author_id: [0, 1])
        assert_equal({ "id" => 1 }, posts.first.as_json)
      end
    end

    def test_optimizer_hints_with_unscope
      assert_queries_match(%r{\ASELECT `posts`\.`id`}) do
        posts = Post.optimizer_hints("/*+ NO_RANGE_OPTIMIZATION(posts index_posts_on_author_id) */")
        posts = posts.select(:id).where(author_id: [0, 1])
        posts.unscope(:optimizer_hints).load
      end
    end

    def test_optimizer_hints_with_or
      assert_queries_match(%r{\ASELECT /\*\+ NO_RANGE_OPTIMIZATION\(posts index_posts_on_author_id\) \*/}) do
        Post.optimizer_hints("NO_RANGE_OPTIMIZATION(posts index_posts_on_author_id)")
          .or(Post.all).load
      end

      queries = capture_sql do
        Post.optimizer_hints("NO_RANGE_OPTIMIZATION(posts index_posts_on_author_id)")
          .or(Post.optimizer_hints("NO_ICP(posts)")).load
      end
      assert_equal 1, queries.length
      assert_includes queries.first, "NO_RANGE_OPTIMIZATION(posts index_posts_on_author_id)"
      assert_not_includes queries.first, "NO_ICP(posts)"

      queries = capture_sql do
        Post.all.or(Post.optimizer_hints("NO_ICP(posts)")).load
      end
      assert_equal 1, queries.length
      assert_not_includes queries.first, "NO_ICP(posts)"
    end

    private
      def assert_eager_loads_like_preload(name, pattern)
        authors = AuthorWithCommentedPosts.order(:id)
        read = ->(relation) { relation.map { |author| [author.id, author.association(name).target.map(&:id).sort] } }
        expected = read.(authors.preload(name))

        assert_queries_match(pattern, count: 1) do
          assert_equal expected, read.(authors.eager_load(name))
        end
      end
  end
end
