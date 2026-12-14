# frozen_string_literal: true

require "concurrent/executor/serialized_execution"
require "concurrent/map"

module ActionCable
  module SubscriptionAdapter
    class SubscriberMap
      # A broadcast payload shared by the fastlane subscribers of a channel. It caches
      # the encoded cable message per channel identifier, so the payload is decoded
      # and re-encoded once per identifier rather than once per subscriber. Only
      # FastlaneSubscriber instances receive it; every other subscriber gets the
      # payload String.
      class Message # :nodoc:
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

      # A subscriber that takes a Message instead of the payload String. It still
      # accepts a String, as adapters that don't use SubscriberMap call it with one.
      class FastlaneSubscriber # :nodoc:
        def initialize(&block)
          @block = block
        end

        def call(message)
          message = Message.new(message) if message.is_a?(String)
          @block.call(message)
        end
      end

      def initialize
        @subscribers = Hash.new { |h, k| h[k] = [] }
        @sync = Mutex.new
      end

      def add_subscriber(channel, subscriber, on_success)
        @sync.synchronize do
          new_channel = !@subscribers.key?(channel)

          @subscribers[channel] << subscriber

          if new_channel
            begin
              add_channel channel, on_success
            rescue Exception
              # The channel was not added, so forget its only subscriber. The
              # next subscriber to the channel then adds it again.
              @subscribers.delete channel
              raise
            end
          elsif on_success
            on_success.call
          end
        end
      end

      def remove_subscriber(channel, subscriber)
        @sync.synchronize do
          return if !@subscribers.key?(channel)
          return unless @subscribers[channel].delete(subscriber)

          if @subscribers[channel].empty?
            @subscribers.delete channel
            remove_channel channel
          end
        end
      end

      def broadcast(channel, message)
        list = @sync.synchronize do
          return if !@subscribers.key?(channel)
          @subscribers[channel].dup
        end

        fastlane_message = nil

        list.each do |subscriber|
          if subscriber.is_a?(FastlaneSubscriber)
            invoke_callback(subscriber, fastlane_message ||= Message.new(message))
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
      end
    end
  end
end
