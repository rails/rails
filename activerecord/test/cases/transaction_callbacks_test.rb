# frozen_string_literal: true

require "cases/helper"
require "models/owner"
require "models/pet"
require "models/topic"

class TransactionCallbacksTest < ActiveRecord::TestCase
  fixtures :topics, :owners, :pets

  class ReplyWithCallbacks < ActiveRecord::Base
    self.table_name = :topics

    belongs_to :topic, foreign_key: "parent_id"

    validates_presence_of :content

    after_commit :do_after_commit, on: :create

    attr_accessor :save_on_after_create
    after_create do
      save! if save_on_after_create
    end

    def history
      @history ||= []
    end

    def do_after_commit
      history << :commit_on_create
    end
  end

  class BasicTopic < ActiveRecord::Base
    self.table_name = :topics

    has_many :replies, class_name: "ReplyWithAfterRollback", foreign_key: "parent_id"
  end

  class ReplyWithAfterRollback < ActiveRecord::Base
    self.table_name = :topics

    belongs_to :topic, foreign_key: "parent_id"
    validates_presence_of :content

    attr_reader :rollback_called

    after_rollback { @rollback_called = true }
  end

  class TopicWithCallbacks < ActiveRecord::Base
    self.table_name = :topics

    has_many :replies, class_name: "ReplyWithCallbacks", foreign_key: "parent_id"

    attr_accessor :abort_before_update, :abort_before_destroy

    before_update { throw :abort if abort_before_update }
    before_destroy { throw :abort if abort_before_destroy }

    before_destroy { self.class.find(id).touch if persisted? }

    before_commit { |record| record.do_before_commit(nil) }
    after_commit { |record| record.do_after_commit(nil) }
    after_save_commit { |record| record.do_after_commit(:save) }
    after_create_commit { |record| record.do_after_commit(:create) }
    after_update_commit { |record| record.do_after_commit(:update) }
    after_destroy_commit { |record| record.do_after_commit(:destroy) }
    after_rollback { |record| record.do_after_rollback(nil) }
    after_rollback(on: :create) { |record| record.do_after_rollback(:create) }
    after_rollback(on: :update) { |record| record.do_after_rollback(:update) }
    after_rollback(on: :destroy) { |record| record.do_after_rollback(:destroy) }

    def history
      @history ||= []
    end

    def before_commit_block(on = nil, &block)
      @before_commit ||= {}
      @before_commit[on] ||= []
      @before_commit[on] << block
    end

    def after_commit_block(on = nil, &block)
      @after_commit ||= {}
      @after_commit[on] ||= []
      @after_commit[on] << block
    end

    def after_rollback_block(on = nil, &block)
      @after_rollback ||= {}
      @after_rollback[on] ||= []
      @after_rollback[on] << block
    end

    def do_before_commit(on)
      blocks = @before_commit[on] if defined?(@before_commit)
      blocks.each { |b| b.call(self) } if blocks
    end

    def do_after_commit(on)
      blocks = @after_commit[on] if defined?(@after_commit)
      blocks.each { |b| b.call(self) } if blocks
    end

    def do_after_rollback(on)
      blocks = @after_rollback[on] if defined?(@after_rollback)
      blocks.each { |b| b.call(self) } if blocks
    end
  end

  def setup
    @first = TopicWithCallbacks.find(1)
  end

  def test_after_rollback_called
    topic = BasicTopic.create!

    reply = topic.replies.new

    assert_not reply.save
    assert reply.rollback_called
  end

  # FIXME: Test behavior, not implementation.
  def test_before_commit_exception_should_pop_transaction_stack
    @first.before_commit_block { raise "better pop this txn from the stack!" }

    original_txn = @first.class.lease_connection.current_transaction

    begin
      @first.save!
      fail
    rescue
      assert_equal original_txn, @first.class.lease_connection.current_transaction
    end
  end

  def test_before_commit_rollback_rolls_back_the_savepoint
    @first.before_commit_block { raise ActiveRecord::Rollback }
    @first.title = "rolled back"

    @first.save

    assert_not_equal "rolled back", @first.reload.title
  end

  def test_call_after_commit_after_transaction_commits
    @first.after_commit_block { |r| r.history << :after_commit }
    @first.after_rollback_block { |r| r.history << :after_rollback }

    @first.save!
    assert_equal [:after_commit], @first.history
  end

  def test_dont_call_any_callbacks_after_transaction_commits_for_invalid_record
    @first.after_commit_block { |r| r.history << :after_commit }
    @first.after_rollback_block { |r| r.history << :after_rollback }

    def @first.valid?(*)
      false
    end

    assert_not @first.save
    assert_equal [], @first.history
  end

  def test_dont_call_any_callbacks_after_explicit_transaction_commits_for_invalid_record
    @first.after_commit_block { |r| r.history << :after_commit }
    @first.after_rollback_block { |r| r.history << :after_rollback }

    def @first.valid?(*)
      false
    end

    @first.transaction do
      assert_not @first.save
    end
    assert_equal [], @first.history
  end

  def test_dont_call_after_commit_on_update_based_on_previous_transaction
    @first.save!
    add_transaction_execution_blocks(@first)

    @first.abort_before_update = true
    @first.transaction { @first.save }

    assert_empty @first.history
  end

  def test_dont_call_after_commit_on_destroy_based_on_previous_transaction
    @first.destroy!
    add_transaction_execution_blocks(@first)

    @first.abort_before_destroy = true
    @first.transaction { @first.destroy }

    assert_empty @first.history
  end

  def test_dont_call_after_commit_on_destroy_after_savepoint_rollback_of_destroy
    add_transaction_execution_blocks @first

    @first.transaction do
      @first.transaction(requires_new: true) do
        @first.destroy
        raise ActiveRecord::Rollback
      end
    end

    @first.update!(title: "Updated title")

    assert_equal [:rollback_on_destroy, :commit_on_update], @first.history
  end

  def test_dont_call_before_commit_after_delete
    @first.before_commit_block { |r| r.history << :before_commit }

    @first.transaction { @first.delete }

    assert_empty @first.history
  end

  def test_only_call_after_commit_on_save_after_transaction_commits_for_saving_record
    record = TopicWithCallbacks.new(title: "New topic", written_on: Date.today)
    record.after_commit_block(:save) { |r| r.history << :after_save }

    record.save!
    assert_equal [:after_save], record.history

    record.update!(title: "Another topic")
    assert_equal [:after_save, :after_save], record.history
  end

  def test_only_call_after_commit_on_update_after_transaction_commits_for_existing_record
    add_transaction_execution_blocks @first

    @first.save!
    assert_equal [:commit_on_update], @first.history
  end

  def test_only_call_after_commit_on_destroy_after_transaction_commits_for_destroyed_record
    add_transaction_execution_blocks @first

    @first.destroy
    assert_equal [:commit_on_destroy], @first.history
  end

  def test_only_call_after_commit_on_create_after_transaction_commits_for_new_record
    new_record = TopicWithCallbacks.new(title: "New topic", written_on: Date.today)
    add_transaction_execution_blocks new_record

    new_record.save!
    assert_equal [:commit_on_create], new_record.history
  end

  def test_call_after_commit_on_create_when_the_model_defines_transaction_actions
    klass = Class.new(TopicWithCallbacks) do
      def self.name; "TopicWithCallbacks"; end
      def transaction_actions; []; end
    end

    topic = klass.new(title: "New topic", written_on: Date.today)
    add_transaction_execution_blocks(topic)

    topic.save!
    assert_equal [:commit_on_create], topic.history
  end

  def test_only_call_after_commit_on_create_after_transaction_commits_for_new_record_if_create_succeeds_creating_through_association
    topic = TopicWithCallbacks.create!(title: "New topic", written_on: Date.today)
    reply = topic.replies.create

    assert_equal [], reply.history
  end

  def test_no_after_commit_on_destroy_after_transaction_commits_for_destroyed_new_record
    new_record = TopicWithCallbacks.new(title: "New topic", written_on: Date.today)
    add_transaction_execution_blocks new_record

    new_record.destroy
    assert_equal [], new_record.history
  end

  def test_save_in_after_create_commit_wont_invoke_extra_after_create_commit
    new_record = TopicWithCallbacks.new(title: "New topic", written_on: Date.today)
    add_transaction_execution_blocks new_record
    new_record.after_commit_block(:create) { |r| r.save! }

    new_record.save!
    assert_equal [:commit_on_create, :commit_on_update], new_record.history
  end

  def test_only_call_after_commit_on_create_and_doesnt_leaky
    r = ReplyWithCallbacks.new(content: "foo")
    r.save_on_after_create = true
    r.save!
    r.content = "bar"
    r.save!
    r.save!
    assert_equal [:commit_on_create], r.history
  end

  def test_only_call_after_commit_on_update_after_transaction_commits_for_existing_record_on_touch
    add_transaction_execution_blocks @first

    @first.touch
    assert_equal [:commit_on_update], @first.history
  end

  def test_only_call_after_commit_on_top_level_transactions
    @first.after_commit_block { |r| r.history << :after_commit }
    assert_empty @first.history

    @first.transaction do
      @first.transaction(requires_new: true) do
        @first.touch
      end
      assert_empty @first.history
    end
    assert_equal [:after_commit], @first.history
  end

  def test_call_after_rollback_after_transaction_rollsback
    @first.after_commit_block { |r| r.history << :after_commit }
    @first.after_rollback_block { |r| r.history << :after_rollback }

    Topic.transaction do
      @first.save!
      raise ActiveRecord::Rollback
    end

    assert_equal [:after_rollback], @first.history
  end

  def test_only_call_after_rollback_on_update_after_transaction_rollsback_for_existing_record
    add_transaction_execution_blocks @first

    Topic.transaction do
      @first.save!
      raise ActiveRecord::Rollback
    end

    assert_equal [:rollback_on_update], @first.history
  end

  def test_only_call_after_rollback_on_update_after_transaction_rollsback_for_existing_record_on_touch
    add_transaction_execution_blocks @first

    Topic.transaction do
      @first.touch
      raise ActiveRecord::Rollback
    end

    assert_equal [:rollback_on_update], @first.history
  end

  def test_only_call_after_rollback_on_destroy_after_transaction_rollsback_for_destroyed_record
    add_transaction_execution_blocks @first

    Topic.transaction do
      @first.destroy
      raise ActiveRecord::Rollback
    end

    assert_equal [:rollback_on_destroy], @first.history
  end

  def test_only_call_after_rollback_on_create_after_transaction_rollsback_for_new_record
    new_record = TopicWithCallbacks.new(title: "New topic", written_on: Date.today)
    add_transaction_execution_blocks new_record

    Topic.transaction do
      new_record.save!
      raise ActiveRecord::Rollback
    end

    assert_equal [:rollback_on_create], new_record.history
  end

  def test_call_after_rollback_when_commit_fails
    @first.after_commit_block { |r| r.history << :after_commit }
    @first.after_rollback_block { |r| r.history << :after_rollback }

    assert_raises RuntimeError do
      @first.transaction do
        tx = @first.class.lease_connection.transaction_manager.current_transaction
        def tx.commit
          raise
        end

        @first.save
      end
    end

    assert_equal [:after_rollback], @first.history
  end

  def test_only_call_after_rollback_on_records_rolled_back_to_a_savepoint
    def @first.rollbacks(i = 0); @rollbacks ||= 0; @rollbacks += i if i; end
    def @first.commits(i = 0); @commits ||= 0; @commits += i if i; end
    @first.after_rollback_block { |r| r.rollbacks(1) }
    @first.after_commit_block { |r| r.commits(1) }

    second = TopicWithCallbacks.find(3)
    def second.rollbacks(i = 0); @rollbacks ||= 0; @rollbacks += i if i; end
    def second.commits(i = 0); @commits ||= 0; @commits += i if i; end
    second.after_rollback_block { |r| r.rollbacks(1) }
    second.after_commit_block { |r| r.commits(1) }

    Topic.transaction do
      @first.save!
      Topic.transaction(requires_new: true) do
        second.save!
        raise ActiveRecord::Rollback
      end
    end

    assert_equal 1, @first.commits
    assert_equal 0, @first.rollbacks
    assert_equal 0, second.commits
    assert_equal 1, second.rollbacks
  end

  def test_only_call_after_rollback_on_records_rolled_back_to_a_savepoint_when_release_savepoint_fails
    def @first.rollbacks(i = 0); @rollbacks ||= 0; @rollbacks += i if i; end
    def @first.commits(i = 0); @commits ||= 0; @commits += i if i; end

    @first.after_rollback_block { |r| r.rollbacks(1) }
    @first.after_commit_block { |r| r.commits(1) }

    Topic.transaction do
      @first.save
      Topic.transaction(requires_new: true) do
        @first.save!
        raise ActiveRecord::Rollback
      end
      Topic.transaction(requires_new: true) do
        @first.save!
        raise ActiveRecord::Rollback
      end
    end

    assert_equal 1, @first.commits
    assert_equal 2, @first.rollbacks
  end

  def test_after_commit_callback_should_not_swallow_errors
    @first.after_commit_block { fail "boom" }
    assert_raises(RuntimeError) do
      Topic.transaction do
        @first.save!
      end
    end
  end

  def test_after_commit_callback_when_raise_should_not_restore_state
    first = TopicWithCallbacks.new
    second = TopicWithCallbacks.new
    first.after_commit_block { fail "boom" }
    second.after_commit_block { fail "boom" }

    begin
      Topic.transaction do
        first.save!
        assert_not_nil first.id
        second.save!
        assert_not_nil second.id
      end
    rescue
    end
    assert_not_nil first.id
    assert_not_nil second.id
    assert first.reload
  end

  def test_after_rollback_callback_should_not_swallow_errors_when_set_to_raise
    error_class = Class.new(StandardError)
    @first.after_rollback_block { raise error_class }
    assert_raises(error_class) do
      Topic.transaction do
        @first.save!
        raise ActiveRecord::Rollback
      end
    end
  end

  def test_after_commit_callback_should_not_rollback_state_that_already_been_succeeded
    klass = Class.new(TopicWithCallbacks) do
      self.inheritance_column = nil
      validates :title, presence: true
    end

    first = klass.new(title: "foo")
    first.after_commit_block { |r| r.update(title: nil) if r.persisted? }
    first.save!

    assert_predicate first, :persisted?
    assert_not_nil first.id
  ensure
    first.destroy!
  end
  uses_transaction :test_after_commit_callback_should_not_rollback_state_that_already_been_succeeded

  def test_after_rollback_callback_when_raise_should_restore_state
    error_class = Class.new(StandardError)

    first = TopicWithCallbacks.new
    second = TopicWithCallbacks.new
    first.after_rollback_block { raise error_class }
    second.after_rollback_block { raise error_class }

    begin
      Topic.transaction do
        first.save!
        assert_not_nil first.id
        second.save!
        assert_not_nil second.id
        raise ActiveRecord::Rollback
      end
    rescue error_class
    end
    assert_nil first.id
    assert_nil second.id
  end

  def test_after_rollback_callbacks_should_validate_on_condition
    assert_raise(ArgumentError) { Topic.after_rollback(on: :save) }
    e = assert_raise(ArgumentError) { Topic.after_rollback(on: "create") }
    assert_match(/:on conditions for after_commit and after_rollback callbacks have to be one of \[:create, :destroy, :update\]/, e.message)
  end

  def test_after_commit_callbacks_should_validate_on_condition
    assert_raise(ArgumentError) { Topic.after_commit(on: :save) }
    e = assert_raise(ArgumentError) { Topic.after_commit(on: "create") }
    assert_match(/:on conditions for after_commit and after_rollback callbacks have to be one of \[:create, :destroy, :update\]/, e.message)
  end

  def test_after_commit_chain_not_called_on_errors
    record_1 = TopicWithCallbacks.create!
    record_2 = TopicWithCallbacks.create!
    record_3 = TopicWithCallbacks.create!
    callbacks = []
    record_1.after_commit_block { raise }
    record_2.after_commit_block { callbacks << record_2.id }
    record_3.after_commit_block { callbacks << record_3.id }
    begin
      TopicWithCallbacks.transaction do
        record_1.save!
        record_2.save!
        record_3.save!
      end
    rescue
      # From record_1.after_commit
    end
    assert_equal [], callbacks
  end

  def test_saving_a_record_with_a_belongs_to_that_specifies_touching_the_parent_should_call_callbacks_on_the_parent_object
    pet   = Pet.first
    owner = pet.owner
    flag = false

    owner.on_after_commit do
      flag = true
    end

    pet.name = "Fluffy the Third"
    pet.save

    assert flag
  end

  def test_saving_two_records_that_override_object_id_should_run_after_commit_callbacks_for_both
    klass = Class.new(TopicWithCallbacks) do
      silence_warnings do
        define_method(:object_id) { 42 }
      end
    end

    records = [klass.new, klass.new]

    klass.transaction do
      records.each do |record|
        record.after_commit_block { |r| r.history << :after_commit }
        record.save!
      end
    end

    assert_equal [:after_commit], records.first.history
    assert_equal [:after_commit], records.second.history
  end

  def test_saving_two_records_that_override_object_id_should_run_after_rollback_callbacks_for_both
    klass = Class.new(TopicWithCallbacks) do
      silence_warnings do
        define_method(:object_id) { 42 }
      end
    end

    records = [klass.new, klass.new]

    klass.transaction do
      records.each do |record|
        record.after_rollback_block { |r| r.history << :after_rollback }
        record.save!
      end
      raise ActiveRecord::Rollback
    end

    assert_equal [:after_rollback], records.first.history
    assert_equal [:after_rollback], records.second.history
  end

  def test_savepoint_rollback_in_after_commit_does_not_skip_the_next_callback
    topic = Class.new(TopicWithCallbacks) do
      self.inheritance_column = nil

      2.times do
        after_commit(on: :update) do
          history << title

          if history.one?
            transaction do
              transaction(requires_new: true) do
                update!(content: "rolled back")
                raise ActiveRecord::Rollback
              end
            end
          end
        end
      end
    end.find(@first.id)

    topic.update!(title: "updated")

    assert_equal ["updated", "updated"], topic.history
  end

  def test_save_in_after_rollback_to_a_savepoint_is_kept
    @first.after_rollback_block(:update) { |r| r.update!(title: "fallback") }
    @first.after_commit_block(:update) { |r| r.history << r.title }
    original_title = @first.title

    rollback_to_savepoint(@first) { @first.update!(title: "attempt") }

    assert_equal ["fallback"], @first.history
    assert_equal "fallback", @first.reload.title

    @first.transaction do
      rollback_to_savepoint(@first) { @first.update!(title: "attempt") }
      @first.update!(title: original_title)
    end

    assert_equal original_title, @first.reload.title
  end

  def test_save_in_after_rollback_writes_only_what_the_callback_changed
    @first.after_rollback_block(:update) { |r| r.update!(content: "fallback") }
    original_title = @first.title

    each_rollback(@first) do |rollback|
      rollback.call { @first.update!(title: "attempt") }

      topic = TopicWithCallbacks.find(@first.id)
      assert_equal original_title, topic.title
      assert_equal "fallback", topic.content
      assert_equal [original_title, "attempt"], @first.title_change_to_be_saved
      assert_not_predicate @first, :content_changed?

      @first.save!
      assert_equal "attempt", topic.reload.title
      @first.update!(title: original_title, content: nil)
    end
  end

  def test_save_in_after_rollback_to_a_savepoint_restores_record_saved_in_outer_transaction
    @first.after_rollback_block(:update) { |r| r.update!(content: "fallback") }

    @first.transaction do
      @first.update!(title: "outer")
      rollback_to_savepoint(@first) { @first.update!(title: "attempt") }

      assert_equal ["outer", "attempt"], @first.title_change_to_be_saved
      assert_not_predicate @first, :content_changed?
    end

    assert_equal ["outer", "fallback"], TopicWithCallbacks.where(id: @first.id).pick(:title, :content)
  end

  def test_save_and_touch_in_after_rollback_of_create_leave_the_record_new
    [:save!, :touch].each do |method|
      topic = TopicWithCallbacks.new(title: "new")
      topic.after_rollback_block(:create) { |r| r.public_send(method) }

      each_rollback(topic) do |rollback|
        rollback.call { topic.save! }

        assert_predicate topic, :new_record?
        assert_nil topic.id
      end
    end
  end

  def test_save_of_another_new_record_in_after_rollback_still_calls_its_after_rollback_on_create
    second = TopicWithCallbacks.new(title: "second")
    second.after_rollback_block(:create) { |r| r.history << :rollback_on_create }

    each_rollback(@first) do |rollback|
      @first.after_rollback_block do
        2.times { TopicWithCallbacks.create!(title: "other") }
        second.save!
      end

      rollback.call do
        @first.update!(title: "attempt")
        second.save!
      end
    end

    assert_equal [:rollback_on_create, :rollback_on_create], second.history
  end

  def test_savepoint_rollback_of_another_record_saved_in_after_rollback
    second = TopicWithCallbacks.find(3)
    second.after_rollback_block { |r| r.history << r.title }
    @first.after_rollback_block do |r|
      second.update!(title: "fallback")
      r.transaction(requires_new: true) do
        second.update!(content: "nested")
        raise ActiveRecord::Rollback
      end
      r.history << second.content_change_to_be_saved.last
    end

    rollback_to_savepoint(@first) do
      @first.update!(title: "attempt")
      second.update!(title: "attempt", author_name: "attempt")
    end

    assert_equal ["nested"], @first.history
    assert_equal ["fallback", "fallback"], second.history
    assert_not_predicate second, :title_changed?
    assert_predicate second, :author_name_changed?
    assert_predicate second, :content_changed?
    assert_equal "fallback", TopicWithCallbacks.find(second.id).title
  end

  def test_what_is_rolled_back_in_after_rollback_is_not_kept
    @first.after_rollback_block(:update) do |r|
      next if r.history.any?

      r.history << :rollback_on_update
      r.transaction(requires_new: true) do
        r.update!(content: "nested")
        raise ActiveRecord::Rollback
      end
    end

    each_rollback(@first) do |rollback|
      @first.history.clear
      rollback.call { @first.update!(title: "attempt") }

      assert_predicate @first, :title_changed?
      assert_predicate @first, :content_changed?
      @first.reload
    end
  end

  def test_save_of_another_record_in_after_rollback_to_a_savepoint_is_kept
    second = TopicWithCallbacks.find(3)
    original_title = second.title
    @first.after_rollback_block { second.update!(title: "fallback") }
    second.after_rollback_block(:update) { |r| r.history << :rollback_on_update }

    @first.transaction do
      rollback_to_savepoint(@first) do
        @first.update!(title: "attempt")
        second.update!(title: "attempt")
      end
      second.update!(title: original_title)
    end

    assert_equal original_title, second.reload.title
    assert_equal [:rollback_on_update], second.history
  end

  def test_failed_save_in_after_rollback_to_a_savepoint
    topic = Class.new(TopicWithCallbacks) do
      self.inheritance_column = nil
      validates :title, presence: true

      2.times do
        after_rollback(on: :create) do
          history << :rollback_on_create
          update(title: nil) if history.one?
        end
      end

      after_commit { history << :commit }
    end.new(title: "new")

    rollback_to_savepoint(topic) { topic.save! }

    assert_equal [:rollback_on_create, :rollback_on_create], topic.history
    assert_predicate topic, :new_record?
  end

  def test_failed_save_in_after_rollback_to_a_savepoint_does_not_call_after_commit_on_update
    @first.after_rollback_block(:update) do |r|
      r.history << :rollback_on_update
      r.abort_before_update = true
      r.save
    end
    @first.after_commit_block(:update) { |r| r.history << :commit_on_update }

    rollback_to_savepoint(@first) { @first.update!(title: "attempt") }

    assert_equal [:rollback_on_update], @first.history
  end

  def test_destroy_rolled_back_after_save_in_after_rollback_calls_after_rollback_on_destroy
    @first.after_rollback_block(:update) do |r|
      r.history << :rollback_on_update
      r.update!(title: "fallback")
    end
    @first.after_rollback_block(:destroy) { |r| r.history << :rollback_on_destroy }

    @first.transaction do
      rollback_to_savepoint(@first) { @first.update!(title: "attempt") }
      rollback_to_savepoint(@first) { @first.destroy! }
    end

    assert_equal [:rollback_on_update, :rollback_on_destroy], @first.history
  end

  def test_destroy_rolled_back_in_after_rollback_to_a_savepoint_calls_after_rollback_on_destroy
    @first.after_rollback_block(:update) do |r|
      r.history << :rollback_on_update
      r.transaction(requires_new: true) do
        r.destroy!
        raise ActiveRecord::Rollback
      end
    end
    @first.after_rollback_block(:destroy) { |r| r.history << :rollback_on_destroy }

    rollback_to_savepoint(@first) { @first.update!(title: "attempt") }

    assert_equal [:rollback_on_update, :rollback_on_destroy], @first.history
    assert_not_predicate @first, :destroyed?
  end

  def test_save_then_destroy_rolled_back_in_after_rollback_calls_after_rollback_on_destroy
    @first.after_rollback_block(:update) do |r|
      r.history << :rollback_on_update
      r.update!(title: "fallback")
      r.transaction(requires_new: true) do
        r.destroy!
        raise ActiveRecord::Rollback
      end
    end
    @first.after_rollback_block(:destroy) { |r| r.history << :rollback_on_destroy }

    each_rollback(@first) do |rollback|
      @first.history.clear
      rollback.call { @first.update!(title: "attempt") }

      assert_equal [:rollback_on_update, :rollback_on_destroy], @first.history
      assert_not_predicate @first, :destroyed?
      assert_equal "fallback", TopicWithCallbacks.find(@first.id).title
    end
  end

  def test_increment_and_update_columns_in_after_rollback_to_a_savepoint_are_kept
    @first.update!(replies_count: 0, unique_replies_count: 0)
    @first.after_rollback_block(:update) do |r|
      r.increment!(:replies_count)
      r.update_columns(unique_replies_count: 5)
    end

    @first.transaction do
      rollback_to_savepoint(@first) { @first.update!(title: "attempt") }

      assert_not_predicate @first, :replies_count_changed?
      assert_not_predicate @first, :unique_replies_count_changed?
      @first.increment!(:replies_count)
    end

    assert_equal 2, @first.reload.replies_count
    assert_equal 5, @first.unique_replies_count
  end

  def test_increment_and_update_columns_in_after_rollback_are_kept_for_record_saved_in_outer_transaction
    @first.update!(replies_count: 0, unique_replies_count: 0)
    @first.after_rollback_block(:update) do |r|
      r.increment!(:replies_count)
      r.update_columns(unique_replies_count: 5)
    end

    @first.transaction do
      @first.update!(title: "outer")
      rollback_to_savepoint(@first) { @first.update!(title: "attempt") }

      assert_not_predicate @first, :replies_count_changed?
      assert_not_predicate @first, :unique_replies_count_changed?
      @first.increment!(:replies_count)
    end

    assert_equal 2, @first.reload.replies_count
    assert_equal 5, @first.unique_replies_count
  end

  def test_after_commit_on_create_is_called_for_record_updated_in_a_savepoint
    [true, false].each do |rollback|
      topic = TopicWithCallbacks.new(title: "new")
      add_transaction_execution_blocks topic

      topic.transaction do
        topic.save!
        topic.transaction(requires_new: true) do
          topic.update!(title: "updated")
          raise ActiveRecord::Rollback if rollback
        end
        topic.history.clear
      end

      assert_equal [:commit_on_create], topic.history
    end
  end

  def test_increment_and_update_columns_in_after_rollback_are_not_kept_when_they_roll_back
    [
      ->(r) { r.increment!(:replies_count, 5) },
      ->(r) { r.update_columns(replies_count: 5) },
    ].each do |write|
      topic = TopicWithCallbacks.create!(title: "topic", written_on: Date.today)
      topic.after_rollback_block(:update) { |r| write.call(r) }

      topic.transaction do
        rollback_to_savepoint(topic) { topic.update!(title: "attempt") }
        raise ActiveRecord::Rollback
      end

      assert_equal [0, 5], topic.replies_count_change_to_be_saved
      topic.save!
      assert_equal 5, topic.reload.replies_count
    end
  end

  def test_increment_and_update_columns_rolled_back_in_after_rollback_are_not_kept
    [
      ->(r) { r.increment!(:replies_count, 5) },
      ->(r) { r.update_columns(replies_count: 5) },
    ].each do |write|
      topic = TopicWithCallbacks.create!(title: "topic", written_on: Date.today)
      topic.after_rollback_block(:update) { |r| rollback_to_savepoint(r) { write.call(r) } }

      each_rollback(topic) do |rollback|
        rollback.call { topic.update!(title: "attempt") }

        assert_equal [0, 5], topic.replies_count_change_to_be_saved
        topic.reload
      end
    end
  end

  def test_increment_in_after_rollback_of_the_same_attribute_is_an_unsaved_change
    each_rollback(@first) do |rollback|
      topic = TopicWithCallbacks.create!(title: "topic", written_on: Date.today)
      topic.after_rollback_block(:update) { |r| r.increment!(:replies_count) }

      rollback.call { topic.update!(replies_count: 5) }

      assert_equal 1, TopicWithCallbacks.find(topic.id).replies_count
      assert_equal [0, 6], topic.replies_count_change_to_be_saved
      topic.save!
      assert_equal 6, topic.reload.replies_count
    end
  end

  def test_increment_in_after_rollback_after_saving_the_same_attribute_is_kept
    each_rollback(@first) do |rollback|
      topic = TopicWithCallbacks.create!(title: "topic", written_on: Date.today)
      topic.after_rollback_block(:update) do |r|
        r.update_columns(replies_count: 7)
        r.increment!(:replies_count)
      end

      rollback.call { topic.update!(replies_count: 5) }

      assert_equal 8, topic.replies_count
      assert_not_predicate topic, :replies_count_changed?
      assert_equal 8, topic.reload.replies_count
    end
  end

  def test_write_in_after_rollback_of_a_changed_id_finds_the_row
    [
      ->(r) { r.update!(replies_count: 1) },
      ->(r) { r.update_columns(replies_count: 1) },
      ->(r) { r.increment!(:replies_count) },
    ].each do |write|
      each_rollback(@first) do |rollback|
        topic = TopicWithCallbacks.create!(title: "topic", written_on: Date.today)
        id = topic.id
        topic.after_rollback_block(:update) do |r|
          write.call(r)
          assert_equal id + 1000, r.id
        end

        rollback.call { topic.update!(id: id + 1000) }

        assert_equal id, topic.id
        assert_not_predicate topic, :replies_count_changed?
        assert_equal 1, topic.reload.replies_count
      end
    end
  end

  def test_delete_and_destroy_in_after_rollback_of_a_changed_id_find_the_row
    [:delete, :destroy].each do |method|
      klass = Class.new(ActiveRecord::Base) do
        self.table_name = "topics"
        self.inheritance_column = nil
        after_rollback(on: :update) { public_send(method) }
      end

      each_rollback(klass) do |rollback|
        topic = klass.create!(title: "topic")
        id = topic.id

        rollback.call { topic.update!(id: id + 1000) }

        assert_predicate topic, :destroyed?
        assert_not klass.exists?(id)
      end
    end
  end

  def test_changing_the_id_again_in_after_rollback_of_a_changed_id
    each_rollback(@first) do |rollback|
      topic = TopicWithCallbacks.create!(title: "topic")
      id = topic.id
      topic.after_rollback_block(:update) { |r| r.update!(id: id + 2000) }

      rollback.call { topic.update!(id: id + 1000) }

      assert_equal id + 2000, topic.id
      assert_equal "topic", topic.reload.title
      assert_not TopicWithCallbacks.exists?(id)
    end
  end

  def test_save_in_after_rollback_of_a_changed_query_constraints_column_finds_the_row
    klass = Class.new(TopicWithCallbacks) { query_constraints :author_name, :id }

    each_rollback(@first) do |rollback|
      topic = klass.create!(title: "original", author_name: "original")
      topic.after_rollback_block(:update) { |r| r.update!(title: "fallback") }

      rollback.call { topic.update!(author_name: "attempt") }

      assert_equal ["fallback", "original"], TopicWithCallbacks.where(id: topic.id).pick(:title, :author_name)
      assert_equal ["original", "attempt"], topic.author_name_change_to_be_saved
      topic.save!
      assert_equal "attempt", topic.reload.author_name
    end
  end

  def test_update_columns_of_a_query_constraints_column_in_after_rollback_finds_the_row
    klass = Class.new(TopicWithCallbacks) { query_constraints :author_name, :title }

    each_rollback(@first) do |rollback|
      topic = klass.create!(author_name: "original", title: "original")
      other = klass.create!(author_name: "attempt", title: "original")
      topic.after_rollback_block(:update) { |r| r.update_columns(author_name: "fallback") }

      rollback.call { topic.update!(author_name: "attempt", title: "attempt") }

      assert_equal ["fallback", "original"], TopicWithCallbacks.where(id: topic.id).pick(:author_name, :title)
      assert_equal ["attempt", "original"], TopicWithCallbacks.where(id: other.id).pick(:author_name, :title)
      assert_equal "fallback", topic.author_name
      assert_not_predicate topic, :author_name_changed?
    end
  end

  # PostgreSQL can't run anything else in the transaction of the test after the error.
  unless current_adapter?(:PostgreSQLAdapter)
    def test_update_columns_to_a_taken_id_in_after_rollback_does_not_change_the_id
      other = TopicWithCallbacks.create!(title: "other")
      topic = TopicWithCallbacks.create!(title: "topic")
      id = topic.id
      topic.after_rollback_block(:update) do |r|
        assert_raises(ActiveRecord::RecordNotUnique) { r.update_columns(id: other.id, replies_count: 1) }
        r.update!(title: "fallback")
      end

      TopicWithCallbacks.transaction do
        topic.update!(title: "attempt")
        raise ActiveRecord::Rollback
      end

      assert_equal id, topic.id
      assert_equal ["fallback", 1], TopicWithCallbacks.where(id: id).pick(:title, :replies_count)
      assert_equal "other", other.reload.title
    end
  end

  def test_update_columns_without_a_row_in_after_rollback_is_still_unsaved
    other = TopicWithCallbacks.create!(title: "other")

    each_rollback(@first) do |rollback|
      topic = TopicWithCallbacks.create!(title: "topic")
      id = topic.id
      topic.after_rollback_block(:update) do |r|
        TopicWithCallbacks.where(id: r.id).delete_all
        assert_equal false, r.update_columns(id: other.id, replies_count: 1)
      end

      rollback.call { topic.update!(title: "attempt") }

      assert_equal id, topic.id
      assert_equal [0, 1], topic.replies_count_change_to_be_saved
    end
  end

  def test_clone_reloaded_after_rollback_of_a_changed_id_finds_its_row
    each_rollback(@first) do |rollback|
      topic = TopicWithCallbacks.create!(title: "topic")
      id = topic.id
      clone = nil

      rollback.call do
        topic.update!(id: id + 1000)
        clone = topic.clone.reload
      end

      other = TopicWithCallbacks.create!(id: id + 1000, title: "other")
      clone.reload.destroy!

      assert_equal other.id, clone.id
      assert TopicWithCallbacks.exists?(id)
      assert_not TopicWithCallbacks.exists?(other.id)
    end
  end

  def test_reload_and_increment_in_after_rollback_are_kept
    each_rollback(@first) do |rollback|
      topic = TopicWithCallbacks.create!(title: "topic")
      topic.after_rollback_block(:update) { |r| r.reload.increment!(:replies_count) }

      rollback.call { topic.update!(replies_count: 5) }

      assert_equal 1, topic.replies_count
      assert_not_predicate topic, :replies_count_changed?
      topic.increment!(:replies_count)
      assert_equal 2, topic.reload.replies_count
    end
  end

  def test_increment_in_after_rollback_to_a_savepoint_is_saved_with_new_record
    topic = TopicWithCallbacks.new(title: "new")
    topic.after_rollback_block(:create) { |r| r.increment!(:replies_count) }

    rollback_to_savepoint(topic) { topic.save! }
    topic.save!

    assert_equal 1, topic.reload.replies_count
  end

  def test_delete_and_destroy_in_after_rollback_are_kept
    [:delete, :destroy].each do |method|
      each_rollback(@first) do |rollback|
        topic = TopicWithCallbacks.create!(title: "original")
        topic.after_rollback_block(:update) { |r| r.public_send(method) }

        rollback.call { topic.update!(title: "attempt") }

        assert_predicate topic, :destroyed?
        assert_predicate topic, :frozen?
        assert_not TopicWithCallbacks.exists?(topic.id)
      end
    end
  end

  def test_reload_and_save_in_after_rollback_of_destroy_are_kept
    each_rollback(@first) do |rollback|
      topic = TopicWithCallbacks.create!(title: "original")
      topic.after_rollback_block(:destroy) { |r| r.reload.update!(title: "fallback") }

      rollback.call { topic.destroy! }

      assert_equal "fallback", topic.title
      assert_not_predicate topic, :changed?
      assert_equal "fallback", TopicWithCallbacks.find(topic.id).title
    end
  end

  def test_after_commit_is_called_after_another_one_wrote_without_saving
    [
      ->(r) { r.increment!(:replies_count) },
      ->(r) { r.update_columns(replies_count: 1) },
    ].each do |write|
      klass = Class.new(TopicWithCallbacks) do
        2.times do
          after_create_commit do
            write.call(self)
            history << :commit_on_create
          end
        end
      end

      assert_equal [:commit_on_create, :commit_on_create], klass.create!(title: "new").history
    end
  end

  def test_save_in_after_rollback_after_update_columns_is_not_a_create
    @first = TopicWithCallbacks.create!(title: "original")
    add_transaction_execution_blocks @first
    @first.after_rollback_block(:update) { |r| r.update!(title: "fallback") }

    rollback_to_savepoint(@first) do
      @first.update_columns(replies_count: 1)
      @first.update!(title: "attempt")
    end

    assert_equal [:rollback_on_update, :commit_on_update], @first.history
  end

  def test_after_commit_does_not_mutate_the_if_options_array
    opts = []

    Class.new(ActiveRecord::Base) do
      self.table_name = "topics"

      after_commit(if: opts, on: :create) { }
    end

    assert_empty opts
  end

  private
    def rollback_to_savepoint(record)
      record.transaction do
        record.transaction(requires_new: true) do
          yield
          raise ActiveRecord::Rollback
        end
      end
    end

    def each_rollback(record)
      yield ->(&block) { rollback_to_savepoint(record, &block) }
      yield ->(&block) {
        record.transaction do
          block.call
          raise ActiveRecord::Rollback
        end
      }
    end

    def add_transaction_execution_blocks(record)
      record.after_commit_block(:create) { |r| r.history << :commit_on_create }
      record.after_commit_block(:update) { |r| r.history << :commit_on_update }
      record.after_commit_block(:destroy) { |r| r.history << :commit_on_destroy }
      record.after_rollback_block(:create) { |r| r.history << :rollback_on_create }
      record.after_rollback_block(:update) { |r| r.history << :rollback_on_update }
      record.after_rollback_block(:destroy) { |r| r.history << :rollback_on_destroy }
    end
