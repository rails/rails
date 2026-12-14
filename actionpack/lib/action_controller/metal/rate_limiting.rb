# frozen_string_literal: true

module ActionController # :nodoc:
  # Information derived from a request that has exceeded a rate limit
  class RateLimit
    # The number of requests within the time frame
    attr_reader :count

    # The maximum number of requests allowed within the time frame
    attr_reader :limit

    # The time frame as a ActiveSupport::Duration instance
    attr_reader :within

    # The value returned by the identity function used to differentiate the source of the request
    attr_reader :by

    # The name of the rate limit
    attr_reader :name

    # The cache store used to count requests. Defaults to `config.action_controller.cache_store`.
    attr_reader :scope

    # The key used to count requests in the cache store
    attr_reader :cache_key

    def initialize(count:, limit:, within:, by:, name:, scope:, cache_key:) # :nodoc:
      @count = count
      @limit = limit
      @within = within
      @by = by
      @name = name
      @scope = scope
      @cache_key = cache_key
    end
  end

  module RateLimiting
    extend ActiveSupport::Concern

    included do
      # Aligns rate limit windows to the clock rather than to the first request.
      # Configured by `config.action_controller.rate_limit_clock_aligned_windows`.
      class_attribute :rate_limit_clock_aligned_windows, instance_writer: false, default: false
    end

    module ClassMethods
      # Applies a rate limit to all actions or those specified by the normal
      # `before_action` filters with `only:` and `except:`.
      #
      # The maximum number of requests allowed is specified by `to:` and constrained to
      # the window of time given by `within:`. By default, a window begins with the
      # first request. When `config.action_controller.rate_limit_clock_aligned_windows`
      # is `true`, windows are aligned to the clock instead. For example, with
      # `within: 10.minutes`, the windows begin at `:00`, `:10`, `:20`, and so on.
      #
      # Both `to:` and `within:` can be static values, callables,
      # or method names (as symbols) that will be evaluated in the context of the
      # controller processing the request.
      #
      # Rate limits are by default unique to the ip address making the request, but
      # you can provide your own identity function by passing a callable in the `by:`
      # parameter. It's evaluated within the context of the controller processing the
      # request. If the callable returns an object that responds to `cache_key`, its
      # value will be used as the cache key. This is useful if you want the rate limit
      # to be scoped by an individual user, instead of their ip address.
      #
      # By default, rate limits are scoped to the controller's path. If you want to
      # share rate limits across multiple controllers, you can provide your own scope,
      # by passing value in the `scope:` parameter.
      #
      # Requests that exceed the rate limit will raise an `ActionController::TooManyRequests`
      # error. By default, Action Dispatch will rescue from the error and refuse the request
      # with a `429 Too Many Requests` response. You can specialize this by passing a callable in the `with:`
      # parameter. It's evaluated within the context of the controller processing the
      # request.
      #
      # Rate limiting relies on a backing `ActiveSupport::Cache` store and defaults to
      # `config.action_controller.cache_store`, which itself defaults to the global
      # `config.cache_store`. If you don't want to store rate limits in the same
      # datastore as your general caches, you can pass a custom store in the `store`
      # parameter.
      #
      # If you want to use multiple rate limits per controller, you need to give each of
      # them an explicit name via the `name:` option.
      #
      # Examples:
      #
      #     class SessionsController < ApplicationController
      #       rate_limit to: 10, within: 3.minutes, only: :create
      #     end
      #
      #     class SignupsController < ApplicationController
      #       rate_limit to: 1000, within: 10.seconds,
      #         by: -> { request.domain }, with: :redirect_to_busy, only: :new
      #
      #       private
      #         def redirect_to_busy
      #           redirect_to busy_controller_url, alert: "Too many signups on domain!"
      #         end
      #     end
      #
      #     class APIController < ApplicationController
      #       RATE_LIMIT_STORE = ActiveSupport::Cache::RedisCacheStore.new(url: ENV["REDIS_URL"])
      #       rate_limit to: 10, within: 3.minutes, store: RATE_LIMIT_STORE
      #       rate_limit to: 100, within: 5.minutes, scope: :api_global
      #       rate_limit to: :max_requests, within: :time_window, by: -> { current_user.id }
      #
      #       private
      #         def max_requests
      #           current_user.premium? ? 1000 : 100
      #         end
      #
      #         def time_window
      #           current_user.premium? ? 1.hour : 1.minute
      #         end
      #     end
      #
      #     class SessionsController < ApplicationController
      #       rate_limit to: 3, within: 2.seconds, name: "short-term"
      #       rate_limit to: 10, within: 5.minutes, name: "long-term"
      #     end
      #
      # For directly testing the behavior of `rate_limit`, you may need to
      # switch the cache store to ActiveSupport::Cache::MemoryStore for the
      # duration of your test.
      def rate_limit(to:, within:, by: -> { request.remote_ip }, with: -> { raise TooManyRequests }, store: cache_store, name: nil, scope: nil, **options)
        before_action -> { rate_limiting(to: to, within: within, by: by, with: with, store: store, name: name, scope: scope || controller_path) }, **options
      end
    end

    private
      def rate_limiting(to:, within:, by:, with:, store:, name:, scope:)
        by = by.is_a?(Symbol) ? send(by) : instance_exec(&by)
        by = by.cache_key if by.respond_to?(:cache_key)
        to = to.is_a?(Symbol) ? send(to) : (to.respond_to?(:call) ? instance_exec(&to) : to)
        within = within.is_a?(Symbol) ? send(within) : (within.respond_to?(:call) ? instance_exec(&within) : within)

        window = Time.now.to_i / within.to_i if rate_limit_clock_aligned_windows
        cache_key = ["rate-limit", scope, name, by, window].compact.join(":")
        count = store.increment(cache_key, 1, expires_in: within)
        if count && count > to
          request.rate_limit = RateLimit.new(
            limit: to,
            count: count,
            within: within,
            by: by,
            name: name,
            scope: scope,
            cache_key: cache_key
          )
          response.retry_after = window ? Time.at((window + 1) * within.to_i) : within.from_now

          ActiveSupport::Notifications.instrument("rate_limit.action_controller",
              request: request,
              count: count,
              to: to,
              within: within,
              by: by,
              name: name,
              scope: scope,
              cache_key: cache_key) do
            with.is_a?(Symbol) ? send(with) : instance_exec(&with)
          end
        end
      end
  end
end
