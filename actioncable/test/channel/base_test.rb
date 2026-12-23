# frozen_string_literal: true

require "test_helper"
require "minitest/mock"
require "stubs/test_socket"
require "stubs/room"

class ActionCable::Channel::BaseTest < ActionCable::TestCase
  class ActionCable::Channel::Base
    def kick
      @last_action = [ :kick ]
    end

    def topic
    end
  end

  class BasicChannel < ActionCable::Channel::Base
    def chatters
      @last_action = [ :chatters ]
    end
  end

  class ChatChannel < BasicChannel
    attr_reader :room, :last_action
    after_subscribe :toggle_subscribed
    after_unsubscribe :toggle_subscribed

    class SomeCustomError < StandardError; end
    rescue_from SomeCustomError, with: :error_handler

    def initialize(*)
      @subscribed = false
      super
    end

    def subscribed
      @room = Room.new params[:id]
      @actions = []
    end

    def unsubscribed
      @room = nil
    end

    def toggle_subscribed
      @subscribed = !@subscribed
    end

    def leave
      @last_action = [ :leave ]
    end

    def speak(data)
      @last_action = [ :speak, data ]
    end

    def topic(data)
      @last_action = [ :topic, data ]
    end

    def subscribed?
      @subscribed
    end

    def after_subscribed_ran?
      @after_subscribed_ran
    end

    def get_latest
      transmit({ data: "latest" })
    end

    def receive
      @last_action = [ :receive ]
    end

    def error_action
      raise SomeCustomError
    end

    private
      def rm_rf
        @last_action = [ :rm_rf ]
      end

      def error_handler
        @last_action = [ :error_action ]
      end
  end

  setup do
    @user = User.new "lifo"
    @connection = TestSocket.new(@user)
    @channel = ChatChannel.new @connection, "{id: 1}", id: 1
  end

  test "identifiers of the connection can be read but are not actions" do
    assert_equal @user, @channel.current_user
    assert_empty @channel.singleton_methods
    assert_not_includes ChatChannel.action_methods, "current_user"
  end

  test "identifiers of the connection replace the methods of the channel" do
    channel_class = Class.new(ChatChannel) do
      private
        def current_user
          "private"
        end
    end

    assert_equal @user, channel_class.new(@connection, "{id: 1}", id: 1).current_user
    assert_equal @user, @channel.current_user
  end

  test "should subscribe to a channel" do
    @channel.subscribe_to_channel
    assert_equal 1, @channel.room.id
  end

  test "on subscribe callbacks" do
    @channel.subscribe_to_channel
    assert @channel.subscribed
  end

  test "channel params" do
    assert_equal({ id: 1 }, @channel.params)
  end

  test "does not log filtered parameters" do
    @connection.server.config.filter_parameters << :password
    data = { password: "password", foo: "foo" }

    assert_logged({ password: "[FILTERED]" }.inspect[1..-2]) do
      @channel.perform_action data
    end
  end

  test "unsubscribing from a channel" do
    @channel.subscribe_to_channel

    assert @channel.room
    assert_predicate @channel, :subscribed?

    @channel.unsubscribe_from_channel

    assert_not @channel.room
    assert_not_predicate @channel, :subscribed?
  end

  test "unsubscribed? method returns correct status" do
    assert_not @channel.unsubscribed?

    @channel.subscribe_to_channel
    assert_not @channel.unsubscribed?

    @channel.unsubscribe_from_channel
    assert @channel.unsubscribed?
  end

  test "connection identifiers" do
    assert_equal @user.name, @channel.current_user.name
  end

  test "callable action without any argument" do
    @channel.perform_action "action" => :leave
    assert_equal [ :leave ], @channel.last_action
  end

  test "callable action with arguments" do
    data = { "action" => :speak, "content" => "Hello World" }

    @channel.perform_action data
    assert_equal [ :speak, data ], @channel.last_action
  end

  test "should not dispatch a private method" do
    @channel.perform_action "action" => :rm_rf
    assert_nil @channel.last_action
  end

  test "should not dispatch a public method defined on Base" do
    @channel.perform_action "action" => :kick
    assert_nil @channel.last_action
  end

  test "should dispatch a public method defined on Base and redefined on channel" do
    data = { "action" => :topic, "content" => "This is Sparta!" }

    @channel.perform_action data
    assert_equal [ :topic, data ], @channel.last_action
  end

  test "should dispatch calling a public method defined in an ancestor" do
    @channel.perform_action "action" => :chatters
    assert_equal [ :chatters ], @channel.last_action
  end

  test "should dispatch receive action when perform_action is called with empty action" do
    data = { "content" => "hello" }
    @channel.perform_action data
    assert_equal [ :receive ], @channel.last_action
  end

  test "transmitting data" do
    @channel.perform_action "action" => :get_latest

    expected = { "identifier" => "{id: 1}", "message" => { "data" => "latest" } }
    assert_equal expected, @connection.last_transmission
  end

  test "do not send subscription confirmation on initialize" do
    assert_nil @connection.last_transmission
  end

  test "subscription confirmation on subscribe_to_channel" do
    expected = { "identifier" => "{id: 1}", "type" => "confirm_subscription" }
    @channel.subscribe_to_channel
    assert_equal expected, @connection.last_transmission
  end

  test "actions available on Channel" do
    available_actions = %w(room last_action subscribed unsubscribed toggle_subscribed leave speak subscribed? after_subscribed_ran? get_latest receive chatters topic error_action).to_set
    assert_equal available_actions, ChatChannel.action_methods
  end

  test "invalid action on Channel" do
    assert_logged("Unable to process ActionCable::Channel::BaseTest::ChatChannel#invalid_action") do
      @channel.perform_action "action" => :invalid_action
    end
  end

  test "notification for perform_action" do
    data = { "action" => :speak, "content" => "hello" }
    expected_payload = { channel_class: "ActionCable::Channel::BaseTest::ChatChannel", action: :speak, data: }

    assert_notifications_count("perform_action.action_cable", 1) do
      assert_notification("perform_action.action_cable", expected_payload) do
        @channel.perform_action data
      end
    end
  end

  test "notification for transmit" do
    data = { data: "latest" }
    expected_payload = { channel_class: "ActionCable::Channel::BaseTest::ChatChannel", data:, via: nil }

    assert_notifications_count("transmit.action_cable", 1) do
      assert_notification("transmit.action_cable", expected_payload) do
        @channel.perform_action "action" => :get_latest
      end
    end
  end

  test "notification for transmit_subscription_confirmation" do
    expected_payload = { channel_class: "ActionCable::Channel::BaseTest::ChatChannel", identifier: "{id: 1}" }

    assert_notifications_count("transmit_subscription_confirmation.action_cable", 1) do
      assert_notification("transmit_subscription_confirmation.action_cable", expected_payload) do
        @channel.send(:transmit_subscription_confirmation)
      end
    end
  end

  test "subscription confirmation is sent once when a stream ends a new deferral while it is being sent" do
    sending = Concurrent::CountDownLatch.new
    finish_sending = Concurrent::CountDownLatch.new
    confirmations = Concurrent::AtomicFixnum.new

    @connection.define_singleton_method(:transmit) do |message|
      if message[:type] == "confirm_subscription" && confirmations.increment == 1
        sending.count_down
        finish_sending.wait(5)
      end
      super(message)
    end

    @channel.send(:defer_subscription_confirmation!) # stream_from in #subscribed
    @channel.send(:ensure_confirmation_sent)         # end of #subscribe_to_channel

    # The stream's pubsub callback starts sending the confirmation on another thread.
    first = Thread.new { @channel.send(:ensure_confirmation_sent) }
    assert sending.wait(5), "confirmation was not sent"

    # An action streams from another broadcasting, and its callback runs meanwhile.
    @channel.send(:defer_subscription_confirmation!)
    @channel.send(:ensure_confirmation_sent)
    assert_equal 1, confirmations.value, "confirmation sent again while the first was still being sent"
    assert_not @channel.send(:subscription_confirmation_sent?), "confirmation reported as sent before it was written"

    finish_sending.count_down
    first.join

    assert_equal 1, confirmations.value
    assert_predicate @channel, :subscription_confirmation_sent?
  ensure
    finish_sending&.count_down
    first&.join
  end

  test "notification for transmit_subscription_rejection" do
    expected_payload = { channel_class: "ActionCable::Channel::BaseTest::ChatChannel", identifier: "{id: 1}" }

    assert_notifications_count("transmit_subscription_rejection.action_cable", 1) do
      assert_notification("transmit_subscription_rejection.action_cable", expected_payload) do
        @channel.send(:transmit_subscription_rejection)
      end
    end
  end

  test "behaves like rescuable" do
    @channel.perform_action "action" => :error_action
    assert_equal [ :error_action ], @channel.last_action
  end

  class RejectBeforeSubscribeChannel < ChatChannel
    before_subscribe { reject }
  end

  test "#reject in before_subscribe" do
    channel = RejectBeforeSubscribeChannel.new @connection, "{id: 1}", id: 1
    channel.subscribe_to_channel
    assert_nil channel.room
    assert_not channel.subscribed?
  end

  private
    def assert_logged(message)
      old_logger = @connection.logger
      log = StringIO.new
      @connection.instance_variable_set(:@logger, Logger.new(log))

      begin
        yield

        log.rewind
        assert_match message, log.read
      ensure
        @connection.instance_variable_set(:@logger, old_logger)
      end
    end
end
