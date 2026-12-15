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

    private
      def with_subquery(&block)
        ActiveRecord.with(where_association_uses_subquery: true, &block)
      end
  end
end
