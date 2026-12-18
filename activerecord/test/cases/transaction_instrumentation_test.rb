# frozen_string_literal: true

require "cases/helper"
require "models/topic"

class TransactionInstrumentationTest < ActiveRecord::TestCase
  self.use_transactional_tests = false
  fixtures :topics

  setup do
    # Warm all lazy-loaded caches (columns, data sources, attribute methods) so no SCHEMA queries
    # fire during the instrumented block in our tests below, which would be a source of flakes.
    Topic.first
  end

  def test_start_transaction_is_triggered_when_the_transaction_is_materialized
    transactions = []
    subscriber = ActiveSupport::Notifications.subscribe("start_transaction.active_record") do |event|
      assert event.payload[:connection]
      transactions << event.payload[:transaction]
    end

    Topic.transaction do |transaction|
      assert_empty transactions # A transaction call, per se, does not trigger the event.
      topics(:first).touch
      assert_equal [transaction], transactions
    end
  ensure
    ActiveSupport::Notifications.unsubscribe(subscriber)
  end

  def test_start_transaction_is_not_triggered_for_ordinary_nested_calls
    transactions = []
    subscriber = ActiveSupport::Notifications.subscribe("start_transaction.active_record") do |event|
      assert event.payload[:connection]
      transactions << event.payload[:transaction]
    end

    Topic.transaction do |t1|
      topics(:first).touch
      assert_equal [t1], transactions

      Topic.transaction do |_t2|
        topics(:first).touch
        assert_equal [t1], transactions
      end
    end
  ensure
    ActiveSupport::Notifications.unsubscribe(subscriber)
  end

  def test_start_transaction_is_triggered_for_requires_new
    transactions = []
    subscriber = ActiveSupport::Notifications.subscribe("start_transaction.active_record") do |event|
      assert event.payload[:connection]
      transactions << event.payload[:transaction]
    end

    Topic.transaction do |t1|
      topics(:first).touch
      assert_equal [t1], transactions

      Topic.transaction(requires_new: true) do |t2|
        topics(:first).touch
        assert_equal [t1, t2], transactions
      end
    end
  ensure
    ActiveSupport::Notifications.unsubscribe(subscriber)
  end

  def test_transaction_instrumentation_on_commit
    topic = topics(:fifth)
    expected_transaction = nil

    event = assert_notification("transaction.active_record") do
      ActiveRecord::Base.transaction do |transaction|
        expected_transaction = transaction
        topic.update(title: "Ruby on Rails")
      end
    end

    assert event.payload[:connection]
    assert_same expected_transaction, event.payload[:transaction]
    assert_equal :commit, event.payload[:outcome]
  end

  def test_transaction_instrumentation_on_rollback
    topic = topics(:fifth)
    expected_transaction = nil

    event = assert_notification("transaction.active_record") do
      ActiveRecord::Base.transaction do |transaction|
        expected_transaction = transaction
        topic.update(title: "Ruby on Rails")
        raise ActiveRecord::Rollback
      end
    end

    assert event.payload[:connection]
    assert_same expected_transaction, event.payload[:transaction]
    assert_equal :rollback, event.payload[:outcome]
  end

  def test_transaction_instrumentation_with_savepoints
    topic = topics(:fifth)
    real_transaction = savepoint_transaction = nil

    events = capture_notifications("transaction.active_record") do
      ActiveRecord::Base.transaction do |transaction|
        real_transaction = transaction
        topic.update(title: "Sinatra")
        ActiveRecord::Base.transaction(requires_new: true) do |transaction|
          savepoint_transaction = transaction
          topic.update(title: "Ruby on Rails")
        end
      end
    end

    assert_equal 2, events.count
    savepoint_event, real_event = events

    assert_same savepoint_transaction, savepoint_event.payload[:transaction]
    assert_equal :commit, savepoint_event.payload[:outcome]

    assert_same real_transaction, real_event.payload[:transaction]
    assert_equal :commit, real_event.payload[:outcome]
  end

  def test_transaction_instrumentation_with_restart_parent_transaction_on_commit
    topic = topics(:fifth)

    events = capture_notifications("transaction.active_record") do
      ActiveRecord::Base.transaction do
        ActiveRecord::Base.transaction(requires_new: true) do
          topic.update(title: "Ruby on Rails")
        end
      end
    end

    if ractor_proxy?
      # Proxied nested transactions are always savepoints
      assert_equal [:commit, :commit], events.map { |event| event.payload[:outcome] }
    else
      assert_equal [:commit], events.map { |event| event.payload[:outcome] }
    end
  end

  def test_transaction_instrumentation_with_restart_parent_transaction_on_rollback
    topic = topics(:fifth)

    events = capture_notifications("transaction.active_record") do
      ActiveRecord::Base.transaction do
        ActiveRecord::Base.transaction(requires_new: true) do
          topic.update(title: "Ruby on Rails")
          raise ActiveRecord::Rollback
        end
        raise ActiveRecord::Rollback
      end
    end

    assert_equal 2, events.count
    nested, real = events
    if ractor_proxy?
      # Proxied nested transactions are always savepoints
      assert_equal :rollback, nested.payload[:outcome]
    else
      assert_equal :restart, nested.payload[:outcome]
    end
    assert_equal :rollback, real.payload[:outcome]
  end

  def test_transaction_instrumentation_with_unmaterialized_restart_parent_transactions
    assert_no_notifications("transaction.active_record") do
      ActiveRecord::Base.transaction do
        ActiveRecord::Base.transaction(requires_new: true) do
          raise ActiveRecord::Rollback
        end
      end
    end
  end

  def test_transaction_instrumentation_with_materialized_restart_parent_transactions
    topic = topics(:fifth)

    event = assert_notification("transaction.active_record") do
      ActiveRecord::Base.transaction do
        topic.update(title: "Sinatra")
        ActiveRecord::Base.transaction(requires_new: true) do
          raise ActiveRecord::Rollback
        end
      end
    end

    assert_equal :commit, event.payload[:outcome]
  end

  def test_transaction_instrumentation_with_restart_savepoint_parent_transactions
    topic = topics(:fifth)

    events = capture_notifications("transaction.active_record") do
      ActiveRecord::Base.transaction do
        topic.update(title: "Sinatry")
        ActiveRecord::Base.transaction(requires_new: true) do
          ActiveRecord::Base.transaction(requires_new: true) do
            topic.update(title: "Ruby on Rails")
            raise ActiveRecord::Rollback
          end
        end
      end
    end

    assert_equal 3, events.count
    nested, savepoint, real = events
    if ractor_proxy?
      # Proxied nested transactions are always savepoints
      assert_equal :rollback, nested.payload[:outcome]
    else
      assert_equal :restart, nested.payload[:outcome]
    end
    assert_equal :commit, savepoint.payload[:outcome]
    assert_equal :commit, real.payload[:outcome]
  end

  def test_transaction_instrumentation_with_restart_savepoint_parent_transactions_on_commit
    topic = topics(:fifth)

    event = assert_notification("transaction.active_record") do
      ActiveRecord::Base.transaction do
        topic.update(title: "Sinatra")
        ActiveRecord::Base.transaction(requires_new: true) do
        end
      end
    end

    assert_equal :commit, event.payload[:outcome]
  end

  def test_transaction_instrumentation_only_fires_if_materialized
    assert_no_notifications("transaction.active_record") do
      ActiveRecord::Base.transaction do
      end
    end
  end

  def test_transaction_instrumentation_only_fires_on_rollback_if_materialized
    assert_no_notifications("transaction.active_record") do
      ActiveRecord::Base.transaction do
        raise ActiveRecord::Rollback
      end
    end
  end

  def test_reconnecting_after_materialized_transaction_starts_new_event
    events = capture_notifications("transaction.active_record") do
      Topic.transaction do
        Topic.lease_connection.materialize_transactions
        Topic.lease_connection.reconnect!(restore_transactions: true)
      end
    end

    if ractor_proxy?
      # The main-side connection restores its own transactions, so the worker's
      # transaction continues as a single event.
      assert_equal [:commit], events.map { |event| event.payload[:outcome] }
    else
      assert_equal [:incomplete, :commit], events.map { |event| event.payload[:outcome] }
    end
  end

  def test_transaction_instrumentation_fires_before_after_commit_callbacks
    notified = false
    after_commit_triggered = false

    topic_model = Class.new(ActiveRecord::Base) do
      self.table_name = "topics"

      after_commit do
        after_commit_triggered = true
      end
    end

    subscriber = ActiveSupport::Notifications.subscribe("transaction.active_record") do |event|
      assert_not after_commit_triggered, "Transaction notification fired after the after_commit callback"
      notified = true
    end

    topic_model.create!

    assert notified
    assert after_commit_triggered
  ensure
    ActiveSupport::Notifications.unsubscribe(subscriber) if subscriber
  end

  def test_transaction_instrumentation_fires_before_after_rollback_callbacks
    notified = false
    after_rollback_triggered = false

    topic_model = Class.new(ActiveRecord::Base) do
      self.table_name = "topics"

      after_rollback do
        after_rollback_triggered = true
      end
    end

    subscriber = ActiveSupport::Notifications.subscribe("transaction.active_record") do |event|
      assert_not after_rollback_triggered, "Transaction notification fired after the after_rollback callback"
      notified = true
    end

    topic_model.transaction do
      topic_model.create!
      raise ActiveRecord::Rollback
    end

    assert notified
    assert after_rollback_triggered
  ensure
    ActiveSupport::Notifications.unsubscribe(subscriber) if subscriber
  end

  def test_sql_events_do_not_overlap
    events = capture_notifications("sql.active_record") { Topic.transaction { Topic.first } }

    assert_equal 3, events.size
    begin_event, select_event, commit_event = events

    assert begin_event.payload[:sql].start_with?("BEGIN")
    assert select_event.payload[:sql].start_with?("SELECT")
    assert commit_event.payload[:sql].start_with?("COMMIT")

    assert_operator begin_event.time, :<=, begin_event.end
    assert_operator begin_event.end, :<=, select_event.time
    assert_operator select_event.time, :<=, select_event.end
    assert_operator select_event.end, :<=, commit_event.time
    assert_operator commit_event.time, :<=, commit_event.end
  end

  def test_sql_events_do_not_overlap_with_savepoints
    events = capture_notifications("sql.active_record") do
      Topic.transaction do
        Topic.count
        Topic.transaction(requires_new: true) { Topic.first }
      end
    end

    assert_equal 6, events.size
    begin_event, count_event, savepoint_event, select_event, release_event, commit_event = events

    assert begin_event.payload[:sql].start_with?("BEGIN")
    assert count_event.payload[:sql].start_with?("SELECT")
    assert savepoint_event.payload[:sql].start_with?("SAVEPOINT")
    assert select_event.payload[:sql].start_with?("SELECT")
    assert release_event.payload[:sql].start_with?("RELEASE")
    assert commit_event.payload[:sql].start_with?("COMMIT")

    events.each_cons(2) do |a, b|
      assert_operator a.end, :<=, b.time
    end
  end

  def test_transaction_instrumentation_on_failed_commit
    topic = topics(:fifth)
    error = Class.new(StandardError)

    assert_notification("transaction.active_record") do
      assert_raises error do
        ActiveRecord::Base.lease_connection.stub(:commit_db_transaction, -> (*) { raise error }) do
          ActiveRecord::Base.transaction do
            topic.update(title: "Ruby on Rails")
          end
        end
      end
    end
  end

  unless in_memory_db?
    def test_transaction_instrumentation_on_failed_rollback
      topic = topics(:fifth)
      error = Class.new(StandardError)

      event = assert_notification("transaction.active_record") do
        assert_raises error do
          ActiveRecord::Base.lease_connection.stub(:rollback_db_transaction, -> (*) { raise error }) do
            ActiveRecord::Base.transaction do
              topic.update(title: "Ruby on Rails")
              raise ActiveRecord::Rollback
            end
          end
        end
      end

      assert_equal :incomplete, event.payload[:outcome]
    end

    def test_transaction_instrumentation_on_failed_rollback_when_unmaterialized
      error = Class.new(StandardError)

      assert_no_notifications("transaction.active_record") do
        assert_raises error do
          # Stubbing this method simulates an error that occurs when the transaction is still unmaterilized.
          Topic.lease_connection.transaction_manager.stub(:rollback_transaction, -> (*) { raise error }) do
            Topic.transaction do
              raise ActiveRecord::Rollback
            end
          end
        end
      end
    end
  end

  def test_transaction_instrumentation_on_broken_subscription
    topic = topics(:fifth)

    error = Class.new(StandardError)
    subscriber = ActiveSupport::Notifications.subscribe("transaction.active_record") do |event|
      raise error
    end

    assert_raises(error) do
      ActiveRecord::Base.transaction do
        topic.update(title: "Ruby on Rails")
      end
    end
  ensure
    ActiveSupport::Notifications.unsubscribe(subscriber) if subscriber
  end

  def test_restart_notification_of_a_savepoint_parent_runs_after_the_rollback_to_savepoint
    connection = Topic.lease_connection
    events = []
    model = Class.new(ActiveRecord::Base) do
      self.table_name = "topics"
      after_commit { events << :commit }
      after_rollback { events << :rollback }
    end

    created = nil
    restarted_once = false

    subscriber = ActiveSupport::Notifications.subscribe("transaction.active_record") do |event|
      if !restarted_once && event.payload[:connection].equal?(connection) && event.payload[:outcome] == :restart
        restarted_once = true
        created = model.create!(title: "from_savepoint_restart")
      end
    end

    connection.stub(:restart_parent_transactions?, true) do
      connection.transaction do
        # A query makes the outer transaction not restartable, so the middle one
        # is a savepoint.
        connection.select_value("SELECT 1")

        connection.transaction(requires_new: true) do
          assert_kind_of ActiveRecord::ConnectionAdapters::SavepointTransaction, connection.current_transaction
          connection.materialize_transactions

          connection.transaction(requires_new: true) do
            assert_kind_of ActiveRecord::ConnectionAdapters::RestartParentTransaction, connection.current_transaction
            raise ActiveRecord::Rollback
          end
        end
      end
    end

    assert_predicate created, :persisted?
    assert model.exists?(created.id)
    assert_equal [:commit], events
  ensure
    ActiveSupport::Notifications.unsubscribe(subscriber) if subscriber
    created&.destroy
  end

  def test_records_of_a_restarting_transaction_are_rolled_back_when_its_restart_notification_raises
    connection = Topic.lease_connection
    events = []
    model = Class.new(ActiveRecord::Base) do
      self.table_name = "topics"
      after_commit { events << :commit }
      after_rollback { events << :rollback }
    end

    created = nil
    raised_once = false

    subscriber = ActiveSupport::Notifications.subscribe("transaction.active_record") do |event|
      if !raised_once && event.payload[:connection].equal?(connection) && event.payload[:outcome] == :restart
        raised_once = true
        raise "restart subscriber failed"
      end
    end

    error = nil
    with_restart_parent_support(connection) do
      connection.transaction do
        connection.materialize_transactions

        error = assert_raises(RuntimeError) do
          connection.transaction(requires_new: true) do
            assert_kind_of ActiveRecord::ConnectionAdapters::RestartParentTransaction, connection.current_transaction
            created = model.create!(title: "from_raising_restart")
            raise ActiveRecord::Rollback
          end
        end
      end
    end

    assert_equal "restart subscriber failed", error.message
    assert_not_predicate created, :persisted?
    assert_not model.exists?(title: "from_raising_restart")
    assert_equal [:rollback], events
  ensure
    ActiveSupport::Notifications.unsubscribe(subscriber) if subscriber
    Topic.where(title: "from_raising_restart").delete_all
  end

  # Only SQLite sends the ROLLBACK with allow_retry, so only there can it
  # reconnect and leave the restore of the parent's BEGIN pending.
  if current_adapter?(:SQLite3Adapter)
    skip_under_ractor_proxy :test_restart_whose_rollback_left_a_pending_restore_begins_once

    def test_restart_whose_rollback_left_a_pending_restore_begins_once
      connection = ActiveRecord::Base.connection_pool.send(:new_connection)
      connection.define_singleton_method(:backoff) { |_| }
      statements = []
      failures = 0

      connection.stub(:restart_parent_transactions?, true) do
        connection.stub(:supports_restart_db_transaction?, false) do
          connection.transaction do
            connection.materialize_transactions

            connection.transaction(requires_new: true) do
              assert_kind_of ActiveRecord::ConnectionAdapters::RestartParentTransaction, connection.current_transaction

              # The ROLLBACK of the restart and the restores of its reconnects lose the
              # connection until the retries run out.
              connection.define_singleton_method(:perform_query) do |raw_connection, intent|
                sql = intent.processed_sql
                if sql.start_with?("ROLLBACK", "BEGIN") && failures < 3
                  failures += 1
                  raise ActiveRecord::ConnectionFailed, "connection dropped"
                end
                statements << sql
                super(raw_connection, intent)
              end

              raise ActiveRecord::Rollback
            end

            assert_equal 1, connection.select_value("SELECT 1")
            raise ActiveRecord::Rollback
          end
        end
      end

      assert_equal 3, failures
      assert_equal 1, statements.count { |sql| sql.start_with?("BEGIN") }, statements.inspect
    ensure
      connection&.disconnect!
    end
  end

  def test_restart_notification_runs_with_parent_as_current_transaction
    connection = Topic.lease_connection
    events = []
    model = Class.new(ActiveRecord::Base) do
      self.table_name = "topics"
      after_commit { events << :commit }
      after_rollback { events << :rollback }
    end

    created = nil
    second_nested_class = nil
    restarted_once = false

    subscriber = ActiveSupport::Notifications.subscribe("transaction.active_record") do |event|
      if !restarted_once && event.payload[:connection].equal?(connection) && event.payload[:outcome] == :restart
        restarted_once = true
        created = model.create!(title: "from_restart")
      end
    end

    with_restart_parent_support(connection) do
      connection.transaction do
        connection.materialize_transactions

        connection.transaction(requires_new: true) do
          assert_kind_of ActiveRecord::ConnectionAdapters::RestartParentTransaction, connection.current_transaction
          raise ActiveRecord::Rollback
        end

        connection.transaction(requires_new: true) do
          second_nested_class = connection.current_transaction.class
          raise ActiveRecord::Rollback
        end
      end
    end

    assert_equal ActiveRecord::ConnectionAdapters::SavepointTransaction, second_nested_class
    assert_predicate created, :persisted?
    assert model.exists?(created.id)
    assert_equal [:commit], events
  ensure
    ActiveSupport::Notifications.unsubscribe(subscriber) if subscriber
    created&.destroy
  end

  def test_restart_notification_stays_inside_restarted_transaction_without_rollback_and_chain
    connection = Topic.lease_connection
    created = nil
    restarted_once = false

    subscriber = ActiveSupport::Notifications.subscribe("transaction.active_record") do |event|
      if !restarted_once && event.payload[:connection].equal?(connection) && event.payload[:outcome] == :restart
        restarted_once = true
        created = Topic.create!(title: "from_fallback_restart")
      end
    end

    connection.stub(:restart_parent_transactions?, true) do
      connection.stub(:supports_restart_db_transaction?, false) do
        connection.transaction do
          connection.materialize_transactions

          connection.transaction(requires_new: true) do
            assert_kind_of ActiveRecord::ConnectionAdapters::RestartParentTransaction, connection.current_transaction
            raise ActiveRecord::Rollback
          end

          raise ActiveRecord::Rollback
        end
      end
    end

    assert_not_nil created
    assert_not Topic.exists?(created.id)
  ensure
    ActiveSupport::Notifications.unsubscribe(subscriber) if subscriber
    Topic.where(title: "from_fallback_restart").delete_all
  end

  def test_failed_fallback_restart_begin_finishes_instrumentation_and_invalidates_parent
    connection = Topic.lease_connection
    committed = false
    outcomes = []

    subscriber = ActiveSupport::Notifications.subscribe("transaction.active_record") do |event|
      outcomes << event.payload[:outcome] if event.payload[:connection].equal?(connection)
    end

    error = nil
    connection.stub(:restart_parent_transactions?, true) do
      connection.stub(:supports_restart_db_transaction?, false) do
        error = assert_raises(ActiveRecord::TransactionAborted) do
          connection.transaction do |tx|
            tx.after_commit { committed = true }
            connection.materialize_transactions

            connection.stub(:begin_db_transaction, -> { raise RuntimeError, "begin failed" }) do
              connection.transaction(requires_new: true) do
                raise ActiveRecord::Rollback
              end
            rescue RuntimeError => begin_error
              assert_equal "begin failed", begin_error.message
            end
          end
        end
      end
    end

    assert_equal "begin failed", error.cause&.message
    assert_not committed
    assert_equal [:incomplete], outcomes
  ensure
    ActiveSupport::Notifications.unsubscribe(subscriber) if subscriber
  end

  def test_eager_nested_restart_parent_does_not_begin_parent_twice
    connection = Topic.lease_connection
    begin_count = 0

    original_begin = connection.method(:begin_db_transaction)
    connection.stub(:restart_parent_transactions?, true) do
      connection.stub(:begin_db_transaction, -> { begin_count += 1; original_begin.call }) do
        parent = connection.begin_transaction
        child = connection.begin_transaction(_lazy: false)

        assert_kind_of ActiveRecord::ConnectionAdapters::RestartParentTransaction, child
        assert_equal 1, begin_count
      ensure
        connection.rollback_transaction if child
        connection.rollback_transaction if parent
      end
    end
  end

  def test_failed_eager_start_transaction_subscriber_rolls_back_enrolled_records
    connection = Topic.lease_connection
    connection.disable_lazy_transactions!

    callbacks = []
    model = Class.new(ActiveRecord::Base) do
      self.table_name = "topics"
      after_rollback { callbacks << :rollback }
    end

    created = nil
    subscriber = ActiveSupport::Notifications.subscribe("start_transaction.active_record") do |event|
      if event.payload[:connection].equal?(connection)
        created = model.create!(title: "from_failing_start")
        raise RuntimeError, "subscriber boom"
      end
    end

    error = assert_raises(RuntimeError) do
      connection.begin_transaction(_lazy: false)
    end

    assert_equal "subscriber boom", error.message
    assert_not_nil created
    assert_not_predicate created, :persisted?
    assert_equal [:rollback], callbacks
    assert_not model.exists?(created.id)
    assert_equal 0, connection.open_transactions
  ensure
    ActiveSupport::Notifications.unsubscribe(subscriber) if subscriber
    connection&.enable_lazy_transactions!
  end

  def test_abort_in_restart_notification_invalidates_parent_without_crashing
    connection = Topic.lease_connection
    aborted_once = false

    subscriber = ActiveSupport::Notifications.subscribe("transaction.active_record") do |event|
      if !aborted_once && event.payload[:connection].equal?(connection) && event.payload[:outcome] == :restart
        aborted_once = true
        connection.rollback_db_transaction
        connection.transaction_manager.abort!(ActiveRecord::Deadlocked.new("made-up deadlock"))
      end
    end

    error = nil
    with_restart_parent_support(connection) do
      error = assert_raises(ActiveRecord::TransactionAborted) do
        connection.transaction do
          connection.materialize_transactions

          connection.transaction(requires_new: true) do
            assert_kind_of ActiveRecord::ConnectionAdapters::RestartParentTransaction, connection.current_transaction
            raise ActiveRecord::Rollback
          end

          connection.select_value("SELECT 1")
        end
      end
    end

    assert_instance_of ActiveRecord::Deadlocked, error.cause
  ensure
    ActiveSupport::Notifications.unsubscribe(subscriber) if subscriber
  end

  def test_abort_in_non_lazy_start_transaction_notification_raises_transaction_aborted
    connection = Topic.lease_connection
    connection.disable_lazy_transactions!

    subscriber = ActiveSupport::Notifications.subscribe("start_transaction.active_record") do |event|
      if event.payload[:connection].equal?(connection)
        connection.rollback_db_transaction
        connection.transaction_manager.abort!(ActiveRecord::Deadlocked.new("made-up deadlock"))
      end
    end

    error = assert_raises(ActiveRecord::TransactionAborted) do
      connection.transaction do
        connection.select_value("SELECT 1")
      end
    end

    assert_instance_of ActiveRecord::Deadlocked, error.cause
  ensure
    ActiveSupport::Notifications.unsubscribe(subscriber) if subscriber
    connection&.enable_lazy_transactions!
  end

  private
    def with_restart_parent_support(connection, &block)
      if connection.restart_parent_transactions? && connection.supports_restart_db_transaction?
        yield
      else
        connection.stub(:restart_parent_transactions?, true) do
          connection.stub(:supports_restart_db_transaction?, true) do
            connection.stub(:restart_db_transaction, -> { connection.rollback_db_transaction; connection.begin_db_transaction }, &block)
          end
        end
      end
    end
end
