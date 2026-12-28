# frozen_string_literal: true

require "rack/body_proxy"

module ActionDispatch
  module SystemTesting
    # Counts the responses the application server is still working on.
    #
    # Capybara stops counting a request as pending once the application has
    # returned its response, but a streaming body, like the one of an
    # ActionController::Live action, keeps running application code until it is
    # closed. A test waits for those too before it lets go of its database
    # connection.
    class PendingResponses # :nodoc:
      TIMEOUT = 60

      @pending = {}
      @lock = Monitor.new
      @idle = @lock.new_cond

      class << self
        def start(response, path)
          @lock.synchronize { @pending[response] = path }
        end

        def finish(response)
          @lock.synchronize do
            @pending.delete(response)
            @idle.broadcast if @pending.empty?
          end
        end

        def any?
          @lock.synchronize { @pending.any? }
        end

        # Raises when a response is still pending after +timeout+ seconds. It
        # forgets that response, so that the tests that follow do not wait for
        # it again.
        def wait(timeout = self::TIMEOUT)
          deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
          @lock.synchronize do
            while @pending.any?
              remaining = deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC)
              if remaining <= 0
                paths = @pending.values
                @pending.clear
                raise "Responses did not finish in #{timeout} seconds: #{paths.join(", ")}"
              end
              @idle.wait(remaining)
            end
          end
        end
      end

      def initialize(app)
        @app = app
      end

      def call(env)
        token = Object.new
        self.class.start(token, env["PATH_INFO"])
        finish = -> { self.class.finish(token) }

        # Registered before the application runs, so it is called after the
        # callbacks of the middleware below, like ActionDispatch::Executor.
        if response_finished = env["rack.response_finished"]
          response_finished << proc { finish.call }
        end

        begin
          response = @app.call(env)

          if hijacked?(env, response)
            # A hijacked connection may never close its body.
            finish.call
          elsif !response_finished
            response << ::Rack::BodyProxy.new(response.pop, &finish)
          end
          returned = true
          response
        ensure
          finish.call if !returned && !response_finished
        end
      end

      private
        def hijacked?(env, response)
          env["rack.hijack_io"] || response[0] == 101 || response[1]&.key?("rack.hijack")
        end
    end
  end
end
