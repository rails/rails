# frozen_string_literal: true

require "cases/helper"
require "models/aircraft"
require "models/reply"
require "models/topic"
require "models/movie"
require "models/car"
require "models/pirate"
require "models/bird"

module ActiveRecord
  class DupTest < ActiveRecord::TestCase
    fixtures :topics, :cars

    def test_dup
      assert_false Topic.new.freeze.dup.frozen?
    end

    def test_not_readonly
      topic = Topic.first

      duped = topic.dup
      assert_false duped.readonly?, "should not be readonly"
    end

    def test_is_readonly
      topic = Topic.first
      topic.readonly!

      duped = topic.dup
      assert_true duped.readonly?, "should be readonly"
    end

    def test_dup_not_persisted
      topic = Topic.first
      duped = topic.dup

      assert_not duped.persisted?, "topic not persisted"
      assert_predicate duped, :new_record?, "topic is new"
    end

    def test_dup_not_previously_new_record
      topic = Topic.first
      duped = topic.dup

      assert_not duped.previously_new_record?, "should not be a previously new record"
    end

    def test_dup_not_destroyed
      topic = Topic.first
      topic.destroy

      duped = topic.dup
      assert_not_predicate duped, :destroyed?
    end

    def test_dup_not_marked_for_destruction
      topic = Topic.first
      topic.mark_for_destruction

      duped = topic.dup
      assert_false duped.marked_for_destruction?
    end

    def test_dup_of_a_record_marked_for_destruction_is_saved_through_autosave
      pirate = Pirate.create!(catchphrase: "Don' botharrr talkin' like one, savvy?")
      bird = pirate.birds.create!(name: "Polly")
      bird.mark_for_destruction

      other_pirate = Pirate.new(catchphrase: "Arr")
      other_pirate.birds << bird.dup
      other_pirate.save!

      assert_equal ["Polly"], other_pirate.reload.birds.map(&:name)
    end

    def test_dup_has_no_id
      topic = Topic.first
      duped = topic.dup
      assert_nil duped.id
    end

    def test_dup_with_modified_attributes
      topic = Topic.first
      topic.author_name = "Aaron"
      duped = topic.dup
      assert_equal "Aaron", duped.author_name
    end

    def test_dup_preserves_came_from_user_state
      topic = Topic.new(title: "Hello")
      assert_predicate topic, :title_came_from_user?
      assert_not_predicate topic, :author_name_came_from_user?

      duped = topic.dup
      assert_predicate duped, :title_came_from_user?
      assert_not_predicate duped, :author_name_came_from_user?
    end

    def test_dup_of_destroyed_record_saves_all_attributes
      [true, false].each do |partial_inserts|
        Topic.with(partial_inserts: partial_inserts) do
          topic = Topic.create!(title: "Hello", author_name: "Aaron")
          topic.destroy

          duped = topic.dup
          assert_predicate duped, :title_changed?
          assert_predicate duped, :author_name_changed?
          duped.save!
          duped.reload
          assert_equal "Hello", duped.title
          assert_equal "Aaron", duped.author_name
        end
      end
    end

    def test_dup_of_new_record_uses_database_default_for_unassigned_attributes
      [true, false].each do |partial_inserts|
        Aircraft.with(partial_inserts: partial_inserts) do
          duped = Aircraft.new(name: "Boeing").dup
          duped.save!
          assert_not_nil duped.reload.manufactured_at
        end
      end
    end

    def test_dup_of_new_record_keeps_explicit_nil_for_default_function_attributes
      if current_adapter?(:Mysql2Adapter, :TrilogyAdapter) && ActiveRecord::Base.lease_connection.database_version < "8.0"
        skip "MySQL < 8.0 does not preserve explicit NULL for timestamp defaults"
      end

      [true, false].each do |partial_inserts|
        Aircraft.with(partial_inserts: partial_inserts) do
          duped = Aircraft.new(name: "Boeing", manufactured_at: nil).dup
          duped.save!
          assert_nil duped.reload.manufactured_at
        end
      end
    end

    def test_dup_of_new_record_keeps_values_before_type_cast
      duped = Topic.new(parent_id: "abc").dup
      assert_equal "abc", duped.parent_id_before_type_cast
    end

    def test_dup_with_changes
      dbtopic = Topic.first
      topic = Topic.new

      topic.attributes = dbtopic.attributes.except("id")

      # duped has no timestamp values
      duped = dbtopic.dup

      # clear topic timestamp values
      topic.send(:clear_timestamp_attributes)

      # duped has no counter cache values
      topic.replies_count = 0

      assert_equal topic.changes, duped.changes
    end

    def test_dup_topics_are_independent
      topic = Topic.first
      topic.author_name = "Aaron"
      duped = topic.dup

      duped.author_name = "meow"

      assert_not_equal topic.changes, duped.changes
    end

    def test_dup_attributes_are_independent
      topic = Topic.first
      duped = topic.dup

      duped.author_name = "meow"
      topic.author_name = "Aaron"

      assert_equal "Aaron", topic.author_name
      assert_equal "meow", duped.author_name
    end

    def test_dup_timestamps_are_cleared
      topic = Topic.first
      assert_not_nil topic.updated_at
      assert_not_nil topic.created_at

      # temporary change to the topic object
      topic.updated_at -= 3.days

      # dup should not preserve the timestamps if present
      new_topic = topic.dup
      assert_nil new_topic.updated_at
      assert_nil new_topic.created_at

      new_topic.save
      assert_not_nil new_topic.updated_at
      assert_not_nil new_topic.created_at
    end

    def test_dup_locking_column_is_cleared
      car = Car.first
      car.touch
      assert_not_equal 0, car.lock_version

      car.lock_version = 1000

      new_car = car.dup
      assert_equal 0, new_car.lock_version
    end

    def test_dup_locking_column_is_not_dirty
      car = Car.first
      car.touch
      assert_not_equal 0, car.lock_version

      car.lock_version += 1
      new_car = car.dup
      assert_not_predicate new_car, :lock_version_changed?
    end

    def test_dup_after_initialize_callbacks
      topic = Topic.new
      assert Topic.after_initialize_called
      Topic.after_initialize_called = false
      topic.dup
      assert Topic.after_initialize_called
    end

    def test_dup_validity_is_independent
      repair_validations(Topic) do
        Topic.validates_presence_of :title
        topic = Topic.new("title" => "Literature")
        topic.valid?

        duped = topic.dup
        duped.title = nil
        assert_true duped.invalid?

        topic.title = nil
        duped.title = "Mathematics"
        assert_true topic.invalid?
        assert_predicate duped, :valid?
      end
    end

    def test_dup_with_default_scope
      prev_default_scopes = Topic.default_scopes
      Topic.default_scopes = [ActiveRecord::Scoping::DefaultScope.new(proc { Topic.where(approved: true) })]
      topic = Topic.new(approved: false)
      assert_not topic.dup.approved?, "should not be overridden by default scopes"
    ensure
      Topic.default_scopes = prev_default_scopes
    end

    def test_dup_without_primary_key
      klass = Class.new(ActiveRecord::Base) do
        self.table_name = "parrots_pirates"
      end

      record = klass.create!

      assert_nothing_raised do
        record.dup
      end
    end

    def test_dup_clears_the_primary_key_the_record_was_loaded_with
      model = Class.new(ActiveRecord::Base) do
        self.table_name = "topics"
        self.primary_key = ["title", "id"]
      end
      record = model.instantiate("id" => 4, "title" => "Composite", "author_name" => "Mary")
      model.primary_key = "id"

      copy = record.dup

      assert_equal [nil, nil], copy.id
      assert_equal "Mary", copy.author_name
    end

    def test_dup_record_not_persisted_after_rollback_transaction
      movie = Movie.new(name: "test")

      assert_raises(ActiveRecord::RecordInvalid) do
        Movie.transaction do
          movie.save!
          duped = movie.dup
          duped.name = nil
          duped.save!
        end
      end

      assert_not movie.persisted?
    end
  end
end