end

class TransactionAfterCommitCallbacksWithOptimisticLockingTest < ActiveRecord::TestCase
  class PersonWithCallbacks < ActiveRecord::Base
    self.table_name = :people

    after_create_commit { |record| record.history << :commit_on_create }
    after_update_commit { |record| record.history << :commit_on_update }
    after_destroy_commit { |record| record.history << :commit_on_destroy }

    def history
      @history ||= []
    end
  end

  def test_after_commit_callbacks_with_optimistic_locking
    person = PersonWithCallbacks.create!(first_name: "first name")
    person.update!(first_name: "another name")
    person.destroy

    assert_equal [:commit_on_create, :commit_on_update, :commit_on_destroy], person.history
  end

  def test_save_in_after_rollback_to_a_savepoint_uses_the_restored_lock_version
    person = PersonWithCallbacks.create!(first_name: "original")
    person.singleton_class.after_rollback(on: :update) { update!(first_name: "fallback") }

    person.transaction do
      person.transaction(requires_new: true) do
        person.update!(first_name: "attempt")
        raise ActiveRecord::Rollback
      end
    end

    assert_equal "fallback", person.reload.first_name
    assert_equal 1, person.lock_version
  end
end

class CallbacksOnMultipleActionsTest < ActiveRecord::TestCase
  self.use_transactional_tests = false

  class TopicWithCallbacksOnMultipleActions < ActiveRecord::Base
    self.table_name = :topics

    after_commit(on: [:create, :destroy]) { |record| record.history << :create_and_destroy }
    after_commit(on: [:create, :update]) { |record| record.history << :create_and_update }
    after_commit(on: [:update, :destroy]) { |record| record.history << :update_and_destroy }

    before_commit(if: :save_before_commit_history) { |record| record.history << :before_commit }
    before_commit(if: :update_title) { |record| record.update(title: "before commit title") }

    def clear_history
      @history = []
    end

    def history
      @history ||= []
    end

    attr_accessor :save_before_commit_history, :update_title
  end

  def test_after_commit_on_multiple_actions
    topic = TopicWithCallbacksOnMultipleActions.new
    topic.save
    assert_equal [:create_and_update, :create_and_destroy], topic.history

    topic.clear_history
    topic.approved = true
    topic.save
    assert_equal [:update_and_destroy, :create_and_update], topic.history

    topic.clear_history
    topic.destroy
    assert_equal [:update_and_destroy, :create_and_destroy], topic.history
  end

  def test_before_commit_actions
    topic = TopicWithCallbacksOnMultipleActions.new
    topic.save_before_commit_history = true
    topic.save

    assert_equal [:before_commit, :create_and_update, :create_and_destroy], topic.history
  end

  def test_before_commit_update_in_same_transaction
    topic = TopicWithCallbacksOnMultipleActions.new
    topic.update_title = true
    topic.save

    assert_equal "before commit title", topic.title
    assert_equal "before commit title", topic.reload.title
  end
