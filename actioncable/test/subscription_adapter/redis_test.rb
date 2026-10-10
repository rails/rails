# frozen_string_literal: true

require "test_helper"
require "minitest/mock"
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

  # Records the commands each round trip to Redis carries: one for a command sent
  # on its own, all of them for a pipeline.
  module RecordRoundTrips
    def call(command, redis_config)
      redis_config.custom[:round_trips] << [command]
      super
    end

    def call_pipelined(commands, redis_config)
      redis_config.custom[:round_trips] << commands
      super
    end
  end

  def test_broadcast_batch_publishes_in_order_in_one_round_trip
    round_trips = Queue.new
    server = ActionCable::Server::Base.new(config: ActionCable::Server::Configuration.new)
    server.config.cable = cable_config.merge(middlewares: [RecordRoundTrips], custom: { round_trips: }).with_indifferent_access
    adapter = server.config.pubsub_adapter.new(server)

    adapter.broadcast_batch([["channel", "one"], ["other channel", "two"], ["channel", "three"]])

    recorded = Array.new(round_trips.size) { round_trips.pop }
    publishes = recorded.select { |commands| commands.any? { |command| command.first == "publish" } }
    assert_equal [[["publish", "channel", "one"], ["publish", "other channel", "two"], ["publish", "channel", "three"]]], publishes
  ensure
    adapter&.shutdown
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

  def expected_pool
    { size: 5, timeout: 5 }
  end

  test "configures the connection pool" do
    pool = nil
    new_pool = ConnectionPool.method(:new)

    ConnectionPool.stub(:new, ->(**options, &block) { pool = options; new_pool.call(**options, &block) }) do
      @adapter.send(:redis_connection)
    end

    assert_equal expected_pool, pool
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

class RedisAdapterTest::ConnectorPool < RedisAdapterTest::ConnectorDefaultID
  def cable_config
    super.merge(pool: { size: 1, timeout: 0.1 })
  end

  def expected_pool
    { size: 1, timeout: 0.1 }
  end

  test "waits for a connection as long as the configured timeout" do
    pool = @adapter.send(:redis_connection)

    pool.with do
      error = assert_raises(RedisClient::CheckoutTimeoutError) do
        Thread.new do
          Thread.current.report_on_exception = false
          pool.with { }
        end.value
      end
      assert_match "Waited 0.1 sec", error.message
    end
  end
end

