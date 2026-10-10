# frozen_string_literal: true

gem "redis-client"
require "redis-client"

require "active_support/core_ext/hash/except"
require "active_support/core_ext/hash/keys"

module ActionCable
  module SubscriptionAdapter
    class Redis < Base # :nodoc:
      prepend ChannelPrefix

      # Overwrite this factory method for Redis connections if you want to use a
      # different Redis library than the redis gem. This is needed, for example, when
      # using Makara proxies for distributed Redis.
      cattr_accessor :redis_connector, default: ->(config) do
        pool = { size: 5, timeout: 5 }.merge(config.fetch(:pool, {}))
        config = config.except(:adapter, :channel_prefix, :pool)
        config[:id] = "ActionCable-PID-#{$$}" unless config.key?(:id)

        redis_config = if config.key?(:sentinels)
          ::RedisClient.sentinel(**config)
        else
          ::RedisClient.config(**config)
        end
        redis_config.new_pool(**pool)
      end

      def initialize(*)
        super
        @listener = nil
        @mutex = Mutex.new
        @redis_connection_for_broadcasts = nil
      end

      def broadcast(channel, payload)
        redis_connection_for_broadcasts.call("publish", channel, payload)
      end

      # Publishes the whole batch in a single pipeline: one round trip to Redis
      # instead of one per broadcast.
      def broadcast_batch(broadcasts)
        redis_connection_for_broadcasts.pipelined do |pipeline|
          broadcasts.each { |channel, payload| pipeline.call("publish", channel_with_prefix(channel), payload) }
        end
      end

      def subscribe(channel, callback, success_callback = nil)
        listener.add_subscriber(channel, callback, success_callback)
      end

      def unsubscribe(channel, callback)
        listener.remove_subscriber(channel, callback)
      end

      def shutdown
        listener.shutdown
      end

      def redis_connection_for_subscriptions
        redis_connection
      end

      private
        def listener
          @listener || @mutex.synchronize { @listener ||= Listener.new(self, config_options, executor) }
        end

        def redis_connection_for_broadcasts
          @redis_connection_for_broadcasts || @mutex.synchronize do
            @redis_connection_for_broadcasts ||= redis_connection
          end
        end

        def redis_connection
          self.class.redis_connector.call(config_options)
        end

        def config_options
          @config_options ||= config.cable.deep_symbolize_keys.merge(id: identifier)
        end

        class Listener < SubscriberMap::Async
          delegate :logger, to: :@adapter

          # A permanent internal subscription keeps the Redis subscription count
          # above zero while any user channel comes and goes, so removing the
          # last user channel doesn't end the listen loop. Only an explicit
          # shutdown (which unsubscribes from everything) drives the count to
          # zero and stops the listener.
          INTERNAL_CHANNEL = "_action_cable_internal"

          # Once the configured reconnect attempts are used up, the listener keeps
          # retrying, doubling its wait from a second up to this many seconds.
          MAX_RECONNECT_DELAY = 30

          # While Redis stays unreachable at the same delay, the listener logs
          # its failure at most this often, in seconds.
          RECONNECT_LOG_INTERVAL = 300

          def initialize(adapter, config_options, executor)
            super(executor)

            @adapter = adapter

            @subscribe_callbacks = Hash.new { |h, k| h[k] = [] }
            @subscription_lock = Mutex.new
            @stopped = ConditionVariable.new

            @reconnect_attempt = 0
            @reconnect_delay = nil
            @reconnect_logged_at = nil
            # Use the same config as used by Redis conn
            @reconnect_attempts = config_options.fetch(:reconnect_attempts, 1)
            @reconnect_attempts = Array.new(@reconnect_attempts, 0) if @reconnect_attempts.is_a?(Integer)

            @subscribed_client = nil

            @when_connected = []

            @thread = nil
            @stopping = false
          end

          def listen(conn)
            pubsub_client = conn.pubsub

            # `add_channel`, `remove_channel` and `shutdown` read
            # `@subscribed_client` and append to `@when_connected` under
            # `@subscription_lock`, so the client is published and the queue is
            # emptied under it too. `@sync` comes first, the order of
            # `add_subscriber` -> `add_channel`, because `resubscribe` reads
            # `@subscribers`. The internal subscription goes first, so no
            # UNSUBSCRIBE can reach Redis ahead of it and drop the subscription
            # count to zero.
            @sync.synchronize do
              @subscription_lock.synchronize do
                return if @stopping

                pubsub_client.call("subscribe", INTERNAL_CHANNEL)
                @subscribed_client = pubsub_client

                until @when_connected.empty?
                  @when_connected.shift.call
                end
              end
            end

            # `next_event` returns nil after 60 seconds without an event, so a
            # shutdown whose UNSUBSCRIBE Redis never answers still ends here.
            until @stopping
              type, chan, message = pubsub_client.next_event(60)
              case type
              when "subscribe"
                # `add_channel` appends to the same list under the lock.
                callbacks = @subscription_lock.synchronize do
                  # A successful write is not a subscription acknowledgement.
                  if chan == INTERNAL_CHANNEL
                    logger&.info "Reconnected to Redis after #{@reconnect_attempt} attempts." if @reconnect_attempt > 0
                    @reconnect_attempt = 0
                    @reconnect_delay = nil
                  end

                  if pending = @subscribe_callbacks[chan]
                    acknowledged = pending.shift
                    @subscribe_callbacks.delete(chan) if pending.empty?
                    acknowledged
                  end
                end
                Array(callbacks).each { |callback| @executor.post(&callback) }
              when "message"
                broadcast(chan, message)
              when "unsubscribe"
                if message == 0
                  @subscription_lock.synchronize do
                    @subscribed_client = nil
                  end
                  break
                end
              end
            end
          end

          def shutdown
            thread = @subscription_lock.synchronize do
              # The listener checks the flag before it connects again and
              # before it publishes a client, so a shutdown that finds no
              # client, or whose UNSUBSCRIBE is lost with the connection,
              # still ends it. It is set even when no listener has started, so
              # a channel added after the shutdown doesn't start one.
              @stopping = true
              @stopped.broadcast

              return if @thread.nil?

              if @subscribed_client
                begin
                  @subscribed_client.call("unsubscribe")
                rescue RedisClient::ConnectionError
                  # The listener's next read raises too, and it finds @stopping.
                end
                @subscribed_client = nil
              end

              @thread
            end

            thread.join
          end

          def add_subscriber(channel, subscriber, on_success)
            # Once shut down, nothing listens, so a subscriber added to a channel
            # that still has one is not confirmed either.
            super(channel, subscriber, on_success && -> { on_success.call unless @stopping })
          end

          def add_channel(channel, on_success)
            @subscription_lock.synchronize do
              # Once shut down, the listener isn't started or replaced again,
              # since nothing would end it. A subscriber added later, as when a
              # task queued in the executor runs after a server restart, is
              # never confirmed.
              return if @stopping

              ensure_listener_running
              @subscribe_callbacks[channel] << on_success
              begin
                when_connected { @subscribed_client.call("subscribe", channel) }
              rescue RedisClient::TimeoutError
                # The connection is still open, so the listener doesn't
                # reconnect and nothing sends the SUBSCRIBE again. Take the
                # confirmation back and raise, so the subscriber is forgotten
                # and the channel's next subscriber adds it again.
                @subscribe_callbacks[channel].pop
                @subscribe_callbacks.delete(channel) if @subscribe_callbacks[channel].empty?
                raise
              rescue RedisClient::ConnectionError
                # A dropped connection makes the listener's next read raise too.
                # Once it reconnects, it subscribes again to every channel that
                # has a subscriber. A SUBSCRIBE queued until the listener
                # connects still raises in the listener, which reconnects.
              end
            end
          end

          def remove_channel(channel)
            @subscription_lock.synchronize do
              return if @stopping

              when_connected { @subscribed_client.call("unsubscribe", channel) }
            end
          end

          private
            def ensure_listener_running
              # The internal sentinel subscription keeps the listener alive in
              # normal operation and connection errors are retried, but the thread
              # can still die for other reasons (e.g. being killed). Since this
              # method memoizes with `||=`, a dead thread would never be replaced
              # and every later subscribe would queue forever. Drop a dead thread
              # so the next subscribe spawns a fresh listener, which subscribes
              # again to every channel once it connects. Forgetting the dead
              # thread's client keeps `resubscribe` from running here, under
              # `@subscription_lock`. `@stopping` stays false, since only
              # `shutdown` sets it.
              if @thread && !@thread.alive?
                @thread = nil
                @reconnect_attempt = 0
                @reconnect_delay = nil
                @subscribed_client = nil
                when_connected { resubscribe }
              end

              @thread ||= Thread.new do
                Thread.current.abort_on_exception = true

                begin
                  conn = @adapter.redis_connection_for_subscriptions
                  listen conn
                rescue RedisClient::ConnectionError => e
                  reset
                  if retry_connecting?(e)
                    when_connected { resubscribe }
                    retry
                  end
                end
              end
            end

            def when_connected(&block)
              if @subscribed_client
                block.call
              else
                @when_connected << block
              end
            end

            def retry_connecting?(error)
              # A shutdown waits for the thread to end, so stop retrying once it
              # has started, even while Redis can't be reached.
              return false if @stopping

              @reconnect_attempt += 1

              if delay = @reconnect_attempts[@reconnect_attempt - 1]
                logger&.warn "Redis connection failed: #{error.message}. Trying to reconnect..."
              else
                # Once the configured attempts are used up, keep retrying instead
                # of letting the listener die with subscriptions that would never
                # receive broadcasts again. Back off up to MAX_RECONNECT_DELAY, and
                # add jitter, so processes that lost Redis together don't all
                # reconnect at the same moment.
                previous_delay = @reconnect_delay
                @reconnect_delay = previous_delay ? [previous_delay * 2, MAX_RECONNECT_DELAY].min : 1
                log_reconnect_failure(error, previous_delay)
                delay = @reconnect_delay * (0.8 + rand * 0.4)
              end

              wait_to_reconnect(delay) if delay > 0

              !@stopping
            end

            def wait_to_reconnect(delay)
              # Wake up as soon as a shutdown starts, rather than after a delay
              # that can be up to MAX_RECONNECT_DELAY plus its jitter.
              @subscription_lock.synchronize do
                @stopped.wait(@subscription_lock, delay) unless @stopping
              end
            end

            def log_reconnect_failure(error, previous_delay)
              now = Process.clock_gettime(Process::CLOCK_MONOTONIC)

              # Log when the listener starts backing off and when its delay grows,
              # then only every RECONNECT_LOG_INTERVAL while Redis stays down.
              if @reconnect_delay != previous_delay || now - @reconnect_logged_at >= RECONNECT_LOG_INTERVAL
                @reconnect_logged_at = now
                logger&.warn "Redis connection failed: #{error.message}. Still trying to reconnect " \
                  "after #{@reconnect_attempt - 1} attempts, every #{@reconnect_delay}s or so..."
              end
            end

            def resubscribe
              # It runs from `@when_connected`, which `listen` empties with
              # `@sync` and `@subscription_lock` held, once the listener is
              # connected again, so it sees every subscriber that left or came
              # while it was away. Only one SUBSCRIBE is sent per channel still
              # in `@subscribers`: drop the confirmations of the other channels,
              # so they can't consume the acknowledgement of a later subscribe,
              # and merge each channel's pending confirmations into one entry,
              # which that single acknowledgement runs.
              @subscribe_callbacks.select! { |channel, _| @subscribers.key?(channel) }
              @subscribe_callbacks.transform_values! { |callbacks| [callbacks.flatten.compact] }

              channels = @subscribers.keys
              @subscribed_client.call("subscribe", *channels) unless channels.empty?
            end

            def reset
              @subscription_lock.synchronize do
                @subscribed_client = nil
                @when_connected.clear
              end
            end
        end
    end
  end
end
