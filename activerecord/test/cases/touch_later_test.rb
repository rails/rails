# frozen_string_literal: true

require "cases/helper"
require "concurrent/atomic/cyclic_barrier"
require "models/account"
require "models/entry"
require "models/invoice"
require "models/line_item"
require "models/message"
require "models/topic"
require "models/node"
require "models/tree"
require "models/owner"
require "models/pet"

class TouchLaterTest < ActiveRecord::TestCase
  fixtures :nodes, :trees, :owners, :pets

  def test_touch_later_raise_if_non_persisted
    invoice = Invoice.new
    Invoice.transaction do
      assert_not_predicate invoice, :persisted?
      assert_raises(ActiveRecord::ActiveRecordError) do
        invoice.touch_later
      end
    end
  end

  def test_touch_later_dont_set_dirty_attributes
    invoice = Invoice.create!
    invoice.touch_later
    assert_not_predicate invoice, :changed?
  end

  def test_touch_later_respects_no_touching_policy
    time = Time.now.utc - 25.days
    topic = Topic.create!(updated_at: time, created_at: time)
    Topic.no_touching do
      topic.touch_later
    end
    assert_equal time.to_i, topic.updated_at.to_i
  end

  def test_touch_later_update_the_attributes
    time = Time.now.utc - 25.days
    topic = Topic.create!(updated_at: time, created_at: time)
    assert_equal time.to_i, topic.updated_at.to_i
    assert_equal time.to_i, topic.created_at.to_i

    Topic.transaction do
      topic.touch_later(:created_at)
      assert_not_equal time.to_i, topic.updated_at.to_i
      assert_not_equal time.to_i, topic.created_at.to_i

      assert_equal time.to_i, topic.reload.updated_at.to_i
      assert_equal time.to_i, topic.reload.created_at.to_i
    end
    assert_not_equal time.to_i, topic.reload.updated_at.to_i
    assert_not_equal time.to_i, topic.reload.created_at.to_i
  end

  def test_touch_touches_immediately
    time = Time.now.utc - 25.days
    topic = Topic.create!(updated_at: time, created_at: time)
    assert_equal time.to_i, topic.updated_at.to_i
    assert_equal time.to_i, topic.created_at.to_i

    Topic.transaction do
      topic.touch_later(:created_at)
      topic.touch

      assert_not_equal time, topic.reload.updated_at
      assert_not_equal time, topic.reload.created_at
    end
  end

  def test_touch_later_an_association_dont_autosave_parent
    time = Time.now.utc - 25.days
    line_item = LineItem.create!(amount: 1)
    invoice = Invoice.create!(line_items: [line_item])
    invoice.touch(time: time)

    Invoice.transaction do
      line_item.update(amount: 2)
      assert_equal time.to_i, invoice.reload.updated_at.to_i
    end

    assert_not_equal time.to_i, invoice.updated_at.to_i
  end

  def test_touch_touches_immediately_with_a_custom_time
    time = (Time.now.utc - 25.days).change(nsec: 0)
    topic = Topic.create!(updated_at: time, created_at: time)
    assert_equal time, topic.updated_at
    assert_equal time, topic.created_at

    Topic.transaction do
      topic.touch_later(:created_at)
      time = Time.now.utc - 2.days
      topic.touch(time: time)

      assert_equal time.to_i, topic.reload.updated_at.to_i
      assert_equal time.to_i, topic.reload.created_at.to_i
    end
  end

  def test_touch_later_dont_hit_the_db
    invoice = Invoice.create!
    assert_no_queries do
      invoice.touch_later
    end
  end

  def test_touching_three_deep
    previous_tree_updated_at        = trees(:root).updated_at
    previous_grandparent_updated_at = nodes(:grandparent).updated_at
    previous_parent_updated_at      = nodes(:parent_a).updated_at
    previous_child_updated_at       = nodes(:child_one_of_a).updated_at

    travel 5.seconds do
      Node.create! parent: nodes(:child_one_of_a), tree: trees(:root)
    end

    assert_not_equal nodes(:child_one_of_a).reload.updated_at, previous_child_updated_at
    assert_not_equal nodes(:parent_a).reload.updated_at, previous_parent_updated_at
    assert_not_equal nodes(:grandparent).reload.updated_at, previous_grandparent_updated_at
    assert_not_equal trees(:root).reload.updated_at, previous_tree_updated_at
  end

  def test_applying_a_deferred_touch_does_not_touch_a_parent_touched_before
    root = nil

    Node.transaction do
      root = Node.create!(tree: trees(:root))
      parent = Node.create!(tree: trees(:root), parent: root)
      Node.create!(tree: trees(:root), parent: parent)
    end

    assert_equal Node.find(root.id).updated_at, root.updated_at
  end

  def test_applying_a_deferred_touch_does_not_touch_a_has_one_again
    message = Message.create!
    Entry.create!(entryable: message, account_id: 1)

    queries = capture_sql { Message.transaction { message.touch_later } }

    assert_equal 1, queries.grep(/UPDATE .*entries/).size
  end

  def test_applying_a_deferred_touch_keeps_the_saved_changes
    owner = owners(:blackbeard)

    Owner.transaction do
      owner.update!(name: "Edward")
      owner.touch_later
    end

    assert_predicate owner, :saved_change_to_name?
  end

  def test_touch_after_an_applied_deferred_touch_touches_the_parent
    pet = pets(:parrot)
    Pet.transaction { pet.touch_later }

    travel_to(Time.utc(2026, 1, 3)) { pet.touch }

    assert_equal Time.utc(2026, 1, 3), pet.owner.reload.updated_at
    assert_predicate pet, :saved_change_to_updated_at?
  end

  def test_touching_through_nested_attributes_without_before_committed_on_all_records
    original = ActiveRecord.before_committed_on_all_records
    ActiveRecord.before_committed_on_all_records = false

    time = Time.now.utc - 25.days

    owner = owners(:blackbeard)

    owner.touch(time: time)

    assert_equal time.to_i, owner.reload.updated_at.to_i

    owner.update pets_attributes: { "0" => { id: "1", name: "Alfred" } }

    # The second copy of the record is not touched, so the owner's updated_at
    # remains the same.
    assert_equal time.to_i, owner.reload.updated_at.to_i
  ensure
    ActiveRecord.before_committed_on_all_records = original
  end

  def test_touching_through_nested_attributes_with_before_committed_on_all_records
    original = ActiveRecord.before_committed_on_all_records
    ActiveRecord.before_committed_on_all_records = true

    time = Time.now.utc - 25.days

    owner = owners(:blackbeard)

    owner.touch(time: time)

    assert_equal time.to_i, owner.reload.updated_at.to_i

    owner.update pets_attributes: { "0" => { id: "1", name: "Alfred" } }

    assert_not_equal time.to_i, owner.reload.updated_at.to_i
  ensure
    ActiveRecord.before_committed_on_all_records = original
  end

  class TransactionTest < ActiveRecord::TestCase
    self.use_transactional_tests = false

    def test_saving_parent_after_committed_association_touch
      owner = travel_to(Time.utc(2026, 1, 1)) { Owner.create! }

      travel_to(Time.utc(2026, 1, 2)) { Pet.create!(owner: owner) }
      assert_equal Time.utc(2026, 1, 2), Owner.find(owner.id).updated_at

      travel_to(Time.utc(2026, 1, 3)) { owner.update!(name: "Updated") }
      assert_equal Time.utc(2026, 1, 3), owner.reload.updated_at
    end

    def test_saving_parent_after_rolled_back_association_touch
      owner = travel_to(Time.utc(2026, 1, 1)) { Owner.create! }

      travel_to(Time.utc(2026, 1, 2)) do
        Owner.transaction do
          Pet.create!(owner: owner)
          raise ActiveRecord::Rollback
        end
      end
      assert_equal Time.utc(2026, 1, 1), Owner.find(owner.id).updated_at

      travel_to(Time.utc(2026, 1, 3)) { owner.update!(name: "Updated") }
      assert_equal Time.utc(2026, 1, 3), owner.reload.updated_at
    end

    def test_rolling_back_savepoint_keeps_only_the_outer_deferred_touch
      owner = travel_to(Time.utc(2026, 1, 1)) { Owner.create! }

      Owner.transaction do
        travel_to(Time.utc(2026, 1, 2)) { Pet.create!(owner: owner) }
        Owner.transaction(requires_new: true) do
          travel_to(Time.utc(2026, 1, 3)) { owner.touch_later(:happy_at) }
          raise ActiveRecord::Rollback
        end
      end

      owner.reload
      assert_equal Time.utc(2026, 1, 2), owner.updated_at
      assert_nil owner.happy_at
    end

    def test_rolling_back_outer_transaction_discards_touch_from_released_savepoint
      owner = travel_to(Time.utc(2026, 1, 1)) { Owner.create! }

      Owner.transaction do
        Owner.transaction(requires_new: true) do
          travel_to(Time.utc(2026, 1, 2)) { Pet.create!(owner: owner) }
        end
        raise ActiveRecord::Rollback
      end
      assert_equal Time.utc(2026, 1, 1), Owner.find(owner.id).updated_at

      travel_to(Time.utc(2026, 1, 3)) { owner.update!(name: "Updated") }
      assert_equal Time.utc(2026, 1, 3), owner.reload.updated_at
    end

    def test_rolling_back_immediate_touch_in_savepoint_keeps_the_outer_deferred_touch
      owner = travel_to(Time.utc(2026, 1, 1)) { Owner.create! }

      Owner.transaction do
        travel_to(Time.utc(2026, 1, 2)) { Pet.create!(owner: owner) }
        Owner.transaction(requires_new: true) do
          owner.touch(time: Time.utc(2026, 1, 3))
          raise ActiveRecord::Rollback
        end
      end

      assert_equal Time.utc(2026, 1, 2), owner.reload.updated_at
    end

    def test_repeated_touch_later_keeps_the_names_given_before
      owner = travel_to(Time.utc(2026, 1, 1)) { Owner.create! }

      Owner.transaction do
        travel_to(Time.utc(2026, 1, 2)) { owner.touch_later(:happy_at) }
        travel_to(Time.utc(2026, 1, 3)) { owner.touch_later }
      end

      owner.reload
      assert_equal Time.utc(2026, 1, 3), owner.happy_at
      assert_equal Time.utc(2026, 1, 3), owner.updated_at
    end

    def test_touch_later_after_an_immediate_touch_is_applied
      owner = travel_to(Time.utc(2026, 1, 1)) { Owner.create! }

      Owner.transaction do
        travel_to(Time.utc(2026, 1, 2)) { owner.touch_later }
        owner.touch(time: Time.utc(2026, 1, 3))
        travel_to(Time.utc(2026, 1, 4)) { owner.touch_later }
      end

      assert_equal Time.utc(2026, 1, 4), owner.reload.updated_at
    end

    def test_immediate_touch_replaces_the_deferred_touch
      owner = travel_to(Time.utc(2026, 1, 1)) { Owner.create! }

      Owner.transaction do
        travel_to(Time.utc(2026, 1, 3)) { owner.touch_later }
        owner.touch(time: Time.utc(2026, 1, 2))
      end

      assert_equal Time.utc(2026, 1, 2), owner.reload.updated_at
    end

    def test_deferred_touch_is_not_applied_to_a_dup
      owner = travel_to(Time.utc(2026, 1, 1)) { Owner.create! }
      copy = nil

      Owner.transaction do
        travel_to(Time.utc(2026, 1, 2)) { owner.touch_later }
        copy = owner.dup
        travel_to(Time.utc(2026, 1, 3)) { copy.save! }
      end

      assert_equal Time.utc(2026, 1, 3), copy.reload.updated_at
    ensure
      Owner.delete(copy.id) if copy&.id
    end

    def test_deferred_touch_scheduled_after_the_others_are_applied_is_dropped_by_the_commit
      owner = travel_to(Time.utc(2026, 1, 1)) { Owner.create! }

      Owner.transaction do
        owner.touch_later
        Owner.lease_connection.current_transaction.before_commit { owner.touch_later }
      end

      owner.update!(updated_at: Time.utc(2026, 1, 3))
      assert_equal Time.utc(2026, 1, 3), owner.reload.updated_at
    end
  end

  class RollbackTest < ActiveRecord::TestCase
    self.use_transactional_tests = false

    setup do
      @owner = travel_to(Time.utc(2026, 1, 1)) { Owner.create!(name: "Original") }
    end

    teardown do
      Pet.where(owner_id: @owner.id).delete_all
      Owner.delete(@owner.id)
    end

    def test_rollback_restores_timestamps_written_by_touch_later
      Owner.transaction do
        travel_to(Time.utc(2026, 1, 2)) { @owner.touch_later(:happy_at) }
        raise ActiveRecord::Rollback
      end

      assert_equal Time.utc(2026, 1, 1), @owner.updated_at
      assert_nil @owner.happy_at
      assert_not_predicate @owner, :changed?
    end

    def test_rollback_restores_timestamps_written_by_repeated_association_touches
      Owner.transaction do
        travel_to(Time.utc(2026, 1, 2)) { Pet.create!(owner: @owner) }
        travel_to(Time.utc(2026, 1, 3)) { Pet.create!(owner: @owner) }
        raise ActiveRecord::Rollback
      end

      assert_equal Time.utc(2026, 1, 1), @owner.updated_at
      assert_not_predicate @owner, :changed?
    end

    def test_savepoint_rollback_restores_timestamp_of_outer_deferred_touch
      Owner.transaction do
        travel_to(Time.utc(2026, 1, 2)) { @owner.touch_later }

        Owner.transaction(requires_new: true) do
          travel_to(Time.utc(2026, 1, 3)) { @owner.touch_later }
          raise ActiveRecord::Rollback
        end

        assert_equal Time.utc(2026, 1, 2), @owner.updated_at
        assert_not_predicate @owner, :changed?
      end
    end

    def test_saving_at_the_time_of_a_rolled_back_touch_updates_the_timestamp
      travel_to(Time.utc(2026, 1, 2)) do
        Owner.transaction do
          @owner.touch_later
          raise ActiveRecord::Rollback
        end

        @owner.update!(name: "Updated")
      end

      assert_equal Time.utc(2026, 1, 2), @owner.reload.updated_at
    end

    def test_rollback_keeps_timestamp_assigned_after_touch_later
      Owner.transaction do
        travel_to(Time.utc(2026, 1, 2)) { @owner.touch_later }
        @owner.updated_at = Time.utc(2026, 1, 3)
        raise ActiveRecord::Rollback
      end

      assert_equal Time.utc(2026, 1, 3), @owner.updated_at
      assert_equal Time.utc(2026, 1, 1), @owner.updated_at_was
    end

    def test_rollback_of_a_save_after_touch_later_keeps_the_original_timestamp
      Owner.transaction do
        travel_to(Time.utc(2026, 1, 2)) { @owner.touch_later }
        travel_to(Time.utc(2026, 1, 3)) { @owner.update!(name: "Updated") }
        raise ActiveRecord::Rollback
      end

      assert_equal "Original", @owner.name_was
      assert_equal Time.utc(2026, 1, 1), @owner.updated_at_was
    end

    def test_rollback_keeps_saved_timestamp_after_touching_again
      Owner.transaction do
        travel_to(Time.utc(2026, 1, 2)) { @owner.touch_later }
        travel_to(Time.utc(2026, 1, 3)) { @owner.update!(name: "Updated") }
        travel_to(Time.utc(2026, 1, 4)) { @owner.touch_later }
        raise ActiveRecord::Rollback
      end

      assert_equal Time.utc(2026, 1, 3), @owner.updated_at
      assert_equal Time.utc(2026, 1, 1), @owner.updated_at_was
    end

    def test_rollback_of_a_touch_later_after_a_save_keeps_the_original_timestamp
      Owner.transaction do
        travel_to(Time.utc(2026, 1, 2)) { @owner.update!(name: "Updated") }
        travel_to(Time.utc(2026, 1, 3)) { @owner.touch_later }
        raise ActiveRecord::Rollback
      end

      assert_equal Time.utc(2026, 1, 1), @owner.updated_at_was
    end

    def test_rollback_restores_timestamp_after_immediate_touch_in_savepoint
      Owner.transaction do
        travel_to(Time.utc(2026, 1, 2)) { @owner.touch_later }
        Owner.transaction(requires_new: true) { @owner.touch(time: Time.utc(2026, 1, 3)) }
        raise ActiveRecord::Rollback
      end

      assert_equal Time.utc(2026, 1, 1), @owner.updated_at_was
    end

    def test_failed_commit_restores_timestamp_after_the_deferred_touch_is_applied
      assert_raises(RuntimeError) do
        Owner.transaction do
          travel_to(Time.utc(2026, 1, 2)) { @owner.touch_later }
          Owner.lease_connection.current_transaction.before_commit { raise "failed" }
        end
      end

      assert_equal Time.utc(2026, 1, 1), Owner.find(@owner.id).updated_at
      assert_equal Time.utc(2026, 1, 1), @owner.updated_at_was
    end

    def test_rollback_restores_timestamp_of_a_destroyed_record
      Owner.transaction do
        travel_to(Time.utc(2026, 1, 2)) { @owner.touch_later }
        @owner.destroy!
        raise ActiveRecord::Rollback
      end

      assert_not_predicate @owner, :frozen?
      assert_equal Time.utc(2026, 1, 1), @owner.updated_at
      assert_not_predicate @owner, :changed?
    end

    def test_rollback_restores_timestamp_of_a_deleted_record
      Owner.transaction do
        travel_to(Time.utc(2026, 1, 2)) { @owner.touch_later }
        @owner.delete
        raise ActiveRecord::Rollback
      end

      assert_not_predicate @owner, :frozen?
      assert_equal Time.utc(2026, 1, 1), @owner.updated_at
      travel_to(Time.utc(2026, 1, 3)) { @owner.update!(name: "Updated") }
      assert_equal Time.utc(2026, 1, 3), @owner.reload.updated_at
    end

    def test_savepoint_rollback_restores_timestamp_of_a_record_touched_and_destroyed_after_a_save
      Owner.transaction do
        travel_to(Time.utc(2026, 1, 2)) { @owner.update!(name: "Updated") }

        Owner.transaction(requires_new: true) do
          travel_to(Time.utc(2026, 1, 3)) { @owner.touch_later }
          @owner.destroy!
          raise ActiveRecord::Rollback
        end

        assert_not_predicate @owner, :frozen?
        assert_equal Time.utc(2026, 1, 2), @owner.updated_at
        assert_not_predicate @owner, :changed?
      end

      assert_equal Time.utc(2026, 1, 2), @owner.reload.updated_at
    end

    def test_savepoint_rollback_of_a_deletion_keeps_the_outer_deferred_touch
      Owner.transaction do
        travel_to(Time.utc(2026, 1, 2)) { @owner.touch_later }

        Owner.transaction(requires_new: true) do
          @owner.delete
          raise ActiveRecord::Rollback
        end

        assert_equal Time.utc(2026, 1, 2), @owner.updated_at
      end

      assert_equal Time.utc(2026, 1, 2), @owner.reload.updated_at
    end

    def test_outer_rollback_restores_timestamps_touched_in_a_released_savepoint
      Owner.transaction do
        travel_to(Time.utc(2026, 1, 2)) { @owner.touch_later }
        Owner.transaction(requires_new: true) do
          travel_to(Time.utc(2026, 1, 3)) { @owner.touch_later(:happy_at) }
        end
        raise ActiveRecord::Rollback
      end

      assert_equal Time.utc(2026, 1, 1), @owner.updated_at
      assert_nil @owner.happy_at
    end

    def test_touch_later_outside_a_transaction_after_a_rollback
      Owner.transaction do
        @owner.touch_later
        raise ActiveRecord::Rollback
      end

      assert_nothing_raised { 2.times { @owner.touch_later } }
    end

    def test_save_at_the_time_of_a_rolled_back_touch_survives_another_savepoint_rollback
      travel_to(Time.utc(2026, 1, 2)) do
        Owner.transaction do
          Owner.transaction(requires_new: true) do
            @owner.touch_later
            raise ActiveRecord::Rollback
          end

          @owner.update!(name: "Updated")

          Owner.transaction(requires_new: true) do
            @owner.update!(name: "Updated again")
            raise ActiveRecord::Rollback
          end
        end
      end

      assert_equal Time.utc(2026, 1, 2), @owner.updated_at_was
    end

    def test_touch_later_in_a_rollback_callback_of_another_record_is_applied
      owner = @owner
      other = create_owner_with_after_rollback { owner.touch_later }

      Owner.transaction do
        Owner.transaction(requires_new: true) do
          other.touch
          travel_to(Time.utc(2026, 1, 2)) { @owner.touch_later(:happy_at) }
          travel_to(Time.utc(2026, 1, 3))
          raise ActiveRecord::Rollback
        end
      end

      @owner.reload
      assert_equal Time.utc(2026, 1, 3), @owner.updated_at
      assert_nil @owner.happy_at
    ensure
      travel_back
      Owner.delete(other.id) if other
    end

    def test_touch_in_a_rollback_callback_of_another_record_ignores_the_rolled_back_touch
      owner = @owner
      other = create_owner_with_after_rollback { owner.touch(time: Time.utc(2026, 1, 3)) }

      Owner.transaction do
        Owner.transaction(requires_new: true) do
          other.touch
          travel_to(Time.utc(2026, 1, 2)) { @owner.touch_later(:happy_at) }
          raise ActiveRecord::Rollback
        end
      end

      @owner.reload
      assert_equal Time.utc(2026, 1, 3), @owner.updated_at
      assert_nil @owner.happy_at
    ensure
      Owner.delete(other.id) if other
    end

    def test_outer_rollback_after_a_touch_later_in_a_rollback_callback_restores_the_original_timestamp
      touched = @owner
      other = create_owner_with_after_rollback { touched&.touch_later }

      Owner.transaction do
        Owner.transaction(requires_new: true) do
          other.touch
          travel_to(Time.utc(2026, 1, 2)) { @owner.touch_later }
          raise ActiveRecord::Rollback
        end
        touched = nil
        raise ActiveRecord::Rollback
      end

      assert_equal Time.utc(2026, 1, 1), @owner.updated_at
    ensure
      Owner.delete(other.id) if other
    end

    def test_rollback_restores_timestamp_touched_again_by_a_clone
      Owner.transaction do
        travel_to(Time.utc(2026, 1, 2)) { @owner.touch_later }
        copy = @owner.clone
        travel_to(Time.utc(2026, 1, 3)) { copy.touch_later }
        raise ActiveRecord::Rollback
      end

      assert_equal Time.utc(2026, 1, 1), @owner.updated_at
      assert_not_predicate @owner, :changed?
    end

    private
      def create_owner_with_after_rollback(&block)
        Class.new(Owner) do
          self.table_name = "owners"
          def self.name; "Owner"; end
          after_rollback(&block)
        end.create!(name: "Other")
      end
  end

  class FullCommitTest < ActiveRecord::TestCase
    self.use_transactional_tests = false

    fixtures :nodes, :trees, :owners, :pets

    def self.run(*args)
      super unless current_adapter?(:SQLite3Adapter)
    end

    module WaitForConcurrentCommit
      attr_accessor :concurrent_thread

      def before_committed!
        super
        concurrent_thread&.wait(1)
        self.concurrent_thread = nil
      end
    end

    class ConcurrentTree < ActiveRecord::Base
      prepend WaitForConcurrentCommit
      self.table_name = "trees"
    end

    class ConcurrentNode < ActiveRecord::Base
      prepend WaitForConcurrentCommit
      self.table_name = "nodes"

      belongs_to :tree, class_name: ConcurrentTree.name, touch: true
      belongs_to :parent, class_name: self.name, touch: true
    end

    def test_touch_callback_deadlocks_in_same_table
      synchronization = Concurrent::CyclicBarrier.new(2)

      assert_nothing_raised do
        concurrent_transaction do
          a = nodes(:parent_a)
          b = nodes(:parent_b)

          a.touch_later
          a.concurrent_thread = synchronization
          b.touch_later
        end

        concurrent_transaction do
          a = nodes(:parent_a)
          b = nodes(:parent_b)

          b.touch_later
          b.concurrent_thread = synchronization
          a.touch_later
        end

        resolve_threads
      end
    end

    class ConcurrentOwner < ActiveRecord::Base
      prepend WaitForConcurrentCommit
      self.table_name = "owners"
    end

    class ConcurrentPet < ActiveRecord::Base
      prepend WaitForConcurrentCommit
      self.table_name = "pets"

      belongs_to :owner, class_name: ConcurrentOwner.name, touch: true
    end

    def test_touch_callback_deadlocks_by_association_depth_across_tables
      synchronization = Concurrent::CyclicBarrier.new(2)

      assert_nothing_raised do
        concurrent_transaction do
          pets(:parrot).becomes(ConcurrentPet).update!(name: "Polly")
          synchronization.wait(1)
        end

        concurrent_transaction do
          pet = pets(:parrot).becomes(ConcurrentPet)
          pet.owner.concurrent_thread = synchronization
          pet.touch_later
        end

        resolve_threads
      end
    end

    def test_touch_callback_deadlocks_by_association_depth
      synchronization = Concurrent::CyclicBarrier.new(2)

      assert_nothing_raised do
        concurrent_transaction do
          nodes(:grandparent).update!(name: "Grandparent updated")
          synchronization.wait(1)
        end

        concurrent_transaction do
          node = nodes(:parent_a)
          node.update!(name: "Parent A updated")
          node.tree.concurrent_thread = synchronization
        end

        resolve_threads
      end
    end

    private
      def nodes(name)
        super.becomes(ConcurrentNode)
      end

      def concurrent_transaction(&block)
        @threads ||= []
        @threads << Thread.new do
          Thread.current.abort_on_exception = true
          ActiveRecord::Base.transaction(requires_new: true, &block)
        end
      end

      def resolve_threads
        @threads.each(&:join)
      end
  end
end

class TouchLaterRactorTest < ActiveRecord::TestCase
  if RUBY_VERSION >= "4.0" && !in_memory_db?
    include ActiveSupport::Testing::Isolation

    def test_association_depth_from_a_ractor
      ActiveSupport::Ractors.with(unshareable_proc_action: :raise) do
        [Node, Tree].each(&:make_reflections_shareable!)

        depths = Ractor.new do
          order = ActiveRecord::ConnectionAdapters::DeadlockPreventionOrder
          [order.association_depth(Node), order.association_depth(Tree)]
        end.value

        assert_equal [1, 0], depths
      end
    end
  end
end
