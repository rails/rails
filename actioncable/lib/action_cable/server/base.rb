# frozen_string_literal: true

require "concurrent/executor/thread_pool_executor"
require "concurrent/timer_task"
require "monitor"

module ActionCable
  module Server
    # # Action Cable Server Base
    #
    # A singleton ActionCable::Server instance is available via ActionCable.server.
    # It acts as an entry point to an Action Cable application providing access to the underlying
    # WebSocket server implementation, the RemoteConnections object, which is used for
    # finding and disconnecting connections across all servers, and the pubsub adapter
    # used for broadcasting. See Broadcasting for more information.
    class Base
      include ActionCable::Server::Broadcasting
      include ActionCable::Server::Connections

      cattr_accessor :config, instance_accessor: false, default: ActionCable::Server::Configuration.new

      attr_reader :config

      def self.logger; config.logger; end
      delegate :logger, to: :config

      attr_reader :mutex

      #: (?config: ActionCable::Configuration) -> void
      def initialize(config: self.class.config)
        @config = config
        @mutex = Monitor.new
        @remote_connections = @websocket_server = @executor = @pubsub = nil
      end

      # Called by Rack to set up the server.
      #
      #: (Hash[String, top]) -> [ Integer, Hash[String, top], top ]
      def call(env)
        return config.health_check_application.call(env) if env["PATH_INFO"] == config.health_check_path
        websocket_server.call(env)
      end

      # Disconnect all the connections identified by `identifiers` on this server or
      # any others via RemoteConnections.
      #
      #: (Hash[Symbol, top]) -> void
      def disconnect(identifiers)
        remote_connections.where(identifiers).disconnect
      end

      def restart
        each_connection do |connection|
          connection.close(reason: ActionCable::INTERNAL[:disconnect_reasons][:server_restart])
        end

        @mutex.synchronize do
          # Drop the closed connections. remove_connection normally runs on the
          # worker pool, which we halt below, so the entries would otherwise leak.
          connections_map.clear

          @websocket_server.try(:restart)

          # Shutdown the pub/sub adapter before the executor: its listener posts
          # broadcasts and confirmations to the executor until it ends, and a
          # post to an executor that was shut down raises in the listener's
          # thread, which re-raises it in the main thread.
          @pubsub.shutdown if @pubsub
          @pubsub = nil

          # Shutdown the executor
          @executor.shutdown if @executor
          @executor = nil
        end
      end

      # Gateway to RemoteConnections. See that class for details.
      #
      #: () -> ActionCable::RemoteConnections
      def remote_connections
        @remote_connections || @mutex.synchronize { @remote_connections ||= RemoteConnections.new(self) }
      end

      # The WebSocket server handles the WebSocket connections of the mounted Rack
      # endpoint. See WebSocketServer for the default implementation, and
      # `config.action_cable.websocket_server` to replace it.
      def websocket_server
        @websocket_server || @mutex.synchronize { @websocket_server ||= config.websocket_server.call(self) }
      end

      def event_loop
        ActionCable.deprecator.warn(<<~MSG.squish)
          `ActionCable.server.event_loop` is deprecated and will be removed in Rails 8.3.
          Use `ActionCable.server.websocket_server.event_loop` instead.
        MSG
        websocket_server.event_loop
      end

      def worker_pool
        ActionCable.deprecator.warn(<<~MSG.squish)
          `ActionCable.server.worker_pool` is deprecated and will be removed in Rails 8.3.
          Use `ActionCable.server.websocket_server.worker_pool` instead.
        MSG
        websocket_server.worker_pool
      end

      # Executor is used by various actions within Action Cable (e.g., pub/sub operations) to run code asynchronously.
      def executor
        @executor || @mutex.synchronize { @executor ||= config.executor.call(self) }
      end

      # Adapter used for all streams/broadcasting.
      #
      #: () -> ActionCable::SubscriptionAdapter::Base
      def pubsub
        @pubsub || (executor && @mutex.synchronize { @pubsub ||= config.pubsub_adapter.new(self) })
      end

      # All of the identifiers applied to the connection class associated with this
      # server.
      #
      #: () -> Set[Symbol]
      def connection_identifiers
        config.connection_class.call.identifiers
      end

      # Tags are declared in the server but computed in the connection. This allows us per-connection tailored tags.
      # You can pass request object either directly or via block to lazily evaluate it.
      def new_tagged_logger(request = nil, &block)
        TaggedLoggerProxy.new logger,
          tags: config.log_tags.map { |tag| tag.respond_to?(:call) ? tag.call(request ||= block.call) : tag.to_s.camelize }
      end

      # Check if the request origin is allowed to connect to the Action Cable server.
      #
      #: (Hash[String, top]) -> bool
      def allow_request_origin?(env)
        return true if config.disable_request_forgery_protection

        request = ActionDispatch::Request.new(env)
        proto = request.ssl? ? "https" : "http"
        if config.allow_same_origin_as_host && env["HTTP_ORIGIN"] == "#{proto}://#{request.host_with_port}"
          true
        elsif Array(config.allowed_request_origins).any? { |allowed_origin|  allowed_origin === env["HTTP_ORIGIN"] }
          true
        else
          logger.error("Request origin not allowed: #{env['HTTP_ORIGIN']}")
          false
        end
      end
    end

    ActiveSupport.run_load_hooks(:action_cable, Base.config)
  end
end