class RedisAdapterTest::ConnectorPartialPool < RedisAdapterTest::ConnectorDefaultID
  def cable_config
    super.merge(pool: { size: 10 })
  end

  def expected_pool
    { size: 10, timeout: 5 }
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
  INTERNAL_CHANNEL = ActionCable::SubscriptionAdapter::Redis::Listener::INTERNAL_CHANNEL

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

  # Records every command, and tells the test each time the listener waits for
  # an event, so the test knows it has done all it could before that.
  class IdlePubSub < FakePubSub
    attr_reader :commands, :idle

    def initialize(events)
      super
      @commands = Concurrent::Array.new
      @idle = Queue.new
    end

    def call(*command)
      @commands << command
    end

    def next_event(_timeout)
      @idle << true
      super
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

  # Drops what the posted work raises, as the server's thread pool does.
  class DroppingExecutor < InlineExecutor
    def post(task = nil, &block)
      super
    rescue StandardError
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

  test "the listener resets reconnect backoff only after Redis acknowledges the internal subscription" do
    log = StringIO.new
    events = Queue.new
    delays = Queue.new
    pubsub = IdlePubSub.new(events)
    listener = ActionCable::SubscriptionAdapter::Redis::Listener.new(
      FakeAdapter.new(FakeConnection.new(pubsub), logger: Logger.new(log)), { reconnect_attempts: 0 }, InlineExecutor.new
    )

    listener.stub(:rand, 0.5) do
      listener.stub(:wait_to_reconnect, ->(delay) { delays << delay }) do
        listener.add_subscriber("channel", ->(_message) { }, nil)
        assert pubsub.idle.pop(timeout: 2), "the listener did not reach the event loop"

        [1, 2, 4].each do |expected_delay|
          events << :drop
          assert_equal expected_delay, delays.pop(timeout: 2)
          assert pubsub.idle.pop(timeout: 2), "the listener did not reach the event loop after reconnect"
        end
        assert_no_match "Reconnected to Redis", log.string

        events << ["subscribe", INTERNAL_CHANNEL, 1]
        assert pubsub.idle.pop(timeout: 2), "the listener did not process the internal subscription acknowledgement"
        assert_equal 1, log.string.scan("Reconnected to Redis after 3 attempts.").size

        events << :drop
        assert_equal 1, delays.pop(timeout: 2)
      ensure
        listener.instance_variable_get(:@thread)&.kill&.join
      end
    end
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

  test "a channel added while the listener connects is subscribed" do
    gate = Queue.new
    listener, pubsub, _events = build_idle_listener(gate: gate)

    # Stop add_channel after it found no client, before it queues its
    # SUBSCRIBE for the listener.
    found_no_client, append = Queue.new, Queue.new
    pending = listener.instance_variable_get(:@when_connected)
    pending.define_singleton_method(:<<) do |block|
      found_no_client << true
      append.pop
      super(block)
    end

    adding = Thread.new { listener.add_subscriber("channel", ->(_message) { }, nil) }
    found_no_client.pop

    # The listener connects, and waits for the lock add_channel holds.
    gate << :connect
    sleep 0.2
    assert_empty pubsub.commands
    assert_empty pubsub.idle

    append << true
    adding.join
    pubsub.idle.pop
    assert_equal [["subscribe", INTERNAL_CHANNEL], ["subscribe", "channel"]], pubsub.commands
  ensure
    adding&.kill
    listener.instance_variable_get(:@thread)&.kill
  end

  test "no channel is unsubscribed before the listener's internal subscription" do
    gate = Queue.new
    listener, pubsub, _events = build_idle_listener(gate: gate)
    at_internal, go = pause_at_internal_subscribe(pubsub)

    first, second = ->(_message) { }, ->(_message) { }
    listener.add_subscriber("channel", first, nil)
    gate << :connect
    at_internal.pop

    changing = Thread.new do
      listener.remove_subscriber("channel", first)
      listener.add_subscriber("other channel", second, nil)
    end
    assert_nil changing.join(0.2), "remove_subscriber did not wait for the listener"
    assert_empty pubsub.commands

    go << true
    changing.join
    assert_equal [["subscribe", INTERNAL_CHANNEL], ["subscribe", "channel"], ["unsubscribe", "channel"], ["subscribe", "other channel"]], pubsub.commands
  ensure
    changing&.kill
    listener.instance_variable_get(:@thread)&.kill
  end

  test "a confirmation added while the listener handles an acknowledgement is kept" do
    listener, pubsub, events = build_idle_listener
    first, second = Concurrent::Event.new, Concurrent::Event.new
    removed, added = ->(_message) { }, ->(_message) { }
    listener.add_subscriber("channel", removed, -> { first.set })
    pubsub.idle.pop

    # Stop the listener after it took the acknowledged confirmation, before
    # it deletes the channel's emptied list.
    deleting, delete = Queue.new, Queue.new
    callbacks = listener.instance_variable_get(:@subscribe_callbacks)
    callbacks.define_singleton_method(:delete) do |channel|
      deleting << true
      delete.pop
      super(channel)
    end

    events << ["subscribe", "channel", 1]
    deleting.pop

    changing = Thread.new do
      listener.remove_subscriber("channel", removed)
      listener.add_subscriber("channel", added, -> { second.set })
    end
    assert_nil changing.join(0.2), "add_channel did not wait for the listener"

    delete << true
    changing.join
    pubsub.idle.pop
    assert_predicate first, :set?
    delete << true
    events << ["subscribe", "channel", 1]
    pubsub.idle.pop

    assert_predicate second, :set?
  ensure
    changing&.kill
    listener.instance_variable_get(:@thread)&.kill
  end

  test "shutdown while the listener connects waits for it and ends its thread" do
    gate = Queue.new
    listener, pubsub, events = build_idle_listener(gate: gate)
    at_internal, go = pause_at_internal_subscribe(pubsub)

    listener.add_subscriber("channel", ->(_message) { }, nil)
    gate << :connect
    at_internal.pop

    thread = listener.instance_variable_get(:@thread)
    stopping = Thread.new { listener.shutdown }
    assert_nil stopping.join(0.2), "shutdown did not wait for the listener"
    assert_empty pubsub.commands

    go << true
    wait_for(message: "shutdown did not unsubscribe") { pubsub.commands.include?(["unsubscribe"]) }
    assert_equal [["subscribe", INTERNAL_CHANNEL], ["subscribe", "channel"], ["unsubscribe"]], pubsub.commands
    events << ["unsubscribe", "channel", 0]

    assert stopping.join(2), "shutdown did not return"
    assert_not_predicate thread, :alive?
    assert_nil thread.value
  ensure
    stopping&.kill
    listener.instance_variable_get(:@thread)&.kill
  end

  test "shutdown returns when its unsubscribe raises" do
    listener, pubsub, events = build_idle_listener
    listener.add_subscriber("channel", ->(_message) { }, nil)
    pubsub.idle.pop

    # The connection drops as shutdown writes its UNSUBSCRIBE, so the
    # listener's read raises too.
    pubsub.define_singleton_method(:call) do |*command|
      if command == ["unsubscribe"]
        events << :drop
        raise RedisClient::ConnectionError, "connection dropped"
      end
      super(*command)
    end

    thread = listener.instance_variable_get(:@thread)
    stopping = Thread.new { listener.shutdown }

    assert stopping.join(2), "shutdown did not return"
    assert_not_predicate thread, :alive?
  ensure
    stopping&.kill
    listener.instance_variable_get(:@thread)&.kill
  end

  test "a subscribe written to a dropped connection is sent again and confirmed once the listener reconnects" do
    listener, pubsub, events = build_idle_listener(executor: DroppingExecutor.new)
    listener.add_subscriber("other channel", ->(_message) { }, nil)
    pubsub.idle.pop

    # The connection drops as add_channel writes its SUBSCRIBE, so the
    # listener's read raises too.
    pubsub.define_singleton_method(:call) do |*command|
      if command == ["subscribe", "channel"]
        events << :drop
        raise RedisClient::ConnectionError, "connection dropped"
      end
      super(*command)
    end

    confirmed = Concurrent::Event.new
    listener.add_subscriber("channel", ->(_message) { }, -> { confirmed.set })

    wait_for(message: "the listener did not subscribe to the channel again") do
      pubsub.commands.include?(["subscribe", "other channel", "channel"])
    end
    events << ["subscribe", "channel", 2]

    assert confirmed.wait(2), "the subscription was never confirmed"
  ensure
    listener.instance_variable_get(:@thread)&.kill
  end

  test "a subscribe whose write times out is forgotten and its channel added again by the next subscriber" do
    listener, pubsub, events = build_idle_listener(executor: DroppingExecutor.new)
    listener.add_subscriber("other channel", ->(_message) { }, nil)
    pubsub.idle.pop

    # The write times out, but the connection stays open, so the listener
    # doesn't reconnect.
    failed = false
    pubsub.define_singleton_method(:call) do |*command|
      if command == ["subscribe", "channel"] && !failed
        failed = true
        raise RedisClient::WriteTimeoutError, "Waited 1 seconds"
      end
      super(*command)
    end

    confirmed = []
    received = []
    listener.add_subscriber("channel", ->(message) { received << [:first, message] }, -> { confirmed << :first })
    listener.add_subscriber("channel", ->(message) { received << [:second, message] }, -> { confirmed << :second })

    assert_includes pubsub.commands, ["subscribe", "channel"]
    events << ["subscribe", "channel", 2]
    events << ["message", "channel", "hello"]
    wait_for(message: "the listener did not deliver the broadcast") { received.any? }

    assert_equal [:second], confirmed
    assert_equal [[:second, "hello"]], received
  ensure
    listener.instance_variable_get(:@thread)&.kill
  end

  test "a queued subscribe that raises as the listener connects is sent again once it reconnects" do
    gate = Queue.new
    listener, pubsub, events = build_idle_listener(gate: gate, executor: DroppingExecutor.new)

    # The connection stays open, so only the error raised while the listener
    # sends the queued SUBSCRIBE makes it reconnect.
    failed = false
    pubsub.define_singleton_method(:call) do |*command|
      if command == ["subscribe", "channel"] && !failed
        failed = true
        raise RedisClient::WriteTimeoutError, "Waited 1 seconds"
      end
      super(*command)
    end

    confirmed = Concurrent::Event.new
    listener.add_subscriber("channel", ->(_message) { }, -> { confirmed.set })
    2.times { gate << :connect }

    wait_for(message: "the listener did not subscribe to the channel again") do
      pubsub.commands.include?(["subscribe", "channel"])
    end
    events << ["subscribe", "channel", 1]

    assert confirmed.wait(2), "the subscription was never confirmed"
  ensure
    listener.instance_variable_get(:@thread)&.kill
  end

  test "shutdown returns when the listener's read times out before Redis answers its unsubscribe" do
    listener, pubsub, events = build_idle_listener
    listener.add_subscriber("channel", ->(_message) { }, nil)
    pubsub.idle.pop

    thread = listener.instance_variable_get(:@thread)
    stopping = Thread.new { listener.shutdown }
    wait_for(message: "shutdown did not unsubscribe") { pubsub.commands.include?(["unsubscribe"]) }
    assert_nil stopping.join(0.2), "shutdown did not wait for the listener"

    # next_event returns nil when its timeout passes without an event.
    events << nil

    assert stopping.join(2), "shutdown did not return"
    assert_not_predicate thread, :alive?
  ensure
    stopping&.kill
    listener.instance_variable_get(:@thread)&.kill
  end

  test "a channel added after shutdown returned starts no listener" do
    listener, pubsub, events = build_idle_listener
    listener.add_subscriber("channel", ->(_message) { }, nil)
    pubsub.idle.pop
    thread = listener.instance_variable_get(:@thread)

    stopping = Thread.new { listener.shutdown }
    wait_for(message: "shutdown did not unsubscribe") { pubsub.commands.include?(["unsubscribe"]) }
    events << ["unsubscribe", "channel", 0]
    assert stopping.join(2), "shutdown did not return"
    assert_not_predicate thread, :alive?
    sent = pubsub.commands.size

    # Server#restart shuts the executor down before the adapter, and the
    # executor still runs the add_subscriber it had queued.
    listener.add_subscriber("other channel", ->(_message) { }, nil)

    assert_same thread, listener.instance_variable_get(:@thread), "the listener's thread was replaced"
    assert_empty pubsub.commands.drop(sent), "commands were sent to Redis after the shutdown"
  ensure
    stopping&.kill
    listener.instance_variable_get(:@thread)&.kill
  end

  test "a channel added after a shutdown that found no listener starts none" do
    listener, pubsub, _events = build_idle_listener
    listener.shutdown

    listener.add_subscriber("channel", ->(_message) { }, nil)

    assert_nil listener.instance_variable_get(:@thread), "a listener started after the shutdown"
    assert_empty pubsub.commands, "commands were sent to Redis after the shutdown"
  ensure
    listener.instance_variable_get(:@thread)&.kill
  end

  test "a subscriber added to a channel that had one when the listener was shut down is not confirmed" do
    listener, pubsub, events = build_idle_listener
    first = ->(_message) { }
    listener.add_subscriber("channel", first, nil)
    pubsub.idle.pop
    thread = listener.instance_variable_get(:@thread)

    stopping = Thread.new { listener.shutdown }
    wait_for(message: "shutdown did not unsubscribe") { pubsub.commands.include?(["unsubscribe"]) }
    events << ["unsubscribe", "channel", 0]
    assert stopping.join(2), "shutdown did not return"

    # The channel still has its first subscriber, so SubscriberMap skips
    # add_channel and confirms the second one itself.
    confirmed = false
    listener.add_subscriber("channel", ->(_message) { }, -> { confirmed = true })

    assert_not confirmed, "a subscriber was confirmed after the shutdown"

    listener.remove_subscriber("channel", first)
    assert_not_predicate thread, :alive?
  ensure
    stopping&.kill
    listener.instance_variable_get(:@thread)&.kill
  end

  test "a second subscriber added to a channel after a shutdown that found no listener is not confirmed" do
    listener, _pubsub, _events = build_idle_listener
    listener.shutdown

    listener.add_subscriber("channel", ->(_message) { }, nil)
    confirmed = false
    listener.add_subscriber("channel", ->(_message) { }, -> { confirmed = true })

    assert_not confirmed, "a subscriber was confirmed after the shutdown"
    assert_nil listener.instance_variable_get(:@thread), "a listener started after the shutdown"
  ensure
    listener.instance_variable_get(:@thread)&.kill
  end

  private
    def build_idle_listener(gate: nil, reconnect_attempts: 1, executor: InlineExecutor.new)
      events = Queue.new
      pubsub = IdlePubSub.new(events)
      listener = ActionCable::SubscriptionAdapter::Redis::Listener.new(
        FakeAdapter.new(FakeConnection.new(pubsub), gate: gate), { reconnect_attempts: reconnect_attempts }, executor
      )
      [listener, pubsub, events]
    end

    def pause_at_internal_subscribe(pubsub)
      # Stops the listener as it sends its internal SUBSCRIBE, until the test
      # pushes to the second queue.
      reached, go = Queue.new, Queue.new
      pubsub.define_singleton_method(:call) do |*command|
        if command == ["subscribe", INTERNAL_CHANNEL]
          reached << true
          go.pop
        end
        super(*command)
      end
      [reached, go]
    end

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

