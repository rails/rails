# frozen_string_literal: true

require "test_helper"

class SubscriberMapTest < ActionCable::TestCase
  test "broadcast should not change subscribers" do
    setup_subscription_map
    origin = @subscription_map.instance_variable_get(:@subscribers).dup

    @subscription_map.broadcast("not_exist_channel", "")

    assert_equal origin, @subscription_map.instance_variable_get(:@subscribers)
  end

  test "remove_subscriber from an unknown channel does not trigger remove_channel" do
    setup_subscription_map
    origin = @subscription_map.instance_variable_get(:@subscribers).dup

    assert_not_called(@subscription_map, :remove_channel) do
      @subscription_map.remove_subscriber("not_exist_channel", "subscriber")
    end

    assert_equal origin, @subscription_map.instance_variable_get(:@subscribers)
  end

  test "remove_subscriber for an absent subscriber on a known channel does not trigger remove_channel" do
    setup_subscription_map
    @subscription_map.add_subscriber("channel", "subscriber", nil)
    origin = @subscription_map.instance_variable_get(:@subscribers).dup

    assert_not_called(@subscription_map, :remove_channel) do
      @subscription_map.remove_subscriber("channel", "other_subscriber")
    end

    assert_equal origin, @subscription_map.instance_variable_get(:@subscribers)
  end

  test "remove_subscriber leaves the remaining subscribers in order" do
    setup_subscription_map
    received = []
    subscribers = 3.times.map { |i| -> _message { received << i } }
    subscribers.each { |subscriber| @subscription_map.add_subscriber("channel", subscriber, nil) }

    @subscription_map.remove_subscriber("channel", subscribers[1])
    @subscription_map.broadcast("channel", "message")

    assert_equal [0, 2], received
  end

  test "a repeated subscriber receives each broadcast twice until removed" do
    setup_subscription_map
    received = []
    subscriber = -> message { received << message }

    @subscription_map.add_subscriber("channel", subscriber, nil)
    @subscription_map.add_subscriber("channel", -> _message { received << :other }, nil)
    @subscription_map.add_subscriber("channel", subscriber, nil)
    @subscription_map.broadcast("channel", "first")
    @subscription_map.remove_subscriber("channel", subscriber)
    @subscription_map.broadcast("channel", "second")

    assert_equal ["first", :other, "first", :other], received
  end

  test "a subscriber that changes its hash when called can still unsubscribe" do
    setup_subscription_map
    subscriber = []
    def subscriber.call(message)
      self << message
    end

    @subscription_map.add_subscriber("channel", -> _message { }, nil)
    @subscription_map.add_subscriber("channel", subscriber, nil)
    @subscription_map.broadcast("channel", "first")
    @subscription_map.remove_subscriber("channel", subscriber)
    @subscription_map.broadcast("channel", "second")

    assert_equal ["first"], subscriber
  end

  test "remove_subscriber removes a method subscriber by equality" do
    setup_subscription_map
    received = []

    @subscription_map.add_subscriber("channel", -> _message { }, nil)
    @subscription_map.add_subscriber("channel", received.method(:push), nil)
    @subscription_map.remove_subscriber("channel", received.method(:push))
    @subscription_map.broadcast("channel", "message")

    assert_empty received
  end

  test "add_subscriber adds the channel again for the next subscriber after add_channel raised" do
    setup_subscription_map
    received = []

    @subscription_map.stub(:add_channel, proc { raise "connection lost" }) do
      assert_raises(RuntimeError, match: "connection lost") do
        @subscription_map.add_subscriber("channel", -> message { received << [:first, message] }, nil)
      end
    end

    assert_called(@subscription_map, :add_channel) do
      @subscription_map.add_subscriber("channel", -> message { received << [:second, message] }, nil)
    end

    @subscription_map.broadcast("channel", "message")

    assert_equal [[:second, "message"]], received
  end

  test "async subscriber map removes a subscriber whose removal is run before its addition" do
    executor = OutOfOrderExecutor.new
    subscription_map = ActionCable::SubscriptionAdapter::SubscriberMap::Async.new(executor)
    received = []
    subscriber = -> message { received << message }

    subscription_map.add_subscriber("channel", subscriber, nil)
    subscription_map.remove_subscriber("channel", subscriber)
    executor.run_all

    subscription_map.broadcast("channel", "message")
    executor.run_all

    assert_empty received
  end

  test "broadcast passes the payload String to subscribers other than broadcast subscribers" do
    setup_subscription_map
    payload = %({"foo":"bar"})
    received = []
    @subscription_map.add_subscriber("channel", ->(message) { received << message }, nil)
    @subscription_map.add_subscriber("channel", ActionCable::SubscriptionAdapter::SubscriberMap::BroadcastSubscriber.new { |message| received << message.encoded_for("id") }, nil)

    @subscription_map.broadcast("channel", payload)

    assert_same payload, received.first
    assert_equal({ "identifier" => "id", "message" => { "foo" => "bar" } }, ActiveSupport::JSON.decode(received.last))
  end

  test "broadcast subscriber called with a String encodes it" do
    received = []
    subscriber = ActionCable::SubscriptionAdapter::SubscriberMap::BroadcastSubscriber.new { |message| received << message.encoded_for("id") }

    subscriber.call(%({"foo":"bar"}))

    assert_equal({ "identifier" => "id", "message" => { "foo" => "bar" } }, ActiveSupport::JSON.decode(received.first))
  end

  test "broadcast encodes a message once per identifier" do
    setup_subscription_map
    received = []
    received2 = []
    @subscription_map.add_subscriber("channel", ActionCable::SubscriptionAdapter::SubscriberMap::BroadcastSubscriber.new { |message| received << message.encoded_for("id-1") }, nil)
    @subscription_map.add_subscriber("channel", ActionCable::SubscriptionAdapter::SubscriberMap::BroadcastSubscriber.new { |message| received << message.encoded_for("id-1") }, nil)
    @subscription_map.add_subscriber("channel", ActionCable::SubscriptionAdapter::SubscriberMap::BroadcastSubscriber.new { |message| received2 << message.encoded_for("id-2") }, nil)

    @subscription_map.broadcast("channel", %({"foo":"bar"}))

    assert_equal 2, received.size
    assert_same received[0], received[1]
    assert_equal 1, received2.size

    assert_equal({ "identifier" => "id-1", "message" => { "foo" => "bar" } }, ActiveSupport::JSON.decode(received[0]))
    assert_equal({ "identifier" => "id-2", "message" => { "foo" => "bar" } }, ActiveSupport::JSON.decode(received2[0]))
  end

  test "async broadcasts reach every broadcast subscriber in order" do
    executor = ActionCable::Server::ThreadedExecutor.new
    map = ActionCable::SubscriptionAdapter::SubscriberMap::Async.new(executor)
    received = Queue.new
    subscribed = Queue.new

    [ 1, 2, 3 ].each do |id|
      subscriber = ActionCable::SubscriptionAdapter::SubscriberMap::BroadcastSubscriber.new do |broadcast|
        received << [ id, broadcast.decoded ]
      end
      map.add_subscriber("channel", subscriber, -> { subscribed << id })
    end
    map.add_subscriber("channel", ->(message) { received << message }, -> { subscribed << 4 })
    4.times { subscribed.pop(timeout: 5) }

    50.times { |n| map.broadcast("channel", n.to_s) }
    messages = Array.new(200) { received.pop(timeout: 5) }

    assert_equal (0...50).map(&:to_s).sort, messages.grep(String).sort
    assert_equal (0...50).flat_map { |n| [ [ 1, n ], [ 2, n ], [ 3, n ] ] }, messages.grep(Array)
  ensure
    executor&.shutdown
  end

  private
    def setup_subscription_map
      @subscription_map = ActionCable::SubscriptionAdapter::SubscriberMap.new
    end
end
