# frozen_string_literal: true

require "test_helper"
require_relative "common"
require_relative "channel_prefix"

class RedisAdapterTest < ActionCable::TestCase
  include CommonSubscriptionAdapterTest
  include ChannelPrefixTest

  def cable_config
    { adapter: "redis", driver: "ruby" }.tap do |x|
      if host = ENV["REDIS_URL"]
        x[:url] = host
      end
    end
  end

  def test_resubscribe_after_removing_the_last_channel
    subscribe_as_queue("channel") do |queue|
      @tx_adapter.broadcast("channel", "hello world")

      assert_equal "hello world", queue.pop
    end

    # The block above unsubscribed from the only channel, driving the Redis
    # subscription count to zero. The listener must stay alive so a brand-new
    # subscription on the same adapter still receives broadcasts.
    subscribe_as_queue("channel") do |queue|
      @tx_adapter.broadcast("channel", "hallo welt")

      assert_equal "hallo welt", queue.pop
    end
  end

  def test_listener_keeps_reconnecting_after_exhausting_reconnect_attempts
    # With reconnect_attempts: 0 the listener used to give up when its
    # connection dropped, and channels it already had never received
    # broadcasts again. It now keeps retrying, and subscribes to them again
    # once it reconnects.
    server = ActionCable::Server::Base.new
    server.config.cable = cable_config.merge(reconnect_attempts: 0).with_indifferent_access
    rx_adapter = server.config.pubsub_adapter.new(server)

    queue = Queue.new
    subscription_confirmed = Concurrent::Event.new
    rx_adapter.subscribe("channel", ->(data) { queue << data }, -> { subscription_confirmed.set })
    assert subscription_confirmed.wait(WAIT_WHEN_EXPECTING_EVENT)

    @tx_adapter.broadcast("channel", "before")
    assert_equal "before", queue.pop

    listener_thread = rx_adapter.send(:listener).instance_variable_get(:@thread)

    drop_pubsub_connections
    wait_pubsub_connection(redis_conn, "channel")

    @tx_adapter.broadcast("channel", "after")
    assert_equal "after", queue.pop(timeout: WAIT_WHEN_EXPECTING_EVENT)
    assert_same listener_thread, rx_adapter.send(:listener).instance_variable_get(:@thread)
  ensure
    rx_adapter&.shutdown
  end

  def test_reconnections
    subscribe_as_queue("channel") do |queue|
      subscribe_as_queue("other channel") do |queue_2|
        @tx_adapter.broadcast("channel", "hello world")

        assert_equal "hello world", queue.pop

        drop_pubsub_connections
        wait_pubsub_connection(redis_conn, "channel")

        @tx_adapter.broadcast("channel", "hallo welt")

        assert_equal "hallo welt", queue.pop

        drop_pubsub_connections
        wait_pubsub_connection(redis_conn, "channel")
        wait_pubsub_connection(redis_conn, "other channel")

        @tx_adapter.broadcast("channel", "hola mundo")
        @tx_adapter.broadcast("other channel", "other message")

        assert_equal "hola mundo", queue.pop
        assert_equal "other message", queue_2.pop
      end
    end
  end

  private
    def redis_conn
      @redis_conn ||= ::RedisClient.config(**cable_config.except(:adapter)).new_client
    end

    def drop_pubsub_connections
      # Emulate connection failure by dropping all connections
      redis_conn.call("client", "kill", "type", "pubsub")
    end

    def wait_pubsub_connection(redis_conn, channel, timeout: 5)
      wait = timeout
      loop do
        break if redis_conn.call("pubsub", "numsub", channel).last > 0

        sleep 0.1
        wait -= 0.1

        raise "Timed out to subscribe to #{channel}" if wait <= 0
      end
    end
end

class RedisAdapterTest::AlternateConfiguration < RedisAdapterTest
  def cable_config
    alt_cable_config = super.dup
    alt_cable_config.delete(:url)
    url = URI(ENV["REDIS_URL"] || "")
    alt_cable_config.merge(host: url.hostname || "127.0.0.1", port: url.port || 6379, db: 12)
  end
