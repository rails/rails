# frozen_string_literal: true

require "test_helper"

class SubscriberMapTest < ActionCable::TestCase
  test "a subscriber stays registered when adding its channel raises" do
    setup_subscription_map
    received = []

    @subscription_map.stub(:add_channel, proc { raise IOError, "connection lost" }) do
      assert_raises(IOError) do
        @subscription_map.add_subscriber("channel", ->(message) { received << message }, nil)
      end
    end

    @subscription_map.broadcast("channel", "message after reconnect")

    assert_equal ["message after reconnect"], received
  end

  test "broadcast should not change subscribers" do
    setup_subscription_map
    origin = @subscription_map.instance_variable_get(:@subscribers).dup

    @subscription_map.broadcast("not_exist_channel", "")

    assert_equal origin, @subscription_map.instance_variable_get(:@subscribers)
  end

  private
    def setup_subscription_map
      @subscription_map = ActionCable::SubscriptionAdapter::SubscriberMap.new
    end
end
