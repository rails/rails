# frozen_string_literal: true

require "test_helper"
require "minitest/mock"
require "stubs/test_socket"
require "stubs/room"
require "concurrent/atomic/cyclic_barrier"
require "active_support/core_ext/object/with"

module ActionCable::StreamTests
  class Connection < ActionCable::Connection::Base
  end

  class ChatChannel < ActionCable::Channel::Base
    def subscribed
      if params[:id]
        @room = Room.new params[:id]
        stream_from "test_room_#{@room.id}", coder: pick_coder(params[:coder])
      end
    end

    def send_confirmation
      transmit_subscription_confirmation
    end

    private
      def pick_coder(coder)
        case coder
        when nil, "json"
          ActiveSupport::JSON
        when "custom"
          DummyEncoder
        when "none"
          nil
        end
      end
  end

  module DummyEncoder
    extend self
    def encode(*) '{ "foo": "encoded" }' end
    def decode(*) { foo: "decoded" } end
  end

  class SymbolChannel < ActionCable::Channel::Base
    def subscribed
      stream_from :channel
    end
  end

  class FailingUnsubscribeChannel < ActionCable::Channel::Base
    def subscribed
      stream_from "test_room"
    end

    def unsubscribed
      raise "Could not clean up"
    end
  end

  class DuplicateStreamChannel < ActionCable::Channel::Base
    def subscribed
      stream_from "test_room"

      begin
        stream_from "test_room"
      rescue ActiveSupport::DeprecationException
        # Keep the first stream.
      end
    end
  end

  class StreamTest < ActionCable::TestCase
    setup do
      @server = TestServer.new(subscription_adapter: SuccessAdapter)
      @pubsub = @server.pubsub
      @socket = TestSocket.new
    end

    attr_reader :socket, :server

    test "streaming start and stop" do
      connection = Connection.new(server, socket)
      pubsub = Minitest::Mock.new server.pubsub

      pubsub.expect(:subscribe, nil, ["test_room_1", Proc, Proc])
      pubsub.expect(:unsubscribe, nil, ["test_room_1", Proc])

      server.stub(:pubsub, pubsub) do
        channel = ChatChannel.new connection, "{id: 1}", id: 1
        channel.subscribe_to_channel

        channel.unsubscribe_from_channel
      end

      assert pubsub.verify
    end

    test "stream from non-string channel" do
      connection = Connection.new(server, socket)
      pubsub = Minitest::Mock.new server.pubsub

      pubsub.expect(:subscribe, nil, ["channel", ActionCable::SubscriptionAdapter::SubscriberMap::BroadcastSubscriber, Proc])
      pubsub.expect(:unsubscribe, nil, ["channel", ActionCable::SubscriptionAdapter::SubscriberMap::BroadcastSubscriber])

      server.stub(:pubsub, pubsub) do
        channel = SymbolChannel.new connection, ""
        channel.subscribe_to_channel

        channel.unsubscribe_from_channel
      end

      assert pubsub.verify
    end

    test "stream_for" do
      connection = Connection.new(server, socket)
      pubsub = Minitest::Mock.new server.pubsub

      pubsub.expect(:subscribe, nil, ["action_cable:stream_tests:chat:Room#1-Campfire", ActionCable::SubscriptionAdapter::SubscriberMap::BroadcastSubscriber, Proc])

      channel = ChatChannel.new connection, ""
      channel.subscribe_to_channel

      server.stub(:pubsub, pubsub) do
        channel.stream_for Room.new(1)
      end

      assert pubsub.verify
    end

    test "stream_or_reject_for" do
      connection = Connection.new(server, socket)
      pubsub = Minitest::Mock.new server.pubsub

      pubsub.expect(:subscribe, nil, ["action_cable:stream_tests:chat:Room#1-Campfire", ActionCable::SubscriptionAdapter::SubscriberMap::BroadcastSubscriber, Proc])

      channel = ChatChannel.new connection, ""
      channel.subscribe_to_channel

      server.stub(:pubsub, pubsub) do
        channel.stream_or_reject_for Room.new(1)
      end

      assert pubsub.verify
    end

    test "reject subscription when nil is passed to stream_or_reject_for" do
      connection = Connection.new(server, socket)

      channel = ChatChannel.new connection, "{id: 1}", id: 1
      def channel.subscribed
        stream_or_reject_for nil
      end

      channel.subscribe_to_channel

      rejection = { "identifier" => "{id: 1}", "type" => "reject_subscription" }
      assert_equal rejection, socket.last_transmission
    end

    test "stream_from subscription confirmation" do
      connection = Connection.new(server, socket)

      channel = ChatChannel.new connection, "{id: 1}", id: 1
      channel.subscribe_to_channel

      confirmation = { "identifier" => "{id: 1}", "type" => "confirm_subscription" }
      assert_equal confirmation, socket.last_transmission, "Did not receive subscription confirmation within 0.1s"
    end

    test "subscription confirmation should only be sent out once" do
      connection = Connection.new(server, socket)

      channel = ChatChannel.new connection, "test_channel"
      channel.send_confirmation
      channel.send_confirmation

      expected = { "identifier" => "test_channel", "type" => "confirm_subscription" }
      assert_equal expected, socket.last_transmission, "Did not receive subscription confirmation"

      assert_equal 1, socket.transmissions.size
    end

    test "streams are stopped when unsubscribed raises" do
      connection = Connection.new(server, socket)

      channel = FailingUnsubscribeChannel.new connection, "{id: 3}"
      channel.subscribe_to_channel

      assert_equal 1, subscribers_of(connection).size

      error = assert_raises(RuntimeError) { channel.unsubscribe_from_channel }

      assert_equal "Could not clean up", error.message
      assert_empty subscribers_of(connection)
    end

    test "stop_all_streams" do
      connection = Connection.new(server, socket)

      channel = ChatChannel.new connection, "{id: 3}"
      channel.subscribe_to_channel

      assert_equal 0, subscribers_of(connection).size

      channel.stream_from "room_one"
      channel.stream_from "room_two"

      assert_equal 2, subscribers_of(connection).size

      channel2 = ChatChannel.new connection, "{id: 3}"
      channel2.subscribe_to_channel

      channel2.stream_from "room_one"

      subscribers = subscribers_of(connection)

      assert_equal 2, subscribers.size
      assert_equal 2, subscribers["room_one"].size
      assert_equal 1, subscribers["room_two"].size

      channel.stop_all_streams

      subscribers = subscribers_of(connection)
      assert_equal 1, subscribers.size
      assert_equal 1, subscribers["room_one"].size
    end

    test "stop_stream_from" do
      connection = Connection.new(server, socket)

      channel = ChatChannel.new connection, "{id: 3}"
      channel.subscribe_to_channel

      channel.stream_from "room_one"
      channel.stream_from "room_two"

      channel2 = ChatChannel.new connection, "{id: 3}"
      channel2.subscribe_to_channel

      channel2.stream_from "room_one"

      subscribers = subscribers_of(connection)

      assert_equal 2, subscribers.size
      assert_equal 2, subscribers["room_one"].size
      assert_equal 1, subscribers["room_two"].size

      channel.stop_stream_from "room_one"

      subscribers = subscribers_of(connection)

      assert_equal 2, subscribers.size
      assert_equal 1, subscribers["room_one"].size
      assert_equal 1, subscribers["room_two"].size
    end

    test "stop_all_streams stops every stream from the same broadcasting" do
      connection = Connection.new(server, socket)

      channel = ChatChannel.new connection, "{id: 3}"
      channel.subscribe_to_channel

      channel.stream_from "room_one"
      assert_deprecated(ActionCable.deprecator) { channel.stream_from "room_one" }

      assert_equal 2, subscribers_of(connection)["room_one"].size

      channel.stop_all_streams

      assert_empty subscribers_of(connection)
    end

    test "stop_stream_from stops every stream from the same broadcasting" do
      connection = Connection.new(server, socket)

      channel = ChatChannel.new connection, "{id: 3}"
      channel.subscribe_to_channel

      channel.stream_from "room_one"
      assert_deprecated(ActionCable.deprecator) { channel.stream_from "room_one" }

      assert_equal 2, subscribers_of(connection)["room_one"].size

      channel.stop_stream_from "room_one"

      assert_empty subscribers_of(connection)
    end

    test "stream_from the same broadcasting more than once is deprecated" do
      channel = ChatChannel.new Connection.new(server, socket), "{id: 3}"
      channel.subscribe_to_channel

      channel.stream_from :"room  one"

      message = /ActionCable::StreamTests::ChatChannel is already streaming from "room  one"\..*will raise an error in Rails 8\.3/
      assert_deprecated(message, ActionCable.deprecator) { channel.stream_from "room  one" }
      assert_deprecated(message, ActionCable.deprecator) { channel.stream_from(:"room  one") { } }
    end

    test "stream_for the same broadcastable more than once is deprecated" do
      channel = ChatChannel.new Connection.new(server, socket), "{id: 3}"
      channel.subscribe_to_channel

      channel.stream_for Room.new(1)

      assert_deprecated(/already streaming from "action_cable:stream_tests:chat:Room#1-Campfire"/, ActionCable.deprecator) do
        channel.stream_for Room.new(1)
      end
    end

    test "streaming again from a stopped broadcasting is not deprecated" do
      channel = ChatChannel.new Connection.new(server, socket), "{id: 3}"
      channel.subscribe_to_channel

      assert_not_deprecated(ActionCable.deprecator) do
        channel.stream_from "room_one"
        channel.stop_stream_from "room_one"
        channel.stream_from "room_one"
        channel.stop_all_streams
        channel.stream_from "room_one"
      end
    end

    test "streaming from the same broadcasting in two subscriptions of a connection is not deprecated" do
      connection = Connection.new(server, socket)

      assert_not_deprecated(ActionCable.deprecator) do
        2.times do |id|
          channel = ChatChannel.new connection, "{id: #{id}}"
          channel.subscribe_to_channel
          channel.stream_from "room_one"
        end
      end

      assert_equal 2, subscribers_of(connection)["room_one"].size
    end

    test "a duplicate stream that raises does not hold back the subscription confirmation" do
      connection = Connection.new(server, socket)
      channel = DuplicateStreamChannel.new connection, "{id: 3}"

      ActionCable.deprecator.with(behavior: :raise) { channel.subscribe_to_channel }

      assert_equal({ "identifier" => "{id: 3}", "type" => "confirm_subscription" }, socket.last_transmission)
      assert_equal 1, subscribers_of(connection)["test_room"].size
    end

    test "stop_stream_from with a non-string broadcasting matches stream_from" do
      connection = Connection.new(server, socket)

      channel = ChatChannel.new connection, "{id: 3}"
      channel.subscribe_to_channel

      channel.stream_from :room_one

      assert_equal 1, subscribers_of(connection).size

      channel.stop_stream_from :room_one

      assert_equal 0, subscribers_of(connection).size
    end

    test "stop_stream_for" do
      connection = Connection.new(server, socket)

      channel = ChatChannel.new connection, "{id: 3}"
      channel.subscribe_to_channel

      channel.stream_for Room.new(1)
      channel.stream_for Room.new(2)

      channel2 = ChatChannel.new connection, "{id: 3}"
      channel2.subscribe_to_channel

      channel2.stream_for Room.new(1)

      subscribers = subscribers_of(connection)

      assert_equal 2, subscribers.size

      assert_equal 2, subscribers[ChatChannel.broadcasting_for(Room.new(1))].size
      assert_equal 1, subscribers[ChatChannel.broadcasting_for(Room.new(2))].size

      channel.stop_stream_for Room.new(1)

      subscribers = subscribers_of(connection)

      assert_equal 2, subscribers.size
      assert_equal 1, subscribers[ChatChannel.broadcasting_for(Room.new(1))].size
      assert_equal 1, subscribers[ChatChannel.broadcasting_for(Room.new(2))].size
    end

    test "concurrent unsubscribe_from_channel and stream_from do not raise RuntimeError" do
      threads = []
      run_in_eventmachine do
        connection = Connection.new(server, socket)
        connection.pubsub.unsubscribe_latency = 0.1

        channel = ChatChannel.new connection, "{id: 1}", id: 1
        channel.subscribe_to_channel

        # Set up initial streams
        channel.stream_from "room_one"
        channel.stream_from "room_two"
        wait_for_async

        # Create barriers to synchronize thread execution
        barrier = Concurrent::CyclicBarrier.new(2)

        exception_caught = nil

        # Thread 1: calls unsubscribe_from_channel
        thread1 = Thread.new do
          barrier.wait
          # Add a small delay to increase the chance of concurrent execution
          sleep 0.001
          channel.unsubscribe_from_channel
        rescue => e
          exception_caught = e
        ensure
          barrier.wait
        end
        threads << thread1

        # Thread 2: calls stream_from during unsubscribe_from_channel iteration
        thread2 = Thread.new do
          barrier.wait
          # Try to add streams while unsubscribe_from_channel is potentially iterating
          10.times do |i|
            channel.stream_from "concurrent_room_#{i}"
            sleep 0.0001 # Small delay to interleave with unsubscribe_from_channel
          end
        rescue => e
          exception_caught = e
        ensure
          barrier.wait
        end
        threads << thread2

        thread1.join
        thread2.join

        # Ensure no RuntimeError was raised during concurrent access
        assert_nil exception_caught, "Concurrent unsubscribe_from_channel and stream_from should not raise RuntimeError: #{exception_caught}"
      end
    ensure
      threads.each(&:kill)
    end

    private
      def subscribers_of(_connection)
        server
          .pubsub
          .subscriber_map
      end
  end

  class UserCallbackChannel < ActionCable::Channel::Base
    def subscribed
      stream_from :channel do
        Thread.current[:ran_callback] = true
      end
    end
  end

  class MultiChatChannel < ActionCable::Channel::Base
    def subscribed
      stream_from "main_room"
      stream_from "test_all_rooms"
    end
  end

  class OverridenStreamHandlersChannel < ActionCable::Channel::Base
    class << self
      def handler_calls = @@handler_calls ||= []
    end

    private
      def stream_handler(broadcasting, user_handler, coder: nil)
        self.class.handler_calls << [:stream_handler, broadcasting, user_handler.present?, coder]
        super
      end

      def default_stream_handler(broadcasting, coder: nil)
        self.class.handler_calls << [:default_stream_handler, broadcasting, nil, coder]
        super
      end
  end

  class UserHandlerChannel < OverridenStreamHandlersChannel
    def subscribed
      stream_from "test_handler" do |message|
        transmit({ "msg" => message })
      end
    end
  end

  class TestCoder
    def self.encode(val) = ActiveSupport::JSON.encode(val)
    def self.decode(val) = ActiveSupport::JSON.decode(val).merge("test" => true)
  end

  class TransmitOverrideChannel < ActionCable::Channel::Base
    def subscribed
      stream_from "main_room"
    end

    private
      def transmit(data, via: nil)
        super({ "wrapped" => data }, via: via)
      end
  end

  class WrappedStreamHandlerChannel < ActionCable::Channel::Base
    class << self
      def received = @@received ||= []
    end

    def subscribed
      stream_from "main_room"
    end

    private
      def stream_handler(...)
        handler = super
        -> message do
          self.class.received << message
          handler.(message)
        rescue JSON::ParserError
          transmit({ "recovered" => true })
        end
      end
  end

  class CoderChannel < OverridenStreamHandlersChannel
    def subscribed
      stream_from "test_coder", coder: TestCoder
    end
  end

  class UserHandlerWithCoderChannel < OverridenStreamHandlersChannel
    def subscribed
      stream_from "test_handler_with_coder", coder: TestCoder do |message|
        transmit(message.invert)
      end
    end
  end

  module FailingCoder
    extend self
    def encode(val) = ActiveSupport::JSON.encode(val)
    def decode(*) = raise(ArgumentError, "Could not decode")
  end

  class FailingCoderChannel < ActionCable::Channel::Base
    def subscribed
      stream_from "failing_coder", coder: FailingCoder
    end
  end

  class FailingTransmitChannel < ActionCable::Channel::Base
    def subscribed
      stream_from params.fetch(:broadcasting, "failing_transmit")
    end

    private
      def transmit(data, via: nil)
        raise "Could not transmit"
      end
  end

  # Calls its subscribers with the broadcast payload String itself, like adapters
  # that don't use SubscriberMap.
  class PlainStringAdapter < ActionCable::SubscriptionAdapter::Base
    def initialize(...)
      super
      @subscribers = Hash.new { |h, k| h[k] = [] }
    end

    def broadcast(channel, payload)
      @subscribers[channel].each { |callback| callback.call(payload) }
    end

    def subscribe(channel, callback, success_callback = nil)
      @subscribers[channel] << callback
      success_callback&.call
    end

    def unsubscribe(channel, callback)
      @subscribers[channel].delete(callback)
    end
  end

  class StreamFromTest < ActionCable::TestCase
    setup do
      @server = TestServer.new(subscription_adapter: ActionCable::SubscriptionAdapter::Async)
      @server.config.allowed_request_origins = %w( http://rubyonrails.com )
      @server.config.connection_class = -> { Connection }
      OverridenStreamHandlersChannel.handler_calls.clear
    end

    attr_reader :socket, :server, :connection

    test "custom encoder broadcasts" do
      run_in_eventmachine do
        open_connection
        subscribe_to identifiers: { id: 1 }

        server.broadcast "test_room_1", { foo: "bar" }, coder: DummyEncoder
        wait_for_async

        assert_equal({ "foo" => "encoded" }, socket.last_transmission.fetch("message"))
      end
    end

    test "user supplied callbacks are run through the worker pool" do
      run_in_eventmachine do
        open_connection
        receive(command: "subscribe", channel: UserCallbackChannel.name, identifiers: { id: 1 })

        server.broadcast "channel", {}
        wait_for_async

        assert_not Thread.current[:ran_callback], "User callback was not run through the worker pool"
      end
    end

    test "default stream handlers do not run through the worker pool" do
      run_in_eventmachine do
        open_connection
        subscribe_to identifiers: { id: 1 }

        assert_not_called socket, :perform_work do
          server.broadcast "test_room_1", { foo: "bar" }
          wait_for_async
        end

        assert_equal({ "foo" => "bar" }, socket.last_transmission.fetch("message"))
      end
    end

    test "user handler without a coder receives the raw broadcast payload" do
      run_in_eventmachine do
        open_connection
        receive(command: "subscribe", channel: UserHandlerChannel.name, identifiers: {})
        wait_for_async

        server.broadcast "test_handler", { foo: "bar" }
        wait_for_async

        assert_equal(
          { "msg" => %({"foo":"bar"}) },
          socket.last_transmission.fetch("message")
        )

        assert_equal 1, UserHandlerChannel.handler_calls.size
        assert_equal [:stream_handler, "test_handler", true, nil], UserHandlerChannel.handler_calls.last
      end
    end

    test "stream_handler override receives the payload String" do
      WrappedStreamHandlerChannel.received.clear

      run_in_eventmachine do
        open_connection
        receive(command: "subscribe", channel: WrappedStreamHandlerChannel.name, identifiers: {})
        wait_for_async

        server.broadcast "main_room", { foo: "bar" }
        wait_for_async

        assert_instance_of String, WrappedStreamHandlerChannel.received.last
        assert_equal %({"foo":"bar"}), WrappedStreamHandlerChannel.received.last
        assert_equal(
          { "identifier" => { channel: WrappedStreamHandlerChannel.name }.to_json, "message" => { "foo" => "bar" } },
          socket.last_transmission
        )
      end
    end

    test "handler with a coder transmits the decoded payload" do
      run_in_eventmachine do
        open_connection
        receive(command: "subscribe", channel: CoderChannel.name, identifiers: {})
        wait_for_async

        server.broadcast "test_coder", { foo: "bar" }
        wait_for_async

        assert_equal(
          { "foo" => "bar", "test" => true },
          socket.last_transmission.fetch("message")
        )

        assert_equal 2, CoderChannel.handler_calls.size
        assert_equal [:stream_handler, "test_coder", false, TestCoder], CoderChannel.handler_calls.first
        assert_equal [:default_stream_handler, "test_coder", nil, TestCoder], CoderChannel.handler_calls.last
      end
    end

    test "user handler with a coder receives the decoded payload" do
      run_in_eventmachine do
        open_connection
        receive(command: "subscribe", channel: UserHandlerWithCoderChannel.name, identifiers: {})
        wait_for_async

        server.broadcast "test_handler_with_coder", { foo: "bar" }
        wait_for_async

        assert_equal(
          { "bar" => "foo", "true" => "test" },
          socket.last_transmission.fetch("message")
        )

        assert_equal 1, UserHandlerWithCoderChannel.handler_calls.size
        assert_equal [:stream_handler, "test_handler_with_coder", true, TestCoder], UserHandlerWithCoderChannel.handler_calls.last
      end
    end

    test "broadcasts to the default handler are encoded once per channel identifier" do
      @server = TestServer.new(subscription_adapter: ActionCable::SubscriptionAdapter::Inline)
      open_connection
      other_socket = TestSocket.new
      other_connection = Connection.new(server, other_socket)
      receive(command: "subscribe", channel: MultiChatChannel.name, identifiers: {})
      receive(command: "subscribe", channel: MultiChatChannel.name, identifiers: {}, connection: other_connection)

      message = { "foo" => "bar" }
      expected = { "identifier" => { channel: MultiChatChannel.name }.to_json, "message" => message }
      payload = message.to_json

      assert_called ActiveSupport::JSON, :encode, returns: expected.to_json do
        server.pubsub.broadcast "main_room", payload
      end

      assert_equal expected, socket.last_transmission
      assert_equal expected, other_socket.last_transmission
    end

    test "every stream from the same broadcasting receives its broadcasts" do
      @server = TestServer.new(subscription_adapter: ActionCable::SubscriptionAdapter::Inline)
      open_connection
      assert_deprecated(ActionCable.deprecator) do
        receive(command: "subscribe", channel: DuplicateStreamChannel.name, identifiers: {})
      end

      server.broadcast "test_room", { foo: "bar" }

      assert_equal [{ "foo" => "bar" }] * 2, socket.transmissions.filter_map { |data| socket.decode(data)["message"] }
    end

    test "broadcasts to the default handler emit transmit.action_cable for each subscriber" do
      run_in_eventmachine do
        open_connection
        receive(command: "subscribe", channel: MultiChatChannel.name, identifiers: {})
        wait_for_async

        notification = assert_notification("transmit.action_cable", channel_class: MultiChatChannel.name, data: { "foo" => "bar" }, via: "streamed from main_room") do
          server.broadcast "main_room", { foo: "bar" }
          wait_for_async
        end
        assert_not_nil notification
      end
    end

    test "broadcasts to the default handler log the transmission" do
      log = StringIO.new

      run_in_eventmachine do
        open_connection
        socket.instance_variable_set(:@logger, ActiveSupport::TaggedLogging.new(ActiveSupport::Logger.new(log)))
        @connection = Connection.new(@server, @socket)
        receive(command: "subscribe", channel: MultiChatChannel.name, identifiers: {})
        wait_for_async

        server.broadcast "main_room", { foo: "bar" }
        wait_for_async
      end

      assert_includes log.string, "#{MultiChatChannel.name} transmitting #{{ "foo" => "bar" }.inspect} (via streamed from main_room)"
    end

    test "transmit override receives broadcasts to the default handler" do
      run_in_eventmachine do
        open_connection
        receive(command: "subscribe", channel: TransmitOverrideChannel.name, identifiers: {})
        wait_for_async

        server.broadcast "main_room", { foo: "bar" }
        wait_for_async

        assert_equal({ "wrapped" => { "foo" => "bar" } }, socket.last_transmission.fetch("message"))
      end
    end

    test "a broadcast the default handler cannot decode is logged" do
      log = log_of_connection do
        receive(command: "subscribe", channel: MultiChatChannel.name, identifiers: {})
        wait_for_async

        server.pubsub.broadcast "main_room", "{not json"
        wait_for_async
      end

      assert_match(/There was an exception - JSON::ParserError/, log)
    end

    test "an exception raised by the coder of a default handler is logged" do
      log = log_of_connection do
        receive(command: "subscribe", channel: FailingCoderChannel.name, identifiers: {})
        wait_for_async

        server.broadcast "failing_coder", { foo: "bar" }
        wait_for_async
      end

      assert_includes log, "There was an exception - ArgumentError(Could not decode)"
      assert_includes log, __FILE__
    end

    test "an exception raised by a transmit override is logged for broadcasts to the default handler" do
      log = log_of_connection do
        receive(command: "subscribe", channel: FailingTransmitChannel.name, identifiers: {})
        wait_for_async

        server.broadcast "failing_transmit", { foo: "bar" }
        wait_for_async
      end

      assert_includes log, "There was an exception - RuntimeError(Could not transmit)"
    end

    test "a default handler that raised keeps receiving broadcasts" do
      log_of_connection do
        receive(command: "subscribe", channel: MultiChatChannel.name, identifiers: {})
        wait_for_async

        server.pubsub.broadcast "main_room", "{not json"
        wait_for_async
        server.broadcast "main_room", { foo: "bar" }
        wait_for_async
      end

      assert_equal({ "foo" => "bar" }, socket.last_transmission.fetch("message"))
    end

    test "a stream_handler override can rescue errors from the default handler" do
      @server = TestServer.new(subscription_adapter: ActionCable::SubscriptionAdapter::Inline)

      log = log_of_connection do
        receive(command: "subscribe", channel: WrappedStreamHandlerChannel.name, identifiers: {})
        server.pubsub.broadcast "main_room", "{not json"
      end

      assert_equal({ "recovered" => true }, socket.last_transmission.fetch("message"))
      assert_not_includes log, "There was an exception"
    end

    test "an inline broadcast reaches later subscribers after a default handler raises" do
      @server = TestServer.new(subscription_adapter: ActionCable::SubscriptionAdapter::Inline)

      log = log_of_connection do
        receive(command: "subscribe", channel: FailingTransmitChannel.name, identifiers: { broadcasting: "main_room" })
        receive(command: "subscribe", channel: MultiChatChannel.name, identifiers: {})
        server.broadcast "main_room", { foo: "bar" }
      end

      assert_includes log, "There was an exception - RuntimeError(Could not transmit)"
      assert_equal({ "foo" => "bar" }, socket.last_transmission.fetch("message"))
    end

    test "an inline broadcast does not swallow Interrupt" do
      @server = TestServer.new(subscription_adapter: ActionCable::SubscriptionAdapter::Inline)
      open_connection
      receive(command: "subscribe", channel: MultiChatChannel.name, identifiers: {})

      socket.stub(:raw_transmit, ->(_message) { raise Interrupt }) do
        assert_raises(Interrupt) { server.broadcast "main_room", { foo: "bar" } }
      end
    end

    test "user handler receives a plain String broadcast from an adapter without SubscriberMap" do
      @server = TestServer.new(subscription_adapter: PlainStringAdapter)

      run_in_eventmachine do
        open_connection
        receive(command: "subscribe", channel: UserHandlerChannel.name, identifiers: {})
        wait_for_async

        server.broadcast "test_handler", { foo: "bar" }
        wait_for_async

        assert_equal({ "msg" => %({"foo":"bar"}) }, socket.last_transmission.fetch("message"))
      end
    end

    test "default handler transmits a plain String broadcast from an adapter without SubscriberMap" do
      @server = TestServer.new(subscription_adapter: PlainStringAdapter)

      run_in_eventmachine do
        open_connection
        receive(command: "subscribe", channel: MultiChatChannel.name, identifiers: {})
        wait_for_async

        server.broadcast "main_room", { foo: "bar" }
        wait_for_async

        assert_equal(
          { "identifier" => { channel: MultiChatChannel.name }.to_json, "message" => { "foo" => "bar" } },
          socket.last_transmission
        )
      end
    end

    test "subscription confirmation should only be sent out once with multiple stream_from" do
      run_in_eventmachine do
        open_connection

        expected = { "identifier" => { "channel" => MultiChatChannel.name }.to_json, "type" => "confirm_subscription" }
        receive(command: "subscribe", channel: MultiChatChannel.name, identifiers: {})
        wait_for_async

        assert_equal expected, socket.last_transmission, "Did not receive subscription confirmation"
      end
    end

    private
      def subscribe_to(identifiers:)
        receive command: "subscribe", identifiers: identifiers
        wait_for_async
      end

      def open_connection
        @socket = TestSocket.new
        @connection = Connection.new(@server, @socket)
      end

      def log_of_connection
        log = StringIO.new

        run_in_eventmachine do
          open_connection
          socket.instance_variable_set(:@logger, ActiveSupport::TaggedLogging.new(ActiveSupport::Logger.new(log)))
          @connection = Connection.new(@server, @socket)
          yield
        end

        log.string
      end

      def receive(command:, identifiers:, channel: "ActionCable::StreamTests::ChatChannel", connection: @connection)
        identifier = JSON.generate(identifiers.merge(channel: channel))
        connection.handle_incoming({ "command" => command, "identifier" => identifier })
      end
  end
end