class RedisAdapterTest::ListenerShutdownAndReconnect < ActionCable::TestCase
  # The same races as ListenerReconnection, against a Redis server whose
  # pub/sub connections the test kills, with the server's own executor.
  setup do
    @adapters = []
    @tx_adapter = build_adapter
  end

  teardown do
    @adapters.each do |adapter|
      adapter.instance_variable_get(:@listener)&.instance_variable_get(:@thread)&.kill
    end
  end

  test "shutdown while the listener waits to reconnect returns once it is woken" do
    rx_adapter = build_adapter(reconnect_attempts: [1])
    assert subscribe(rx_adapter, "channel")[:confirmed].wait(3)
    thread = listener_thread(rx_adapter)

    drop_pubsub_connections
    wait_for(message: "the listener did not reset") { rx_adapter.send(:listener).instance_variable_get(:@subscribed_client).nil? }

    started = now
    rx_adapter.shutdown
    assert_operator now - started, :<, 3
    assert_not_predicate thread, :alive?
    assert_nil thread.value
  end

  test "shutdown at any moment after the first subscribe returns and ends the listener" do
    40.times do |i|
      rx_adapter = build_adapter
      subscribe(rx_adapter, "channel")
      sleep(i * 0.0005)
      thread = listener_thread(rx_adapter)
      Timeout.timeout(5) { rx_adapter.shutdown }
      assert_not_predicate thread, :alive? if thread
    end
  end

  test "shutdown as the connection is killed returns" do
    20.times do |i|
      rx_adapter = build_adapter(reconnect_attempts: [0.05, 0.05])
      assert subscribe(rx_adapter, "channel")[:confirmed].wait(3)
      thread = listener_thread(rx_adapter)
      killer = Thread.new { sleep(i * 0.0005); drop_pubsub_connections }
      Timeout.timeout(5) { rx_adapter.shutdown }
      killer.join
      assert_not_predicate thread, :alive?
    end
  end

  test "channels added and removed while the listener reconnects are subscribed and confirmed" do
    rx_adapter = build_adapter(reconnect_attempts: [0.3, 0.3, 0.3])
    stays = subscribe(rx_adapter, "stays")
    leaves = subscribe(rx_adapter, "leaves")
    assert stays[:confirmed].wait(3)
    assert leaves[:confirmed].wait(3)

    drop_pubsub_connections
    wait_for(message: "the listener did not reset") { rx_adapter.send(:listener).instance_variable_get(:@subscribed_client).nil? }
    rx_adapter.unsubscribe("leaves", leaves[:callback])
    added = subscribe(rx_adapter, "added")

    assert added[:confirmed].wait(3)
    assert_equal "after", broadcast_until_received(added[:queue], "added")
    assert_equal "after", broadcast_until_received(stays[:queue], "stays")

    again = subscribe(rx_adapter, "leaves")
    assert again[:confirmed].wait(3), "the confirmation of the subscriber that left took this acknowledgement"
    assert_equal "after", broadcast_until_received(again[:queue], "leaves")
    assert_nil leaves[:queue].pop(timeout: 0.2)
  ensure
    rx_adapter&.shutdown
  end

  test "subscribers that come and go while the connection is killed all end up subscribed and confirmed" do
    rx_adapter = build_adapter(reconnect_attempts: [0.01] * 200)
    stop = false
    killer = Thread.new { until stop; sleep 0.05; drop_pubsub_connections; end }

    kept = Concurrent::Array.new
    workers = 6.times.map do |w|
      Thread.new do
        60.times do |i|
          channel = "channel #{(w + i) % 4}"
          subscription = subscribe(rx_adapter, channel).merge(channel: channel)
          if i % 3 == 0
            kept << subscription
          else
            rx_adapter.unsubscribe(channel, subscription[:callback])
          end
        end
      end
    end
    assert workers.all? { |worker| worker.join(30) }, "a subscribe or unsubscribe never returned"
    stop = true
    killer.join

    kept.each do |subscription|
      assert subscription[:confirmed].wait(5), "a subscription to #{subscription[:channel]} was not confirmed"
      assert_equal "after", broadcast_until_received(subscription[:queue], subscription[:channel])
    end

    thread = listener_thread(rx_adapter)
    Timeout.timeout(5) { rx_adapter.shutdown }
    assert_not_predicate thread, :alive?
  ensure
    stop = true
    killer&.join
  end

  test "a broadcast the listener reads while the server restarts does not end its thread with an error" do
    server = ActionCable::Server::Base.new(config: ActionCable::Server::Configuration.new)
    server.config.cable = cable_config.with_indifferent_access
    server.config.logger = Logger.new(nil)
    @adapters << server.pubsub
    assert subscribe(server.pubsub, "channel")[:confirmed].wait(3)
    thread = listener_thread(server.pubsub)
    # Read the error through Thread#value, rather than have
    # abort_on_exception raise it in the main thread.
    thread.abort_on_exception = thread.report_on_exception = false

    handled = Concurrent::Event.new
    server.pubsub.send(:listener).define_singleton_method(:broadcast) do |*args|
      super(*args)
    ensure
      handled.set
    end

    # Hold Server#restart after it shuts the executor down until the listener
    # has handled a broadcast, or has ended, as it has once the adapter is shut
    # down first.
    redis = redis_conn
    server.executor.define_singleton_method(:shutdown) do
      super()
      redis.call("publish", "channel", "hello")
      20.times { break if handled.wait(0.1) || !thread.alive? }
    end

    Timeout.timeout(5) { server.restart }
    assert thread.join(2)
    assert_nil thread.value
  end

  private
    def cable_config
      { adapter: "redis", driver: "ruby" }.tap do |x|
        if host = ENV["REDIS_URL"]
          x[:url] = host
        end
      end
    end

    def build_adapter(**options)
      server = ActionCable::Server::Base.new
      server.config.cable = cable_config.merge(options).with_indifferent_access
      server.config.logger = Logger.new(nil)
      server.config.pubsub_adapter.new(server).tap { |adapter| @adapters << adapter }
    end

    def subscribe(adapter, channel)
      queue = Queue.new
      confirmed = Concurrent::Event.new
      callback = ->(message) { queue << message }
      adapter.subscribe(channel, callback, -> { confirmed.set })
      { queue: queue, confirmed: confirmed, callback: callback }
    end

    def listener_thread(adapter)
      adapter.send(:listener).instance_variable_get(:@thread)
    end

    def redis_conn
      @redis_conn ||= ::RedisClient.config(**cable_config.except(:adapter)).new_client
    end

    def drop_pubsub_connections
      redis_conn.call("client", "kill", "type", "pubsub")
    end

    def broadcast_until_received(queue, channel)
      deadline = now + 3
      while now < deadline
        @tx_adapter.broadcast(channel, "after")
        received = queue.pop(timeout: 0.2)
        return received if received
      end
    end

    def now
      Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end
