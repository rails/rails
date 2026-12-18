# frozen_string_literal: true

require "cases/helper"
require "models/post"

module AsynchronousQueriesSharedTests
  include ActiveRecord::TestCase::WaitForTestHelper

  def test_async_select_failure
    if in_memory_db?
      assert_raises ActiveRecord::StatementInvalid do
        @connection.select_all "SELECT * FROM does_not_exists", async: true
      end
    else
      future_result = @connection.select_all "SELECT * FROM does_not_exists", async: true
      assert_kind_of ActiveRecord::FutureResult, future_result
      assert_raises ActiveRecord::StatementInvalid do
        future_result.result
      end
    end
  end

  def test_async_query_from_transaction
    assert_nothing_raised do
      @connection.select_all "SELECT * FROM posts", async: true
    end

    unless in_memory_db?
      @connection.transaction do
        assert_raises ActiveRecord::AsynchronousQueryInsideTransactionError do
          @connection.select_all "SELECT * FROM posts", async: true
        end
      end
    end
  end

  def test_async_query_cache
    @connection.enable_query_cache!

    @connection.select_all "SELECT * FROM posts"
    result = @connection.select_all "SELECT * FROM posts", async: true
    assert_equal ActiveRecord::FutureResult::Complete, result.class
  ensure
    @connection.disable_query_cache!
  end

  def test_async_query_foreground_fallback
    events = capture_notifications("sql.active_record") do
      @connection.pool.stub(:schedule_query, proc { }) do
        if in_memory_db?
          assert_raises ActiveRecord::StatementInvalid do
            @connection.select_all "SELECT * FROM does_not_exists", async: true
          end
        else
          future_result = @connection.select_all "SELECT * FROM does_not_exists", async: true
          assert_kind_of ActiveRecord::FutureResult, future_result
          assert_raises ActiveRecord::StatementInvalid do
            future_result.result
          end
        end
      end
    end

    event = events.find { _1.payload[:sql] == "SELECT * FROM does_not_exists" }
    assert_not_nil event
    assert_false event.payload[:async]
  end

  private
    def wait_for_future_result(result)
      wait_for(message: "future result still pending", timeout: 10, interval: 0.02) { !result.pending? }
    end
end

