# frozen_string_literal: true

require "cases/helper"
require "models/person"
require "action_dispatch"
require "concurrent/atomic/count_down_latch"

module ActiveRecord
  class ShardSelectorTest < ActiveRecord::TestCase
    def test_middleware_locks_to_shard_by_default
      middleware = ActiveRecord::Middleware::ShardSelector.new(lambda { |env|
        assert_predicate ActiveRecord::Base, :shard_swapping_prohibited?
        [200, {}, ["body"]]
      }, ->(*) { :shard_one })

      assert_equal [200, {}, ["body"]], call_and_collect(middleware)
    end

    def test_middleware_can_turn_off_lock_option
      middleware = ActiveRecord::Middleware::ShardSelector.new(lambda { |env|
        assert_not_predicate ActiveRecord::Base, :shard_swapping_prohibited?
        [200, {}, ["body"]]
      }, ->(*) { :shard_one }, { lock: false })

      assert_equal [200, {}, ["body"]], call_and_collect(middleware)
    end

    def test_middleware_can_change_shards
      middleware = ActiveRecord::Middleware::ShardSelector.new(lambda { |env|
        assert ActiveRecord::Base.connected_to?(role: :writing, shard: :shard_one)
        [200, {}, ["body"]]
      }, ->(*) { :shard_one })

      assert_equal [200, {}, ["body"]], call_and_collect(middleware)
    end

    def test_middleware_can_handle_string_shards
      middleware = ActiveRecord::Middleware::ShardSelector.new(lambda { |env|
        assert ActiveRecord::Base.connected_to?(role: :writing, shard: :shard_one)
        [200, {}, ["body"]]
      }, ->(*) { "shard_one" })

      assert_equal [200, {}, ["body"]], call_and_collect(middleware)
    end

    def test_middleware_can_handle_integer_shards
      middleware = ActiveRecord::Middleware::ShardSelector.new(lambda { |env|
        assert ActiveRecord::Base.connected_to?(role: :writing, shard: 1)
        [200, {}, ["body"]]
      }, ->(*) { 1 })

      assert_equal [200, {}, ["body"]], call_and_collect(middleware)
    end

    def test_thread_sharing_the_execution_state_keeps_the_shard_after_the_middleware_returns
      state_shared = Concurrent::CountDownLatch.new
      middleware_returned = Concurrent::CountDownLatch.new
      thread = nil

      middleware = ActiveRecord::Middleware::ShardSelector.new(lambda { |env|
        # Like ActionController::Live, keep working on another thread after
        # the response has been returned.
        context = ActiveSupport::IsolatedExecutionState.context
        thread = Thread.new do
          ActiveSupport::IsolatedExecutionState.share_with(context) do
            state_shared.count_down
            middleware_returned.wait

            ActiveRecord::Base.current_shard
          end
        end

        state_shared.wait
        [200, {}, ["body"]]
      }, ->(*) { :shard_one })

      assert_equal [200, {}, ["body"]], call_and_collect(middleware)
      middleware_returned.count_down

      assert_equal :shard_one, thread.value
    ensure
      middleware_returned.count_down
      thread&.join
    end

    def test_middleware_can_do_granular_database_connection_switching
      klass = Class.new(ActiveRecord::Base) do |k|
        class << self
          attr_reader :connected_to_shard

          def connected_to(shard:)
            @connected_to_shard = shard
            yield
          end

          def prohibit_shard_swapping(...)
            yield
          end

          def connected_to?(role: nil, shard:)
            @connected_to_shard.to_sym == shard.to_sym
          end
        end
      end
      Object.const_set :ShardSelectorTestModel, klass

      middleware = ActiveRecord::Middleware::ShardSelector.new(lambda { |env|
        assert_not ActiveRecord::Base.connected_to?(role: :writing, shard: :shard_one)
        assert klass.connected_to?(role: :writing, shard: :shard_one)
        [200, {}, ["body"]]
      }, ->(*) { :shard_one }, { class_name: "ShardSelectorTestModel" })

      assert_equal [200, {}, ["body"]], call_and_collect(middleware)
      assert_equal(:shard_one, klass.connected_to_shard)
    ensure
      Object.send(:remove_const, :ShardSelectorTestModel)
    end

    def test_middleware_keeps_shard_selected_while_streamed_body_is_iterated
      shard_during_iteration = nil
      swapping_prohibited = nil
      streamed_body = Enumerator.new do |yielder|
        shard_during_iteration = ActiveRecord::Base.current_shard
        swapping_prohibited = ActiveRecord::Base.shard_swapping_prohibited?
        yielder << "body"
      end

      middleware = ActiveRecord::Middleware::ShardSelector.new(lambda { |env|
        [200, {}, streamed_body]
      }, ->(*) { :shard_one })

      _status, _headers, body = middleware.call("REQUEST_METHOD" => "GET")
      body.each { |_chunk| }
      body.close if body.respond_to?(:close)

      assert_equal :shard_one, shard_during_iteration
      assert swapping_prohibited, "expected shard swapping to be prohibited while the body was iterated"
      assert_equal ActiveRecord::Base.default_shard, ActiveRecord::Base.current_shard
    end

    def test_middleware_restores_shard_after_a_streamed_body_raises
      raising_body = Enumerator.new do |yielder|
        yielder << "body"
        raise "boom mid-stream"
      end

      middleware = ActiveRecord::Middleware::ShardSelector.new(lambda { |env|
        [200, {}, raising_body]
      }, ->(*) { :shard_one })

      _status, _headers, body = middleware.call("REQUEST_METHOD" => "GET")
      assert_raises(RuntimeError) { body.each { |_chunk| } }

      assert_equal ActiveRecord::Base.default_shard, ActiveRecord::Base.current_shard
      assert_not ActiveRecord::Base.shard_swapping_prohibited?
    end

    def test_middleware_keeps_shard_selected_while_a_call_body_is_streamed
      shard_during_call = nil
      swapping_prohibited = nil
      call_body = Object.new
      call_body.define_singleton_method(:call) do |stream|
        shard_during_call = ActiveRecord::Base.current_shard
        swapping_prohibited = ActiveRecord::Base.shard_swapping_prohibited?
        stream << "body"
      end

      middleware = ActiveRecord::Middleware::ShardSelector.new(lambda { |env|
        [200, {}, call_body]
      }, ->(*) { :shard_one })

      _status, _headers, body = middleware.call("REQUEST_METHOD" => "GET")
      body.call([])

      assert_equal :shard_one, shard_during_call
      assert swapping_prohibited, "expected shard swapping to be prohibited while the body was streamed"
      assert_equal ActiveRecord::Base.default_shard, ActiveRecord::Base.current_shard
    end

    private
      def call_and_collect(middleware)
        status, headers, body = middleware.call("REQUEST_METHOD" => "GET")
        collected = []
        body.each { |chunk| collected << chunk }
        body.close if body.respond_to?(:close)
        [status, headers, collected]
      end
  end
end
