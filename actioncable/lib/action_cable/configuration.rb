# frozen_string_literal: true

require "rack"
require "active_support/core_ext/string/inflections"

module ActionCable
  # # Action Cable Configuration
  #
  # An instance of this configuration object is available via
  # ActionCable.server.config, which allows you to tweak Action Cable
  # configuration in a Rails config initializer.
  class Configuration
    attr_accessor :logger, :log_tags
    attr_accessor :connection_class, :worker_pool_size, :executor_pool_size
    attr_accessor :disable_request_forgery_protection, :allowed_request_origins, :allow_same_origin_as_host, :filter_parameters
    attr_accessor :cable, :url, :mount_path
    attr_accessor :precompile_assets
    attr_accessor :health_check_path, :health_check_application
    attr_writer :pubsub_adapter
    attr_accessor :executor, :websocket_server

    #: () -> void
    def initialize
      @log_tags = []

      @connection_class = -> { ActionCable::Connection::Base }
      @worker_pool_size = 4
      @executor_pool_size = 10

      @executor = ->(server) { ActionCable::Server::ThreadedExecutor.new(max_size: server.config.executor_pool_size, name: "streamer") }
      @websocket_server = ->(server) { ActionCable::Server::WebSocketServer.new(server) }

      @disable_request_forgery_protection = false
      @allow_same_origin_as_host = true
      @filter_parameters = []

      @health_check_application = ->(env) {
        [200, { Rack::CONTENT_TYPE => "text/html", "date" => Time.now.httpdate }, []]
      }
    end

    # Returns constant of subscription adapter specified in config/cable.yml or directly in the configuration.
    # If the adapter cannot be found, this will default to the Redis adapter. Also makes
    # sure proper dependencies are required.
    #
    #: () -> singleton(ActionCable::SubscriptionAdapter::Base)
    def pubsub_adapter
      # Provided explicitly in the configuration
      return @pubsub_adapter.constantize if @pubsub_adapter

      adapter = (cable.fetch("adapter") { "redis" })

      # Require the adapter itself and give useful feedback about
      #     1. Missing adapter gems and
      #     2. Adapter gems' missing dependencies.
      path_to_adapter = "action_cable/subscription_adapter/#{adapter}"
      begin
        require path_to_adapter
      rescue LoadError => e
        # We couldn't require the adapter itself. Raise an exception that points out
        # config typos and missing gems.
        if e.path == path_to_adapter
          # We can assume that a non-builtin adapter was specified, so it's either
          # misspelled or missing from Gemfile.
          raise e.class, "Could not load the '#{adapter}' Action Cable pubsub adapter. Ensure that the adapter is spelled correctly in config/cable.yml and that you've added the necessary adapter gem to your Gemfile.", e.backtrace

        # Bubbled up from the adapter require. Prefix the exception message with some
        # guidance about how to address it and reraise.
        else
          raise e.class, "Error loading the '#{adapter}' Action Cable pubsub adapter. Missing a gem it depends on? #{e.message}", e.backtrace
        end
      end

      adapter = adapter.camelize
      adapter = "PostgreSQL" if adapter == "Postgresql"
      "ActionCable::SubscriptionAdapter::#{adapter}".constantize
    end
  end
end
