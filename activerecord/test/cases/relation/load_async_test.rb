# frozen_string_literal: true

require "cases/helper"
require "models/post"
require "models/category"
require "models/comment"
require "models/other_dog"
require "concurrent/atomic/count_down_latch"

module ActiveRecord
  class LoadAsyncTest < ActiveRecord::TestCase
    include WaitForTestHelper

    fixtures :posts, :comments, :categories, :categories_posts

    def test_scheduled?
      deferred_posts = Post.where(author_id: 1).load_async
      if in_memory_db?
        assert_false deferred_posts.scheduled?
      else
        assert_true deferred_posts.scheduled?
      end
      assert_predicate deferred_posts, :loaded?
      deferred_posts.to_a
      assert_false deferred_posts.scheduled?
    end

    def test_null_scheduled?
      deferred_null_posts = Post.none.load_async
      if in_memory_db?
        assert_false deferred_null_posts.scheduled?
      else
        assert_true deferred_null_posts.scheduled?
      end
      assert_predicate deferred_null_posts, :loaded?
      deferred_null_posts.to_a
      assert_false deferred_null_posts.scheduled?
    end

    def test_reset
      deferred_posts = Post.where(author_id: 1).load_async
      if in_memory_db?
        assert_false deferred_posts.scheduled?
      else
        assert_true deferred_posts.scheduled?
      end
      deferred_posts.reset
      assert_false deferred_posts.scheduled?
    end

    unless in_memory_db?
      def test_using_the_relation_in_another_query_does_not_cancel_its_query
        expected_ids = Post.where(author_id: 1).order(:id).ids

        # Nothing runs the query in the background, so it is pending until it is read.
        Post.connection_pool.stub(:schedule_query, nil) do
          deferred_posts = Post.where(author_id: 1).distinct.select(:id).order(:id).load_async
          assert_equal expected_ids.first(1), deferred_posts.limit(1).map(&:id)
          assert_equal expected_ids, deferred_posts.map(&:id)

          deferred_posts = Post.where(author_id: 1).distinct.select(:id).order(:id).load_async
          assert_equal expected_ids, Post.where(id: deferred_posts).order(:id).ids
          assert_equal expected_ids, deferred_posts.map(&:id)
        end
      end

      uses_transaction :test_failed_query_raises_again
      def test_failed_query_raises_again
        deferred_posts = Post.where("no_such_column = 1").load_async

        assert_raises(ActiveRecord::StatementInvalid, match: /no_such_column/) { deferred_posts.to_a }
        assert_not_predicate deferred_posts, :loaded?
        assert_queries_count(1) do
          assert_raises(ActiveRecord::StatementInvalid, match: /no_such_column/) { deferred_posts.to_a }
        end
      end
    end

    unless in_memory_db?
      def test_load_async_has_many_association
        post = Post.first

        deferred_comments = post.comments.load_async
        assert_true deferred_comments.scheduled?

        wait_for_async_query
        events = capture_notifications("sql.active_record") do
          deferred_comments.to_a
        end.reject { |e| e.payload[:name] == "SCHEMA" }

        assert_equal [["Comment Load", true]], events.map { |e| [e.payload[:name], e.payload[:async]] }
        assert_not_predicate post.comments, :loaded?
      end

      def test_load_async_has_many_through_association
        post = Post.first

        deferred_categories = post.scategories.load_async
        assert_true deferred_categories.scheduled?

        wait_for_async_query
        events = capture_notifications("sql.active_record") do
          deferred_categories.to_a
        end.reject { |e| e.payload[:name] == "SCHEMA" }

        assert_equal [["Category Load", true]], events.map { |e| [e.payload[:name], e.payload[:async]] }
        assert_not_predicate post.scategories, :loaded?
      end
    end

    def test_notification_forwarding
      expected_records = Post.where(author_id: 1).to_a

      status = {}

      subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |event|
        if event.payload[:name] == "Post Load"
          status[:executed] = true
          status[:async] = event.payload[:async]
          status[:thread_id] = Thread.current.object_id
          status[:lock_wait] = event.payload[:lock_wait]
        end
      end

      deferred_posts = Post.where(author_id: 1).load_async
      wait_for_async_query

      assert_equal_unordered expected_records, deferred_posts.to_a
      assert_equal Post.lease_connection.supports_concurrent_connections?, status[:async]
      assert_equal Thread.current.object_id, status[:thread_id]
      if Post.lease_connection.supports_concurrent_connections?
        assert_instance_of Float, status[:lock_wait]
      else
        assert_nil status[:lock_wait]
      end
    ensure
      ActiveSupport::Notifications.unsubscribe(subscriber) if subscriber
    end

    def test_simple_query
      expected_records = Post.where(author_id: 1).to_a

      status = {}

      subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |event|
        if event.payload[:name] == "Post Load"
          status[:executed] = true
          status[:async] = event.payload[:async]
        end
      end

      deferred_posts = Post.where(author_id: 1).load_async
      wait_for_async_query

      assert_equal_unordered expected_records, deferred_posts.to_a
      assert_equal Post.lease_connection.supports_concurrent_connections?, status[:async]
    ensure
      ActiveSupport::Notifications.unsubscribe(subscriber) if subscriber
    end

    def test_load_async_from_transaction
      posts = nil
      Post.transaction do
        Post.where(author_id: 1).update_all(title: "In Transaction")
        posts = Post.where(author_id: 1).load_async
        if in_memory_db?
          assert_false posts.scheduled?
        else
          assert_true posts.scheduled?
        end
        assert_predicate posts, :loaded?
        raise ActiveRecord::Rollback
      end

      assert_not_nil posts
      assert_equal ["In Transaction"], posts.map(&:title).uniq
    end

    def test_load_async_instrumentation_is_thread_safe
      skip unless ActiveRecord::Base.connection.async_enabled?

      begin
        latch1 = Concurrent::CountDownLatch.new
        latch2 = Concurrent::CountDownLatch.new

        connection = ActiveRecord::Base.connection
        # Begin the lazy test transaction now: the executor would otherwise
        # send its BEGIN through the hook below and release latch2 early.
        connection.materialize_transactions
        old_start_intent_log = connection.method(:start_intent_log)
        connection.singleton_class.undef_method(:start_intent_log)

        connection.singleton_class.define_method(:start_intent_log) do |intent|
          if intent.ran_async
            latch1.count_down
            latch2.wait
            old_start_intent_log.call(intent)
          else
            # The executor holds the pinned connection's lock, so Post.count
            # can't run its query until the executor is done: release it once
            # this thread has started its log.
            old_start_intent_log.call(intent)
            latch2.count_down
          end
        end

        Post.async_count
        latch1.wait

        assert_notification("sql.active_record") do
          Post.count
        end
      ensure
        latch2.count_down
        connection.singleton_class.undef_method(:start_intent_log)
        connection.singleton_class.define_method(:start_intent_log, old_start_intent_log)
      end
    end

    def test_reading_a_scheduled_query_inside_a_transaction_block_does_not_deadlock
      skip unless ActiveRecord::Base.connection.async_enabled?

      begin
        connection = ActiveRecord::Base.connection
        old_start_intent_log = connection.method(:start_intent_log)
        at_query = Concurrent::Event.new
        in_transaction = Concurrent::Event.new

        # Parks the executor just before it starts the query, until this thread
        # holds the connection's lock in a transaction block.
        connection.singleton_class.define_method(:start_intent_log) do |intent|
          if intent.ran_async
            at_query.set
            in_transaction.wait(1)
          end

          old_start_intent_log.call(intent)
        end

        posts = Post.where(author_id: 1).load_async
        assert at_query.wait(5), "the executor did not get to the query"

        Post.transaction(requires_new: true) do
          in_transaction.set
          Timeout.timeout(5) { posts.to_a }
        end

        assert_equal_unordered Post.where(author_id: 1).to_a, posts.to_a
      ensure
        in_transaction.set
        connection.singleton_class.remove_method(:start_intent_log)
      end
    end

    def test_execute_or_skip_does_not_contaminate_caller_thread_instrumenter
      skip unless ActiveRecord::Base.connection.async_enabled?

      begin
        # Intercept schedule_query to run execute_or_skip on the current thread,
        # simulating what happens when the async executor's caller_runs fallback
        # policy triggers due to a saturated thread pool.
        pool = Post.connection_pool
        old_schedule_query = pool.method(:schedule_query)
        pool.singleton_class.undef_method(:schedule_query)
        pool.singleton_class.define_method(:schedule_query) do |future_result|
          future_result.execute_or_skip
        end

        # This async query runs execute_or_skip on the current thread
        Post.async_count

        # After the async query completes, synchronous queries must still
        # publish sql.active_record notifications
        assert_notification("sql.active_record") do
          Post.count
        end
      ensure
        pool.singleton_class.undef_method(:schedule_query)
        pool.singleton_class.define_method(:schedule_query, old_schedule_query)
        ActiveSupport::IsolatedExecutionState.delete(:active_record_instrumenter)
      end
    end

    def test_eager_loading_query
      expected_records = Post.where(author_id: 1).eager_load(:comments).to_a

      status = {}

      subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |event|
        if event.payload[:name] == "Post Eager Load"
          status[:executed] = true
          status[:async] = event.payload[:async]
        end
      end

      deferred_posts = Post.where(author_id: 1).eager_load(:comments).load_async
      wait_for_async_query

      if in_memory_db?
        assert_false deferred_posts.scheduled?
      else
        assert_true deferred_posts.scheduled?
      end

      assert_equal expected_records, deferred_posts.to_a
      assert_queries_count(0) do
        deferred_posts.each(&:comments)
      end
      assert_equal Post.lease_connection.supports_concurrent_connections?, status[:async]
    ensure
      ActiveSupport::Notifications.unsubscribe(subscriber) if subscriber
    end

    def test_contradiction
      assert_queries_count(0) do
        assert_equal [], Post.where(id: []).load_async.to_a
      end

      Post.where(id: []).load_async.reset
    end

    def test_pluck
      titles = Post.where(author_id: 1).pluck(:title)
      assert_equal_unordered titles, Post.where(author_id: 1).load_async.pluck(:title)
    end

    def test_count
      count = Post.where(author_id: 1).count
      assert_equal count, Post.where(author_id: 1).load_async.count
    end

    def test_size
      expected_size = Post.where(author_id: 1).size

      deferred_posts = Post.where(author_id: 1).load_async

      assert_equal expected_size, deferred_posts.size
      assert_predicate deferred_posts, :loaded?
    end

    def test_empty?
      deferred_posts = Post.where(author_id: 1).load_async

      assert_false deferred_posts.empty?
      assert_predicate deferred_posts, :loaded?
    end

    def test_load_async_pluck_with_query_cache
      titles = Post.where(author_id: 1).pluck(:title)
      Post.cache do
        assert_equal_unordered titles, Post.where(author_id: 1).load_async.pluck(:title)
      end
    end

    def test_load_async_count_with_query_cache
      count = Post.where(author_id: 1).count
      Post.cache do
        assert_equal count, Post.where(author_id: 1).load_async.count
      end
    end
  end

  class LoadAsyncNullExecutorTest < ActiveRecord::TestCase
    unless in_memory_db?
      fixtures :posts, :comments

      def setup
        @old_config = ActiveRecord.async_query_executor
        ActiveRecord.async_query_executor = nil
      end

      def teardown
        ActiveRecord.async_query_executor = @old_config
      end

      def test_scheduled?
        deferred_posts = Post.where(author_id: 1).load_async
        assert_false deferred_posts.scheduled?
        assert_predicate deferred_posts, :loaded?
        deferred_posts.to_a
        assert_false deferred_posts.scheduled?
      end

      def test_reset
        deferred_posts = Post.where(author_id: 1).load_async
        assert_false deferred_posts.scheduled?
        deferred_posts.reset
        assert_false deferred_posts.scheduled?
      end

      def test_simple_query
        expected_records = Post.where(author_id: 1).to_a

        status = {}

        subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |event|
          if event.payload[:name] == "Post Load"
            status[:async] = event.payload[:async]
          end
        end

        deferred_posts = Post.where(author_id: 1).load_async

        assert_equal_unordered expected_records, deferred_posts.to_a
        assert_not_equal Post.lease_connection.supports_concurrent_connections?, status[:async]
      ensure
        ActiveSupport::Notifications.unsubscribe(subscriber) if subscriber
      end

      def test_load_async_from_transaction
        posts = nil
        Post.transaction do
          Post.where(author_id: 1).update_all(title: "In Transaction")
          posts = Post.where(author_id: 1).load_async
          assert_false posts.scheduled?
          assert_predicate posts, :loaded?
          raise ActiveRecord::Rollback
        end

        assert_not_nil posts
        assert_equal ["In Transaction"], posts.map(&:title).uniq
      end

      def test_eager_loading_query
        expected_records = Post.where(author_id: 1).eager_load(:comments).to_a

        status = {}

        subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |event|
          if event.payload[:name] == "SQL"
            status[:async] = event.payload[:async]
          end
        end

        deferred_posts = Post.where(author_id: 1).eager_load(:comments).load_async

        assert_false deferred_posts.scheduled?

        assert_equal expected_records, deferred_posts.to_a
        assert_queries_count(0) do
          deferred_posts.each(&:comments)
        end

        assert_true Post.lease_connection.supports_concurrent_connections?
        assert_not status[:async], "Expected async to be false with NullExecutor"
      ensure
        ActiveSupport::Notifications.unsubscribe(subscriber) if subscriber
      end

      def test_contradiction
        assert_queries_count(0) do
          assert_equal [], Post.where(id: []).load_async.to_a
        end

        Post.where(id: []).load_async.reset
      end

      def test_pluck
        titles = Post.where(author_id: 1).pluck(:title)
        assert_equal_unordered titles, Post.where(author_id: 1).load_async.pluck(:title)
      end

      def test_size
        expected_size = Post.where(author_id: 1).size

        deferred_posts = Post.where(author_id: 1).load_async

        assert_equal expected_size, deferred_posts.size
        assert_predicate deferred_posts, :loaded?
      end

      def test_empty?
        deferred_posts = Post.where(author_id: 1).load_async

        assert_false deferred_posts.empty?
        assert_predicate deferred_posts, :loaded?
      end
    end
  end

  class LoadAsyncMultiThreadPoolExecutorTest < ActiveRecord::TestCase
    unless in_memory_db?
      include WaitForTestHelper

      fixtures :posts, :comments

      def before_setup
        @old_config = ActiveRecord.async_query_executor
        ActiveRecord.async_query_executor = :multi_thread_pool

        config_hash1 = ActiveRecord::Base.connection_pool.db_config.configuration_hash.merge(min_threads: 0, max_threads: 10)
        config_hash2 = ARUnit2Model.connection_pool.db_config.configuration_hash.merge(min_threads: 0, max_threads: 10)

        ActiveRecord::Base.establish_connection(config_hash1)
        ARUnit2Model.establish_connection(config_hash2)

        super
      end

      def after_teardown
        super
        ActiveRecord.async_query_executor = @old_config
        clean_up_connection_handler
        ActiveRecord::Base.establish_connection(:arunit)
        ARUnit2Model.establish_connection(:arunit2)
      end

      def test_async_query_executor_and_configuration
        assert_equal :multi_thread_pool, ActiveRecord.async_query_executor

        assert_equal 0, ActiveRecord::Base.connection_pool.db_config.configuration_hash[:min_threads]
        assert_equal 0, ARUnit2Model.connection_pool.db_config.configuration_hash[:min_threads]

        assert_equal 10, ActiveRecord::Base.connection_pool.db_config.configuration_hash[:max_threads]
        assert_equal 10, ARUnit2Model.connection_pool.db_config.configuration_hash[:max_threads]
      end

      def test_scheduled?
        deferred_posts = Post.where(author_id: 1).load_async
        assert_true deferred_posts.scheduled?
        assert_predicate deferred_posts, :loaded?
        deferred_posts.to_a
        assert_false deferred_posts.scheduled?
      end

      def test_reset
        deferred_posts = Post.where(author_id: 1).load_async
        assert_true deferred_posts.scheduled?
        deferred_posts.reset
        assert_false deferred_posts.scheduled?
      end

      def test_simple_query
        expected_records = Post.where(author_id: 1).to_a

        status = {}

        subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |event|
          if event.payload[:name] == "Post Load"
            status[:async] = event.payload[:async]
          end
        end

        deferred_posts = Post.where(author_id: 1).load_async
        wait_for_async_query

        assert_equal_unordered expected_records, deferred_posts.to_a
        assert_equal Post.lease_connection.supports_concurrent_connections?, status[:async]
      ensure
        ActiveSupport::Notifications.unsubscribe(subscriber) if subscriber
      end

      def test_load_async_from_transaction
        posts = nil
        Post.transaction do
          Post.where(author_id: 1).update_all(title: "In Transaction")
          posts = Post.where(author_id: 1).load_async
          assert_true posts.scheduled?
          assert_predicate posts, :loaded?
          raise ActiveRecord::Rollback
        end

        assert_not_nil posts
        assert_equal ["In Transaction"], posts.map(&:title).uniq
      end

      def test_async_queries_from_transaction_run_synchronously
        events = []
        Post.transaction do
          Post.where(author_id: 1).update_all(title: "In Transaction")
          scope = Post.where(title: "In Transaction")
          expected_ids = scope.order(:id).ids

          events = capture_notifications("sql.active_record") do
            assert_equal expected_ids.size, scope.async_count.value
            assert_equal expected_ids.sum, scope.async_sum(:id).value
            assert_equal expected_ids.min, scope.async_minimum(:id).value
            assert_equal expected_ids.max, scope.async_maximum(:id).value
            assert_in_delta expected_ids.sum.fdiv(expected_ids.size), scope.async_average(:id).value
            assert_equal expected_ids.min, scope.order(:id).async_pick(:id).value
            assert_equal expected_ids, scope.order(:id).async_pluck(:id).value
            assert_equal expected_ids, scope.order(:id).async_ids.value
            assert_equal({ 1 => expected_ids.size }, scope.group(:author_id).async_count.value)
            assert_equal expected_ids.size, Post.async_count_by_sql("SELECT COUNT(*) FROM posts WHERE title = 'In Transaction'").value
            assert_equal expected_ids, Post.async_find_by_sql("SELECT * FROM posts WHERE title = 'In Transaction' ORDER BY id").value.map(&:id)
            assert_equal expected_ids.size + 1, scope.async_count.then { |count| count + 1 }.value
          end

          raise ActiveRecord::Rollback
        end

        assert_not_empty events
        assert events.none? { |event| event.payload[:async] }
      end

      def test_async_queries_outside_application_transaction_remain_async
        expected_count = Post.where(author_id: 1).count

        events = capture_notifications("sql.active_record") do
          count = Post.where(author_id: 1).async_count
          wait_for_async_query
          assert_equal expected_count, count.value
        end

        event = events.find { |e| e.payload[:name] == "Post Count" }
        assert_equal Post.lease_connection.supports_concurrent_connections?, event.payload[:async]
      end

      def test_eager_loading_query
        expected_records = Post.where(author_id: 1).eager_load(:comments).to_a

        status = {}

        subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |event|
          if event.payload[:name] == "Post Eager Load"
            status[:async] = event.payload[:async]
          end
        end

        deferred_posts = Post.where(author_id: 1).eager_load(:comments).load_async
        wait_for_async_query

        assert_true deferred_posts.scheduled?

        assert_equal expected_records, deferred_posts.to_a
        assert_queries_count(0) do
          deferred_posts.each(&:comments)
        end
        assert_equal Post.lease_connection.supports_concurrent_connections?, status[:async]
      ensure
        ActiveSupport::Notifications.unsubscribe(subscriber) if subscriber
      end

      def test_contradiction
        assert_queries_count(0) do
          assert_equal [], Post.where(id: []).load_async.to_a
        end

        Post.where(id: []).load_async.reset
      end

      def test_pluck
        titles = Post.where(author_id: 1).pluck(:title)
        assert_equal_unordered titles, Post.where(author_id: 1).load_async.pluck(:title)
      end

      def test_size
        expected_size = Post.where(author_id: 1).size

        deferred_posts = Post.where(author_id: 1).load_async

        assert_equal expected_size, deferred_posts.size
        assert_predicate deferred_posts, :loaded?
      end

      def test_empty?
        deferred_posts = Post.where(author_id: 1).load_async

        assert_false deferred_posts.empty?
        assert_predicate deferred_posts, :loaded?
      end
    end
  end

  class LoadAsyncMixedThreadPoolExecutorTest < ActiveRecord::TestCase
    unless in_memory_db?
      include WaitForTestHelper

      fixtures :posts, :comments, :other_dogs

      def before_setup
        @previous_env, ENV["RAILS_ENV"] = ENV["RAILS_ENV"], "default_env"
        @old_config = ActiveRecord.async_query_executor
        ActiveRecord.async_query_executor = :multi_thread_pool
        config_hash1 = ActiveRecord::Base.configurations.configs_for(env_name: "arunit", name: "primary").configuration_hash
        config_hash2 = ActiveRecord::Base.configurations.configs_for(env_name: "arunit2", name: "primary").configuration_hash
        config = {
          "default_env" => {
            "animals" => config_hash2.merge({ min_threads: 0, max_threads: 0 }),
            "primary" => config_hash1.merge({ min_threads: 0, max_threads: 10 })
          }
        }
        @prev_configs, ActiveRecord::Base.configurations = ActiveRecord::Base.configurations, config

        ActiveRecord::Base.establish_connection(:primary)
        ARUnit2Model.establish_connection(:animals)

        super
      end

      def after_teardown
        super
        ENV["RAILS_ENV"] = @previous_env
        ActiveRecord::Base.configurations = @prev_configs
        ActiveRecord.async_query_executor = @old_config
        clean_up_connection_handler
      end

      def test_scheduled?
        deferred_posts = Post.where(author_id: 1).load_async
        assert_true deferred_posts.scheduled?
        assert_predicate deferred_posts, :loaded?
        deferred_posts.to_a
        assert_false deferred_posts.scheduled?

        deferred_dogs = OtherDog.where(id: 1).load_async
        assert_false deferred_dogs.scheduled?
        assert_predicate deferred_dogs, :loaded?
      end

      def test_simple_query
        expected_records = Post.where(author_id: 1).to_a
        expected_dogs = OtherDog.where(id: 1).to_a

        status = {}
        dog_status = {}

        subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |event|
          if event.payload[:name] == "Post Load"
            status[:async] = event.payload[:async]
          end

          if event.payload[:name] == "OtherDog Load"
            dog_status[:async] = event.payload[:async]
          end
        end

        deferred_posts = Post.where(author_id: 1).load_async
        deferred_dogs = OtherDog.where(id: 1).load_async

        wait_for_async_query
        wait_for_async_query

        assert_equal_unordered expected_records, deferred_posts.to_a
        assert_equal expected_dogs, deferred_dogs.to_a

        assert_equal Post.lease_connection.async_enabled?, status[:async]
        assert_equal OtherDog.lease_connection.async_enabled?, dog_status[:async]
      ensure
        ActiveSupport::Notifications.unsubscribe(subscriber) if subscriber
      end
    end
  end
end
