# frozen_string_literal: true

require "test_helper"
require "stubs/test_server"
require "active_support/core_ext/object/json"

class ActionCable::Connection::MessageBufferTest < ActionCable::TestCase
  class Connection < ActionCable::Connection::Base
    attr_reader :log

    def initialize(*)
      super
      @log = Concurrent::Array.new
    end

    def dispatch_websocket_message(websocket_message)
      log << decode(websocket_message)["command"]
    end

    private
      def send_welcome_message
      end
  end

  setup do
    @server = TestServer.new
    @server.config.allowed_request_origins = %w( http://rubyonrails.com )
  end

  test "a message received while the buffer starts processing is not left in the buffer" do
    connection = open_connection
    buffer = connection.send(:message_buffer)
    read, resume = Concurrent::Event.new, Concurrent::Event.new
    worker, processed = nil, Concurrent::Event.new

    # The event loop sees the buffer is not processing yet, then waits until process!
    # ran, or until it waits for the event loop.
    buffer.define_singleton_method(:processing?) do
      super().tap do
        read.set
        resume.wait
      end
    end
    buffer.define_singleton_method(:process!) do
      worker = Thread.current
      super()
      processed.set
    end

    event_loop = Thread.new { connection.on_message({ command: "subscribe" }.to_json) }
    read.wait

    connection.on_open
    wait_for { processed.set? || worker&.stop? }
    resume.set
    event_loop.join
    wait_for { processed.set? }
    wait_for_executor @server.worker_pool.executor

    assert_equal %w[ subscribe ], connection.log, "left in the buffer: #{buffer.send(:buffered_messages).inspect}"
  end

  private
    def open_connection
      env = Rack::MockRequest.env_for "/test", "HTTP_CONNECTION" => "upgrade", "HTTP_UPGRADE" => "websocket",
        "HTTP_HOST" => "localhost", "HTTP_ORIGIN" => "http://rubyonrails.com",
        "HTTP_SEC_WEBSOCKET_VERSION" => "13", "HTTP_SEC_WEBSOCKET_KEY" => "dGhlIHNhbXBsZSBub25jZQ=="

      Connection.new(@server, env)
    end

    def wait_for(timeout: 2)
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
      until yield
        flunk "Timed out waiting" if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
        Thread.pass
      end
    end
end
