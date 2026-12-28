# frozen_string_literal: true

require "cases/helper"
require "rack"

module ActiveRecord
  module ConnectionAdapters
    class ConnectionManagementTest < ActiveRecord::TestCase
      self.use_transactional_tests = false

      class App
        attr_reader :calls
        def initialize
          @calls = []
        end

        def call(env)
          @calls << env
          [200, {}, ["hi mom"]]
        end
      end

      def setup
        @env = {}
        @app = App.new
        @management = middleware(@app)

        # make sure we have an active connection
        assert ActiveRecord::Base.lease_connection
        assert_true ActiveRecord::Base.connection_handler.active_connections?(:all)
      end

      def test_app_delegation
        manager = middleware(@app)

        manager.call @env
        assert_equal [@env], @app.calls
      end

      def test_body_responds_to_each
        _, _, body = @management.call(@env)
        bits = []
        body.each { |bit| bits << bit }
        assert_equal ["hi mom"], bits
      end

      def test_connections_are_cleared_after_body_close
        _, _, body = @management.call(@env)
        body.close
        assert_false ActiveRecord::Base.connection_handler.active_connections?(:all)
      end

      test "connections are cleared even if inside a non-joinable transaction" do
        ActiveRecord::Base.connection_pool.pin_connection!(Thread.current)
        ActiveRecord::Base.lease_connection.begin_transaction(joinable: false, _lazy: false)
        Thread.new do
          assert ActiveRecord::Base.lease_connection
          assert_true ActiveRecord::Base.connection_handler.active_connections?(:all)
          _, _, body = @management.call(@env)
          body.close
          assert_false ActiveRecord::Base.connection_handler.active_connections?(:all)
        end.join
      ensure
        connection = ActiveRecord::Base.lease_connection
        connection.rollback_transaction if connection.transaction_open?
        ActiveRecord::Base.connection_pool.unpin_connection!
      end

      test "a borrowed pinned connection is cleared even inside the pinning thread's joinable transaction" do
        pool = ActiveRecord::Base.connection_pool
        pool.pin_connection!(Thread.current)
        connection = pool.lease_connection
        connection.begin_transaction(joinable: false, _lazy: false)
        connection.begin_transaction(_lazy: false)

        Thread.new do
          executor.wrap { assert_same connection, ActiveRecord::Base.lease_connection }
          assert_false ActiveRecord::Base.connection_handler.active_connections?(:all)
        end.join

        executor.wrap { ActiveRecord::Base.lease_connection }
        assert_true ActiveRecord::Base.connection_handler.active_connections?(:all)
      ensure
        connection.rollback_transaction while connection.transaction_open?
        pool.unpin_connection!
      end

      def test_active_connections_are_not_cleared_on_body_close_during_transaction
        ActiveRecord::Base.transaction do
          _, _, body = @management.call(@env)
          body.close
          assert_true ActiveRecord::Base.connection_handler.active_connections?(:all)
        end
      end

      def test_connections_closed_if_exception
        app       = Class.new(App) { def call(env); raise NotImplementedError; end }.new
        explosive = middleware(app)
        assert_raises(NotImplementedError) { explosive.call(@env) }
        assert_false ActiveRecord::Base.connection_handler.active_connections?(:all)
      end

      def test_connections_not_closed_if_exception_inside_transaction
        ActiveRecord::Base.transaction do
          app               = Class.new(App) { def call(env); raise RuntimeError; end }.new
          explosive         = middleware(app)
          assert_raises(RuntimeError) { explosive.call(@env) }
          assert_true ActiveRecord::Base.connection_handler.active_connections?(:all)
        end
      end

      test "cancel asynchronous queries if an exception is raised" do
        unless ActiveRecord::Base.lease_connection.supports_concurrent_connections?
          skip "This adapter doesn't support asynchronous queries"
        end

        app = Class.new(App) do
          attr_reader :future_result

          def call(env)
            @future_result = ActiveRecord::Base.lease_connection.select_all("SELECT * FROM does_not_exists", async: true)
            raise NotImplementedError
          end
        end.new

        explosive = middleware(app)
        assert_raises(NotImplementedError) { explosive.call(@env) }

        assert_raises FutureResult::Canceled do
          app.future_result.to_a
        end
      end

      test "doesn't clear active connections when running in a test case" do
        executor.wrap do
          @management.call(@env)
          assert_true ActiveRecord::Base.connection_handler.active_connections?(:all)
        end
      end

      test "a transaction the unit of work leaves open is seen after it" do
        in_new_thread_with_temporary_pool do
          executor.wrap { ActiveRecord::Base.lease_connection.begin_transaction }
          assert_equal 1, ActiveRecord.all_open_transactions.size
        ensure
          ActiveRecord::Base.lease_connection.rollback_transaction
        end
      end

      test "a unit of work only consults the pools it has used" do
        in_new_thread_with_temporary_pool do |pool_config|
          other_pool = ConnectionPool.new(pool_config)
          executor.wrap { other_pool.lease_connection }

          executor.wrap do
            ActiveRecord::Base.lease_connection
            used_pools = ConnectionPool.enum_for(:each_used_pool).to_a
            assert_includes used_pools, ActiveRecord::Base.connection_pool
            assert_not_includes used_pools, other_pool
          end
        ensure
          other_pool&.disconnect!
        end
      end

      test "a pool used again in a later unit of work has its query cache enabled again" do
        in_new_thread_with_temporary_pool do
          2.times do
            executor.wrap do
              ActiveRecord::Base.connection_pool.with_connection do |connection|
                assert_queries_count(1) { 2.times { connection.select_all("SELECT 1") } }
              end
            end
          end
        end
      end

      test "a query cache enabled before the unit of work is left alone by it" do
        in_new_thread_with_temporary_pool do
          pool = ActiveRecord::Base.connection_pool
          pool.enable_query_cache!
          pool.with_connection { |connection| connection.select_all("SELECT 1") }

          executor.wrap do
            assert_no_queries { pool.with_connection { |connection| connection.select_all("SELECT 1") } }
          end

          assert_no_queries { pool.with_connection { |connection| connection.select_all("SELECT 1") } }
        end
      end

      test "proxy is polite to its body and responds to it" do
        body = Class.new(String) { def to_path; "/path"; end }.new
        app = lambda { |_| [200, {}, body] }
        response_body = middleware(app).call(@env)[2]
        assert_respond_to response_body, :to_path
        assert_equal "/path", response_body.to_path
      end

      test "doesn't mutate the original response" do
        original_response = [200, {}, "hi"]
        app = lambda { |_| original_response }
        middleware(app).call(@env)[2]
        assert_equal "hi", original_response.last
      end

      private
        # Runs the block in a new execution context, against a temporary pool:
        # with an in-memory database, any extra connection the thread left in the
        # real pool would be to an empty database.
        def in_new_thread_with_temporary_pool
          with_temporary_connection_pool do |pool_config|
            Thread.new do
              yield pool_config
            ensure
              ActiveRecord::Base.connection_handler.clear_active_connections!(:all)
            end.join
          end
        end

        def executor
          @executor ||= Class.new(ActiveSupport::Executor).tap do |exe|
            ActiveRecord::QueryCache.install_executor_hooks(exe)
            ActiveRecord::AsynchronousQueriesTracker.install_executor_hooks(exe)
            ActiveRecord::ConnectionAdapters::ConnectionPool.install_executor_hooks(exe)
          end
        end

        def middleware(app)
          lambda do |env|
            a, b, c = executor.wrap { app.call(env) }
            [a, b, Rack::BodyProxy.new(c) { }]
          end
        end
    end
  end
end