end

class BeforeCommitRollbackTest < ActiveRecord::TestCase
  self.use_transactional_tests = false
  fixtures :topics

  class TopicWithBeforeCommitRollback < ActiveRecord::Base
    self.table_name = :topics

    attr_accessor :abort_before_update, :rollback_before_commit

    before_update { throw :abort if abort_before_update }
    before_commit { raise ActiveRecord::Rollback if rollback_before_commit }
  end

  def setup
    @topic = TopicWithBeforeCommitRollback.find(1)
    @topic.rollback_before_commit = true
  end

  def test_save_returns_falsy_when_before_commit_rolls_back_create
    topic = TopicWithBeforeCommitRollback.new(title: "rolled back", rollback_before_commit: true)

    assert_not topic.save
    assert_not_predicate topic, :persisted?
    assert_not TopicWithBeforeCommitRollback.exists?(title: "rolled back")
  end

  def test_save_returns_falsy_when_before_commit_rolls_back_update
    @topic.title = "rolled back"

    assert_not @topic.save
    assert_not_equal "rolled back", @topic.reload.title
  end

  def test_destroy_returns_falsy_when_before_commit_rolls_back
    assert_not @topic.destroy
    assert TopicWithBeforeCommitRollback.exists?(@topic.id)
  end

  def test_destroy_bang_raises_when_before_commit_rolls_back
    assert_raises(ActiveRecord::RecordNotDestroyed) { @topic.destroy! }
    assert TopicWithBeforeCommitRollback.exists?(@topic.id)
  end

  def test_save_returns_false_when_aborted_with_before_commit_callbacks
    @topic.abort_before_update = true
    @topic.title = "aborted"

    assert_equal false, @topic.save
  end

  def test_save_in_explicit_transaction_returns_true_when_before_commit_rolls_back
    @topic.title = "rolled back"

    TopicWithBeforeCommitRollback.transaction do
      assert @topic.save
    end

    assert_not_equal "rolled back", @topic.reload.title
  end