end

class RedisAdapterTest::ConnectorDefaultID < ActionCable::TestCase
  def setup
    server = ActionCable::Server::Base.new
    server.config.cable = cable_config.merge(adapter: "redis").with_indifferent_access

    @adapter = server.config.pubsub_adapter.new(server)
  end

  def cable_config
    { url: "redis://example.com" }
  end

  def connection_id
    "ActionCable-PID-#{$$}"
  end

  def expected_connection
    cable_config.merge(id: connection_id)
  end

  test "sets connection id for connection" do
    client = @adapter.send(:redis_connection)
    if connection_id.nil?
      assert_nil client.id
    else
      assert_equal connection_id, client.id
    end
  end
end

class RedisAdapterTest::ConnectorCustomID < RedisAdapterTest::ConnectorDefaultID
  def cable_config
    super.merge(id: connection_id)
  end

  def connection_id
    "Some custom ID"
  end
end

class RedisAdapterTest::ConnectorCustomIDNil < RedisAdapterTest::ConnectorDefaultID
  def cable_config
    super.merge(id: connection_id)
  end

  def connection_id
    nil
  end
end

class RedisAdapterTest::ConnectorWithExcluded < RedisAdapterTest::ConnectorDefaultID
  def cable_config
    super.merge(adapter: "redis", channel_prefix: "custom")
  end

  def expected_connection
    super.except(:adapter, :channel_prefix)
  end
end

class RedisAdapterTest::SentinelConfigAsHash < ActionCable::TestCase
  def setup
    server = ActionCable::Server::Base.new
    server.config.cable = cable_config.merge(adapter: "redis").with_indifferent_access

    @adapter = server.config.pubsub_adapter.new(server)
  end

  def cable_config
    { url: "redis://test", sentinels: [{ "host" => "localhost", "port" => 26379 }] }
  end

  def expected_connection
    { url: "redis://test", sentinels: [{ host: "localhost", port: 26379 }], id: connection_id }
  end

  def connection_id
    "ActionCable-PID-#{$$}"
  end

  test "sets sentinels as array of hashes with keyword arguments" do
    redis_client = @adapter.send(:redis_connection)
    assert_kind_of RedisClient::SentinelConfig, redis_client.config
  end
end

