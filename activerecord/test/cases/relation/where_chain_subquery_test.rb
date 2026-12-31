# frozen_string_literal: true

require "cases/helper"
require "active_support/core_ext/object/with"
require "models/author"
require "models/post"
require "models/comment"
require "models/category"
require "models/categorization"
require "models/tag"
require "models/tagging"

module ActiveRecord
  class WhereChainSubqueryTest < ActiveRecord::TestCase
    fixtures :posts, :comments, :authors, :author_addresses, :categories, :tags, :taggings

    def test_disabled_by_default
      assert_not ActiveRecord.where_association_uses_subquery

      records = Post.where.associated(:comments).to_a

      assert_not_equal records.uniq, records
    end

    def test_associated_does_not_return_duplicates
      records = with_subquery { Post.where.associated(:comments).to_a }

      assert_not_empty records
      assert_equal records.uniq, records
      assert_equal Post.joins(:comments).ids.uniq.sort, records.map(&:id).sort
    end

    def test_associated_with_through_association_does_not_return_duplicates
      records = with_subquery { Author.where.associated(:comments).to_a }

      assert_not_empty records
      assert_equal records.uniq, records
      assert_equal Author.joins(:comments).ids.uniq.sort, records.map(&:id).sort
    end

    def test_associated_with_singular_association
      relation = with_subquery { Post.where.associated(:author) }

      assert_includes     relation, posts(:welcome)
      assert_not_includes relation, posts(:authorless)
    end

    def test_associated_with_self_referential_association
      # The subquery selects from the table the records themselves come from,
      # which has to be aliased for the correlation to reach them.
      records = with_subquery { Comment.where.associated(:children).to_a }

      assert_not_empty records
      assert_equal Comment.joins(:children).ids.uniq.sort, records.map(&:id).sort
    end

    def test_associated_with_a_joined_association_keeps_conditions_on_it_resolvable
      relation = with_subquery do
        Post.joins(:comments).where.associated(:comments).merge(Comment.where(body: "Thank you for the welcome"))
      end

      assert_equal [posts(:welcome)], relation.to_a
    end

    def test_associated_is_matched_with_the_association_when_the_default_scope_joins
      # The default scope of the model joins `categorizations`, which is not the
      # join of the association being matched.
      sql = with_subquery { PostWithSpecialCategorization.where.associated(:comments).to_sql }

      assert_match(/EXISTS \(SELECT 1 FROM #{Regexp.escape(Comment.quoted_table_name)}/, sql)
    end

    def test_missing_with_through_association_does_not_match_owners_with_associated_records
      author = authors(:david)

      # A left outer join of the association matches the rows of the posts that
      # have no comments, even though the author does have comments through the
      # other ones.
      assert_predicate author.comments, :any?
      assert_predicate author.posts.where.missing(:comments), :any?

      relation = with_subquery { Author.where.missing(:comments) }

      assert_not_includes relation, author
      assert_equal (Author.ids - Author.joins(:comments).ids).sort, relation.ids.sort
    end

    def test_missing_with_through_association_does_not_match_owners_of_a_dangling_join_record
      post = posts(:welcome)
      post.taggings.create!(tag: nil)

      # A left outer join of the association matches the row of the tagging that
      # has no tag, even though the post does have a tag through the other one.
      assert_predicate post.tags, :any?

      relation = with_subquery { Post.where.missing(:tags) }

      assert_not_includes relation, post
      assert_equal (Post.ids - Post.joins(:tags).ids).sort, relation.ids.sort
    end

    def test_missing_with_scoped_association_that_joins_another_table
      author = Author.create!(name: "no general categorization", author_address: AuthorAddress.create!)
      author.categorizations.create!(post: posts(:welcome), category: categories(:technology))

      # The association's scope joins categories with an inner join, which drops
      # the author's rows from the outer join altogether.
      assert_predicate author.general_categorizations, :empty?

      assert_includes with_subquery { Author.where.missing(:general_categorizations) }, author
    end

    def test_missing_with_singular_association
      relation = with_subquery { Post.where.missing(:author) }

      assert_includes     relation, posts(:authorless)
      assert_not_includes relation, posts(:welcome)
    end

    def test_missing_with_a_joined_association_is_still_matched_with_the_subquery
      author = authors(:david)

      # The join is kept, but it is not what the association is matched with, so
      # the rows of the posts that have no comments don't match the author.
      relation = with_subquery { Author.left_joins(:comments).where.missing(:comments) }

      assert_not_includes relation, author
    end

    def test_associated_with_a_block_narrows_the_subquery
      relation = with_subquery do
        Post.where.associated(:comments) { where(type: "SpecialComment") }
      end

      # A post with comments, but with no special comment among them.
      assert_not_includes relation, posts(:welcome)
      assert_includes     relation, posts(:thinking)
      assert_equal Post.joins(:special_comments).ids.uniq.sort, relation.ids.sort
    end

    def test_missing_with_a_block_narrows_the_subquery
      relation = with_subquery do
        Post.where.missing(:comments) { where(type: "SpecialComment") }
      end

      assert_includes     relation, posts(:welcome)
      assert_not_includes relation, posts(:thinking)
      assert_equal (Post.ids - Post.joins(:special_comments).ids).sort, relation.ids.sort
    end

    def test_associated_with_a_block_on_a_through_association
      relation = with_subquery do
        Author.where.associated(:comments) { where(type: "SpecialComment") }
      end

      assert_not_empty relation
      assert_equal Author.joins(:comments).where(comments: { type: "SpecialComment" }).ids.uniq.sort, relation.ids.sort
    end

    def test_associated_with_a_block_nests_the_subqueries
      relation = with_subquery do
        Author.where.associated(:posts) { where.associated(:comments) }
      end

      assert_not_empty relation
      assert_equal Author.joins(posts: :comments).ids.uniq.sort, relation.ids.sort
    end

    def test_associated_with_a_block_applies_the_association_scope_once
      sql = with_subquery do
        Post.where.associated(:special_comments) { where(body: "special") }.to_sql
      end

      assert_equal 1, sql.scan(/#{Regexp.escape(quoted(Comment, :type))}/).size
    end

    def test_associated_with_a_block_aliases_a_join_it_adds
      sql = with_subquery do
        Post.where.associated(:comments) { joins(:post) }.to_sql
      end

      # The subquery is correlated to the outer `posts`, so the block's own join
      # of the same table has to be named apart from it.
      alias_name = Post.lease_connection.quote_table_name("posts_comments")
      assert_match(/INNER JOIN #{Regexp.escape(Post.quoted_table_name)} (AS )?#{Regexp.escape(alias_name)}/, sql)
      assert_match(/#{Regexp.escape(quoted(Comment, :post_id))} = #{Regexp.escape(quoted(Post, :id))}/, sql)
    end

    def test_associated_with_a_block_on_a_self_referential_association
      relation = Comment.where.associated(:children) { where(body: "Thank you again for the welcome") }

      assert_equal [comments(:greetings)], relation.to_a
      assert_empty Comment.where.associated(:children) { where(body: "Thank you for the welcome") }
    end

    def test_block_on_a_self_referential_association_with_conditions_on_its_name
      relation = Comment.where.associated(:children) { where(children: { body: "Thank you again for the welcome" }) }

      assert_equal [comments(:greetings)], relation.to_a
    end

    def test_block_with_conditions_on_the_name_of_an_association_with_a_class_name
      relation = Post.where.associated(:special_comments) { where(special_comments: { body: "Don't think too hard" }) }

      assert_equal [posts(:thinking)], relation.to_a
    end

    def test_block_with_a_string_join_of_a_table_the_association_goes_through
      relation = Author.where.associated(:comments) do
        joins("INNER JOIN posts ON posts.id = comments.post_id").where(posts: { title: "Welcome to the weblog" })
      end

      assert_equal [authors(:david)], relation.to_a
    end

    def test_block_on_a_self_referential_association_named_after_the_table
      model = Class.new(ActiveRecord::Base) do
        self.table_name = "comments"
        self.inheritance_column = nil
        def self.name = "Comment"
        has_many :comments, anonymous_class: self, foreign_key: :parent_id
      end

      relation = model.where.associated(:comments) { where(body: "Thank you again for the welcome") }

      assert_equal [comments(:greetings).id], relation.ids
    end

    def test_missing_with_a_block_on_a_self_referential_association
      relation = Comment.where.missing(:children) { where(body: "Thank you again for the welcome") }

      assert_equal (Comment.ids - [comments(:greetings).id]).sort, relation.ids.sort
    end

    def test_block_on_a_self_referential_association_joins_from_the_association
      welcome, thinking = posts(:welcome, :thinking)
      comments(:more_greetings).update_columns(post_id: thinking.id)

      relation = Comment.where.associated(:children) { joins(:post).where(posts: { title: thinking.title }) }
      assert_equal [comments(:greetings)], relation.to_a

      relation = Comment.where.associated(:children) { joins(:post).where(posts: { title: welcome.title }) }
      assert_empty relation
    end

    def test_block_on_a_self_referential_association_merges_joins_from_the_association
      welcome, thinking = posts(:welcome, :thinking)
      comments(:more_greetings).update_columns(post_id: thinking.id)

      relation = Comment.where.associated(:children) { merge(Comment.joins(:post)).where(posts: { title: thinking.title }) }
      assert_equal [comments(:greetings)], relation.to_a

      relation = Comment.where.associated(:children) { merge(Comment.joins(:post)).where(posts: { title: welcome.title }) }
      assert_empty relation
    end

    def test_block_on_a_self_referential_association_left_joins_from_the_association
      comments(:more_greetings).update_columns(post_id: 0)

      relation = Comment.where.associated(:children) { left_joins(:post).where(posts: { id: nil }) }

      assert_equal [comments(:greetings)], relation.to_a
    end

    def test_block_on_a_self_referential_association_nests_the_subqueries
      grandchild = Comment.create!(post: posts(:welcome), body: "grandchild", parent: comments(:more_greetings))

      relation = Comment.where.associated(:children) do
        where.associated(:children) { where(body: "grandchild") }
      end
      assert_equal [comments(:greetings)], relation.to_a

      relation = with_subquery { Comment.where.associated(:children) { where.missing(:children) } }
      assert_equal [grandchild.parent], relation.to_a
    end

    def test_block_matches_with_the_subquery_without_the_config
      assert_not ActiveRecord.where_association_uses_subquery

      relation = Post.where.associated(:comments) { where(type: "SpecialComment") }

      assert_match(/EXISTS \(SELECT 1 FROM #{Regexp.escape(Comment.quoted_table_name)}/, relation.to_sql)
      assert_equal Post.joins(:special_comments).ids.uniq.sort, relation.ids.sort
    end

    def test_block_matches_missing_with_the_subquery_without_the_config
      assert_not ActiveRecord.where_association_uses_subquery

      relation = Post.where.missing(:comments) { where(type: "SpecialComment") }

      assert_match(/NOT \(EXISTS \(SELECT 1 FROM #{Regexp.escape(Comment.quoted_table_name)}/, relation.to_sql)
      assert_equal (Post.ids - Post.joins(:special_comments).ids).sort, relation.ids.sort
    end

    def test_block_nests_missing_as_a_subquery_without_the_config
      assert_not ActiveRecord.where_association_uses_subquery

      # An author with comments also has a post without any, which a join would
      # match as missing them.
      relation = Post.where.associated(:author) { where.missing(:comments) }

      assert_equal Post.where(author: Author.where.not(id: Author.joins(:comments))).ids.sort, relation.ids.sort
    end

    def test_block_nests_missing_on_a_self_referential_association_without_the_config
      assert_not ActiveRecord.where_association_uses_subquery

      relation = Comment.where.associated(:children) { where.missing(:children) }

      assert_equal [comments(:greetings)], relation.to_a
    end

    def test_block_nests_associated_as_a_subquery_without_the_config
      assert_not ActiveRecord.where_association_uses_subquery

      nested = Post.where.associated(:author) { where(name: "David").where.associated(:comments) }

      assert_equal with_subquery { Post.where.associated(:author) { where(name: "David").where.associated(:comments) }.to_sql }, nested.to_sql
      assert_no_match(/JOIN/, Post.where.associated(:author) { where.associated(:posts) }.to_sql)
    end

    def test_block_leaves_relations_outside_of_it_to_the_config
      assert_not ActiveRecord.where_association_uses_subquery

      relation = Post.where.associated(:comments) { where(type: "SpecialComment") }

      assert_match(/JOIN/, relation.where.associated(:author).to_sql)
    end

    def test_block_requires_a_single_association
      error = assert_raises(ArgumentError) do
        with_subquery { Post.where.associated(:comments, :author) { where(id: 1) } }
      end

      assert_match(/take a block for a single association/, error.message)
    end

    def test_block_returning_nil_matches_the_association_as_it_is
      relation = with_subquery { Post.where.associated(:comments) { nil } }

      assert_equal with_subquery { Post.where.associated(:comments).to_sql }, relation.to_sql
    end

    def test_block_has_to_return_a_relation
      error = assert_raises(ArgumentError) do
        with_subquery { Post.where.associated(:comments) { 1 } }
      end

      assert_match(/is not an ActiveRecord::Relation/, error.message)
    end

    private
      def with_subquery(&block)
        ActiveRecord.with(where_association_uses_subquery: true, &block)
      end

      def quoted(model, column)
        "#{model.quoted_table_name}.#{model.lease_connection.quote_column_name(column)}"
      end
  end
end