end

class CallbackOrderTest < ActiveRecord::TestCase
  self.use_transactional_tests = false

  module Behavior
    extend ActiveSupport::Concern

    included do
      self.table_name = :topics

      after_commit { |record| record.history << 3 }
      after_commit { |record| record.history << 4 }
      after_commit(prepend: true) { |record| record.history << "prepend 1" }
      after_commit(prepend: true) { |record| record.history << "prepend 2" }
      after_save_commit { |record| record.history << "save" }
      after_create_commit { |record| record.history << "create" }
      after_update_commit { |record| record.history << "update" }
      after_destroy_commit { |record| record.history << "destroy" }

      after_rollback { |record| record.history << "rollback1" }
      after_rollback { |record| record.history << "rollback2" }

      before_commit { |record| record.history << 1 }
      before_commit { |record| record.history << 2 }
    end

    def clear_history
      @history = []
    end

    def history
      @history ||= []
    end
  end

  run_after_transaction_callbacks_in_order_defined_was = ActiveRecord.run_after_transaction_callbacks_in_order_defined
  ActiveRecord.run_after_transaction_callbacks_in_order_defined = true
  class TopicWithCallbacksWithSpecificOrderWithSettingTrue < ActiveRecord::Base
    include Behavior
  end
  ActiveRecord.run_after_transaction_callbacks_in_order_defined = run_after_transaction_callbacks_in_order_defined_was

  run_after_transaction_callbacks_in_order_defined_was = ActiveRecord.run_after_transaction_callbacks_in_order_defined
  ActiveRecord.run_after_transaction_callbacks_in_order_defined = false
  class TopicWithCallbacksWithSpecificOrderWithSettingFalse < ActiveRecord::Base
    include Behavior
  end
  ActiveRecord.run_after_transaction_callbacks_in_order_defined = run_after_transaction_callbacks_in_order_defined_was

  def test_callbacks_run_in_order_defined_in_model_if_using_run_after_transaction_callbacks_in_order_defined
    topic = TopicWithCallbacksWithSpecificOrderWithSettingTrue.new
    topic.save
    assert_equal [1, 2, "prepend 2", "prepend 1", 3, 4, "save", "create"], topic.history

    topic.clear_history
    topic.approved = true
    topic.save
    assert_equal [1, 2, "prepend 2", "prepend 1", 3, 4, "save", "update"], topic.history

    topic.clear_history
    topic.transaction do
      topic.approved = false
      topic.save
      raise ActiveRecord::Rollback
    end
    assert_equal ["rollback1", "rollback2"], topic.history

    topic.clear_history
    topic.destroy
    assert_equal [1, 2, "prepend 2", "prepend 1", 3, 4, "destroy"], topic.history
  end

  def test_callbacks_run_in_reverse_order_defined_in_model_if_not_using_run_after_transaction_callbacks_in_order_defined
    topic = TopicWithCallbacksWithSpecificOrderWithSettingFalse.new
    topic.save
    assert_equal [1, 2, "create", "save", 4, 3, "prepend 1", "prepend 2"], topic.history

    topic.clear_history
    topic.approved = true
    topic.save
    assert_equal [1, 2, "update", "save", 4, 3, "prepend 1", "prepend 2"], topic.history

    topic.clear_history
    topic.transaction do
      topic.approved = false
      topic.save
      raise ActiveRecord::Rollback
    end
    assert_equal ["rollback2", "rollback1"], topic.history

    topic.clear_history
    topic.destroy
    assert_equal [1, 2, "destroy", 4, 3, "prepend 1", "prepend 2"], topic.history
  end