end

class RedisAdapterTest::ServerRestart < ActionCable::TestCase
  # Server#restart, as on a code reload in development, with streams still
  # subscribing to the adapter it shuts down.
  setup do
    @server = ActionCable::Server::Base.new(config: ActionCable::Server::Configuration.new)
    @server.config.cable = cable_config.with_indifferent_access
    @server.config.logger = Logger.new(nil)
    @server.config.executor_pool_size = 1
  end

  teardown do
    @listener&.instance_variable_get(:@thread)&.kill
  end

  test "a subscribe queued in the executor when the server restarts leaves no listener behind" do
    pubsub = @server.pubsub
    assert subscribe(pubsub, "before").wait(3)
    @listener = pubsub.send(:listener)
    thread = @listener.instance_variable_get(:@thread)

    # The executor's only thread is busy, as with a slow callback, so the
    # add_subscriber of the next subscribe waits in its queue.
    busy, release = Concurrent::Event.new, Concurrent::Event.new
    @server.executor.post { busy.set; release.wait(5) }
    assert busy.wait(3)
    pubsub.subscribe("queued", ->(_message) { }, nil)

    Timeout.timeout(5) { @server.restart }
    assert_not_predicate thread, :alive?

    release.set
    wait_for(message: "the queued add_subscriber did not run") { @listener.instance_variable_get(:@subscribers).key?("queued") }
    @listener.instance_variable_get(:@sync).synchronize { }

    assert_not @listener.instance_variable_get(:@thread).alive?, "a listener of the adapter that was shut down runs"
    assert_equal 0, redis_conn.call("pubsub", "numsub", "queued").last, "Redis has a subscription of that adapter"
  end

  test "a subscribe to the adapter that was shut down leaves no listener behind" do
    pubsub = @server.pubsub
    assert subscribe(pubsub, "before").wait(3)
    @listener = pubsub.send(:listener)

    Timeout.timeout(5) { @server.restart }

    # A channel that streams in the worker pool while the server restarts still
    # has the old adapter. Its executor rejects the post, so add_subscriber
    # runs in the caller.
    pubsub.subscribe("late", ->(_message) { }, nil)
    assert @listener.instance_variable_get(:@subscribers).key?("late")

    assert_not @listener.instance_variable_get(:@thread).alive?, "a listener of the adapter that was shut down runs"
    assert_equal 0, redis_conn.call("pubsub", "numsub", "late").last, "Redis has a subscription of that adapter"
  end

  private
    def cable_config
      { adapter: "redis", driver: "ruby" }.tap do |x|
        if host = ENV["REDIS_URL"]
          x[:url] = host
        end
      end
    end

    def subscribe(pubsub, channel)
      Concurrent::Event.new.tap do |confirmed|
        pubsub.subscribe(channel, ->(_message) { }, -> { confirmed.set })
      end
    end

    def redis_conn
      @redis_conn ||= ::RedisClient.config(**cable_config.except(:adapter)).new_client
    end
end
