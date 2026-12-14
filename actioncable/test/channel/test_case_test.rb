# frozen_string_literal: true

require "test_helper"

class TestTestChannel < ActionCable::Channel::Base
end

class NonInferrableExplicitClassChannelTest < ActionCable::Channel::TestCase
  tests TestTestChannel

  def test_set_channel_class_manual
    assert_equal TestTestChannel, self.class.channel_class
  end
end

class NonInferrableSymbolNameChannelTest < ActionCable::Channel::TestCase
  tests :test_test_channel

  def test_set_channel_class_manual_using_symbol
    assert_equal TestTestChannel, self.class.channel_class
  end
end

class NonInferrableStringNameChannelTest < ActionCable::Channel::TestCase
  tests "test_test_channel"

  def test_set_channel_class_manual_using_string
    assert_equal TestTestChannel, self.class.channel_class
  end
end

class SubscriptionsTestChannel < ActionCable::Channel::Base
end

class SubscriptionsTestChannelTest < ActionCable::Channel::TestCase
  def setup
    stub_connection
  end

  def test_no_subscribe
    assert_nil subscription
  end

  def test_subscribe
    subscribe

    assert_predicate subscription, :confirmed?
    assert_not subscription.rejected?
    assert_equal 1, socket.transmissions.size
    assert_equal ActionCable::INTERNAL[:message_types][:confirmation],
                 socket.transmissions.last["type"]
  end
end

class StubConnectionTest < ActionCable::Channel::TestCase
  class Connection < ActionCable::Connection::Base
    identified_by :username, :admin
  end

  tests_connection Connection
  tests SubscriptionsTestChannel

  def test_connection_identifiers
    stub_connection username: "John", admin: true

    subscribe

    assert_equal "John", subscription.username
    assert subscription.admin
    assert_equal "John:true", connection.connection_identifier
  end

  def test_unknown_identifiers
    assert_raises NoMethodError do
      stub_connection non_existing: "John"
    end
  end
end

class RejectionTestChannel < ActionCable::Channel::Base
  def subscribed
    reject
  end
end

class RejectionTestChannelTest < ActionCable::Channel::TestCase
  def test_rejection
    subscribe

    assert_not subscription.confirmed?
    assert_predicate subscription, :rejected?
    assert_equal 1, socket.transmissions.size
    assert_equal ActionCable::INTERNAL[:message_types][:rejection],
                 socket.transmissions.last["type"]
  end
end

class StreamsTestChannel < ActionCable::Channel::Base
  def subscribed
    stream_from "test_#{params[:id] || 0}"
  end

  def unsubscribed
    stop_stream_from "test_#{params[:id] || 0}"
  end
end

class StreamsTestChannelTest < ActionCable::Channel::TestCase
  def test_stream_without_params
    subscribe

    assert_has_stream "test_0"
  end

  def test_stream_with_params
    subscribe id: 42

    assert_has_stream "test_42"
  end

  def test_not_stream_without_params
    subscribe
    unsubscribe

    assert_has_no_stream "test_0"
  end

  def test_not_stream_with_params
    subscribe id: 42
    perform :unsubscribed, id: 42

    assert_has_no_stream "test_42"
  end

  def test_unsubscribe_from_stream
    subscribe
    unsubscribe

    assert_no_streams
  end

  def test_stream_callback_transmits
    subscribe
    testserver.streams["test_0"].each { |callback| callback.call(%({"text":"hello"})) }

    assert_equal [{ "text" => "hello" }], transmissions
  end
end

class SymbolStreamsTestChannel < ActionCable::Channel::Base
  def subscribed
    stream_from :my_room
  end
end

class SymbolStreamsTestChannelTest < ActionCable::Channel::TestCase
  def test_assert_has_stream_with_symbol_broadcasting
    subscribe

    # stream_from coerces the broadcasting with String(), so it is stored as a
    # String; the assertion must coerce its argument the same way to match.
    assert_equal ["my_room"], subscription.stream_names
    assert_has_stream :my_room
  end

  def test_assert_has_no_stream_with_symbol_broadcasting
    subscribe

    # The stream is active, so asserting its absence must fail loudly rather
    # than silently passing because the raw Symbol never matched the String key.
    assert_raises(Minitest::Assertion) { assert_has_no_stream :my_room }
  end
end

class StreamsForTestChannel < ActionCable::Channel::Base
  def subscribed
    stream_for User.new(params[:id])
  end

  def unsubscribed
    stop_stream_for User.new(params[:id])
  end
end

class StreamsForTestChannelTest < ActionCable::Channel::TestCase
  def test_stream_with_params
    subscribe id: 42

    assert_has_stream_for User.new(42)
  end

  def test_not_stream_with_params
    subscribe id: 42
    perform :unsubscribed, id: 42

    assert_has_no_stream_for User.new(42)
  end