end

class CallbacksOnDestroyUpdateActionRaceTest < ActiveRecord::TestCase
  self.use_transactional_tests = false

  class TopicWithHistory < ActiveRecord::Base
    self.table_name = :topics

    def self.clear_history
      @@history = []
    end

    def self.history
      @@history ||= []
    end
  end

  class TopicWithCallbacksOnDestroy < TopicWithHistory
    after_commit(on: :destroy) { |record| record.class.history << :commit_on_destroy }
    after_rollback(on: :destroy) { |record| record.class.history << :rollback_on_destroy }

    before_destroy :before_destroy_for_transaction

    private
      def before_destroy_for_transaction; end
  end

  class TopicWithCallbacksOnUpdate < TopicWithHistory
    after_commit(on: :update) { |record| record.class.history << :commit_on_update }

    before_save :before_save_for_transaction

    private
      def before_save_for_transaction; end
  end

  def test_trigger_once_on_multiple_deletion_within_transaction
    TopicWithCallbacksOnDestroy.clear_history
    topic = TopicWithCallbacksOnDestroy.new
    topic.save
    topic_clone = TopicWithCallbacksOnDestroy.find(topic.id)

    topic.define_singleton_method(:before_destroy_for_transaction) do
      topic_clone.destroy
    end

    topic.destroy

    assert_equal [:commit_on_destroy], TopicWithCallbacksOnDestroy.history
  end

  def test_trigger_once_on_multiple_deletions
    TopicWithCallbacksOnDestroy.clear_history
    topic = TopicWithCallbacksOnDestroy.new
    topic.save
    topic_clone = TopicWithCallbacksOnDestroy.find(topic.id)

    topic.destroy
    topic.destroy
    topic_clone.destroy

    assert_equal [:commit_on_destroy], TopicWithCallbacksOnDestroy.history
  end

  def test_trigger_once_on_multiple_deletions_in_a_transaction
    TopicWithCallbacksOnDestroy.clear_history
    topic = TopicWithCallbacksOnDestroy.new
    topic.save

    TopicWithCallbacksOnDestroy.transaction do
      topic.destroy
      topic.destroy
    end

    assert_equal [:commit_on_destroy], TopicWithCallbacksOnDestroy.history
  end

  def test_rollback_on_multiple_deletions
    TopicWithCallbacksOnDestroy.clear_history
    topic = TopicWithCallbacksOnDestroy.new
    topic.save
    topic_clone = TopicWithCallbacksOnDestroy.find(topic.id)

    topic.define_singleton_method(:before_destroy_for_transaction) do
      topic_clone.update!(author_name: "Test Author Clone")
      topic_clone.destroy
    end

    TopicWithCallbacksOnDestroy.transaction do
      topic.update!(author_name: "Test Author")
      topic.destroy
      raise ActiveRecord::Rollback
    end

    assert_not_predicate topic, :destroyed?
    assert_not_predicate topic_clone, :destroyed?
    assert_equal [nil, "Test Author"], topic.author_name_change_to_be_saved
    assert_equal [nil, "Test Author Clone"], topic_clone.author_name_change_to_be_saved

    assert_equal [:rollback_on_destroy], TopicWithCallbacksOnDestroy.history
  end

  def test_trigger_on_update_where_row_was_deleted
    TopicWithCallbacksOnUpdate.clear_history
    topic = TopicWithCallbacksOnUpdate.new
    topic.save
    topic_clone = TopicWithCallbacksOnUpdate.find(topic.id)

    topic_clone.define_singleton_method(:before_save_for_transaction) do
      topic.destroy
    end

    topic_clone.author_name = "Test Author"
    topic_clone.save

    assert_equal [], TopicWithCallbacksOnUpdate.history
  end
