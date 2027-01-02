# frozen_string_literal: true

require "cases/helper"
require "models/topic"
require "models/bulb"
require "models/person"
require "models/car"
require "models/aircraft"
require "models/author"
require "models/wheel"
require "models/engine"
require "models/tire"
require "models/reply"
require "models/category"
require "models/categorization"
require "models/dog"
require "models/dog_lover"
require "models/friendship"
require "models/subscriber"
require "models/subscription"
require "models/book"
require "models/scoped_counter_cache_topic"
require "models/scoped_counter_cache_child"
require "models/cpk"
require "models/post"
require "models/tag"
require "models/tagging"
require "active_support/core_ext/enumerable"
require "active_support/testing/ractors_assertions"

class CounterCacheTest < ActiveRecord::TestCase
  include ActiveSupport::Testing::RactorsAssertions

  fixtures :topics, :categories, :categorizations, :cars, :dogs, :dog_lovers, :people, :friendships, :subscribers, :subscriptions, :books,
    :cpk_orders, :cpk_books, :posts, :tags, :taggings

  class ::SpecialTopic < ::Topic
    has_many :special_replies, foreign_key: "parent_id"
    has_many :lightweight_special_replies, -> { select("topics.id, topics.title") }, foreign_key: "parent_id", class_name: "SpecialReply"
  end

  class ::SpecialReply < ::Reply
    belongs_to :special_topic, foreign_key: "parent_id", counter_cache: "replies_count"
  end

  module Namespaced
    class Category < ActiveRecord::Base
      self.table_name = "categories"

      has_many :categorizations
      has_many :authors, through: :categorizations, counter_cache: :categorizations_count
    end

    class Categorization < ActiveRecord::Base
      self.table_name = "categorizations"

      belongs_to :category, counter_cache: true
      belongs_to :author
      belongs_to :post, counter_cache: :tags_count
      belongs_to :top_level_category, class_name: "::Category", counter_cache: :top_level_count
      belongs_to :category_defined_later, class_name: "CategoryDefinedLater", counter_cache: true
    end

    class Post < ActiveRecord::Base
      self.table_name = "posts"
    end
  end

  class ::CategoryDefinedLater < ActiveRecord::Base
    self.table_name = "categories"
  end

  setup do
    @topic = Topic.find(1)
  end

  test "update counters uses only all-query default scopes" do
    assert_difference -> { @topic.reload.replies_count } do
      ScopedCounterCacheTopic.update_counters(@topic.id, replies_count: 1)
    end
  end

  test "reset counters uses only all-query default scopes" do
    @topic.update_columns(replies_count: 0)
    ScopedCounterCacheTopic.reset_counters(@topic.id, :replies)

    assert_equal 1, @topic.reload.replies_count
  end

  test "belongs_to counter cache uses only all-query default scopes" do
    assert_difference -> { @topic.reload.replies_count } do
      ScopedCounterCacheChild.create!(title: "Counter cache child", parent_id: @topic.id, approved: true)
    end
  end

  test "increment counter" do
    assert_difference "@topic.reload.replies_count" do
      Topic.increment_counter(:replies_count, @topic.id)
    end
  end

  test "increment counter by specific amount" do
    assert_difference -> { @topic.reload.replies_count }, +2 do
      Topic.increment_counter(:replies_count, @topic.id, by: 2)
    end
  end

  test "increment counter for cpk model" do
    order = Cpk::Order.first
    assert_difference -> { order.reload.books_count } do
      Cpk::Order.increment_counter(:books_count, order.id)
    end
  end

  test "increment counter for multiple cpk model records" do
    order1, order2 = Cpk::Order.first(2)
    assert_difference [-> { order1.reload.books_count }, -> { order2.reload.books_count }] do
      Cpk::Order.increment_counter(:books_count, [order1.id, order2.id])
    end
  end

  test "decrement counter" do
    assert_difference "@topic.reload.replies_count", -1 do
      Topic.decrement_counter(:replies_count, @topic.id)
    end
  end

  test "decrement counter by specific amount" do
    assert_difference "@topic.reload.replies_count", -2 do
      Topic.decrement_counter(:replies_count, @topic.id, by: 2)
    end
  end

  test "decrement counter for cpk model" do
    order = Cpk::Order.first
    assert_difference -> { order.reload.books_count }, -1 do
      Cpk::Order.decrement_counter(:books_count, order.id)
    end
  end

  test "reset counters" do
    # throw the count off by 1
    Topic.increment_counter(:replies_count, @topic.id)

    # check that it gets reset
    assert_difference "@topic.reload.replies_count", -1 do
      Topic.reset_counters(@topic.id, :replies)
    end
  end

  test "reset counters by counter name" do
    # throw the count off by 1
    Topic.increment_counter(:replies_count, @topic.id)

    # check that it gets reset
    assert_difference "@topic.reload.replies_count", -1 do
      Topic.reset_counters(@topic.id, :replies_count)
    end
  end

  test "reset counters for multiple records" do
    t1, t2 = topics(:first, :second)
    Topic.increment_counter(:replies_count, [t1.id, t2.id])

    assert_difference ["t1.reload.replies_count", "t2.reload.replies_count"], -1 do
      Topic.reset_counters([t1.id, t2.id], :replies_count)
    end
  end

  test "reset multiple counters" do
    Topic.update_counters @topic.id, replies_count: 1, unique_replies_count: 1
    assert_difference ["@topic.reload.replies_count", "@topic.reload.unique_replies_count"], -1 do
      Topic.reset_counters(@topic.id, :replies, :unique_replies)
    end
  end

  test "reset counters with string argument" do
    Topic.increment_counter("replies_count", @topic.id)

    assert_difference "@topic.reload.replies_count", -1 do
      Topic.reset_counters(@topic.id, "replies")
    end
  end

  test "reset counters with string id" do
    assert @topic.replies_count > 0, "Must have replies"
    Topic.increment_counter("replies_count", @topic.id)

    assert_difference "@topic.reload.replies_count", -1 do
      Topic.reset_counters(@topic.id.to_s, :replies)
    end
  end

  test "reset counters with modularized and camelized classnames" do
    special = SpecialTopic.create!(title: "Special")
    SpecialTopic.increment_counter(:replies_count, special.id)

    assert_difference "special.reload.replies_count", -1 do
      SpecialTopic.reset_counters(special.id, :special_replies)
    end
  end

  test "reset counter with belongs_to which has class_name" do
    car = cars(:honda)
    assert_nothing_raised do
      Car.reset_counters(car.id, :engines)
    end
    assert_nothing_raised do
      Car.reset_counters(car.id, :wheels)
    end
  end

  test "reset the right counter if two have the same class_name" do
    david = dog_lovers(:david)

    DogLover.increment_counter(:bred_dogs_count, david.id)
    DogLover.increment_counter(:trained_dogs_count, david.id)

    assert_difference "david.reload.bred_dogs_count", -1 do
      DogLover.reset_counters(david.id, :bred_dogs)
    end
    assert_difference "david.reload.trained_dogs_count", -1 do
      DogLover.reset_counters(david.id, :trained_dogs)
    end
  end

  test "reset counter skips query for correct counter" do
    Topic.reset_counters(@topic.id, :replies_count)

    # SELECT "topics".* FROM "topics" WHERE "topics"."id" = ? LIMIT ?
    # SELECT COUNT(*) FROM "topics" WHERE "topics"."type" IN (?, ?, ?, ?, ?) AND "topics"."parent_id" = ?
    assert_queries_count(2) do
      Topic.reset_counters(@topic.id, :replies_count)
    end
  end

  test "reset counter performs query for correct counter with touch: true" do
    Topic.reset_counters(@topic.id, :replies_count)

    # SELECT COUNT(*) FROM "topics" WHERE "topics"."type" IN (?, ?, ?, ?, ?) AND "topics"."parent_id" = ?
    # UPDATE "topics" SET "updated_at" = ? WHERE "topics"."id" = ?
    assert_queries_count(2) do
      Topic.reset_counters(@topic.id, :replies_count, touch: true)
    end
  end

  test "reset counters for cpk model" do
    order = Cpk::Order.first
    # throw the count off by 1
    Cpk::Order.increment_counter(:books_count, order.id)

    # check that it gets reset
    assert_difference -> { order.reload.books_count }, -1 do
      Cpk::Order.reset_counters(order.id, :books)
    end
  end

  test "belongs_to counter cache is maintained on create/update/destroy for cpk model" do
    order1 = Cpk::Order.create!(id: [9999, 10001], status: "open")
    order2 = Cpk::Order.create!(id: [9999, 10002], status: "open")

    book = nil
    assert_difference -> { order1.reload.books_count }, 1 do
      book = Cpk::Book.create!(id: [9999, 10001], title: "Book", order: order1)
    end

    assert_difference(
      { -> { order1.reload.books_count } => -1,
        -> { order2.reload.books_count } => 1 }
    ) do
      book.update!(order: order2)
    end

    assert_difference -> { order2.reload.books_count }, -1 do
      book.destroy!
    end
  end

  test "belongs_to counter cache with touch updates the parent timestamp in memory" do
    topic = topics(:first)
    topic.update_columns(updated_at: 5.minutes.ago, replies_count: 0)
    previous_updated_at = topic.updated_at

    Reply.create!(topic_with_primary_key: topic)

    assert_equal 1, topic.replies_count
    assert_operator previous_updated_at, :<, topic.updated_at
    assert_equal Topic.find(topic.id).updated_at, topic.updated_at
  end

  test "belongs_to counter cache is maintained when composite foreign key is manually set" do
    author = Cpk::Author.create!(name: "author")
    book = Cpk::Book.create!(id: [author.id, 9999], title: "Book")
    assert_nil book.shop_id
    assert_nil book.order_id

    order = Cpk::Order.create!(id: [1, 200], status: "open")

    assert_difference -> { order.reload.books_count }, 1 do
      book.update!(order: order)
    end
  end

  test "reset counters for cpk model with string ids" do
    order = cpk_orders(:cpk_book_order_1)
    assert order.books_count > 0, "Must have books"

    Cpk::Order.increment_counter(:books_count, order.id)

    # check that it gets reset
    assert_difference -> { order.reload.books_count }, -1 do
      string_id = order.id.map(&:to_s)
      Cpk::Order.reset_counters(string_id, :books)
    end
  end

  test "update counter with initial null value" do
    category = categories(:general)
    assert_equal 2, category.categorizations.count
    assert_nil category.categorizations_count

    Category.update_counters(category.id, categorizations_count: category.categorizations.count)
    assert_equal 2, category.reload.categorizations_count
  end

  test "update counter for decrement" do
    assert_difference "@topic.reload.replies_count", -3 do
      Topic.update_counters(@topic.id, replies_count: -3)
    end
  end

  test "update counters of multiple records" do
    t1, t2 = topics(:first, :second)

    assert_difference ["t1.reload.replies_count", "t2.reload.replies_count"], 2 do
      Topic.update_counters([t1.id, t2.id], replies_count: 2)
    end
  end

  test "update multiple counters" do
    assert_difference ["@topic.reload.replies_count", "@topic.reload.unique_replies_count"], 2 do
      Topic.update_counters @topic.id, replies_count: 2, unique_replies_count: 2
    end
  end

  test "update counter for decrement for cpk model" do
    order = Cpk::Order.first
    assert_difference -> { order.reload.books_count }, -3 do
      Cpk::Order.update_counters(order.id, books_count: -3)
    end
  end

  test "update other counters on parent destroy" do
    david, joanna = dog_lovers(:david, :joanna)
    _ = joanna # squelch a warning

    assert_difference "joanna.reload.dogs_count", -1 do
      david.destroy
    end
  end

  class CarWithOneEngine < ActiveRecord::Base
    self.table_name = "cars"

    has_one :engine, class_name: "ReplaceableEngine", foreign_key: :car_id, inverse_of: :car, dependent: :destroy
  end

  class ReplaceableEngine < ActiveRecord::Base
    self.table_name = "engines"

    belongs_to :car, class_name: "CarWithOneEngine", counter_cache: :engines_count

    attr_reader :destroyed_by
    before_destroy { @destroyed_by = destroyed_by_association&.name }
  end

  test "assigning another dependent has_one record decrements the counter cache" do
    car = CarWithOneEngine.create!
    engine = car.create_engine!

    car.engine = ReplaceableEngine.new

    assert_predicate engine, :destroyed?
    assert_equal :engine, engine.destroyed_by
    assert_equal 1, car.engines_count
    assert_equal 1, car.reload.engines_count
  end

  test "building another dependent has_one record decrements the counter cache" do
    car = CarWithOneEngine.create!
    car.create_engine!

    car.build_engine

    assert_equal 0, car.engines_count
    assert_equal 0, car.reload.engines_count
  end

  test "creating another dependent has_one record decrements the counter cache" do
    car = CarWithOneEngine.create!
    car.create_engine!

    car.create_engine!

    assert_equal 1, car.engines_count
    assert_equal 1, car.reload.engines_count
  end

  test "removing a dependent has_one record decrements the counter cache" do
    car = CarWithOneEngine.create!
    car.create_engine!

    car.engine = nil

    assert_equal 0, car.engines_count
    assert_equal 0, car.reload.engines_count
  end

  test "destroying the owner of a dependent has_one record does not update the counter cache" do
    car = CarWithOneEngine.create!
    engine = car.create_engine!

    assert_no_queries_match(/UPDATE/) { car.destroy! }

    assert_predicate engine, :destroyed?
    assert_equal 1, car.engines_count
  end

  class CarWithDeletedEngine < ActiveRecord::Base
    self.table_name = "cars"

    with_options foreign_key: :car_id, dependent: :delete do
      has_one :engine, class_name: "DeletedEngine", inverse_of: :car
      has_one :engine_with_aliased_key, class_name: "DeletedEngine", foreign_key: :vehicle_id, inverse_of: :car
      has_one :engine_deleted_by_destroy, inverse_of: :car
      has_one :uncounted_engine
    end
  end

  class DeletedEngine < ActiveRecord::Base
    self.table_name = "engines"

    alias_attribute :vehicle_id, :car_id
    belongs_to :car, class_name: "CarWithDeletedEngine", counter_cache: :engines_count
  end

  class EngineDeletedByDestroy < DeletedEngine
    def delete
      destroy
    end
  end

  class UncountedEngine < ActiveRecord::Base
    self.table_name = "engines"
  end

  test "assigning another has_one record with dependent delete decrements the counter cache" do
    car = CarWithDeletedEngine.create!
    engine = car.create_engine!

    car.engine = DeletedEngine.new

    assert_predicate engine, :destroyed?
    assert_equal 1, car.engines_count
    assert_equal 1, car.reload.engines_count
  end

  test "building another has_one record with dependent delete decrements the counter cache" do
    car = CarWithDeletedEngine.create!
    car.create_engine!

    car.build_engine

    assert_equal 0, car.engines_count
    assert_equal 0, car.reload.engines_count
  end

  test "creating another has_one record with dependent delete decrements the counter cache" do
    car = CarWithDeletedEngine.create!
    car.create_engine!

    car.create_engine!

    assert_equal 1, car.engines_count
    assert_equal 1, car.reload.engines_count
  end

  test "removing a has_one record with dependent delete decrements the counter cache" do
    car = CarWithDeletedEngine.create!
    car.create_engine!

    car.engine = nil

    assert_equal 0, car.engines_count
    assert_equal 0, car.reload.engines_count
  end

  test "removing a has_one record whose row is already gone does not decrement the counter cache" do
    car = CarWithDeletedEngine.create!
    engine = car.create_engine!
    DeletedEngine.where(id: engine.id).delete_all

    car.engine = nil

    assert_equal 1, car.engines_count
    assert_equal 1, car.reload.engines_count
  end

  test "removing a has_one record with an aliased foreign key decrements the counter cache" do
    car = CarWithDeletedEngine.create!
    car.create_engine_with_aliased_key!

    car.engine_with_aliased_key = nil

    assert_equal 0, car.engines_count
    assert_equal 0, car.reload.engines_count
  end

  test "removing a has_one record whose delete calls destroy decrements the counter cache once" do
    car = CarWithDeletedEngine.create!
    car.create_engine_deleted_by_destroy!

    car.engine_deleted_by_destroy = nil

    assert_equal 0, car.engines_count
    assert_equal 0, car.reload.engines_count
  end

  test "building another has_one record keeps the old one when its counter cache can't be decremented" do
    car = CarWithDeletedEngine.create!
    engine = car.create_engine!
    car.delete

    assert_raises(ActiveRecord::ActiveRecordError) { car.build_engine }

    assert_predicate engine, :persisted?
    assert DeletedEngine.exists?(engine.id)
  end

  test "building another has_one record with dependent delete and no counter cache only deletes the old one" do
    car = CarWithDeletedEngine.create!
    car.create_uncounted_engine!

    assert_queries_count(1) { car.build_uncounted_engine }
  end

  test "destroying the owner of a has_one record with dependent delete does not update the counter cache" do
    car = CarWithDeletedEngine.create!
    engine = car.create_engine!

    assert_no_queries_match(/UPDATE/) { car.destroy! }

    assert_predicate engine, :destroyed?
    assert_equal 1, car.engines_count
  end

  test "counter cache after a rolled back dependent destroy" do
    car = cars(:honda)
    car.engines.create!
    engine = car.reload.engines.to_a.first

    Car.transaction do
      car.destroy!
      raise ActiveRecord::Rollback
    end

    assert_predicate engine, :persisted?
    engine.destroy!
    assert_equal 0, car.engines.count
    assert_equal 0, car.reload.engines_count
  end
  uses_transaction :test_counter_cache_after_a_rolled_back_dependent_destroy

  test "counter cache for an unvisited sibling after a dependent destroy fails" do
    car = cars(:honda)
    2.times { car.engines.create! }
    first, second = car.reload.engines.to_a
    first.readonly!

    assert_raises(ActiveRecord::ReadOnlyRecord) { car.destroy! }

    second.destroy!
    assert_equal 1, car.engines.count
    assert_equal 1, car.reload.engines_count
  end

  test "destroying a duplicate of a dependently destroyed record decrements the new parent's counter cache" do
    car, other_car = cars(:honda, :zyke)
    car.engines.create!
    engine = car.reload.engines.to_a.first
    car.destroy!
    assert_equal :engines, engine.destroyed_by_association.name

    copy = engine.dup
    copy.update!(my_car: other_car)
    assert_equal 1, other_car.reload.engines_count

    copy.destroy!
    assert_equal 0, other_car.engines.count
    assert_equal 0, other_car.reload.engines_count
  end

  test "duplicating a record does not copy its counter cache" do
    topic = topics(:first)
    assert_equal 1, topic.replies_count

    [true, false].each do |partial_inserts|
      Topic.with(partial_inserts: partial_inserts) do
        copy = topic.dup
        assert_equal 0, copy.replies_count
        assert_not_predicate copy, :replies_count_changed?

        copy.save!
        assert_equal 0, copy.reload.replies.size

        copy = topic.dup
        copy.replies.build(title: "re: first", content: "reply")
        copy.save!
        assert_equal 1, copy.reload.replies_count

        copy = topic.dup
        copy.update!(replies_count: 5)
        assert_equal 5, copy.reload.replies_count
      end
    end

    assert_equal 1, topic.reload.replies_count
  end

  test "duplicating a record does not copy its polymorphic counter cache" do
    post = posts(:welcome)
    assert_equal 1, post.tags_count

    copy = post.dup
    copy.tags = [tags(:misc)]
    copy.save!
    assert_equal 1, copy.reload.tags_count
  end

  test "reset the right counter if two have the same foreign key" do
    michael = people(:michael)
    assert_nothing_raised do
      Person.reset_counters(michael.id, :friends_too)
    end
  end

  test "reset counter of has_many :through association" do
    subscriber = subscribers("second")
    Subscriber.reset_counters(subscriber.id, "books")
    Subscriber.increment_counter("books_count", subscriber.id)

    assert_difference "subscriber.reload.books_count", -1 do
      Subscriber.reset_counters(subscriber.id, "books")
    end
  end

  test "the passed symbol needs to be an association name or counter name" do
    e = assert_raises(ArgumentError) do
      Topic.reset_counters(@topic.id, :undefined_count)
    end
    assert_equal "'Topic' has no association called 'undefined_count'", e.message
  end

  test "reset counter works with select declared on association" do
    special = SpecialTopic.create!(title: "Special")
    SpecialTopic.increment_counter(:replies_count, special.id)

    assert_difference "special.reload.replies_count", -1 do
      SpecialTopic.reset_counters(special.id, :lightweight_special_replies)
    end
  end

  test "counters are updated both in memory and in the database on create" do
    car = Car.new(engines_count: 0)
    car.engines = [Engine.new, Engine.new]
    car.save!

    assert_equal 2, car.engines_count
    assert_equal 2, car.reload.engines_count
  end

  test "counter caches are updated in memory when the default value is nil" do
    car = Car.new(engines_count: nil)
    car.engines = [Engine.new, Engine.new]
    car.save!

    assert_equal 2, car.engines_count
    assert_equal 2, car.reload.engines_count
  end

  test "update counters in a polymorphic relationship" do
    aircraft = Aircraft.create!

    assert_difference "aircraft.reload.wheels_count" do
      aircraft.wheels << Wheel.create!
    end

    assert_difference "aircraft.reload.wheels_count", -1 do
      aircraft.wheels.first.destroy
    end
  end

  test "removing association updates counter" do
    michael = people(:michael)
    car = cars(:honda)

    assert_difference -> { michael.reload.cars_count }, -1 do
      car.destroy
    end
  end

  test "polymorphic counter cache is decremented through an aliased foreign type" do
    model = Class.new(ActiveRecord::Base) do
      self.table_name = "comments"

      def self.name; "AliasedTypeComment"; end

      alias_attribute :target_kind, :author_type
      belongs_to :target,
        polymorphic: true,
        foreign_key: :author_id,
        foreign_type: :target_kind,
        counter_cache: :legacy_comments_count,
        optional: true
    end
    target = Post.create!(title: "Aliased type", body: "Aliased type")
    target.update_column(:legacy_comments_count, 1)
    model.create!(post_id: target.id, body: "Aliased type comment").update_columns(
      author_id: target.id,
      author_type: Post.polymorphic_name
    )
    comment = model.find_by!(body: "Aliased type comment")

    comment.author_id = nil
    comment.save!

    assert_equal 0, target.reload.legacy_comments_count
  end

  test "counter cache of the previous target is decremented through a foreign key alias remapped by a subclass" do
    model = Class.new(ActiveRecord::Base) do
      self.table_name = "comments"
      self.inheritance_column = nil

      def self.name; "AliasedKeyComment"; end

      alias_attribute :post_key, :post_id
      belongs_to :keyed_post,
        class_name: "Post",
        foreign_key: :post_key,
        counter_cache: :legacy_comments_count,
        optional: true
    end
    remapped_model = Class.new(model) do
      def self.name; "RemappedKeyComment"; end

      alias_attribute :post_key, :author_id
    end
    decoy = Post.create!(title: "Decoy", body: "Decoy")
    original = Post.create!(title: "Original", body: "Original")
    replacement = Post.create!(title: "Replacement", body: "Replacement")
    comment = remapped_model.create!(post_id: decoy.id, keyed_post: original, body: "Counted comment")
    assert_equal 1, original.reload.legacy_comments_count

    comment.update!(keyed_post: replacement)

    assert_equal 0, original.reload.legacy_comments_count
    assert_equal 1, replacement.reload.legacy_comments_count
    assert_equal 0, decoy.reload.legacy_comments_count
  end

  test "counter cache is not decremented through a partial composite foreign key" do
    model = Class.new(ActiveRecord::Base) do
      self.table_name = "sponsors"

      def self.name; "CompositeCounterSponsor"; end

      belongs_to :post,
        foreign_key: [:club_id, :sponsorable_id],
        primary_key: [:author_id, :id],
        counter_cache: :legacy_comments_count,
        optional: true
    end
    unrelated = Post.create!(author_id: nil, title: "Unrelated", body: "Unrelated")
    post = Post.create!(author_id: 9_000_001, title: "Composite counter", body: "Composite counter")
    reference = model.create!(club_id: nil, sponsorable_id: unrelated.id)
    unrelated.update_column(:legacy_comments_count, 1)

    reference.update!(club_id: post.author_id, sponsorable_id: post.id)

    assert_equal 1, unrelated.reload.legacy_comments_count
    assert_equal 1, post.reload.legacy_comments_count
  end

  test "update counters doesn't touch timestamps by default" do
    @topic.update_column :updated_at, 5.minutes.ago
    previously_updated_at = @topic.updated_at

    Topic.update_counters(@topic.id, replies_count: -1)

    assert_equal previously_updated_at, @topic.updated_at
  end

  test "update counters doesn't touch timestamps with touch: []" do
    @topic.update_column :updated_at, 5.minutes.ago
    previously_updated_at = @topic.updated_at

    Topic.update_counters(@topic.id, replies_count: -1, touch: [])

    assert_equal previously_updated_at, @topic.updated_at
  end

  test "update counters with touch: true" do
    assert_touching @topic, :updated_at do
      Topic.update_counters(@topic.id, replies_count: -1, touch: true)
    end
  end

  test "update counters of multiple records with touch: true" do
    t1, t2 = topics(:first, :second)

    assert_touching t1, :updated_at do
      assert_difference ["t1.reload.replies_count", "t2.reload.replies_count"], 2 do
        Topic.update_counters([t1.id, t2.id], replies_count: 2, touch: true)
      end
    end
  end

  test "update multiple counters with touch: true" do
    assert_touching @topic, :updated_at do
      Topic.update_counters(@topic.id, replies_count: 2, unique_replies_count: 2, touch: true)
    end
  end

  test "reset counters with touch: true" do
    assert_touching @topic, :updated_at do
      Topic.reset_counters(@topic.id, :replies, touch: true)
    end
  end

  test "reset multiple counters with touch: true" do
    assert_touching @topic, :updated_at do
      Topic.update_counters(@topic.id, replies_count: 1, unique_replies_count: 1)
      Topic.reset_counters(@topic.id, :replies, :unique_replies, touch: { time: Time.now.utc })
    end
  end

  test "update counters doesn't modify the touch option" do
    touch = [:written_on, { time: Time.utc(2021, 1, 1) }].freeze

    Topic.update_counters(@topic.id, replies_count: 1, touch: touch)

    assert_equal Time.utc(2021, 1, 1), @topic.reload.updated_at
    assert_equal Time.utc(2021, 1, 1), @topic.written_on
  end

  test "reset counters doesn't modify the touch option" do
    touch = [:written_on, { time: Time.utc(2021, 1, 1) }].freeze

    Topic.reset_counters(@topic.id, :replies, touch: touch)

    assert_equal Time.utc(2021, 1, 1), @topic.reload.updated_at
    assert_equal Time.utc(2021, 1, 1), @topic.written_on
  end

  test "increment counters with touch: true" do
    assert_touching @topic, :updated_at do
      Topic.increment_counter(:replies_count, @topic.id, touch: true)
    end
  end

  test "decrement counters with touch: true" do
    assert_touching @topic, :updated_at do
      Topic.decrement_counter(:replies_count, @topic.id, touch: true)
    end
  end

  test "update counters with touch: :written_on" do
    assert_touching @topic, :updated_at, :written_on do
      Topic.update_counters(@topic.id, replies_count: -1, touch: :written_on)
    end
  end

  test "update multiple counters with touch: :written_on" do
    assert_touching @topic, :updated_at, :written_on do
      Topic.update_counters(@topic.id, replies_count: 2, unique_replies_count: 2, touch: :written_on)
    end
  end

  test "reset counters with touch: :written_on" do
    assert_touching @topic, :updated_at, :written_on do
      Topic.reset_counters(@topic.id, :replies, touch: :written_on)
    end
  end

  test "reset multiple counters with touch: :written_on" do
    assert_touching @topic, :updated_at, :written_on do
      Topic.update_counters(@topic.id, replies_count: 1, unique_replies_count: 1)
      Topic.reset_counters(@topic.id, :replies, :unique_replies, touch: :written_on)
    end
  end

  test "increment counters with touch: :written_on" do
    assert_touching @topic, :updated_at, :written_on do
      Topic.increment_counter(:replies_count, @topic.id, touch: :written_on)
    end
  end

  test "decrement counters with touch: :written_on" do
    assert_touching @topic, :updated_at, :written_on do
      Topic.decrement_counter(:replies_count, @topic.id, touch: :written_on)
    end
  end

  test "update counters with touch: %i( updated_at written_on )" do
    assert_touching @topic, :updated_at, :written_on do
      Topic.update_counters(@topic.id, replies_count: -1, touch: %i( updated_at written_on ))
    end
  end

  test "update multiple counters with touch: %i( updated_at written_on )" do
    assert_touching @topic, :updated_at, :written_on do
      Topic.update_counters(@topic.id, replies_count: 2, unique_replies_count: 2, touch: %i( updated_at written_on ))
    end
  end

  test "reset counters with touch: %i( updated_at written_on )" do
    assert_touching @topic, :updated_at, :written_on do
      Topic.reset_counters(@topic.id, :replies, touch: %i( updated_at written_on ))
    end
  end

  test "reset multiple counters with touch: %i( updated_at written_on )" do
    assert_touching @topic, :updated_at, :written_on do
      Topic.update_counters(@topic.id, replies_count: 1, unique_replies_count: 1)
      Topic.reset_counters(@topic.id, :replies, :unique_replies, touch: %i( updated_at written_on ))
    end
  end

  test "increment counters with touch: %i( updated_at written_on )" do
    assert_touching @topic, :updated_at, :written_on do
      Topic.increment_counter(:replies_count, @topic.id, touch: %i( updated_at written_on ))
    end
  end

  test "decrement counters with touch: %i( updated_at written_on )" do
    assert_touching @topic, :updated_at, :written_on do
      Topic.decrement_counter(:replies_count, @topic.id, touch: %i( updated_at written_on ))
    end
  end

  test "counter_cache_column?" do
    assert Person.counter_cache_column?("cars_count")
    assert_not Car.counter_cache_column?("cars_count")
  end

  test "counter_cache_column? with a namespaced association" do
    assert Namespaced::Category.counter_cache_column?("categorizations_count")
    assert_not Namespaced::Categorization.counter_cache_column?("categorizations_count")
    assert ::Category.counter_cache_column?("top_level_count")
  end

  test "counter_cache_column? with a class defined after the association" do
    assert CategoryDefinedLater.counter_cache_column?("categorizations_count")
  end

  test "counter cache does not keep an association from finding a class defined later" do
    assert_equal Namespaced::Post, Namespaced::Categorization.reflect_on_association(:post).klass
  end

  test "namespaced counter cache is not written like other attributes" do
    [true, false].each do |partial_inserts|
      Namespaced::Category.with(partial_inserts: partial_inserts) do
        category = Namespaced::Category.create!(name: "New", authors: [Author.create!(name: "David")])
        assert_equal 1, category.reload.categorizations_count

        category.update!(categorizations_count: 7)
        assert_equal 1, category.reload.categorizations_count

        copy = category.dup
        copy.save!
        assert_equal 0, copy.reload.categorizations_count.to_i
      end
    end
  end

  test "counter_cache_column? with a polymorphic association" do
    assert Post.counter_cache_column?("tags_count")
    assert_not Tagging.counter_cache_column?("tags_count")
  end

  test "saving a stale record does not overwrite its polymorphic counter cache" do
    Post.with(partial_updates: false) do
      post = Post.create!(title: "Tagged", body: "Body")
      stale_post = Post.find(post.id)
      Tagging.create!(taggable: post, tag: Tag.create!(name: "New"))

      stale_post.update!(title: "Updated")
      assert_equal 1, post.reload.tags_count
    end
  end

  test "partial inserts false preserves explicitly assigned counter cache value" do
    original_partial_inserts = ActiveRecord::Base.partial_inserts
    ActiveRecord::Base.partial_inserts = false

    category = Category.create!(name: "Explicit counter", categorizations_count: 5)

    assert_equal 5, category.reload.categorizations_count
  ensure
    ActiveRecord::Base.partial_inserts = original_partial_inserts
  end

  test "inactive counter cache" do
    car = Car.new
    car.bulbs = [Bulb.new, Bulb.new]
    car.save!

    assert_equal 2, car.bulbs_count
    car.reload

    assert_queries_count(5) do
      assert_equal 2, car.bulbs.size
      assert_equal 2, car.bulbs.count
      assert_not_predicate car.bulbs, :empty?
      assert_predicate car.bulbs, :any?
      assert_not_predicate car.bulbs, :none?
    end
  end

  test "active counter cache" do
    car = Car.new
    car.tires = [Tire.new, Tire.new]
    car.save!

    assert_equal 2, car.custom_tires_count
    car.reload

    assert_no_queries do
      assert_equal 2, car.tires.size
      assert_not_predicate car.tires, :empty?
      assert_predicate car.tires, :any?
      assert_not_predicate car.tires, :none?
    end

    assert_queries_count(1) do
      assert_equal 2, car.tires.count
    end
  end

  test "counter cache configuration is ractor shareable" do
    assert_ractor_shareable SpecialReply.counter_cached_association_names
    assert_ractor_shareable SpecialReply._counter_cache_columns
  end

  private
    def assert_touching(record, *attributes)
      record.update_columns attributes.index_with(5.minutes.ago)
      touch_times = attributes.index_with { |attr| record.public_send(attr) }

      yield

      touch_times.each do |attr, previous_touch_time|
        assert_operator previous_touch_time, :<, record.reload.public_send(attr)
      end
    end
end