class RedisAdapterTest::ListenerReconnection < ActionCable::TestCase
  # Drives the real Listener#listen/reset/resubscribe path with a fake pub/sub
  # connection so we can deterministically simulate a connection drop while a
  # subscription confirmation is still in flight. The blocking event queue is the
  # only point at which the listener loop advances, so the test fully controls the
  # ordering of the drop and the acknowledgements; no real Redis is involved.
  class FakePubSub
    def initialize(events)
      @events = events
    end

    def call(*)
    end

    def next_event(_timeout)
      event = @events.pop
      raise RedisClient::ConnectionError, "connection dropped" if event == :drop
      event
    end
  end

  class RecordingPubSub < FakePubSub
    attr_reader :commands

    def initialize(events)
      super
      @commands = Queue.new
    end

    def call(*command)
      @commands << command
    end
  end

  class FakeConnection
    def initialize(pubsub)
      @pubsub = pubsub
    end

    attr_reader :pubsub
  end

  class FakeAdapter
    # With a gate, the listener connects only once the test pushes to it.
    def initialize(connection, logger: nil, gate: nil)
      @connection = connection
      @logger = logger
      @gate = gate
    end

    def redis_connection_for_subscriptions
      @gate&.pop
      @connection
    end

    attr_reader :logger
  end

  class UnreachableAdapter < FakeAdapter
    def initialize
      super(nil)
    end

    def redis_connection_for_subscriptions
      raise RedisClient::CannotConnectError, "connection refused"
    end
  end

  # Runs posted work inline so the test stays single-threaded apart from the
  # listener loop itself.
  class InlineExecutor
    def post(task = nil, &block)
      (task || block).call
    end
  end

  test "an in-flight subscription confirmation is delivered after a reconnect" do
    events = Queue.new
    listener = ActionCable::SubscriptionAdapter::Redis::Listener.new(
      FakeAdapter.new(FakeConnection.new(FakePubSub.new(events))), {}, InlineExecutor.new
    )

    confirmed = Concurrent::Event.new
    listener.add_subscriber("channel", ->(_message) { }, -> { confirmed.set })

    # The "subscribe" acknowledgement never arrives before the connection drops,
    # so the confirmation is still pending when the listener resets...
    events << :drop
    # ...and after it reconnects and re-subscribes, the acknowledgement for the
    # still-pending subscription must fire its confirmation callback.
    events << ["subscribe", "channel", 1]

    assert confirmed.wait(2), "expected the in-flight subscription confirmation to be delivered after reconnect"
  ensure
    listener.instance_variable_get(:@thread)&.kill
  end

  test "removes a subscriber whose removal is run before its addition" do
    executor = OutOfOrderExecutor.new
    listener = ActionCable::SubscriptionAdapter::Redis::Listener.new(
      FakeAdapter.new(FakeConnection.new(FakePubSub.new(Queue.new))), {}, executor
    )
    received = []
    subscriber = -> message { received << message }

    listener.add_subscriber("channel", subscriber, nil)
    listener.remove_subscriber("channel", subscriber)
    executor.run_all

    listener.broadcast("channel", "message")
    executor.run_all

    assert_empty received
  ensure
    listener.instance_variable_get(:@thread)&.kill
  end

  test "the listener keeps reconnecting after exhausting reconnect attempts" do
    events = Queue.new
    pubsub = RecordingPubSub.new(events)
    listener = ActionCable::SubscriptionAdapter::Redis::Listener.new(
      FakeAdapter.new(FakeConnection.new(pubsub)), { reconnect_attempts: 0 }, InlineExecutor.new
    )

    listener.add_subscriber("channel", ->(_message) { }, nil)
    2.times { pubsub.commands.pop(timeout: 2) }
    thread = listener.instance_variable_get(:@thread)

    events << :drop
    subscriptions = 2.times.map { pubsub.commands.pop(timeout: 3) }

    assert_includes subscriptions, ["subscribe", "channel"]
    assert_same thread, listener.instance_variable_get(:@thread)
    assert_predicate thread, :alive?
  ensure
    listener.instance_variable_get(:@thread)&.kill&.join
  end

  test "shutdown stops reconnecting while Redis can't be reached" do
    listener = ActionCable::SubscriptionAdapter::Redis::Listener.new(
      UnreachableAdapter.new, { reconnect_attempts: 0 }, InlineExecutor.new
    )

    listener.add_subscriber("channel", ->(_message) { }, nil)
    thread = listener.instance_variable_get(:@thread)

    shutdown = Thread.new { listener.shutdown }

    assert shutdown.join(3), "shutdown did not return"
    assert_not_predicate thread, :alive?
  ensure
    shutdown&.kill
    thread&.kill&.join
  end

  test "after the configured attempts the listener backs off from a second up to a cap" do
    listener = build_backoff_listener(reconnect_attempts: [0.1, 0.2])

    delays = retry_delays(listener, 9, jitter: 0.5)

    assert_equal [0.1, 0.2, 1, 2, 4, 8, 16, 30, 30], delays
  end

  test "the listener adds up to 20% of jitter to each delay after the configured attempts" do
    listener = build_backoff_listener(reconnect_attempts: 0)

    assert_equal [0.8, 1.6, 3.2], retry_delays(listener, 3, jitter: 0.0)

    listener = build_backoff_listener(reconnect_attempts: 0)

    assert_equal [1.2, 2.4, 4.8], retry_delays(listener, 3, jitter: 1.0)
  end

  test "the listener logs when it backs off further, then every few minutes" do
    log = StringIO.new
    listener = build_backoff_listener(reconnect_attempts: 1, logger: Logger.new(log))
    now = 0

    Process.stub(:clock_gettime, ->(*) { now }) do
      # the configured attempt, then delays of 1, 2, 4, 8, 16 and 30 seconds
      retry_delays(listener, 7, jitter: 0.5)
      assert_equal 7, log.string.lines.count

      # at the cap, nothing more until five minutes have passed
      now += 299
      retry_delays(listener, 5, jitter: 0.5)
      assert_equal 7, log.string.lines.count

      now += 1
      retry_delays(listener, 1, jitter: 0.5)
      assert_equal 8, log.string.lines.count
    end

    assert_match "Still trying to reconnect after 12 attempts, every 30s or so", log.string.lines.last
  end

  test "the listener logs once when it reconnects" do
    log = StringIO.new
    events = Queue.new
    pubsub = RecordingPubSub.new(events)
    listener = ActionCable::SubscriptionAdapter::Redis::Listener.new(
      FakeAdapter.new(FakeConnection.new(pubsub), logger: Logger.new(log)), { reconnect_attempts: 0 }, InlineExecutor.new
    )

    listener.add_subscriber("channel", ->(_message) { }, nil)
    2.times { pubsub.commands.pop(timeout: 2) }

    events << :drop
    2.times { pubsub.commands.pop(timeout: 3) }

    assert_equal 1, log.string.scan("Reconnected to Redis after 1 attempts.").size
  ensure
    listener.instance_variable_get(:@thread)&.kill&.join
  end

  test "shutdown wakes up a listener waiting to reconnect" do
    listener = ActionCable::SubscriptionAdapter::Redis::Listener.new(
      UnreachableAdapter.new, { reconnect_attempts: [10] }, InlineExecutor.new
    )

    listener.add_subscriber("channel", ->(_message) { }, nil)
    thread = listener.instance_variable_get(:@thread)
    wait_for(message: "the listener did not start waiting") { thread.status == "sleep" }

    shutdown = Thread.new { listener.shutdown }

    assert shutdown.join(1), "shutdown did not return"
    assert_not_predicate thread, :alive?
  ensure
    shutdown&.kill
    thread&.kill&.join
  end

  test "a restarted listener resubscribes existing channels after its thread is killed" do
    events = Queue.new
    pubsub = RecordingPubSub.new(events)
    listener = ActionCable::SubscriptionAdapter::Redis::Listener.new(
      FakeAdapter.new(FakeConnection.new(pubsub)), { reconnect_attempts: 0 }, InlineExecutor.new
    )

    confirmations = Queue.new
    messages = Queue.new
    listener.add_subscriber("channel", ->(message) { messages << message }, -> { confirmations << "channel" })
    initial_subscriptions = 2.times.map { pubsub.commands.pop(timeout: 2) }
    assert_includes initial_subscriptions, ["subscribe", ActionCable::SubscriptionAdapter::Redis::Listener::INTERNAL_CHANNEL]
    assert_includes initial_subscriptions, ["subscribe", "channel"]
    events << ["subscribe", "channel", 2]
    assert_equal "channel", confirmations.pop(timeout: 2)
    events << ["message", "channel", "before"]
    assert_equal "before", messages.pop(timeout: 2)

    original_thread = listener.instance_variable_get(:@thread)
    original_thread.kill
    assert original_thread.join(2), "the listener did not stop"

    listener.add_subscriber("other channel", ->(message) { messages << message }, -> { confirmations << "other channel" })
    subscriptions = 3.times.map { pubsub.commands.pop(timeout: 2) }
    assert_includes subscriptions, ["subscribe", ActionCable::SubscriptionAdapter::Redis::Listener::INTERNAL_CHANNEL]
    assert_includes subscriptions.compact.flat_map { |command| command.drop(1) }, "channel"

    subscriptions.each do |command|
      command.drop(1).each { |channel| events << ["subscribe", channel, 3] }
    end
    events << ["message", "channel", "after"]
    assert_equal "after", messages.pop(timeout: 2)
    assert_equal "other channel", confirmations.pop(timeout: 2)
    assert_empty confirmations
  ensure
    listener.instance_variable_get(:@thread)&.kill&.join
  end

  test "every confirmation pending across a reconnect runs on the resubscribe acknowledgement" do
    events = Queue.new
    listener = ActionCable::SubscriptionAdapter::Redis::Listener.new(
      FakeAdapter.new(FakeConnection.new(FakePubSub.new(events))), {}, InlineExecutor.new
    )
    first, second = Concurrent::Event.new, Concurrent::Event.new
    removed, added = ->(_message) { }, ->(_message) { }
    listener.add_subscriber("channel", removed, -> { first.set })
    listener.remove_subscriber("channel", removed)
    listener.add_subscriber("channel", added, -> { second.set })

    events << :drop
    events << ["subscribe", "channel", 1]

    assert first.wait(2)
    assert second.wait(2), "the re-added subscription was never confirmed"
  ensure
    listener.instance_variable_get(:@thread)&.kill
  end

  test "a confirmation for a channel dropped before a reconnect does not consume a later subscribe acknowledgement" do
    events = Queue.new
    listener = ActionCable::SubscriptionAdapter::Redis::Listener.new(
      FakeAdapter.new(FakeConnection.new(FakePubSub.new(events))), {}, InlineExecutor.new
    )
    stale, fresh = Concurrent::Event.new, Concurrent::Event.new
    old_subscriber, new_subscriber = ->(_message) { }, ->(_message) { }
    listener.add_subscriber("channel", old_subscriber, -> { stale.set })
    listener.remove_subscriber("channel", old_subscriber)

    events << :drop

    # The channel has no subscribers when the connection drops, so its pending
    # confirmation must not linger and swallow the acknowledgement of the
    # subscription below.
    listener.add_subscriber("channel", new_subscriber, -> { fresh.set })
    events << ["subscribe", "channel", 1]

    assert fresh.wait(2), "the new subscription was never confirmed"
  ensure
    listener.instance_variable_get(:@thread)&.kill
  end

  test "a confirmation for a channel dropped while the listener reconnects does not consume a later subscribe acknowledgement" do
    events, gate = Queue.new, Queue.new
    listener = ActionCable::SubscriptionAdapter::Redis::Listener.new(
      FakeAdapter.new(FakeConnection.new(FakePubSub.new(events)), gate: gate), {}, InlineExecutor.new
    )
    stale, fresh = Concurrent::Event.new, Concurrent::Event.new
    old_subscriber, new_subscriber = ->(_message) { }, ->(_message) { }
    gate << :connect
    listener.add_subscriber("channel", old_subscriber, -> { stale.set })

    # The connection drops before the acknowledgement, and the last subscriber
    # leaves after the listener reset, while it waits to connect again.
    events << :drop
    wait_until_waiting(gate)
    listener.remove_subscriber("channel", old_subscriber)
    gate << :connect
    wait_until_waiting(events)

    listener.add_subscriber("channel", new_subscriber, -> { fresh.set })
    events << ["subscribe", "channel", 1]

    assert fresh.wait(2), "the new subscription was never confirmed"
    assert_not stale.set?
  ensure
    listener.instance_variable_get(:@thread)&.kill
  end

  private
    def build_backoff_listener(reconnect_attempts:, logger: nil)
      ActionCable::SubscriptionAdapter::Redis::Listener.new(
        FakeAdapter.new(nil, logger: logger), { reconnect_attempts: reconnect_attempts }, InlineExecutor.new
      )
    end

    # Runs retry_connecting? as the listener's thread does after each failed
    # connection, and returns the delays it waited.
    def retry_delays(listener, count, jitter:)
      delays = []
      error = RedisClient::CannotConnectError.new("connection refused")

      listener.stub(:rand, jitter) do
        listener.stub(:wait_to_reconnect, ->(delay) { delays << delay.round(6) }) do
          count.times { assert listener.send(:retry_connecting?, error) }
        end
      end

      delays
    end

    def wait_until_waiting(queue)
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 2
      until queue.num_waiting == 1
        flunk "the listener never waited" if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
        sleep 0.01
      end
    end
end
