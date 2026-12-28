# frozen_string_literal: true

require "cases/helper"
require "models/author"
require "models/binary"
require "models/cake_designer"
require "models/car"
require "models/category"
require "models/categorization"
require "models/chef"
require "models/post"
require "models/comment"
require "models/edge"
require "models/essay"
require "models/price_estimate"
require "models/rating"
require "models/topic"
require "models/treasure"
require "models/vertex"
require "models/cpk"
require "support/stubs/strong_parameters"

module ActiveRecord
  class WhereTest < ActiveRecord::TestCase
    fixtures :authors, :author_addresses, :categories, :categorizations, :cars, :treasures, :price_estimates,
      :binaries, :edges, :essays, :posts, :comments, :topics, :ratings

    class AliasedSponsor < ActiveRecord::Base
      self.table_name = "sponsors"
      alias_attribute :kind, :sponsorable_type
    end

    class AliasedMember < ActiveRecord::Base
      self.table_name = "members"
      has_one :sponsor, as: :sponsorable, foreign_type: :kind, class_name: "ActiveRecord::WhereTest::AliasedSponsor"
    end

    class AbstractMember < ActiveRecord::Base
      self.abstract_class = true
      self.table_name = "members"
      has_one :sponsor, as: :sponsorable, class_name: "ActiveRecord::WhereTest::AliasedSponsor"
    end

    class MemberWithInheritedSponsor < AbstractMember
    end

    class CustomPolymorphicNameMember < AliasedMember
      def self.polymorphic_name
        "custom_member"
      end
    end

    def test_type_casting_nested_joins
      comment = comments(:eager_other_comment1)
      assert_equal [comment], Comment.joins(post: :author).where(authors: { id: "2-foo" })
    end

    def test_where_with_through_association
      assert_equal [authors(:david)], Author.joins(:comments).where(comments: comments(:greetings))
      assert_equal [authors(:bob)], Author.joins(:categories).where(categories: categories(:technology))
    end

    def test_type_cast_is_not_evaluated_at_relation_build_time
      posts = nil

      assert_not_called_on_instance_of(Type::Value, :cast) do
        posts = Post.where(id: "1-foo")
      end
      assert_equal [posts(:welcome)], posts.to_a

      assert_not_called_on_instance_of(Type::Value, :cast) do
        posts = Post.where(id: ["1-foo", "bar"])
      end
      assert_equal [posts(:welcome)], posts.to_a
    end

    def test_where_copies_bind_params
      author = authors(:david)
      posts  = author.posts.where("posts.id != 1")
      joined = Post.where(id: posts)

      assert_operator joined.length, :>, 0

      joined.each { |post|
        assert_equal author, post.author
        assert_not_equal 1, post.id
      }
    end

    def test_where_copies_bind_params_in_the_right_order
      author = authors(:david)
      posts = author.posts.where.not(id: 1)
      joined = Post.where(id: posts, title: posts.first.title)

      assert_equal joined, [posts.first]
    end

    def test_where_copies_arel_bind_params
      chef = Chef.create!
      CakeDesigner.create!(chef: chef)

      cake_designers = CakeDesigner.joins(:chef).where(chefs: { id: chef.id })
      chefs = Chef.where(employable: cake_designers)

      assert_equal [chef], chefs.to_a
    end

    def test_where_with_invalid_value
      topics(:first).update!(parent_id: 0, written_on: nil, bonus_time: nil, last_read: nil)
      assert_empty Topic.where(parent_id: Object.new)
      assert_empty Topic.where(parent_id: "not-a-number")
      assert_empty Topic.where(written_on: "")
      assert_empty Topic.where(bonus_time: "")
      assert_empty Topic.where(last_read: "")
    end

    def test_rewhere_on_root
      assert_equal posts(:welcome), Post.rewhere(title: "Welcome to the weblog").first
    end

    def test_where_with_tuple_syntax
      first_topic = topics(:first)
      third_topic = topics(:third)

      key = [:title, :author_name]

      conditions = [
        [first_topic.title, first_topic.author_name],
        [third_topic.title, third_topic.author_name],
      ]

      assert_equal [first_topic], Topic.where([:id] => [[first_topic.id]])
      assert_equal [first_topic, third_topic].sort, Topic.where(key => conditions).sort
    end

    def test_where_with_tuple_syntax_on_composite_models
      book_one = Cpk::Book.create!(id: [1, 2])
      book_two = Cpk::Book.create!(id: [3, 4])

      assert_equal [book_one], Cpk::Book.where([:author_id, :id] => [[1, 2]])
      assert_equal [book_one, book_two].sort, Cpk::Book.where(Cpk::Book.primary_key => [[1, 2], [3, 4]]).sort
      assert_empty Cpk::Book.where([:author_id, :id] => [[1, 4], [3, 2]])
    end

    def test_where_with_tuple_syntax_and_lists_in_more_than_1000_tuples
      book = Cpk::Book.create!(id: [1, 2])
      tuples = Array.new(1_100) { |i| [10_000 + i, [1, 2]] } << [1, [2, 3]]

      assert_equal [book], Cpk::Book.where(Cpk::Book.primary_key => tuples)
    end

    def test_where_with_tuple_syntax_and_composite_records
      book_one = Cpk::Book.create!(id: [1, 2])
      book_two = Cpk::Book.create!(id: [3, 4])

      assert_equal [book_one], Cpk::Book.where([:author_id, :id] => book_one)
      assert_equal [book_one, book_two].sort, Cpk::Book.where(Cpk::Book.primary_key => [book_one, book_two]).sort
      assert_equal [book_one, book_two].sort, Cpk::Book.where([:author_id, :id] => [book_one, [3, 4]]).sort
    end

    def test_where_with_tuple_syntax_and_delegated_composite_records
      book_one = Cpk::Book.create!(id: [1, 2])
      book_two = Cpk::Book.create!(id: [3, 4])
      decorator = Class.new(SimpleDelegator)

      assert_equal [book_one, book_two].sort,
        Cpk::Book.where([:author_id, :id] => [book_one, book_two].map { |book| decorator.new(book) }).sort
    end

    def test_where_with_tuple_syntax_and_no_values
      assert_no_queries do
        assert_empty Cpk::Book.where([:author_id, :id] => []).to_a
      end
    end

    def test_where_not_with_tuple_syntax_and_no_values
      Cpk::Book.create!(id: [1, 2])

      assert_equal Cpk::Book.all.sort, Cpk::Book.where.not([:author_id, :id] => []).sort
    end

    def test_where_with_tuple_syntax_with_incorrect_arity
      error = assert_raise ArgumentError do
        Cpk::Book.where([:one, :two, :three] => [1, 2, 3])
      end

      assert_match(/Expected corresponding value for.*to be an Array/, error.message)

      error = assert_raise ArgumentError do
        Cpk::Book.where([:one, :two] => 1)
      end

      assert_match(/Expected corresponding value for.*to be an Array/, error.message)
    end

    def test_where_with_tuple_syntax_and_regular_syntax_combined
      book_one = Cpk::Book.create!(id: [1, 2], title: "The Alchemist")
      book_two = Cpk::Book.create!(id: [3, 4], title: "The Alchemist")

      assert_equal [book_one, book_two].sort, Cpk::Book.where(title: "The Alchemist").sort
      assert_equal [book_one, book_two].sort, Cpk::Book.where(title: "The Alchemist", [:author_id, :id] => [[1, 2], [3, 4]]).sort
      assert_equal [book_two], Cpk::Book.where(title: "The Alchemist", [:author_id, :id] => [[3, 4]])
    end

    def test_where_with_tuple_syntax_and_association_syntax_combined
      order = Cpk::Order.create!(id: [1, 2])
      book = order.books.create!(id: [3, 4])

      assert_equal [book], Cpk::Book.where([:shop_id, :order_id] => [[1, 2]], order: order)
      assert_equal [book], Cpk::Book.where(order: order, [:shop_id, :order_id] => [[1, 2]])
    end

    def test_with_tuple_syntax_and_large_values_list
      book = Cpk::Book.create!(id: [1, 2])
      ids = Array.new(1500) { |i| [1, i + 1] }

      assert_equal [book], Cpk::Book.where([:author_id, :id] => ids)
    end

    def test_where_with_tuple_syntax_sql
      author_id = Regexp.escape(quote_table_name("cpk_books.author_id"))
      id = Regexp.escape(quote_table_name("cpk_books.id"))

      sql = Cpk::Book.where([:author_id, :id] => [[1, 2], [3, 4]]).to_sql
      expected =
        if current_adapter?(:PostgreSQLAdapter)
          /\(#{author_id} = 1 AND #{id} = 2 OR #{author_id} = 3 AND #{id} = 4\)/
        elsif current_adapter?(:Mysql2Adapter, :TrilogyAdapter)
          /\(\(#{author_id}, #{id}\) IN \(\(1, 2\), \(3, 4\)\) AND #{id} IN \(2, 4\)\)/
        else
          /\(\(#{author_id}, #{id}\) IN \(\(1, 2\), \(3, 4\)\)\)/
        end
      assert_match(/WHERE #{expected}\z/, sql)

      sql = Cpk::Book.where([:author_id, :id] => [[1, 2]]).to_sql
      assert_match(/WHERE #{author_id} = 1 AND #{id} = 2\z/, sql)
    end

    def test_where_with_tuple_syntax_and_values_that_do_not_fit_in_a_list
      books = [[1, 1], [2, 2], [3, 3], [4, 4]].map { |id| Cpk::Book.create!(id: id, shop_id: id.first) }
      books.third.update!(shop_id: nil)
      key = [:author_id, :shop_id]
      relation = Cpk::Book.where(author_id: 1..4)

      assert_equal books.first(3), relation.where(key => [[1, 1], [2, 2], [3, nil]]).sort
      assert_equal [books.fourth], relation.where.not(key => [[1, 1], [2, 2], [3, nil]])
      assert_equal [books.first, books.second, books.fourth], relation.where(key => [[1, 1], [2, 2], [3..4, 4]]).sort
      assert_equal books.first(2), relation.where(key => [[1, 1], [2, 2], [3, 2**70]]).sort
      assert_empty relation.where(key => [[1, 2], [2, 1]])
    end

    def test_where_with_tuple_syntax_and_different_columns_per_tuple
      david, mary, bob = authors(:david, :mary, :bob)
      posts = [david, mary, bob].map { |author| author.posts.create!(title: "tuple", body: "tuple") }
      names_and_ids = [{ name: david.name }, { id: mary.id }, { name: bob.name }]

      relation = Post.joins(:author).where([:authors, :id] => names_and_ids.zip(posts.map(&:id)))
      assert_equal posts, relation.order(:id)

      relation = Post.joins(:author).where([:authors, :id] => names_and_ids.zip(posts.rotate.map(&:id)))
      assert_empty relation
    end

    def test_where_not_with_tuple_syntax
      books = [[1, 2], [3, 4], [1, 4]].map { |id| Cpk::Book.create!(id: id) }

      assert_equal [books.last], Cpk::Book.where(author_id: [1, 3]).where.not([:author_id, :id] => [[1, 2], [3, 4]])
    end

    def test_unscope_and_merge_with_tuple_syntax
      relation = Cpk::Book.where([:author_id, :id] => [[1, 2], [3, 4]])

      assert_empty relation.unscope(where: [:author_id, :id]).where_clause
      assert_equal relation.where_clause, relation.unscope(where: :author_id).where_clause
      assert_equal relation.where_clause, relation.merge(relation).where_clause
    end

    def test_where_with_tuple_syntax_referencing_another_table
      categorization = categorizations(:mary_thinking_general)

      key = [:category_id, "authors.name"]

      conditions = [
        [categorization.category_id, categorization.author.name],
      ]

      assert_equal [categorization], Categorization.joins(:author).where(key => conditions)
    end

    def test_where_with_tuple_syntax_referencing_another_table_with_includes
      categorization = categorizations(:mary_thinking_general)

      key = [:category_id, "authors.name"]

      conditions = [
        [categorization.category_id, categorization.author.name],
      ]

      relation = Categorization.includes(:author).where(key => conditions)

      assert_equal %w{authors}, relation.references_values
      assert_equal [categorization], relation
    end

    def test_where_with_tuple_syntax_on_joined_table
      post = posts(:welcome)
      conditions = { [:id, :title] => [[post.id, post.title]] }

      assert_equal post.comments.sort, Comment.joins(:post).where(post: conditions).sort
      assert_equal post.comments.sort, Comment.joins(:post).where(posts: conditions).sort
    end

    def test_where_with_nil_cpk_association
      order = Cpk::Order.create!(id: [1, 2])
      book = order.books.create!(id: [3, 4])
      assert_includes Cpk::Book.where(order: order), book

      book.update!(order: nil)
      assert_includes Cpk::Book.where(order: nil), book
    end

    def test_belongs_to_shallow_where
      author = Author.new
      author.id = 1

      assert_equal Post.where(author_id: 1).to_sql, Post.where(author: author).to_sql
    end

    def test_belongs_to_nil_where
      assert_equal Post.where(author_id: nil).to_sql, Post.where(author: nil).to_sql
    end

    def test_belongs_to_array_value_where
      assert_equal Post.where(author_id: [1, 2]).to_sql, Post.where(author: [1, 2]).to_sql
    end

    def test_belongs_to_nested_relation_where
      expected = Post.where(author_id: Author.where(id: [1, 2])).to_sql
      actual   = Post.where(author:    Author.where(id: [1, 2])).to_sql

      assert_equal expected, actual
    end

    def test_belongs_to_nested_where
      parent = Comment.new
      parent.id = 1

      expected = Post.where(comments: { parent_id: 1 }).joins(:comments)
      actual   = Post.where(comments: { parent: parent }).joins(:comments)

      assert_equal expected.to_sql, actual.to_sql
    end

    def test_belongs_to_nested_where_with_relation
      author = authors(:david)

      expected = Author.where(id: author).joins(:posts)
      actual   = Author.where(posts: { author_id: Author.where(id: author.id) }).joins(:posts)

      assert_equal expected.to_a, actual.to_a
    end

    def test_polymorphic_shallow_where
      treasure = Treasure.new
      treasure.id = 1

      expected = PriceEstimate.where(estimate_of_type: "Treasure", estimate_of_id: 1)
      actual   = PriceEstimate.where(estimate_of: treasure)

      assert_equal expected.to_sql, actual.to_sql
    end

    def test_where_not_polymorphic_association
      sapphire = treasures(:sapphire)

      all = [treasures(:diamond), sapphire, cars(:honda), sapphire]
      assert_equal all, PriceEstimate.all.sort_by(&:id).map(&:estimate_of)

      actual = PriceEstimate.where.not(estimate_of: sapphire)
      only = PriceEstimate.where(estimate_of: sapphire)

      expected = all - [sapphire]
      assert_equal expected, actual.sort_by(&:id).map(&:estimate_of)
      assert_equal all - expected, only.sort_by(&:id).map(&:estimate_of)
    end

    def test_where_not_polymorphic_id_and_type_as_nand
      sapphire = treasures(:sapphire)

      all = [treasures(:diamond), sapphire, cars(:honda), sapphire]
      assert_equal all, PriceEstimate.all.sort_by(&:id).map(&:estimate_of)

      actual = PriceEstimate.where.not(estimate_of_type: sapphire.class.polymorphic_name, estimate_of_id: sapphire.id)
      only = PriceEstimate.where(estimate_of_type: sapphire.class.polymorphic_name, estimate_of_id: sapphire.id)

      expected = all - [sapphire]
      assert_equal expected, actual.sort_by(&:id).map(&:estimate_of)
      assert_equal all - expected, only.sort_by(&:id).map(&:estimate_of)
    end

    def test_where_not_association_as_nand
      sapphire = treasures(:sapphire)
      treasure = Treasure.create!(name: "my_treasure")
      PriceEstimate.create!(estimate_of: treasure, price: 2, currency: "USD")

      expected = [treasures(:diamond), sapphire, sapphire]
      actual = Treasure.joins(:price_estimates).where.not(price_estimates: { price: 2, currency: "USD" })

      assert_equal expected.sort_by(&:id), actual.sort_by(&:id)
    end

    def test_polymorphic_nested_array_where
      treasure = Treasure.new
      treasure.id = 1
      hidden = HiddenTreasure.new
      hidden.id = 2

      expected = PriceEstimate.where(estimate_of_type: "Treasure", estimate_of_id: [treasure, hidden])
      actual   = PriceEstimate.where(estimate_of: [treasure, hidden])

      assert_equal expected.to_sql, actual.to_sql
    end

    def test_polymorphic_nested_array_where_not
      treasure = treasures(:diamond)
      car = cars(:honda)

      expected = [price_estimates(:sapphire_1), price_estimates(:sapphire_2)]
      actual   = PriceEstimate.where.not(estimate_of: [treasure, car])

      assert_equal expected.sort_by(&:id), actual.sort_by(&:id)
    end

    def test_polymorphic_array_where_with_nil_and_unscope
      relation = PriceEstimate.where(estimate_of: [nil, treasures(:diamond)])

      assert_equal relation.to_sql, relation.unscope(where: :estimate_of_id).to_sql
    end

    def test_polymorphic_array_where_multiple_types
      treasure_1 = treasures(:diamond)
      treasure_2 = treasures(:sapphire)
      car = cars(:honda)

      expected = [price_estimates(:diamond), price_estimates(:sapphire_1), price_estimates(:sapphire_2), price_estimates(:honda)].sort
      actual = PriceEstimate.where(estimate_of: [treasure_1, treasure_2, car]).to_a.sort

      assert_equal expected, actual
    end

    def test_polymorphic_nested_relation_where
      expected = PriceEstimate.where(estimate_of_type: "Treasure", estimate_of_id: Treasure.where(id: [1, 2]))
      actual   = PriceEstimate.where(estimate_of: Treasure.where(id: [1, 2]))

      assert_equal expected.to_sql, actual.to_sql
    end

    def test_inverse_polymorphic_relation_with_an_abstract_declaring_class
      member = MemberWithInheritedSponsor.create!(name: "Concrete member")
      member.create_sponsor!
      other_member = MemberWithInheritedSponsor.create!(name: "Abstract type")
      AliasedSponsor.create!(sponsorable_id: other_member.id, sponsorable_type: AbstractMember.polymorphic_name)

      assert_equal [member], MemberWithInheritedSponsor.where(sponsor: AliasedSponsor.all).to_a
    end

    def test_inverse_polymorphic_relation_with_an_inherited_custom_polymorphic_name
      member = CustomPolymorphicNameMember.create!(name: "Custom polymorphic name")
      member.create_sponsor!
      other_member = AliasedMember.create!(name: "Declaring type")
      other_member.create_sponsor!

      assert_equal [member], CustomPolymorphicNameMember.where(sponsor: AliasedSponsor.all).to_a
    end

    def test_inverse_polymorphic_relation_with_an_sti_origin
      expected = HiddenTreasure.where(id: PriceEstimate.where(estimate_of_type: "Treasure").select(:estimate_of_id))
      actual = HiddenTreasure.where(price_estimates: PriceEstimate.all)

      assert_equal expected.to_sql, actual.to_sql
    end

    def test_inverse_polymorphic_relation_respects_an_aliased_type_condition
      member = AliasedMember.create!(name: "Aliased type condition")
      AliasedSponsor.create!(sponsorable_id: member.id, sponsorable_type: "Other")

      assert_equal [member], AliasedMember.where(sponsor: AliasedSponsor.where(kind: "Other")).to_a
      assert_equal [member], AliasedMember.where(sponsor: AliasedSponsor.where(sponsorable_type: "Other")).to_a
    end

    def test_polymorphic_sti_shallow_where
      treasure = HiddenTreasure.new
      treasure.id = 1

      expected = PriceEstimate.where(estimate_of_type: "Treasure", estimate_of_id: 1)
      actual   = PriceEstimate.where(estimate_of: treasure)

      assert_equal expected.to_sql, actual.to_sql
    end

    def test_polymorphic_nested_where
      thing = Post.new
      thing.id = 1

      expected = Treasure.where(price_estimates: { thing_type: "Post", thing_id: 1 }).joins(:price_estimates)
      actual   = Treasure.where(price_estimates: { thing: thing }).joins(:price_estimates)

      assert_equal expected.to_sql, actual.to_sql
    end

    def test_polymorphic_sti_nested_where
      treasure = HiddenTreasure.new
      treasure.id = 1

      expected = Treasure.where(price_estimates: { estimate_of_type: "Treasure", estimate_of_id: 1 }).joins(:price_estimates)
      actual   = Treasure.where(price_estimates: { estimate_of: treasure }).joins(:price_estimates)

      assert_equal expected.to_sql, actual.to_sql
    end

    def test_decorated_polymorphic_where
      treasure_decorator = Struct.new(:model) do
        def self.method_missing(method, *args, &block)
          Treasure.send(method, *args, &block)
        end

        def is_a?(klass)
          model.is_a?(klass)
        end

        def method_missing(...)
          model.send(...)
        end
      end

      treasure = Treasure.new
      treasure.id = 1
      decorated_treasure = treasure_decorator.new(treasure)

      expected = PriceEstimate.where(estimate_of_type: "Treasure", estimate_of_id: 1)
      actual   = PriceEstimate.where(estimate_of: decorated_treasure)

      assert_equal expected.to_sql, actual.to_sql
    end

    def test_aliased_attribute
      expected = Topic.where(heading: "The First Topic")
      actual   = Topic.where(title: "The First Topic")

      assert_equal expected.to_sql, actual.to_sql
    end

    def test_where_error
      assert_nothing_raised do
        Post.where(id: { "posts.author_id" => 10 }).first
      end
    end

    def test_where_with_table_name
      post = Post.first
      assert_equal post, Post.where(posts: { "id" => post.id }).first
    end

    def test_where_with_table_name_and_empty_hash
      assert_equal 0, Post.where(posts: {}).count
    end

    def test_where_with_table_name_and_empty_array
      assert_equal 0, Post.where(id: []).count
    end

    def test_where_with_empty_hash_and_no_foreign_key
      assert_equal 0, Edge.where(sink: {}).count
    end

    def test_where_with_blank_conditions
      [[], {}, nil, ""].each do |blank|
        assert_equal 4, Edge.where(blank).order("sink_id").to_a.size
      end
    end

    def test_where_with_empty_string_condition_and_values
      edges = Edge.where(sink_id: [2, 3])
      [{}, { sink_id: 1 }, 1].each do |values|
        assert_equal 2, edges.where("", values).count
        assert_equal 2, edges.where(["", values]).count
      end
    end

    def test_where_with_sanitized_string_condition_and_values
      [
        ["sink_id = %s", 2, "sink_id = 2"],
        ["(sink_id = %s)", 2, "(sink_id = 2)"],
        ["sink_id = %s OR sink_id = 4", 2, "sink_id = 2 OR sink_id = 4"],
      ].each do |condition, value, expected|
        edges = Edge.where(sink_id: [2, 3])
        expected_sql = edges.where(expected).to_sql
        [edges.where(condition, value), edges.where([condition, value])].each do |relation|
          assert_equal expected_sql, relation.to_sql
          assert_equal [2], relation.pluck(:sink_id)
        end
      end
    end

    def test_where_with_bound_sql_literal_is_grouped
      condition = Arel.sql("sink_id = ? OR sink_id = ?", 2, 4)
      edges = Edge.where(sink_id: [3, 4])

      assert_equal edges.where("sink_id = ? OR sink_id = ?", 2, 4).to_sql, edges.where(condition).to_sql
      assert_equal [4], Edge.where(condition).where(sink_id: [3, 4]).pluck(:sink_id)
      assert_equal [4], Edge.where(condition).merge(edges).pluck(:sink_id)
    end

    def test_where_with_sql_literal_and_bind_values
      condition = Arel.sql("sink_id = ? OR sink_id = ?")
      edges = Edge.where(sink_id: [3, 4])

      assert_equal edges.where("sink_id = ? OR sink_id = ?", 2, 4).to_sql, edges.where(condition, 2, 4).to_sql
      assert_equal [4], edges.where(condition, 2, 4).pluck(:sink_id)
    end

    def test_where_with_integer_for_string_column
      count = Post.where(title: 0).count
      assert_equal 0, count
    end

    def test_where_with_float_for_string_column
      count = Post.where(title: 0.0).count
      assert_equal 0, count
    end

    def test_where_with_boolean_for_string_column
      count = Post.where(title: false).count
      assert_equal 0, count
    end

    def test_where_with_decimal_for_string_column
      count = Post.where(title: BigDecimal(0)).count
      assert_equal 0, count
    end

    def test_where_with_rational_for_string_column
      count = Post.where(title: Rational(0)).count
      assert_equal 0, count
    end

    def test_where_with_duration_for_string_column
      count = Post.where(title: 0.seconds).count
      assert_equal 0, count
    end

    def test_where_with_integer_for_binary_column
      count = Binary.where(data: 0).count
      assert_equal 0, count
    end

    def test_where_with_emoji_for_binary_column
      Binary.create!(data: "🥦")
      assert Binary.where(data: ["🥦", "🍦"]).to_sql.include?("f09fa5a6")
      assert Binary.where(data: ["🥦", "🍦"]).to_sql.include?("f09f8da6")
    end

    def test_where_on_association_with_custom_primary_key
      author = authors(:david)
      essay = Essay.where(writer: author).first

      assert_equal essays(:david_modest_proposal), essay
    end

    def test_where_on_association_with_custom_primary_key_with_relation
      author = authors(:david)
      essay = Essay.where(writer: Author.where(id: author.id)).first

      assert_equal essays(:david_modest_proposal), essay
    end

    def test_where_on_association_with_relation_performs_subselect_not_two_queries
      author = authors(:david)

      assert_queries_count(1) do
        Essay.where(writer: Author.where(id: author.id)).to_a
      end
    end

    def test_where_on_association_with_custom_primary_key_with_array_of_base
      author = authors(:david)
      essay = Essay.where(writer: [author]).first

      assert_equal essays(:david_modest_proposal), essay
    end

    def test_where_on_association_with_custom_primary_key_with_array_of_ids
      essay = Essay.where(writer: ["David"]).first

      assert_equal essays(:david_modest_proposal), essay
    end

    def test_where_with_relation_on_has_many_association
      essay = essays(:david_modest_proposal)
      author = Author.where(essays: Essay.where(id: essay.id)).first

      assert_equal authors(:david), author
    end

    def test_where_with_relation_on_has_one_association
      author = authors(:david)
      author_address = AuthorAddress.where(author: Author.where(id: author.id)).first
      assert_equal author_addresses(:david_address), author_address
    end

    def test_where_on_association_with_select_relation
      essay = Essay.where(author: Author.where(name: "David").select(:name)).take
      assert_equal essays(:david_modest_proposal), essay
    end

    def test_where_on_association_with_collection_polymorphic_relation
      treasures = Treasure.where(name: ["diamond", "emerald"], price_estimates: PriceEstimate.all)
      assert_equal [treasures(:diamond)], treasures
    end

    def test_where_with_strong_parameters
      author = authors(:david)
      params = ProtectedParams.new(name: author.name)
      assert_raises(ActiveModel::ForbiddenAttributesError) { Author.where(params) }
      assert_equal author, Author.where(params.permit!).first
    end

    def test_merge_where_with_strong_parameters
      author = authors(:david)
      params = ProtectedParams.new(name: author.name)
      assert_raises(ActiveModel::ForbiddenAttributesError) { Author.all.merge(where: [params]) }
      assert_equal author, Author.all.merge(where: [params.permit!]).first
    end

    def test_where_with_large_number
      assert_equal [authors(:bob)], Author.where(id: [3, 9223372036854775808])
      assert_equal [authors(:bob)], Author.where(id: 3..9223372036854775808)
    end

    def test_to_sql_with_large_number
      assert_equal [authors(:bob)], Author.find_by_sql(Author.where(id: [3, 9223372036854775808]).to_sql)
      assert_equal [authors(:bob)], Author.find_by_sql(Author.where(id: 3..9223372036854775808).to_sql)
    end

    def test_where_with_unsupported_arguments
      assert_raises(ArgumentError) { Author.where(42) }
    end

    def test_invert_where
      author = authors(:david)
      posts = author.posts.where.not(id: 1)

      assert_equal 1, posts.invert_where.first.id
    end

    def test_nested_conditional_on_enum
      post = Post.first
      Comment.create!(label: :default, post: post, body: "Nice weather today")
      assert_equal [post], Post.joins(:comments).where(comments: { label: :default, body: "Nice weather today" }).to_a
    end

    def test_where_on_an_explicit_join_alias_casts_values_as_attributes_of_the_model
      parent = comment_with_a_child_labelled_child
      relation = Comment.joins(children: { _as: :kids })

      assert_equal [parent], relation.where(kids: { label: "child" }).to_a
      assert_equal [parent], relation.where(kids: { label: :child }).to_a
      assert_equal [parent], relation.where("kids.label": "child").to_a
      assert_equal [parent], relation.where.not(kids: { label: "default" }).to_a
      assert_empty relation.where(kids: { label: "default" })
    end

    def test_where_on_an_explicit_join_alias_resolves_attribute_aliases
      body = posts(:welcome).body
      expected = Comment.joins(:post).where(posts: { text: body }).order(:id).to_a

      assert_not_empty expected
      assert_equal expected, Comment.joins(post: { _as: :article }).where(article: { text: body }).order(:id).to_a
    end

    def test_having_group_order_select_and_pluck_on_an_explicit_join_alias
      parent = comment_with_a_child_labelled_child
      child = parent.children.first
      relation = Comment.joins(children: { _as: :kids })

      assert_equal({ "child" => 1 }, relation.group(kids: :label).having(kids: { label: "child" }).count)
      assert_equal [parent], relation.order(kids: { label: :desc }).to_a
      assert_equal [parent], relation.order("kids.label" => :desc).to_a
      assert_equal ["child"], relation.select(kids: [:label]).map(&:label)
      assert_equal ["child"], relation.pluck("kids.label")
      assert_equal [["child", child.id]], relation.pluck(kids: [:label, :id])
    end

    def test_where_on_an_explicit_join_alias_before_the_join_raises
      [
        Comment.where(kids: { label: "child" }),
        Comment.where("kids.label": "child"),
        Comment.where.not(kids: { label: "child" }),
        Comment.where.not(kids: { label: "child", id: 1 }),
        Comment.where(kids: { label: "child" }).or(Comment.where(kids: { id: 1 })),
        Comment.group(:id).having(kids: { label: "child" }),
      ].each do |relation|
        relation = relation.joins(children: { _as: :kids })

        error = assert_raises(ArgumentError) { relation.to_sql }
        assert_match(/'kids\.label' was built before 'kids' was joined with `_as`/, error.message)
        assert_raises(ArgumentError) { relation.to_a }
      end
    end

    def test_where_on_the_tables_an_explicit_join_alias_goes_through_casts_values_as_attributes_of_their_models
      comment = ratings(:normal_comment_rating).comment
      comment.update_columns(label: "child")
      expected = Author.joins(:ratings).where(comments: { label: "child" }).to_a
      relation = Author.joins(ratings: { _as: :r })

      assert_equal [comment.post.author], expected
      assert_equal ["r_join_2", "r_join", "r"], relation.arel.join_sources.map { |join| join.left.name }

      assert_equal expected, relation.where(r_join: { label: "child" }).to_a
      assert_equal expected, relation.where("r_join.label": :child).to_a
      assert_equal expected, relation.where(r_join: { label: "child" }, r_join_2: { text: comment.post.body }).to_a
      assert_empty relation.where(r_join: { label: "child" }).where.not(r_join_2: { text: comment.post.body })
      assert_equal ["child"], relation.where(r_join: { id: comment.id }).pluck("r_join.label")
      assert_equal relation.to_sql, relation.where(r_join: { label: "child" }).unscope(where: "r_join.label").to_sql
    end

    def test_where_on_the_tables_an_explicit_join_alias_goes_through_before_the_join_raises
      [
        Author.where(r_join: { label: "child" }),
        Author.where.not("r_join.label": "child"),
        Author.group(:id).having(r_join: { label: "child" }),
      ].each do |relation|
        relation = relation.joins(ratings: { _as: :r })

        error = assert_raises(ArgumentError) { relation.to_sql }
        assert_match(/'r_join\.label' was built before 'r_join' was joined with `_as`/, error.message)
      end

      error = assert_raises(ArgumentError) do
        Author.where(r_join_2: { text: "hello" }).joins(ratings: { _as: :r }).to_sql
      end
      assert_match(/'r_join_2\.text' was built before 'r_join_2' was joined with `_as`/, error.message)
    end

    def test_having_group_order_select_and_pluck_on_the_tables_an_explicit_join_alias_goes_through
      comment = ratings(:normal_comment_rating).comment
      comment.update_columns(label: "child")
      relation = Author.joins(ratings: { _as: :r })
      rated = relation.where(r_join: { id: comment.id })

      assert_equal({ "child" => 1 }, relation.group(r_join: :label).having(r_join: { label: "child" }).count)
      assert_equal comment.post.author, relation.order(r_join: { label: :desc }).first
      assert_equal comment.post.author, relation.order("r_join.label" => :desc).first
      assert_equal [comment.post.title], rated.select(r_join_2: [:title]).map(&:title)
      assert_equal [["child", comment.post_id]], rated.pluck(r_join: [:label, :post_id])
    end

    def test_rewhere_and_unscope_where_on_the_tables_an_explicit_join_alias_goes_through
      relation = Author.joins(ratings: { _as: :r })
      conditions = relation.where(r_join: { label: "child" })

      assert_equal relation.where(r_join: { label: "default" }).to_sql,
        conditions.rewhere(r_join: { label: "default" }).to_sql
      assert_equal relation.to_sql, conditions.unscope(where: { r_join: :label }).to_sql
    end

    def test_arel_and_string_conditions_on_an_explicit_join_alias_before_the_join_are_used_as_written
      parent = comment_with_a_child_labelled_child
      kids = Arel::Table.new(name: "kids")

      assert_equal [parent], Comment.where(kids[:label].eq(1)).joins(children: { _as: :kids }).to_a
      assert_equal [parent], Comment.where("kids.label = 1").joins(children: { _as: :kids }).to_a
    end

    def test_order_and_select_on_an_explicit_join_alias_before_the_join_are_used_as_written
      parent = comment_with_a_child_labelled_child
      relation = Comment.order("kids.id").select("comments.*", kids: [:label]).joins(children: { _as: :kids })

      assert_equal [parent], relation.to_a
    end

    def test_rewhere_on_an_explicit_join_alias
      relation = Post.joins(author: { _as: :writer }).where(writer: { name: "David" })

      assert_equal Post.where(author_id: authors(:mary).id).order(:id).to_a,
        relation.rewhere(writer: { name: "Mary" }).order(:id).to_a
    end

    def test_or_on_an_explicit_join_alias
      relation = Post.joins(author: { _as: :writer })
      david_or_mary = relation.where(writer: { name: "David" }).or(relation.where(writer: { name: "Mary" }))

      assert_equal Post.where(author_id: [authors(:david).id, authors(:mary).id]).order(:id).to_a,
        david_or_mary.order(:id).to_a
    end

    def test_unscope_where_on_an_explicit_join_alias
      relation = Post.joins(author: { _as: :writer })
      conditions = relation.where(writer: { name: "David" }, type: "SpecialPost")

      assert_equal relation.where(type: "SpecialPost").to_sql, conditions.unscope(where: "writer.name").to_sql
      assert_equal relation.where(type: "SpecialPost").to_sql, conditions.unscope(where: { writer: :name }).to_sql
    end

    private
      def comment_with_a_child_labelled_child
        child = Comment.where.not(parent_id: nil).sole
        child.update_columns(label: "child")
        child.parent
      end
  end
end