end

class NoStreamsTestChannel < ActionCable::Channel::Base
  def subscribed; end # no-op
end

class NoStreamsTestChannelTest < ActionCable::Channel::TestCase
  def test_stream_with_params
    subscribe

    assert_no_streams
  end
end

class PerformTestChannel < ActionCable::Channel::Base
  def echo(data)
    data.delete("action")
    transmit data
  end

  def ping
    transmit({ type: "pong" })
  end
end

class PerformTestChannelTest < ActionCable::Channel::TestCase
  class Connection < ActionCable::Connection::Base
    identified_by :user_id
  end

  tests_connection Connection

  def setup
    stub_connection user_id: 2016
    subscribe id: 5
  end

  def test_perform_with_params
    perform :echo, text: "You are man!"

    assert_equal({ "text" => "You are man!" }, transmissions.last)
  end

  def test_perform_and_transmit
    perform :ping

    assert_equal "pong", transmissions.last["type"]
  end
end

class PerformUnsubscribedTestChannelTest < ActionCable::Channel::TestCase
  tests PerformTestChannel

  def test_perform_when_unsubscribed
    assert_raises do
      perform :echo
    end
  end
end

class SymbolBroadcastTestChannel < ActionCable::Channel::Base
end

class SymbolBroadcastTestChannelTest < ActionCable::Channel::TestCase
  def test_assert_broadcasts_with_string_stream_name
    # Control: a String stream name already works.
    assert_broadcasts("my_room", 1) do
      ActionCable.server.broadcast("my_room", { text: "hi" })
    end
  end

  def test_assert_broadcasts_with_symbol_stream_name
    # A Symbol naming a literal stream must be treated as that stream, like
    # stream_from(:my_room) does, not scoped to the channel as a broadcastable.
    assert_broadcasts(:my_room, 1) do
      ActionCable.server.broadcast("my_room", { text: "hi" })
    end
  end
end

class BroadcastsTestChannel < ActionCable::Channel::Base
  def broadcast(data)
    ActionCable.server.broadcast(
      "broadcast_#{params[:id]}",
      { text: data["message"], user_id: user_id }
    )
  end

  def broadcast_to_user(data)
    user = User.new user_id

    broadcast_to user, text: data["message"]
  end

  def broadcast_through_connection(data)
    connection.broadcast(
      "broadcast_#{params[:id]}",
      { text: data["message"], user_id: user_id }
    )
  end
end

class BroadcastsTestChannelTest < ActionCable::Channel::TestCase
  class Connection < ActionCable::Connection::Base
    identified_by :user_id
  end

  tests_connection Connection

  def setup
    stub_connection user_id: 2017
    subscribe id: 5
  end

  def test_broadcast_matchers_included
    assert_broadcast_on("broadcast_5", user_id: 2017, text: "SOS") do
      perform :broadcast, message: "SOS"
    end
  end

  def test_broadcast_through_connection
    assert_broadcast_on("broadcast_5", user_id: 2017, text: "SOS") do
      perform :broadcast_through_connection, message: "SOS"
    end
  end

  def test_broadcast_to_object
    user = User.new(2017)

    assert_broadcasts(user, 1) do
      perform :broadcast_to_user, text: "SOS"
    end
  end

  def test_broadcast_to_object_with_data
    user = User.new(2017)

    assert_broadcast_on(user, text: "SOS") do
      perform :broadcast_to_user, message: "SOS"
    end
  end

  def test_capture_broadcasts_to_object
    user = User.new(2017)

    messages = capture_broadcasts(user) do
      perform :broadcast_to_user, message: "SOS"
    end

    assert_equal [{ "text" => "SOS" }], messages
  end
end

class PeriodicCounterChannel < ActionCable::Channel::Base
  periodically :tick, every: 5

  attr_reader :tick_count

  def subscribed
    @tick_count = 0
  end

  private
    def tick
      @tick_count += 1
    end
end

class PeriodicCounterChannelTest < ActionCable::Channel::TestCase
  tests PeriodicCounterChannel

  def test_advance_time_fires_periodic_callback_when_interval_is_reached
    subscribe
    assert_equal 0, subscription.tick_count

    advance_time 4
    assert_equal 0, subscription.tick_count

    advance_time 1
    assert_equal 1, subscription.tick_count

    advance_time 12
    assert_equal 3, subscription.tick_count
  end

  def test_timer_stops_firing_after_unsubscribe
    subscribe
    advance_time 5
    assert_equal 1, subscription.tick_count

    unsubscribe
    advance_time 100
    assert_equal 1, subscription.tick_count
  end
end
