# frozen_string_literal: true

require "cases/helper"
require "models/admin"
require "models/admin/user"
require "models/topic"
require "models/reply"

class MarshalSerializationTest < ActiveRecord::TestCase
  fixtures :topics

  def test_deserializing_rails_7_1_marshal_basic
    Topic.undefine_attribute_methods
    topic = Marshal.load(marshal_fixture("rails_7_1_topic"))

    assert_not_predicate topic, :new_record?
    assert_equal 1, topic.id
    assert_equal "The First Topic", topic.title
    assert_equal "Have a nice day", topic.content
  end

  def test_deserializing_rails_7_1_marshal_with_loaded_association_cache
    topic = Marshal.load(marshal_fixture("rails_7_1_topic_associations"))

    assert_not_predicate topic, :new_record?
    assert_equal 1, topic.id
    assert_equal "The First Topic", topic.title
    assert_equal "Have a nice day", topic.content
    assert_predicate topic.association(:replies), :loaded?
    assert_predicate topic.replies.first.association(:topic), :loaded?
    assert_same topic, topic.replies.first.topic
  end

  def test_rails_7_1_rountrip
    topic = Topic.find(1)
    topic.replies.each(&:topic)
    assert_not_equal 0, topic.replies.size
    topic.replies.each do |reply|
      assert_same topic, reply.topic
    end

    topic.association(:open_replies)
    assert_true topic.association_cached?(:open_replies)
    assert_not_predicate topic.association(:open_replies), :loaded?

    topic = Marshal.load(Marshal.dump(topic))

    assert_not_predicate topic, :new_record?
    assert_equal 1, topic.id
    assert_equal "The First Topic", topic.title
    assert_equal "Have a nice day", topic.content
    assert_predicate topic.association(:replies), :loaded?

    assert_not_predicate topic.association(:open_replies), :loaded?

    assert_not_equal 0, topic.replies.size
    topic.replies.each do |reply|
      assert_same topic, reply.topic
    end
  end

  def test_unselected_columns_are_still_missing_after_a_roundtrip
    topic = Topic.select(:id, :title, :parent_id).find(1)
    topic = Marshal.load(Marshal.dump(topic))

    assert_equal "The First Topic", topic.title
    assert topic.has_attribute?(:parent_id)
    assert_nil topic.parent_id
    assert_not topic.has_attribute?(:content)
    assert_raises(ActiveModel::MissingAttributeError) { topic.content }
  end

  def test_dump_serializes_the_attributes_the_record_had_when_called
    topic = Topic.select(:id, :title, :author_name).find(1)
    topic.author_name = "David"
    title = Object.new
    title.define_singleton_method(:to_s) { topic.author_name = "Mary"; "title" }
    topic.title = title

    restored = Marshal.load(Marshal.dump(topic))

    assert_equal "David", restored.author_name
    assert_equal "Mary", topic.author_name
    assert_not restored.has_attribute?(:content)
  end

  def test_custom_attributes_for_database_still_applies_to_selected_columns
    topic = Topic.select(:id, :title, :parent_id).find(1)
    def topic.attributes_for_database
      super.merge("title" => "Custom title", "author_name" => "Custom author", headline: "Custom headline").freeze
    end

    restored = Marshal.load(Marshal.dump(topic))

    assert restored.has_attribute?(:parent_id)
    assert_equal "Custom title", restored.title
    assert_equal "Custom author", restored.author_name
    assert_equal "Custom headline", restored.attributes[:headline]
    assert_raises(ActiveModel::MissingAttributeError) { restored.content }
  end

  def test_unselected_columns_stay_missing_after_becomes
    reply = Topic.select(:id, :title).find(1).becomes(Reply)
    reply = Marshal.load(Marshal.dump(reply))

    assert_equal "The First Topic", reply.title
    assert_raises(ActiveModel::MissingAttributeError) { reply.content }
  end

  def test_unselected_serialized_column_cannot_be_overwritten_by_mutating_its_default
    user = Admin::User.create!(preferences: { "theme" => "dark" })
    partial = Admin::User.select(:id).find(user.id)
    restored = Marshal.load(Marshal.dump(partial))

    assert_raises(ActiveModel::MissingAttributeError) do
      restored.preferences["lang"] = "fr"
      restored.save!
    end
    assert_equal({ "theme" => "dark" }, user.reload.preferences)
  end

  private
    def marshal_fixture(file_name)
      File.binread(marshal_fixture_path(file_name))
    end

    def marshal_fixture_path(file_name)
      File.expand_path(
        "support/marshal_compatibility_fixtures/#{ActiveRecord::Base.lease_connection.adapter_name}/#{file_name}.dump",
        TEST_ROOT
      )
    end
end