class AsynchronousQueriesTest < ActiveRecord::TestCase
  self.use_transactional_tests = false

  include AsynchronousQueriesSharedTests

  def setup
    @connection = ActiveRecord::Base.lease_connection
    @restore_adapter_methods = []
  end

  def teardown
    @restore_adapter_methods.reverse_each(&:call)
  end

  def test_async_select_all
    events = capture_notifications("sql.active_record") do
      future_result = @connection.select_all "SELECT * FROM posts", async: true

      if in_memory_db?
        assert_kind_of ActiveRecord::FutureResult::Complete, future_result
      else
        assert_kind_of ActiveRecord::FutureResult, future_result
        wait_for_future_result(future_result)
      end

      assert_kind_of ActiveRecord::Result, future_result.result
    end

    event = events.find { _1.payload[:sql] == "SELECT * FROM posts" }
    assert_not_nil event
    assert_equal @connection.supports_concurrent_connections?, event.payload[:async]
  end

  def test_async_select_all_reports_the_row_count
    events = capture_notifications("sql.active_record") do
      future_result = @connection.select_all "SELECT 1 AS value", "Async Row Count", async: true
      wait_for_future_result(future_result) unless in_memory_db?
      future_result.result
    end

    event = events.find { _1.payload[:name] == "Async Row Count" }
    assert_equal 1, event.payload[:row_count]
  end

  def test_async_select_failure_reports_the_exception
    error = nil
    events = capture_notifications("sql.active_record") do
      error = assert_raises ActiveRecord::StatementInvalid do
        future_result = @connection.select_all "SELECT * FROM does_not_exists", async: true
        wait_for_future_result(future_result) unless in_memory_db?
        future_result.result
      end
    end

    event = events.find { _1.payload[:sql] == "SELECT * FROM does_not_exists" }
    assert_equal [error.class.name, error.message], event.payload[:exception]
    assert_same error, event.payload[:exception_object]
  end

  def test_async_query_retries_query_failure
    skip unless @connection.async_enabled?

    failure = ActiveRecord::LockWaitTimeout.new("lock wait timeout")
    matching = ->(intent) { intent.name == "Async Retry" }

    with_async_query_failures([failure], matching: matching) do |attempts|
      future_result = @connection.select_all(
        "SELECT 1 AS value", "Async Retry", async: true, allow_retry: true
      )
      wait_for_future_result(future_result)

      assert_equal 2, attempts.value
      assert_equal [[1]], future_result.result.rows
    end
  end

  def test_async_query_reports_failure_after_retries_are_exhausted
    skip unless @connection.async_enabled?
    skip unless @connection.connection_retries > 0

    failure = ActiveRecord::LockWaitTimeout.new("lock wait timeout")
    matching = ->(intent) { intent.name == "Async Retry Exhausted" }

    with_async_query_failures([failure], matching: matching, repeat_last: true) do |attempts|
      future_result = @connection.select_all(
        "SELECT 1 AS value", "Async Retry Exhausted", async: true, allow_retry: true
      )
      wait_for_async_query(@connection)

      assert_operator attempts.value, :>, 1
      error = assert_raises(ActiveRecord::LockWaitTimeout) { future_result.result }
      assert_equal "lock wait timeout", error.message
    end
  end

  def test_async_query_retries_connection_failure
    skip unless @connection.async_enabled?

    failure = ActiveRecord::ConnectionFailed.new("connection failed")
    matching = ->(intent) { intent.name == "Async Connection Retry" }

    with_async_query_failures([failure], matching: matching) do |attempts|
      future_result = @connection.select_all(
        "SELECT 1 AS value", "Async Connection Retry", async: true, allow_retry: true
      )
      wait_for_future_result(future_result)

      assert_equal 2, attempts.value
      assert_equal [[1]], future_result.result.rows
    end
  end

  def test_async_query_foreground_fallback_retries_query_failure
    skip unless @connection.async_enabled?

    failure = ActiveRecord::LockWaitTimeout.new("lock wait timeout")
    matching = ->(intent) { intent.name == "Async Fallback Retry" }

    with_async_query_failures([failure], matching: matching) do |attempts|
      @connection.pool.stub(:schedule_query, proc { }) do
        future_result = @connection.select_all(
          "SELECT 1 AS value", "Async Fallback Retry", async: true, allow_retry: true
        )

        assert_equal [[1]], future_result.result.rows
      end

      assert_equal 2, attempts.value
    end
  end

  def test_load_async_retries_query_failure
    skip unless @connection.async_enabled?

    failure = ActiveRecord::LockWaitTimeout.new("lock wait timeout")
    matching = ->(intent) { intent.name == "Post Load" }

    with_async_query_failures([failure], matching: matching) do |attempts|
      deferred_posts = Post.where(id: -1).load_async
      wait_for_async_query(@connection)

      assert_equal 2, attempts.value
      assert_empty deferred_posts.to_a
    end
  end

  def test_canceled_async_query_is_not_sent
    skip unless @connection.async_enabled?

    matching = ->(intent) { intent.name == "Async Cancel" }

    with_async_query_failures([], matching: matching) do |attempts|
      future_result = @connection.pool.stub(:schedule_query, proc { }) do
        @connection.select_all "SELECT 1 AS value", "Async Cancel", async: true
      end

      future_result.cancel
      assert_not_predicate future_result, :pending?

      # What the executor does when it gets to the query.
      intent = future_result.instance_variable_get(:@intent)
      Thread.new { intent.execute_or_skip }.join

      assert_equal 0, attempts.value
      assert_raises(ActiveRecord::FutureResult::Canceled) { future_result.result }
      assert_raises(ActiveRecord::FutureResult::Canceled) { future_result.result }
    end
  end

  def test_cancel_does_not_wait_for_or_cancel_a_running_async_query
    skip unless @connection.async_enabled?

    running = Concurrent::Event.new
    canceled = Concurrent::Event.new
    matching = ->(intent) do
      next false unless intent.name == "Async Cancel Running"

      running.set
      canceled.wait(5)
      true
    end

    with_async_query_failures([], matching: matching) do |attempts|
      future_result = @connection.select_all "SELECT 1 AS value", "Async Cancel Running", async: true
      assert running.wait(5), "the executor did not run the query"

      future_result.cancel
      assert_not_predicate future_result.instance_variable_get(:@intent), :raw_result_available?
      canceled.set

      assert_equal [[1]], future_result.result.rows
      assert_equal 1, attempts.value
    end
  end

  def test_async_query_whose_session_ends_before_select_all_returns_is_canceled
    skip unless @connection.async_enabled?

    sent = record_sent_queries("Async Session Ended")
    session = ActiveRecord::Base.asynchronous_queries_session

    # Another thread ends the session after the query is scheduled, before
    # select_all returns.
    future_result = @connection.pool.stub(:schedule_query, proc { Thread.new { session.finalize }.join(5) }) do
      @connection.select_all "SELECT 1 AS value", "Async Session Ended", async: true
    end

    assert_instance_of ActiveRecord::FutureResult, future_result
    assert_predicate future_result, :canceled?
    assert_raises(ActiveRecord::FutureResult::Canceled) { future_result.result }
    assert_empty sent
  end

  def test_async_query_whose_session_ends_while_the_reader_waits_for_it_is_canceled
    skip unless @connection.async_enabled?

    sent = record_sent_queries("Async Session Ended")
    future_result, intent = schedule_held_back("SELECT 1 AS value", "Async Session Ended")
    session = intent.session

    # Another thread ends the session after the reader checked canceled?,
    # before it takes the intent's mutex.
    mutex = intent.instance_variable_get(:@mutex)
    mutex.define_singleton_method(:synchronize) do |&block|
      Thread.new { session.finalize }.join(5)
      super(&block)
    end

    assert_raises(ActiveRecord::FutureResult::Canceled) { future_result.result }
    assert_not session.active?
    assert_nil intent.adapter
    assert_empty sent
    assert_raises(ActiveRecord::FutureResult::Canceled) { future_result.result }
  end

  def test_async_query_result_is_cast_before_its_connection_is_released
    skip unless @connection.async_enabled?

    with_cast_result_spy do |casts|
      future_result = @connection.select_all "SELECT 1 AS value", async: true
      wait_for_async_query(@connection)

      assert_equal [[1]], future_result.result.rows
      assert_not_empty casts
      assert casts.all?, "the result was cast on a connection the casting thread didn't hold"
    end
  end

  def test_async_query_foreground_fallback_casts_before_its_connection_is_released
    skip unless @connection.async_enabled?

    @connection.pool.stub(:schedule_query, proc { }) do
      @connection.pool.release_connection
      future_result = ActiveRecord::Base.with_connection do |connection|
        connection.select_all "SELECT 1 AS value", async: true
      end

      with_cast_result_spy do |casts|
        assert_equal [[1]], future_result.result.rows
        assert_not_empty casts
        assert casts.all?, "the result was cast on a connection the casting thread didn't hold"
      end
    end
  end

  def test_async_query_whose_connection_is_not_ready_raises_the_connection_error
    skip unless @connection.async_enabled?

    main = Thread.current
    wrap_adapter_method(:ensure_connection_ready) do |original, **options|
      raise ActiveRecord::ConnectionFailed, "server is down" unless Thread.current == main
      original.call(**options)
    end
    sent = record_sent_queries("Async Not Ready")

    future_result = @connection.select_all "SELECT 1 AS value", "Async Not Ready", async: true
    wait_for_async_query(@connection)

    assert_not_predicate future_result, :pending?
    assert_raises(ActiveRecord::ConnectionFailed) { future_result.result }
    assert_empty sent, "the query was sent after its connection failed"
  end

  def test_async_query_foreground_fallback_failure_is_not_sent_by_the_executor
    skip unless @connection.async_enabled?

    main = Thread.current
    wrap_adapter_method(:ensure_connection_ready) do |original, **options|
      raise ActiveRecord::ConnectionFailed, "server is down" if Thread.current == main
      original.call(**options)
    end
    sent = record_sent_queries("Async Fallback Failure")

    future_result, intent = schedule_held_back("SELECT 1 AS value", "Async Fallback Failure")
    @connection.pool.release_connection
    # The executor gets to the intent after the fallback failed, before the
    # reader settles the failure.
    run_executor_before_pump_retries(intent) { intent.finalized? }

    assert_raises(ActiveRecord::ConnectionFailed) { future_result.result }
    assert_empty sent, "the executor sent the query of a failed fallback"
    assert_nil intent.log_handle
  end

  def test_async_query_foreground_fallback_failing_before_the_query_is_not_sent_by_the_executor
    skip unless @connection.async_enabled?

    main = Thread.current
    wrap_adapter_method(:materialize_transactions) do |original|
      raise ActiveRecord::StatementInvalid, "raised before the query" if Thread.current == main
      original.call
    end
    sent = record_sent_queries("Async Early Failure")

    future_result, intent = schedule_held_back("SELECT 1 AS value", "Async Early Failure")
    run_executor_before_pump_retries(intent) { intent.error }

    error = assert_raises(ActiveRecord::StatementInvalid) { future_result.result }
    assert_equal "raised before the query", error.message
    assert_empty sent, "the executor sent the query of a failed fallback"
  end

  def test_async_select_failure_read_while_the_executor_finishes_its_log_reports_one_event
    skip unless @connection.async_enabled?

    main = Thread.current
    finishing = Concurrent::Event.new
    wrap_adapter_method(:finish_intent_log) do |original, intent, exception: nil|
      if Thread.current != main && intent.processed_sql.include?("does_not_exists")
        finishing.set
        # Give the reader time to get to the result.
        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 0.5
        sleep 0.001 until main.status == "sleep" || Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
      end
      original.call(intent, exception: exception)
    end

    events = capture_notifications("sql.active_record") do
      future_result = @connection.select_all "SELECT * FROM does_not_exists", async: true
      assert finishing.wait(5), "the executor did not finish the query's log"

      assert_raises(ActiveRecord::StatementInvalid) { future_result.result }
      wait_for_async_query(@connection)
      assert_raises(ActiveRecord::StatementInvalid) { future_result.result }
    end

    events = events.select { _1.payload[:sql] == "SELECT * FROM does_not_exists" }
    assert_equal 1, events.size
    assert_equal "ActiveRecord::StatementInvalid", events.first.payload[:exception].first
  end

  private
    # Replaces the adapter's +name+ until the end of the test. The block gets
    # the original method, bound to the connection, then the arguments.
    def wrap_adapter_method(name, &block)
      adapter_class = @connection.class
      original = adapter_class.instance_method(name)
      visibility = adapter_class.private_method_defined?(name) ? :private : :public
      defined_here = original.owner == adapter_class

      adapter_class.silence_redefinition_of_method(name)
      adapter_class.send(:define_method, name) do |*args, **options|
        instance_exec(original.bind(self), *args, **options, &block)
      end
      adapter_class.send(visibility, name)

      @restore_adapter_methods << -> do
        adapter_class.silence_redefinition_of_method(name)
        if defined_here
          adapter_class.send(:define_method, name, original)
          adapter_class.send(visibility, name)
        else
          adapter_class.send(:remove_method, name)
        end
      end
    end

    # Records, for each query named +name+ that is sent, whether the test's
    # thread sent it (:reader) or the executor did.
    def record_sent_queries(name)
      main = Thread.current
      sent = Concurrent::Array.new
      wrap_adapter_method(:perform_query) do |original, raw_connection, intent|
        sent << (Thread.current == main ? :reader : :executor) if intent.name == name
        original.call(raw_connection, intent)
      end
      sent
    end

    # Schedules a query without handing it to the executor, as when all of its
    # threads are busy.
    def schedule_held_back(sql, name)
      future_result = @connection.pool.stub(:schedule_query, proc { }) do
        @connection.select_all sql, name, async: true
      end
      [future_result, future_result.instance_variable_get(:@intent)]
    end

    # Runs the executor's job for +intent+ when the reader's fallback gets to
    # pump_retries with the block true.
    def run_executor_before_pump_retries(intent, &condition)
      main = Thread.current
      intent.define_singleton_method(:pump_retries) do
        if Thread.current == main && condition.call
          singleton_class.send(:remove_method, :pump_retries)
          Thread.new { execute_or_skip }.join(5)
        end
        super()
      end
    end

    # Yields an array that records, for each cast_result, whether the
    # casting thread held the connection doing the cast.
    def with_cast_result_spy
      adapter_class = @connection.class
      original_cast_result = adapter_class.instance_method(:cast_result)
      casts = Concurrent::Array.new

      adapter_class.silence_redefinition_of_method(:cast_result)
      adapter_class.send(:define_method, :cast_result) do |raw_result|
        casts << owner.equal?(ActiveSupport::IsolatedExecutionState.context)
        original_cast_result.bind_call(self, raw_result)
      end
      adapter_class.send(:private, :cast_result)

      yield casts
    ensure
      if original_cast_result.owner == adapter_class
        adapter_class.silence_redefinition_of_method(:cast_result)
        adapter_class.send(:define_method, :cast_result, original_cast_result)
        adapter_class.send(:private, :cast_result)
      else
        adapter_class.send(:remove_method, :cast_result)
      end
    end

    def with_async_query_failures(failures, matching:, repeat_last: false)
      # Under the Ractor proxy, queries are performed and retried by the
      # main-side connection, so that's where we inject failures.
      adapter_class = main_ractor_connection(@connection).class
      original_perform_query = adapter_class.instance_method(:perform_query)
      visibility = if adapter_class.private_instance_methods(false).include?(:perform_query)
        :private
      elsif adapter_class.protected_instance_methods(false).include?(:perform_query)
        :protected
      elsif adapter_class.instance_methods(false).include?(:perform_query)
        :public
      end
      attempts = Concurrent::AtomicFixnum.new

      adapter_class.silence_redefinition_of_method(:perform_query)
      adapter_class.send(:define_method, :perform_query) do |raw_connection, intent|
        if matching.call(intent)
          attempt = attempts.increment
          failure = failures[attempt - 1]
          failure ||= failures.last if repeat_last
          raise failure if failure
        end

        original_perform_query.bind_call(self, raw_connection, intent)
      end
      adapter_class.send(:private, :perform_query)

      yield attempts
    ensure
      if visibility
        adapter_class.silence_redefinition_of_method(:perform_query)
        adapter_class.send(:define_method, :perform_query, original_perform_query)
        adapter_class.send(visibility, :perform_query)
      else
        adapter_class.send(:remove_method, :perform_query)
      end
    end
