# frozen_string_literal: true

require "test_helper"
require "minitest/mock"
require "stubs/test_connection"
require "stubs/room"
require "concurrent/atomic/cyclic_barrier"

module ActionCable::StreamTests
  class Connection < ActionCable::Connection::Base
    attr_reader :websocket

    def send_async(method, *args)
      send method, *args
    end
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

  class StreamTest < ActionCable::TestCase
    test "streaming start and stop" do
      run_in_eventmachine do
        connection = TestConnection.new
        pubsub = Minitest::Mock.new connection.pubsub

        pubsub.expect(:subscribe, nil, ["test_room_1", Proc, Proc])
        pubsub.expect(:unsubscribe, nil, ["test_room_1", Proc])

        connection.stub(:pubsub, pubsub) do
          channel = ChatChannel.new connection, "{id: 1}", id: 1
          channel.subscribe_to_channel

          wait_for_async
          channel.unsubscribe_from_channel
        end

        assert pubsub.verify
      end
    end

    test "stream from non-string channel" do
      run_in_eventmachine do
        connection = TestConnection.new
        pubsub = Minitest::Mock.new connection.pubsub

        pubsub.expect(:subscribe, nil, ["channel", Proc, Proc])
        pubsub.expect(:unsubscribe, nil, ["channel", Proc])

        connection.stub(:pubsub, pubsub) do
          channel = SymbolChannel.new connection, ""
          channel.subscribe_to_channel

          wait_for_async

          channel.unsubscribe_from_channel
        end

        assert pubsub.verify
      end
    end

    test "stream_for" do
      run_in_eventmachine do
        connection = TestConnection.new

        channel = ChatChannel.new connection, ""
        channel.subscribe_to_channel
        channel.stream_for Room.new(1)
        wait_for_async

        pubsub_call = channel.pubsub.class.class_variable_get "@@subscribe_called"

        assert_equal "action_cable:stream_tests:chat:Room#1-Campfire", pubsub_call[:channel]
        assert_instance_of Proc, pubsub_call[:callback]
        assert_instance_of Proc, pubsub_call[:success_callback]
      end
    end

    test "stream_or_reject_for" do
      run_in_eventmachine do
        connection = TestConnection.new

        channel = ChatChannel.new connection, ""
        channel.subscribe_to_channel
        channel.stream_or_reject_for Room.new(1)
        wait_for_async

        pubsub_call = channel.pubsub.class.class_variable_get "@@subscribe_called"

        assert_equal "action_cable:stream_tests:chat:Room#1-Campfire", pubsub_call[:channel]
        assert_instance_of Proc, pubsub_call[:callback]
        assert_instance_of Proc, pubsub_call[:success_callback]
      end
    end

    test "reject subscription when nil is passed to stream_or_reject_for" do
      run_in_eventmachine do
        connection = TestConnection.new
        channel = ChatChannel.new connection, "{id: 1}", id: 1
        channel.subscribe_to_channel
        channel.stream_or_reject_for nil
        assert_nil connection.last_transmission

        wait_for_async

        rejection = { "identifier" => "{id: 1}", "type" => "reject_subscription" }
        connection.transmit(rejection)
        assert_equal rejection, connection.last_transmission
      end
    end

    test "stream_from subscription confirmation" do
      run_in_eventmachine do
        connection = TestConnection.new

        channel = ChatChannel.new connection, "{id: 1}", id: 1
        channel.subscribe_to_channel

        assert_nil connection.last_transmission

        wait_for_async

        confirmation = { "identifier" => "{id: 1}", "type" => "confirm_subscription" }
        connection.transmit(confirmation)

        assert_equal confirmation, connection.last_transmission, "Did not receive subscription confirmation within 0.1s"
      end
    end

    test "subscription confirmation should only be sent out once" do
      run_in_eventmachine do
        connection = TestConnection.new

        channel = ChatChannel.new connection, "test_channel"
        channel.send_confirmation
        channel.send_confirmation

        wait_for_async

        expected = { "identifier" => "test_channel", "type" => "confirm_subscription" }
        assert_equal expected, connection.last_transmission, "Did not receive subscription confirmation"

        assert_equal 1, connection.transmissions.size
      end
    end

    test "streams are stopped when unsubscribed raises" do
      run_in_eventmachine do
        connection = TestConnection.new

        channel = FailingUnsubscribeChannel.new connection, "{id: 3}"
        channel.subscribe_to_channel

        wait_for_async
        assert_equal 1, subscribers_of(connection).size

        error = assert_raises(RuntimeError) { channel.unsubscribe_from_channel }

        assert_equal "Could not clean up", error.message
        assert_empty subscribers_of(connection)
      end
    end

    test "stop_all_streams" do
      run_in_eventmachine do
        connection = TestConnection.new

        channel = ChatChannel.new connection, "{id: 3}"
        channel.subscribe_to_channel

        assert_equal 0, subscribers_of(connection).size

        channel.stream_from "room_one"
        channel.stream_from "room_two"

        wait_for_async
        assert_equal 2, subscribers_of(connection).size

        channel2 = ChatChannel.new connection, "{id: 3}"
        channel2.subscribe_to_channel

        channel2.stream_from "room_one"
        wait_for_async

        subscribers = subscribers_of(connection)

        assert_equal 2, subscribers.size
        assert_equal 2, subscribers["room_one"].size
        assert_equal 1, subscribers["room_two"].size

        channel.stop_all_streams

        subscribers = subscribers_of(connection)
        assert_equal 1, subscribers.size
        assert_equal 1, subscribers["room_one"].size
      end
    end

    test "stop_stream_from" do
      run_in_eventmachine do
        connection = TestConnection.new

        channel = ChatChannel.new connection, "{id: 3}"
        channel.subscribe_to_channel

        channel.stream_from "room_one"
        channel.stream_from "room_two"

        channel2 = ChatChannel.new connection, "{id: 3}"
        channel2.subscribe_to_channel

        channel2.stream_from "room_one"

        subscribers = subscribers_of(connection)

        wait_for_async

        assert_equal 2, subscribers.size
        assert_equal 2, subscribers["room_one"].size
        assert_equal 1, subscribers["room_two"].size

        channel.stop_stream_from "room_one"

        subscribers = subscribers_of(connection)

        assert_equal 2, subscribers.size
        assert_equal 1, subscribers["room_one"].size
        assert_equal 1, subscribers["room_two"].size
      end
    end

    test "stop_all_streams stops every stream from the same broadcasting" do
      run_in_eventmachine do
        connection = TestConnection.new
        channel = ChatChannel.new connection, "{id: 3}"
        channel.subscribe_to_channel

        channel.stream_from "room_one"
        channel.stream_from "room_one"
        wait_for_async

        assert_equal 2, subscribers_of(connection)["room_one"].size

        channel.stop_all_streams

        assert_empty subscribers_of(connection)
      end
    end

    test "stop_stream_from stops every stream from the same broadcasting" do
      run_in_eventmachine do
        connection = TestConnection.new
        channel = ChatChannel.new connection, "{id: 3}"
        channel.subscribe_to_channel

        channel.stream_from "room_one"
        channel.stream_from "room_one"
        wait_for_async

        assert_equal 2, subscribers_of(connection)["room_one"].size

        channel.stop_stream_from "room_one"

        assert_empty subscribers_of(connection)
      end
    end

    test "disconnecting stops the streams left when stop_all_streams raises" do
      run_in_eventmachine do
        connection = TestConnection.new
        channel = ChatChannel.new connection, "{id: 3}"
        channel.subscribe_to_channel

        channel.stream_from "room_one"
        channel.stream_from "room_two"
        wait_for_async

        unsubscribe = connection.pubsub.method(:unsubscribe)
        failing_unsubscribe = ->(*args) do
          unsubscribe.call(*args)
          raise "connection lost"
        end

        connection.pubsub.stub(:unsubscribe, failing_unsubscribe) do
          assert_raises(RuntimeError) { channel.stop_all_streams }
        end
        assert_equal ["room_two"], subscribers_of(connection).keys

        channel.unsubscribe_from_channel

        assert_empty subscribers_of(connection)
      end
    end

    test "a pending stream doesn't start when disconnecting raises" do
      connection = TestConnection.new
      channel = ChatChannel.new connection, "{id: 3}"
      channel.subscribe_to_channel
      tasks = []

      connection.server.event_loop.stub(:post, ->(&task) { tasks << task }) do
        channel.stream_from "room_one"
        tasks.shift.call
        channel.stream_from "room_two"

        connection.pubsub.stub(:unsubscribe, ->(*) { raise "connection lost" }) do
          assert_raises(RuntimeError) { channel.unsubscribe_from_channel }
        end
        tasks.shift.call
      end

      assert_not_includes subscribers_of(connection), "room_two"
    end

    test "confirmation waits for a stream whose handler is still being built" do
      connection = TestConnection.new
      channel = ChatChannel.new connection, "{id: 3}"
      building_handler = ->(*, **) do
        channel.subscribe_to_channel
        ->(message) { }
      end

      connection.server.event_loop.stub(:post, nil) do
        channel.stub(:stream_handler, building_handler) { channel.stream_from "room_one" }
      end

      assert_empty connection.transmissions
    end

    %w[stop_stream_from stop_all_streams unsubscribe_from_channel].each do |action|
      test "#{action} stops repeated streams still pending in the async adapter" do
        connection = TestConnection.new(subscription_adapter: ActionCable::SubscriptionAdapter::Async)
        channel = ChatChannel.new connection, "{id: 3}"
        channel.subscribe_to_channel
        tasks = []

        connection.server.event_loop.stub(:post, ->(&task) { tasks << task }) do
          channel.stream_from "room_one"
          channel.stream_from "room_one"

          # Run the stream_from jobs, leaving the async adapter's own jobs queued.
          tasks.shift.call
          tasks.shift.call

          if action == "stop_stream_from"
            channel.stop_stream_from "room_one"
          else
            channel.public_send(action)
          end

          tasks.shift.call until tasks.empty?
        end

        subscriber_map = connection.pubsub.send(:subscriber_map)
        assert_empty subscriber_map.instance_variable_get(:@subscribers)
      end
    end

    test "stop_stream_for" do
      run_in_eventmachine do
        connection = TestConnection.new

        channel = ChatChannel.new connection, "{id: 3}"
        channel.subscribe_to_channel

        channel.stream_for Room.new(1)
        channel.stream_for Room.new(2)

        channel2 = ChatChannel.new connection, "{id: 3}"
        channel2.subscribe_to_channel

        channel2.stream_for Room.new(1)

        subscribers = subscribers_of(connection)

        wait_for_async

        assert_equal 2, subscribers.size

        assert_equal 2, subscribers[ChatChannel.broadcasting_for(Room.new(1))].size
        assert_equal 1, subscribers[ChatChannel.broadcasting_for(Room.new(2))].size

        channel.stop_stream_for Room.new(1)

        subscribers = subscribers_of(connection)

        assert_equal 2, subscribers.size
        assert_equal 1, subscribers[ChatChannel.broadcasting_for(Room.new(1))].size
        assert_equal 1, subscribers[ChatChannel.broadcasting_for(Room.new(2))].size
      end
    end

    test "concurrent unsubscribe_from_channel and stream_from do not raise RuntimeError" do
      threads = []
      run_in_eventmachine do
        connection = TestConnection.new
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
      def subscribers_of(connection)
        connection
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

  class StreamFromTest < ActionCable::TestCase
    setup do
      @server = TestServer.new(subscription_adapter: ActionCable::SubscriptionAdapter::Async)
      @server.config.allowed_request_origins = %w( http://rubyonrails.com )
    end

    test "custom encoder" do
      run_in_eventmachine do
        connection = open_connection
        subscribe_to connection, identifiers: { id: 1 }

        assert_called(connection.websocket, :transmit) do
          @server.broadcast "test_room_1", { foo: "bar" }, coder: DummyEncoder
          wait_for_async
          wait_for_executor connection.server.worker_pool.executor
        end
      end
    end

    test "user supplied callbacks are run through the worker pool" do
      run_in_eventmachine do
        connection = open_connection
        receive(connection, command: "subscribe", channel: UserCallbackChannel.name, identifiers: { id: 1 })

        @server.broadcast "channel", {}
        wait_for_async
        assert_not Thread.current[:ran_callback], "User callback was not run through the worker pool"
      end
    end

    test "subscription confirmation should only be sent out once with multiple stream_from" do
      run_in_eventmachine do
        connection = open_connection
        expected = { "identifier" => { "channel" => MultiChatChannel.name }.to_json, "type" => "confirm_subscription" }
        assert_called_with(connection.websocket, :transmit, [expected.to_json]) do
          receive(connection, command: "subscribe", channel: MultiChatChannel.name, identifiers: {})
          wait_for_async
        end
      end
    end

    private
      def subscribe_to(connection, identifiers:)
        receive connection, command: "subscribe", identifiers: identifiers
      end

      def open_connection
        env = Rack::MockRequest.env_for "/test", "HTTP_HOST" => "localhost", "HTTP_CONNECTION" => "upgrade", "HTTP_UPGRADE" => "websocket", "HTTP_ORIGIN" => "http://rubyonrails.com",
          "HTTP_SEC_WEBSOCKET_VERSION" => "13", "HTTP_SEC_WEBSOCKET_KEY" => "dGhlIHNhbXBsZSBub25jZQ=="

        Connection.new(@server, env).tap do |connection|
          connection.process
          assert_predicate connection.websocket, :possible?

          wait_for_async
          assert_predicate connection.websocket, :alive?
        end
      end

      def receive(connection, command:, identifiers:, channel: "ActionCable::StreamTests::ChatChannel")
        identifier = JSON.generate(identifiers.merge(channel: channel))
        connection.dispatch_websocket_message JSON.generate(command: command, identifier: identifier)
        wait_for_async
      end
  end
end
