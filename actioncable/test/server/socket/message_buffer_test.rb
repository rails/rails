# frozen_string_literal: true

require "test_helper"
require "stubs/test_server"
require "active_support/core_ext/object/json"

class ActionCable::Server::Socket::MessageBufferTest < ActionCable::TestCase
  class Connection
    attr_reader :log

    def initialize(_server, _socket)
      @log = Concurrent::Array.new
    end

    def handle_open
    end

    def handle_incoming(payload)
      log << payload["command"]
    end
  end

  setup do
    @server = TestServer.new
    @server.config.allowed_request_origins = %w( http://rubyonrails.com )
    @server.config.connection_class = -> { Connection }
  end

  test "a message received while the buffered messages are processed runs after them" do
    socket = open_socket
    buffer = socket.send(:message_buffer)
    buffer.append({ command: "unsubscribe" }.to_json)

    # The event loop receives a message after process! marked the buffer as processing,
    # but before it handled the buffered message.
    event_loop = nil
    buffer.send(:buffered_messages).define_singleton_method(:shift) do
      event_loop ||= Thread.new { socket.on_message({ command: "subscribe" }.to_json) }
      Thread.pass until event_loop.stop?
      super()
    end

    socket.process
    wait_for { event_loop&.join(0) }
    wait_for_async

    assert_equal %w[ unsubscribe subscribe ], socket.connection.log
  end

  test "a message received while the buffer starts processing is not left in the buffer" do
    socket = open_socket
    buffer = socket.send(:message_buffer)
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

    event_loop = Thread.new { socket.on_message({ command: "subscribe" }.to_json) }
    read.wait

    socket.process
    wait_for { processed.set? || worker&.stop? }
    resume.set
    event_loop.join
    wait_for { processed.set? }
    wait_for_async

    assert_equal %w[ subscribe ], socket.connection.log
  end

  private
    def open_socket
      env = Rack::MockRequest.env_for "/test", "HTTP_CONNECTION" => "upgrade", "HTTP_UPGRADE" => "websocket",
        "HTTP_HOST" => "localhost", "HTTP_ORIGIN" => "http://rubyonrails.com",
        "HTTP_SEC_WEBSOCKET_VERSION" => "13", "HTTP_SEC_WEBSOCKET_KEY" => "dGhlIHNhbXBsZSBub25jZQ=="

      ActionCable::Server::Socket.new(@server.websocket_server, env)
    end
end