end

class CallbacksOnActionAndConditionTest < ActiveRecord::TestCase
  self.use_transactional_tests = false

  class TopicWithCallbacksOnActionAndCondition < ActiveRecord::Base
    self.table_name = :topics

    after_commit(on: [:create, :update], if: :run_callback?) { |record| record.history << :create_or_update }

    def clear_history
      @history = []
    end

    def history
      @history ||= []
    end

    def run_callback?
      self.history << :run_callback?
      true
    end

    attr_accessor :save_before_commit_history, :update_title
  end

  def test_callback_on_action_with_condition
    topic = TopicWithCallbacksOnActionAndCondition.new
    topic.save
    assert_equal [:run_callback?, :create_or_update], topic.history

    topic.clear_history
    topic.approved = true
    topic.save
    assert_equal [:run_callback?, :create_or_update], topic.history

    topic.clear_history
    topic.destroy
    assert_equal [], topic.history
  end
end

class CallbacksOnMultipleInstancesInATransactionTest < ActiveRecord::TestCase
  class TopicWithTitleHistory < ActiveRecord::Base
    self.table_name = :topics

    def self.clear_history
      @@history = []
    end

    def self.history
      @@history ||= []
    end

    after_create_commit { |record| record.class.history << "Created (title = #{record.title.inspect})" }
    after_update_commit { |record| record.class.history << "Updated (title = #{record.title.inspect})" }
    after_destroy_commit { |record| record.class.history << "Destroyed (title = #{record.title.inspect})" }
  end

  def test_created_callback_called_on_last_to_save_of_separate_instances_in_a_transaction
    with_run_commit_callbacks_on_first_saved_instances_in_transaction(false) do
      TopicWithTitleHistory.clear_history

      TopicWithTitleHistory.transaction do
        topic = TopicWithTitleHistory.create!(title: "A")
        TopicWithTitleHistory.find(topic.id).update!(title: "B")
      end

      assert_equal ['Created (title = "B")'], TopicWithTitleHistory.history
    end
  end

  def test_created_callback_called_on_first_to_save_in_transaction_with_old_configuration
    with_run_commit_callbacks_on_first_saved_instances_in_transaction(true) do
      TopicWithTitleHistory.clear_history

      TopicWithTitleHistory.transaction do
        topic = TopicWithTitleHistory.create!(title: "A")
        TopicWithTitleHistory.find(topic.id).update!(title: "B")
      end

      assert_equal ['Created (title = "A")'], TopicWithTitleHistory.history
    end
  end

  def test_updated_callback_called_on_last_to_save_of_separate_instances_in_a_transaction
    with_run_commit_callbacks_on_first_saved_instances_in_transaction(false) do
      topic = TopicWithTitleHistory.create!(title: "one")
      TopicWithTitleHistory.clear_history

      TopicWithTitleHistory.transaction do
        TopicWithTitleHistory.find(topic.id).update!(title: "two")
        TopicWithTitleHistory.find(topic.id).update!(title: "three")
      end

      assert_equal ['Updated (title = "three")'], TopicWithTitleHistory.history
    end
  end

  def test_updated_callback_called_on_first_to_save_in_transaction_with_old_configuration
    with_run_commit_callbacks_on_first_saved_instances_in_transaction(true) do
      topic = TopicWithTitleHistory.create!(title: "one")
      TopicWithTitleHistory.clear_history

      TopicWithTitleHistory.transaction do
        TopicWithTitleHistory.find(topic.id).update!(title: "two")
        TopicWithTitleHistory.find(topic.id).update!(title: "three")
      end

      assert_equal ['Updated (title = "two")'], TopicWithTitleHistory.history
    end
  end

  def test_destroyed_callback_called_on_destroyed_instance_when_preceded_in_transaction_by_save_from_separate_instance
    with_run_commit_callbacks_on_first_saved_instances_in_transaction(false) do
      topic = TopicWithTitleHistory.create!(title: "one")
      TopicWithTitleHistory.clear_history

      TopicWithTitleHistory.transaction do
        TopicWithTitleHistory.find(topic.id).update!(title: "two")
        TopicWithTitleHistory.find(topic.id).destroy!
      end

      assert_equal ['Destroyed (title = "two")'], TopicWithTitleHistory.history
    end
  end

  def test_updated_callback_called_on_first_to_save_when_followed_in_transaction_by_destroy_from_separate_instance_with_old_configuration
    with_run_commit_callbacks_on_first_saved_instances_in_transaction(true) do
      topic = TopicWithTitleHistory.create!(title: "one")
      TopicWithTitleHistory.clear_history

      TopicWithTitleHistory.transaction do
        TopicWithTitleHistory.find(topic.id).update!(title: "two")
        TopicWithTitleHistory.find(topic.id).destroy!
      end

      assert_equal ['Updated (title = "two")'], TopicWithTitleHistory.history
    end
  end

  def test_destroyed_callbacks_called_on_destroyed_instance_even_when_followed_by_update_from_separate_instances_in_a_transaction
    with_run_commit_callbacks_on_first_saved_instances_in_transaction(false) do
      topic = TopicWithTitleHistory.create!(title: "one")
      TopicWithTitleHistory.clear_history

      TopicWithTitleHistory.transaction do
        TopicWithTitleHistory.find(topic.id).destroy!
        topic.update!(title: "two")
      end

      assert_equal ['Destroyed (title = "one")'], TopicWithTitleHistory.history
    end
  end

  def test_destroyed_callbacks_called_on_first_saved_instance_in_transaction_with_old_configuration
    with_run_commit_callbacks_on_first_saved_instances_in_transaction(true) do
      topic = TopicWithTitleHistory.create!(title: "one")
      TopicWithTitleHistory.clear_history

      TopicWithTitleHistory.transaction do
        TopicWithTitleHistory.find(topic.id).destroy!
        topic.update!(title: "two")
      end

      assert_equal ['Destroyed (title = "one")'], TopicWithTitleHistory.history
    end
  end

  def with_run_commit_callbacks_on_first_saved_instances_in_transaction(value, model: ActiveRecord::Base)
    old = model.run_commit_callbacks_on_first_saved_instances_in_transaction
    model.run_commit_callbacks_on_first_saved_instances_in_transaction = value
    yield
  ensure
    model.run_commit_callbacks_on_first_saved_instances_in_transaction = old
    if model != ActiveRecord::Base && !old
      # reset the class_attribute
      model.singleton_class.remove_method(:run_commit_callbacks_on_first_saved_instances_in_transaction)
    end
  end
