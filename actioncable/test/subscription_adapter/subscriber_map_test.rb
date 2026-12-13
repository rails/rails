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

  private
    def setup_subscription_map
      @subscription_map = ActionCable::SubscriptionAdapter::SubscriberMap.new
    end
end