end

class AsynchronousQueriesWithTransactionalTest < ActiveRecord::TestCase
  include AsynchronousQueriesSharedTests

  def setup
    @connection = ActiveRecord::Base.lease_connection
    @connection.materialize_transactions
  end
end

class AsynchronousExecutorTypeTest < ActiveRecord::TestCase
  def teardown
    clean_up_connection_handler
  end

  def test_null_configuration_uses_a_single_null_executor_by_default
    old_value = ActiveRecord.async_query_executor
    ActiveRecord.async_query_executor = nil

    handler = ActiveRecord::ConnectionAdapters::ConnectionHandler.new
    db_config = ActiveRecord::Base.configurations.configs_for(env_name: "arunit", name: "primary")
    db_config2 = ActiveRecord::Base.configurations.configs_for(env_name: "arunit2", name: "primary")
    pool1 = handler.establish_connection(db_config)
    pool2 = handler.establish_connection(db_config2, owner_name: ARUnit2Model)

    async_pool1 = pool1.instance_variable_get(:@async_executor)
    async_pool2 = pool2.instance_variable_get(:@async_executor)

    assert_nil async_pool1
    assert_nil async_pool2

    assert_equal 2, handler.connection_pool_list(:all).count
  ensure
    ActiveRecord.async_query_executor = old_value
  end

  def test_one_global_thread_pool_is_used_when_set_with_default_concurrency
    old_value = ActiveRecord.async_query_executor
    ActiveRecord.async_query_executor = :global_thread_pool

    handler = ActiveRecord::ConnectionAdapters::ConnectionHandler.new
    db_config = ActiveRecord::Base.configurations.configs_for(env_name: "arunit", name: "primary")
    db_config2 = ActiveRecord::Base.configurations.configs_for(env_name: "arunit2", name: "primary")
    pool1 = handler.establish_connection(db_config)
    pool2 = handler.establish_connection(db_config2, owner_name: ARUnit2Model)

    async_pool1 = pool1.instance_variable_get(:@async_executor)
    async_pool2 = pool2.instance_variable_get(:@async_executor)

    assert async_pool1.is_a?(Concurrent::ThreadPoolExecutor)
    assert async_pool2.is_a?(Concurrent::ThreadPoolExecutor)

    assert_equal 0, async_pool1.min_length
    assert_equal 4, async_pool1.max_length
    assert_equal 16, async_pool1.max_queue
    assert_equal :caller_runs, async_pool1.fallback_policy

    assert_equal 0, async_pool2.min_length
    assert_equal 4, async_pool2.max_length
    assert_equal 16, async_pool2.max_queue
    assert_equal :caller_runs, async_pool2.fallback_policy

    assert_equal 2, handler.connection_pool_list(:all).count
    assert_equal async_pool1, async_pool2
  ensure
    ActiveRecord.async_query_executor = old_value
  end

  def test_concurrency_can_be_set_on_global_thread_pool
    old_value = ActiveRecord.async_query_executor
    ActiveRecord.async_query_executor = :global_thread_pool
    old_concurrency = ActiveRecord.global_executor_concurrency
    old_global_thread_pool_async_query_executor = ActiveRecord.instance_variable_get(:@global_thread_pool_async_query_executor)
    ActiveRecord.instance_variable_set(:@global_thread_pool_async_query_executor, nil)
    ActiveRecord.global_executor_concurrency = 8

    handler = ActiveRecord::ConnectionAdapters::ConnectionHandler.new
    db_config = ActiveRecord::Base.configurations.configs_for(env_name: "arunit", name: "primary")
    db_config2 = ActiveRecord::Base.configurations.configs_for(env_name: "arunit2", name: "primary")
    pool1 = handler.establish_connection(db_config)
    pool2 = handler.establish_connection(db_config2, owner_name: ARUnit2Model)

    async_pool1 = pool1.instance_variable_get(:@async_executor)
    async_pool2 = pool2.instance_variable_get(:@async_executor)

    assert async_pool1.is_a?(Concurrent::ThreadPoolExecutor)
    assert async_pool2.is_a?(Concurrent::ThreadPoolExecutor)

    assert_equal 0, async_pool1.min_length
    assert_equal 8, async_pool1.max_length
    assert_equal 32, async_pool1.max_queue
    assert_equal :caller_runs, async_pool1.fallback_policy

    assert_equal 0, async_pool2.min_length
    assert_equal 8, async_pool2.max_length
    assert_equal 32, async_pool2.max_queue
    assert_equal :caller_runs, async_pool2.fallback_policy

    assert_equal 2, handler.connection_pool_list(:all).count
    assert_equal async_pool1, async_pool2
  ensure
    ActiveRecord.global_executor_concurrency = old_concurrency
    ActiveRecord.async_query_executor = old_value
    ActiveRecord.instance_variable_set(:@global_thread_pool_async_query_executor, old_global_thread_pool_async_query_executor)
  end

  def test_concurrency_cannot_be_set_with_null_executor_or_multi_thread_pool
    old_value = ActiveRecord.async_query_executor
    ActiveRecord.async_query_executor = nil

    assert_raises ArgumentError do
      ActiveRecord.global_executor_concurrency = 8
    end

    ActiveRecord.async_query_executor = :multi_thread_pool

    assert_raises ArgumentError do
      ActiveRecord.global_executor_concurrency = 8
    end
  ensure
    ActiveRecord.async_query_executor = old_value
  end

  def test_multi_thread_pool_executor_configuration
    old_value = ActiveRecord.async_query_executor
    ActiveRecord.async_query_executor = :multi_thread_pool

    handler = ActiveRecord::ConnectionAdapters::ConnectionHandler.new
    config_hash = ActiveRecord::Base.configurations.configs_for(env_name: "arunit", name: "primary").configuration_hash
    new_config_hash = config_hash.merge(min_threads: 0, max_threads: 10)
    db_config = ActiveRecord::DatabaseConfigurations::HashConfig.new("arunit", "primary", new_config_hash)
    db_config2 = ActiveRecord::Base.configurations.configs_for(env_name: "arunit2", name: "primary")
    pool1 = handler.establish_connection(db_config)
    pool2 = handler.establish_connection(db_config2, owner_name: ARUnit2Model)

    async_pool1 = pool1.instance_variable_get(:@async_executor)
    async_pool2 = pool2.instance_variable_get(:@async_executor)

    assert async_pool1.is_a?(Concurrent::ThreadPoolExecutor)
    assert async_pool2.is_a?(Concurrent::ThreadPoolExecutor)

    assert_equal 0, async_pool1.min_length
    assert_equal 10, async_pool1.max_length
    assert_equal 40, async_pool1.max_queue
    assert_equal :caller_runs, async_pool1.fallback_policy

    assert_equal 0, async_pool2.min_length
    assert_equal 5, async_pool2.max_length
    assert_equal 20, async_pool2.max_queue
    assert_equal :caller_runs, async_pool2.fallback_policy

    assert_equal 2, handler.connection_pool_list(:all).count
    assert_not_equal async_pool1, async_pool2
  ensure
    ActiveRecord.async_query_executor = old_value
  end

  def test_multi_thread_pool_is_used_only_by_configurations_that_enable_it
    old_value = ActiveRecord.async_query_executor
    ActiveRecord.async_query_executor = :multi_thread_pool

    handler = ActiveRecord::ConnectionAdapters::ConnectionHandler.new

    config_hash1 = ActiveRecord::Base.configurations.configs_for(env_name: "arunit", name: "primary").configuration_hash
    new_config1 = config_hash1.merge(min_threads: 0, max_threads: 10)
    db_config1 = ActiveRecord::DatabaseConfigurations::HashConfig.new("arunit", "primary", new_config1)

    config_hash2 = ActiveRecord::Base.configurations.configs_for(env_name: "arunit2", name: "primary").configuration_hash
    new_config2 = config_hash2.merge(min_threads: 0, max_threads: 0)
    db_config2 = ActiveRecord::DatabaseConfigurations::HashConfig.new("arunit2", "primary", new_config2)

    pool1 = handler.establish_connection(db_config1)
    pool2 = handler.establish_connection(db_config2, owner_name: ARUnit2Model)

    async_pool1 = pool1.instance_variable_get(:@async_executor)
    async_pool2 = pool2.instance_variable_get(:@async_executor)

    assert async_pool1.is_a?(Concurrent::ThreadPoolExecutor)
    assert_nil async_pool2

    assert_equal 0, async_pool1.min_length
    assert_equal 10, async_pool1.max_length
    assert_equal 40, async_pool1.max_queue
    assert_equal :caller_runs, async_pool1.fallback_policy

    assert_equal 2, handler.connection_pool_list(:all).count
    assert_not_equal async_pool1, async_pool2
  ensure
    ActiveRecord.async_query_executor = old_value
  end
end