end

class SetCallbackTest < ActiveRecord::TestCase
  self.use_transactional_tests = false

  class TopicWithHistory < ActiveRecord::Base
    self.table_name = :topics
    self.run_commit_callbacks_on_first_saved_instances_in_transaction = true

    def self.clear_history
      @@history = []
    end

    def self.history
      @@history ||= []
    end
  end

  class TopicWithCallbacksOnUpdate < TopicWithHistory
    after_commit :after_commit_on_update_1, on: :update
    after_update_commit :after_commit_on_update_2

    private
      def after_commit_on_update_1
        self.class.history << :after_commit_on_update_1
      end

      def after_commit_on_update_2
        self.class.history << :after_commit_on_update_2
      end
  end

  def test_set_callback_with_on
    topic = TopicWithCallbacksOnUpdate.create!(title: "New topic", written_on: Date.today)
    assert_empty TopicWithCallbacksOnUpdate.history

    topic.update!(title: "Updated topic 1")
    expected_history = [:after_commit_on_update_2, :after_commit_on_update_1]
    assert_equal expected_history, TopicWithCallbacksOnUpdate.history

    TopicWithCallbacksOnUpdate.skip_callback(:commit, :after, :after_commit_on_update_2)
    topic.update!(title: "Updated topic 2")
    expected_history << :after_commit_on_update_1
    assert_equal expected_history, TopicWithCallbacksOnUpdate.history

    TopicWithCallbacksOnUpdate.set_callback(:commit, :after, :after_commit_on_update_2, on: :update)
    topic = TopicWithCallbacksOnUpdate.create!(title: "New topic", written_on: Date.today)
    topic.update!(title: "Updated topic 3")
    expected_history << :after_commit_on_update_2
    expected_history << :after_commit_on_update_1
    assert_equal expected_history, TopicWithCallbacksOnUpdate.history
  end

  if RUBY_VERSION >= "4.0"
    def test_transaction_callbacks_with_on_option_are_ractor_shareable
      ActiveSupport::Ractors.with(unshareable_proc_action: :raise) do
        assert_nothing_raised do
          klass = Class.new do
            include ActiveSupport::Callbacks
            include ActiveRecord::Transactions

            def noop; end
          end

          klass.after_commit :noop, on: [:create, :update]
          klass.after_rollback :noop, on: :destroy
        end
      end
    end
  end
end
