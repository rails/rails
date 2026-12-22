# frozen_string_literal: true

require "abstract_unit"

class RateLimitedController < ActionController::Base
  ModelWithKey = Struct.new(:cache_key)

  self.cache_store = ActiveSupport::Cache::MemoryStore.new
  rate_limit to: 2, within: 2.seconds, only: :limited
  rate_limit to: 5, within: 1.minute, name: "long-term", only: :limited

  def limited
    head :ok
  end

  rate_limit to: 2, within: 2.seconds, by: -> { params[:rate_limit_key] }, with: -> { head :forbidden }, only: :limited_with
  def limited_with
    head :ok
  end

  rate_limit to: 2, within: 2.seconds, by: :by_method, with: :head_forbidden, only: :limited_with_methods
  def limited_with_methods
    head :ok
  end

  rate_limit to: :dynamic_to, within: :dynamic_within, only: :limited_with_dynamic_to_within
  def limited_with_dynamic_to_within
    head :ok
  end

  rate_limit to: -> { params[:max_requests]&.to_i || 2 }, within: -> { params[:time_window]&.to_i&.seconds || 2.seconds }, only: :limited_with_callable_to_within
  def limited_with_callable_to_within
    head :ok
  end

  rate_limit to: 2, within: 2.seconds, by: -> { ModelWithKey.new(params[:rate_limit_key]) }, only: :limited_with_key
  def limited_with_key
    head :ok
  end

  private
    def by_method
      params[:rate_limit_key]
    end

    def head_forbidden
      head :forbidden
    end

    def dynamic_to
      params[:max_requests]&.to_i || 2
    end

    def dynamic_within
      params[:time_window]&.to_i&.seconds || 2.seconds
    end
end

class RateLimitedBaseController < ActionController::Base
  self.cache_store = ActiveSupport::Cache::MemoryStore.new
end

class RateLimitedSharedOneController < RateLimitedBaseController
  rate_limit to: 2, within: 2.seconds, scope: "shared"

  def limited_shared_one
    head :ok
  end
end

class RateLimitedSharedTwoController < RateLimitedBaseController
  rate_limit to: 2, within: 2.seconds, scope: "shared"

  def limited_shared_two
    head :ok
  end
end

class RateLimitedSharedController < ActionController::Base
  self.cache_store = ActiveSupport::Cache::MemoryStore.new
  rate_limit to: 2, within: 2.seconds
end

class RateLimitedSharedThreeController < RateLimitedSharedController
  def limited_shared_three
    head :ok
  end
end

class RateLimitedSharedFourController < RateLimitedSharedController
  def limited_shared_four
    head :ok
  end
end

