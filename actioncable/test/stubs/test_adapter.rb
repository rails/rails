# frozen_string_literal: true

class SuccessAdapter < ActionCable::SubscriptionAdapter::Base
  attr_reader :subscriber_map
  attr_accessor :unsubscribe_latency

  def initialize(...)
    super
    @subscriber_map_mutex = Mutex.new
    @subscriber_map = Hash.new { |h, k| h[k] = [] }
    @unsubscribe_latency = nil
  end

  def broadcast(channel, payload)
  end

  def subscribe(channel, callback, success_callback = nil)
    @subscriber_map_mutex.synchronize { subscriber_map[channel] << callback }
    @@subscribe_called = { channel: channel, callback: callback, success_callback: success_callback }
    success_callback&.call
  end

  def unsubscribe(channel, callback)
    sleep @unsubscribe_latency if @unsubscribe_latency
    @subscriber_map_mutex.synchronize do
      callbacks = subscriber_map[channel]
      callbacks.delete(callback)
      subscriber_map.delete(channel) if callbacks.empty?
    end
    @@unsubscribe_called = { channel: channel, callback: callback }
  end
end
