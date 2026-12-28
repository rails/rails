# frozen_string_literal: true

module ActionCable
  module SubscriptionAdapter
    class Base
      delegate :logger, to: :config

      #: (ActionCable::Server::Base) -> void
      def initialize(server)
        @executor = server.executor
        @config = server.config
      end

      def broadcast(channel, payload)
        raise NotImplementedError
      end

      def subscribe(channel, message_callback, success_callback = nil)
        raise NotImplementedError
      end

      def unsubscribe(channel, message_callback)
        raise NotImplementedError
      end

      def shutdown
        raise NotImplementedError
      end

      def identifier
        config.cable[:id] = "ActionCable-PID-#{$$}" unless config.cable.key?(:id)
        config.cable[:id]
      end

      private
        attr_reader :executor, :config
    end
  end
end
