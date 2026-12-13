# frozen_string_literal: true

require "test_helper"

class SubscriberMapTest < ActionCable::TestCase
  test "broadcast should not change subscribers" do
    setup_subscription_map
    origin = @subscription_map.instance_variable_get(:@subscribers).dup

    @subscription_map.broadcast("not_exist_channel", "")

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

  private
    def setup_subscription_map
      @subscription_map = ActionCable::SubscriptionAdapter::SubscriberMap.new
    end
end
