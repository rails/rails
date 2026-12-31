# frozen_string_literal: true

require "test_helper"
require "stubs/test_server"
require "active_support/core_ext/hash/indifferent_access"
require "active_support/core_ext/object/with"

class BaseTest < ActionCable::TestCase
  def setup
    @server = ActionCable::Server::Base.new
    @server.config.cable = { adapter: "async" }.with_indifferent_access
  end

  class FakeConnection
    def close
    end
  end

  test "#restart closes all open connections" do
    conn = FakeConnection.new
    @server.add_connection(conn)

    assert_called(conn, :close) do
      @server.restart
    end
  end

  class ClosableConnection
    def close(*); end
  end

  test "#restart clears the connections registry" do
    @server.add_connection(ClosableConnection.new)
    assert_equal 1, @server.connections.size

    @server.restart

    # remove_connection normally runs via the worker pool, which restart halts,
    # so the closed connections must be dropped here or they leak (e.g. on every
    # dev-mode code reload, which calls restart on the singleton server).
    assert_empty @server.connections
  end

  test "#disconnect disconnects the connections with the given identifiers" do
    connection_class = Class.new(ActionCable::Connection::Base) { identified_by :user_id }

    @server.config.with(connection_class: -> { connection_class }) do
      assert_called_with(@server, :broadcast, ["action_cable/1", { type: "disconnect", reconnect: true }]) do
        @server.disconnect(user_id: 1)
      end
    end
  end

  test "#each_connection iterates a snapshot so connections can be added during iteration" do
    beating = Class.new do
      def initialize(server)
        @server = server
      end

      def beat
        @server.add_connection(Object.new)
      end
    end.new(@server)

    @server.add_connection(beating)

    # A connection completing its handshake (add_connection) on a worker thread
    # while the 3s heartbeat iterates the live connections must not raise
    # "can't add a new key into hash during iteration".
    assert_nothing_raised do
      @server.each_connection(&:beat)
    end
  end

  test "#restart restarts the WebSocket server" do
    assert_called(@server.websocket_server, :restart) do
      @server.restart
    end
  end

  test "#restart shuts down pub/sub adapter" do
    assert_called(@server.pubsub, :shutdown) do
      @server.restart
    end
  end

  test "server configuration is available from ActionCable" do
    assert_same ActionCable::Configuration, ActionCable::Server::Configuration
    assert_instance_of ActionCable::Configuration, ActionCable::Server::Base.config
  end

  test "uses configured executor" do
    executor = []

    config = ActionCable::Configuration.new
    config.executor = -> (server) { executor.tap { _1 << server } }

    @server = ActionCable::Server::Base.new(config:)

    assert_same @server.executor, executor
    assert_same @server.executor[0], @server
  end

  test "uses configured websocket server" do
    ws_class = Data.define(:server) do
      def call(env) = [418, {}, ["It's tea time!"]]
    end

    config = ActionCable::Configuration.new
    config.websocket_server = -> (server) { ws_class.new(server) }

    @server = ActionCable::Server::Base.new(config:)

    assert_instance_of ws_class, @server.websocket_server
    assert_same @server.websocket_server.server, @server
    assert_equal 418, @server.call("PATH_INFO" => "/cable")[0]
  end

  test "answers the health check before the configured websocket server" do
    config = ActionCable::Configuration.new
    config.health_check_path = "/up"
    config.health_check_application = ->(env) { [200, {}, ["up"]] }
    config.websocket_server = ->(server) { ->(env) { [418, {}, []] } }

    @server = ActionCable::Server::Base.new(config:)

    assert_equal 200, @server.call("PATH_INFO" => "/up")[0]
    assert_equal 418, @server.call("PATH_INFO" => "/cable")[0]
  end

  test "#worker_pool is deprecated and delegates to the websocket server" do
    worker_pool = assert_deprecated(ActionCable.deprecator) { @server.worker_pool }
    assert_same @server.websocket_server.worker_pool, worker_pool
  end

  test "#event_loop is deprecated and delegates to the websocket server" do
    event_loop = assert_deprecated(ActionCable.deprecator) { @server.event_loop }
    assert_same @server.websocket_server.event_loop, event_loop
  end
end
