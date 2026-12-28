# frozen_string_literal: true

require "test_helper"
require_relative "common"
require_relative "channel_prefix"

require "active_record"

class PostgresqlAdapterTest < ActionCable::TestCase
  include CommonSubscriptionAdapterTest
  include ChannelPrefixTest

  def setup
    database_config = { "adapter" => "postgresql", "database" => "activerecord_unittest" }
    ar_tests = File.expand_path("../../../activerecord/test", __dir__)
    if Dir.exist?(ar_tests)
      require File.join(ar_tests, "config")
      require File.join(ar_tests, "support/config")
      local_config = ARTest.config["connections"]["postgresql"]["arunit"]
      database_config.update local_config if local_config
    end

    ActiveRecord::Base.establish_connection database_config

    begin
      ActiveRecord::Base.lease_connection.connect!
    rescue
      @rx_adapter = @tx_adapter = nil
      skip "Couldn't connect to PostgreSQL: #{database_config.inspect}"
    end

    super
  end

  def teardown
    super

    @listener&.instance_variable_get(:@thread)&.kill&.join(2)
    @server&.restart
    ActiveRecord::Base.connection_handler.clear_all_connections!
  end

  def cable_config
    { adapter: "postgresql" }
  end

  def test_clear_active_record_connections_adapter_still_works
    server = ActionCable::Server::Base.new
    server.config.cable = cable_config.with_indifferent_access

    adapter_klass = Class.new(server.config.pubsub_adapter) do
      def active?
        !@listener.nil?
      end
    end

    adapter = adapter_klass.new(server)

    subscribe_as_queue("channel", adapter) do |queue|
      adapter.broadcast("channel", "hello world")
      assert_equal "hello world", queue.pop
    end

    ActiveRecord::Base.connection_handler.clear_reloadable_connections!

    assert_predicate adapter, :active?
  end

  def test_long_multibyte_identifiers
    # PostgreSQL identifiers are limited to 63 *bytes*. A multibyte name with <= 63
    # characters but > 63 bytes must still be hashed, otherwise PostgreSQL silently
    # truncates it: the adapter subscribes under the full name but dispatches by the
    # name wait_for_notify reports back (truncated), so the keys disagree.
    long = ("あ" * 30) + "X"   # 31 chars / 91 bytes -> over the 63-byte limit
    short = "あ" * 21          # 21 chars / 63 bytes == long's 63-byte truncation target

    subscribe_as_queue(long) do |long_queue|
      subscribe_as_queue(short) do |short_queue|
        @tx_adapter.broadcast(long, "long payload")

        # The long channel's own subscriber must receive the broadcast. Bounded wait
        # so the buggy String#size behavior (which truncates and drops the message)
        # fails here instead of blocking forever.
        assert_equal "long payload", long_queue.pop(timeout: WAIT_WHEN_EXPECTING_EVENT),
          "broadcast to a >63-byte multibyte channel must reach its own subscribers"

        # A different channel whose name equals long's 63-byte truncation must not
        # receive it. Under the bug, PostgreSQL truncates long down to short and the
        # broadcast is misrouted there.
        assert_nil short_queue.pop(timeout: WAIT_WHEN_NOT_EXPECTING_EVENT),
          "broadcast must not leak to a channel sharing long's 63-byte truncation"
      end
    end
  end

  def test_default_subscription_connection_identifier
    subscribe_as_queue("channel") { }

    identifiers = ActiveRecord::Base.lease_connection.exec_query("SELECT application_name FROM pg_stat_activity").rows
    assert_includes identifiers, ["ActionCable-PID-#{$$}"]
  end

  def test_subscriber_added_to_a_channel_that_had_one_when_the_adapter_was_shut_down_is_not_confirmed
    pubsub = new_server.pubsub
    @listener = pubsub.send(:listener)
    assert subscribe(pubsub, "channel").wait(WAIT_WHEN_EXPECTING_EVENT)

    Timeout.timeout(5) { pubsub.shutdown }
    assert_not_predicate @listener.instance_variable_get(:@thread), :alive?

    # The channel still has its subscriber, so add_subscriber confirms the
    # new one itself instead of asking the listener to LISTEN.
    confirmed = subscribe(pubsub, "channel")
    wait_for_subscribers(@listener, "channel", 2)

    assert_not_predicate confirmed, :set?, "a subscriber was confirmed after the shutdown"
  end

  def test_subscribe_after_a_shutdown_that_found_no_listener_starts_none
    server = new_server
    pubsub = server.pubsub
    pubsub.shutdown
    @listener = pubsub.send(:listener)

    pubsub.subscribe("channel", ->(_message) { }, nil)
    wait_for_subscribers(@listener, "channel", 1)

    assert_not @listener.instance_variable_get(:@thread)&.alive?, "a listener of the adapter that was shut down runs"
    assert_equal 0, subscription_connections(server), "PostgreSQL has a connection of that adapter"
  end

  def test_subscribe_to_the_adapter_of_a_server_that_restarted_raises_nothing
    server = new_server
    pubsub = server.pubsub
    Timeout.timeout(5) { server.restart }

    # A channel that streams in the worker pool while the server restarts still
    # has the old adapter. Its executor rejects the post, so add_subscriber runs
    # in the caller. A listener it starts posts the confirmation to the executor
    # that was shut down once its LISTEN ran, which raises here through
    # abort_on_exception while this thread waits for the listener to end.
    assert_nothing_raised do
      pubsub.subscribe("channel", ->(_message) { }, -> { })
      @listener = pubsub.send(:listener)
      if thread = @listener.instance_variable_get(:@thread)
        wait_for(message: "the listener did not end") { !thread.alive? }
      end
    end
  end

  def test_custom_subscription_connection_identifier
    server = ActionCable::Server::Base.new
    server.config.cable = cable_config.merge(id: "hello-world-42").with_indifferent_access

    adapter = server.config.pubsub_adapter.new(server)

    subscribe_as_queue("channel", adapter) { }

    identifiers = ActiveRecord::Base.lease_connection.exec_query("SELECT application_name FROM pg_stat_activity").rows
    assert_includes identifiers, ["hello-world-42"]
  end

  private
    def new_server
      @server = ActionCable::Server::Base.new(config: ActionCable::Server::Configuration.new).tap do |server|
        server.config.cable = cable_config.merge(id: "ActionCable-#{SecureRandom.hex(4)}").with_indifferent_access
        server.config.logger = Logger.new(nil)
      end
    end

    def subscribe(pubsub, channel)
      Concurrent::Event.new.tap do |confirmed|
        pubsub.subscribe(channel, ->(_message) { }, -> { confirmed.set })
      end
    end

    def wait_for_subscribers(listener, channel, count)
      # add_subscriber runs in the executor and confirms under @sync, so it is
      # done once the channel has the subscribers and @sync is free.
      subscribers = listener.instance_variable_get(:@subscribers)
      wait_for(message: "add_subscriber did not run") { subscribers.key?(channel) && subscribers[channel].size == count }
      listener.instance_variable_get(:@sync).synchronize { }
    end

    def subscription_connections(server)
      ActiveRecord::Base.lease_connection.select_value(
        "SELECT count(*) FROM pg_stat_activity WHERE application_name = #{ActiveRecord::Base.lease_connection.quote(server.config.cable[:id])}"
      )
    end
end