class RateLimitingTest < ActionController::TestCase
  tests RateLimitedController

  setup do
    RateLimitedController.cache_store.clear
  end

  test "exceeding basic limit" do
    get :limited
    get :limited
    assert_response :ok

    assert_raises ActionController::TooManyRequests do
      get :limited
    end
  end

  test "notification on limit action" do
    get :limited
    get :limited

    assert_notification("rate_limit.action_controller",
        count: 3,
        to: 2,
        within: 2.seconds,
        name: nil,
        by: request.remote_ip) do
      assert_raises ActionController::TooManyRequests do
        get :limited
      end
    end
  end

  test "multiple rate limits" do
    freeze_time
    get :limited
    get :limited
    assert_response :ok

    travel 3.seconds
    get :limited
    get :limited
    assert_response :ok

    travel 3.seconds
    get :limited
    assert_raises ActionController::TooManyRequests do
      get :limited
    end
  end

  test "limit resets after time" do
    get :limited
    get :limited
    assert_response :ok

    travel_to Time.now + 3.seconds do
      get :limited
      assert_response :ok
    end
  end

  test "limit windows begin with the first request by default" do
    freeze_time Time.current.beginning_of_minute + 1.second
    get :limited
    get :limited
    assert_response :ok

    travel 1.second
    assert_raises ActionController::TooManyRequests do
      get :limited
    end
  end

  test "limit windows are aligned to the clock when rate_limit_clock_aligned_windows is true" do
    RateLimitedController.with(rate_limit_clock_aligned_windows: true) do
      freeze_time Time.current.beginning_of_minute + 1.second
      get :limited
      get :limited
      assert_response :ok

      travel 1.second
      get :limited
      assert_response :ok
    end
  end

  test "clock aligned limit windows include the window in the cache key" do
    RateLimitedController.with(rate_limit_clock_aligned_windows: true) do
      freeze_time
      window = Time.now.to_i / 2.seconds.to_i

      assert_notification("rate_limit.action_controller", cache_key: "rate-limit:rate_limited:#{request.remote_ip}:#{window}") do
        3.times { get :limited }
      rescue ActionController::TooManyRequests
      end
    end
  end

  test "limit by callable" do
    get :limited_with
    get :limited_with
    get :limited_with
    assert_response :forbidden

    get :limited_with, params: { rate_limit_key: "other" }
    assert_response :ok
  end

  test "limited with callable" do
    get :limited_with
    get :limited_with
    get :limited_with
    assert_response :forbidden
  end

  test "limit by method" do
    get :limited_with_methods
    get :limited_with_methods
    get :limited_with_methods
    assert_response :forbidden

    get :limited_with_methods, params: { rate_limit_key: "other" }
    assert_response :ok
  end

  test "limited with method" do
    get :limited_with_methods
    get :limited_with_methods
    get :limited_with_methods
    assert_response :forbidden
  end

  test "dynamic to and within with methods" do
    get :limited_with_dynamic_to_within
    get :limited_with_dynamic_to_within
    assert_response :ok

    assert_raises ActionController::TooManyRequests do
      get :limited_with_dynamic_to_within
    end
  end

  test "dynamic to and within with methods using custom values" do
    get :limited_with_dynamic_to_within, params: { max_requests: 5, time_window: 10 }
    get :limited_with_dynamic_to_within, params: { max_requests: 5, time_window: 10 }
    get :limited_with_dynamic_to_within, params: { max_requests: 5, time_window: 10 }
    get :limited_with_dynamic_to_within, params: { max_requests: 5, time_window: 10 }
    get :limited_with_dynamic_to_within, params: { max_requests: 5, time_window: 10 }
    assert_response :ok

    assert_raises ActionController::TooManyRequests do
      get :limited_with_dynamic_to_within, params: { max_requests: 5, time_window: 10 }
    end
  end

  test "dynamic to and within with callables" do
    get :limited_with_callable_to_within
    get :limited_with_callable_to_within
    assert_response :ok

    assert_raises ActionController::TooManyRequests do
      get :limited_with_callable_to_within
    end
  end

  test "dynamic to and within with callables using custom values" do
    get :limited_with_callable_to_within, params: { max_requests: 3, time_window: 5 }
    get :limited_with_callable_to_within, params: { max_requests: 3, time_window: 5 }
    get :limited_with_callable_to_within, params: { max_requests: 3, time_window: 5 }
    assert_response :ok

    assert_raises ActionController::TooManyRequests do
      get :limited_with_callable_to_within, params: { max_requests: 3, time_window: 5 }
    end
  end

  test "limit by object with cache_key" do
    get :limited_with_key, params: { rate_limit_key: "user/1" }
    get :limited_with_key, params: { rate_limit_key: "user/1" }
    assert_response :ok

    assert_raises ActionController::TooManyRequests do
      get :limited_with_key, params: { rate_limit_key: "user/1" }
    end

    get :limited_with_key, params: { rate_limit_key: "user/2" }
    assert_response :ok
  end

  test "exceeding limit writes to the request and response" do
    freeze_time

    5.times do
      get :limited
      travel 1.second

      assert_response :ok
      assert_nil request.rate_limit
      assert_nil response.retry_after
    end

    assert_raises ActionController::TooManyRequests do
      get :limited
    end

    assert_equal "long-term", request.rate_limit.name
    assert_equal RateLimitedController.controller_name, request.rate_limit.scope
    assert_equal 5, request.rate_limit.limit
    assert_equal 6, request.rate_limit.count
    assert_equal "rate-limit:rate_limited:long-term:#{request.remote_ip}", request.rate_limit.cache_key
    assert_equal request.remote_ip, request.rate_limit.by
    assert_equal 1.minute.from_now.httpdate, response.retry_after
    assert_equal 1.minute.from_now.httpdate, response.headers["Retry-After"]
  end

  test "exceeding a clock aligned limit retries after the window ends" do
    RateLimitedController.with(rate_limit_clock_aligned_windows: true) do
      window_starts_at = Time.current.beginning_of_minute
      window_ends_at = window_starts_at + 1.minute
      freeze_time window_starts_at + 30.seconds

      5.times do
        get :limited
        travel 1.second
      end

      assert_raises ActionController::TooManyRequests do
        get :limited
      end

      assert_equal "long-term", request.rate_limit.name
      assert_equal window_ends_at.httpdate, response.retry_after
    end
  end

  test "cross-controller rate limit" do
    @controller = RateLimitedSharedOneController.new
    get :limited_shared_one
    assert_response :ok

    get :limited_shared_one
    assert_response :ok

    @controller = RateLimitedSharedTwoController.new

    assert_raises ActionController::TooManyRequests do
      get :limited_shared_two
    end

    @controller = RateLimitedSharedOneController.new

    assert_raises ActionController::TooManyRequests do
      get :limited_shared_one
    end
  ensure
    RateLimitedBaseController.cache_store.clear
  end

  test "inherited rate limit isn't shared between controllers" do
    @controller = RateLimitedSharedThreeController.new
    get :limited_shared_three
    assert_response :ok

    get :limited_shared_three
    assert_response :ok

    @controller = RateLimitedSharedFourController.new

    get :limited_shared_four
    assert_response :ok

    @controller = RateLimitedSharedThreeController.new

    assert_raises ActionController::TooManyRequests do
      get :limited_shared_three
    end
  ensure
    RateLimitedSharedController.cache_store.clear
  end
end
