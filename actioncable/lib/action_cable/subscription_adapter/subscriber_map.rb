# frozen_string_literal: true

require "concurrent/executor/serialized_execution"
require "concurrent/map"

module ActionCable
  module SubscriptionAdapter
    class SubscriberMap
      # A broadcast payload shared by the BroadcastSubscriber instances of a channel.
      # It caches the encoded cable message per channel identifier, so the payload is
      # decoded and re-encoded once per identifier rather than once per subscriber.
      # Every other subscriber gets the payload String.
      class Broadcast # :nodoc:
        def initialize(payload)
          @payload = payload
          @encoded = Concurrent::Map.new
        end

        def decoded
          @decoded = ActiveSupport::JSON.decode(@payload) unless defined?(@decoded)
          @decoded
        end

        def encoded_for(identifier)
          @encoded.compute_if_absent(identifier) do
            ActiveSupport::JSON.encode({ identifier: identifier, message: decoded })
          end
        end
      end

      # A subscriber that takes a Broadcast instead of the payload String. It still
      # accepts a String, as adapters that don't use SubscriberMap call it with one.
      class BroadcastSubscriber # :nodoc:
        def initialize(&block)
          @block = block
        end

        def call(message)
          message = Broadcast.new(message) if message.is_a?(String)
          @block.call(message)
        end
      end

      def initialize
        @subscribers = {}
        @sync = Mutex.new
      end

      def add_subscriber(channel, subscriber, on_success)
        @sync.synchronize do
          if subscribers = @subscribers[channel]
            @subscribers[channel] = append_subscriber(subscribers, subscriber)
            on_success.call if on_success
          else
            @subscribers[channel] = [subscriber]
            begin
              add_channel channel, on_success
            rescue Exception
              # The channel was not added, so forget its only subscriber. The
              # next subscriber to the channel then adds it again.
              @subscribers.delete channel
              raise
            end
          end
        end
      end

      def remove_subscriber(channel, subscriber)
        @sync.synchronize do
          subscribers = @subscribers[channel]
          return unless subscribers&.delete(subscriber)

          if subscribers.empty?
            @subscribers.delete channel
            remove_channel channel
          end
        end
      end

      def broadcast(channel, message)
        list = @sync.synchronize do
          subscribers = @subscribers[channel]
          return unless subscribers
          subscribers.is_a?(Hash) ? subscribers.keys : subscribers.dup
        end

        invoke_subscribers(list, message)
      end

      def invoke_subscribers(subscribers, message)
        shared_broadcast = nil

        subscribers.each do |subscriber|
          if subscriber.is_a?(BroadcastSubscriber)
            invoke_callback(subscriber, shared_broadcast ||= Broadcast.new(message))
          else
            invoke_callback(subscriber, message)
          end
        end
      end

      def add_channel(channel, on_success)
        on_success.call if on_success
      end

      def remove_channel(channel)
      end

      def invoke_callback(callback, message)
        callback.call message
      end

      class Async < self
        def initialize(executor)
          @executor = executor
          # The executor runs tasks on several threads, so tasks posted one after
          # the other can run out of order. Subscribers must be added and removed in
          # the order they were requested, or an unsubscribe that runs first is lost
          # and the subscriber added after it is never removed.
          @serial_execution = Concurrent::SerializedExecution.new
          @broadcast_execution = Concurrent::SerializedExecution.new
          super()
        end

        def add_subscriber(*)
          @serial_execution.post(@executor) { super }
        end

        def remove_subscriber(*)
          @serial_execution.post(@executor) { super }
        end

        def invoke_callback(*)
          @executor.post { super }
        end

        # Broadcast subscribers only write a message to a socket's buffer, and log
        # their errors. One task for all of them needs fewer thread switches than
        # one task for each, and delivers the broadcasts in order.
        def invoke_subscribers(subscribers, message)
          broadcast_subscribers, subscribers = subscribers.partition { |subscriber| subscriber.is_a?(BroadcastSubscriber) }

          @broadcast_execution.post(@executor) do
            broadcast = Broadcast.new(message)
            broadcast_subscribers.each { |subscriber| subscriber.call(broadcast) }
          end if broadcast_subscribers.any?

          super
        end
      end

      private
        def append_subscriber(subscribers, subscriber)
          # A channel with more than one subscriber keeps them as the keys of a
          # Hash, so removing one doesn't scan the whole channel under @sync. A
          # subscriber that can't be a key, or that is added twice, turns it back
          # into an Array, which keeps the order and the repeated deliveries.
          if subscribers.is_a?(Hash)
            if indexable?(subscriber) && !subscribers.key?(subscriber)
              subscribers[subscriber] = true
              subscribers
            else
              subscribers.keys << subscriber
            end
          elsif subscribers.size == 1 && indexable?(subscribers.first)
            append_subscriber({ subscribers.first => true }, subscriber)
          else
            subscribers << subscriber
          end
        end

        def indexable?(subscriber)
          # Array#delete compares subscribers with ==. A Hash finds Procs and
          # BroadcastSubscribers the same way, while a custom callable may define
          # == without a matching hash, or change its hash when it handles a message.
          subscriber.instance_of?(Proc) || subscriber.instance_of?(BroadcastSubscriber)
        end
    end
  end
end
