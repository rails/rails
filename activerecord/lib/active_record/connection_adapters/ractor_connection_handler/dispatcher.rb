# frozen_string_literal: true

module ActiveRecord
  module ConnectionAdapters
    class RactorConnectionHandler # :nodoc:
      # Runs operations of worker Ractors on the main Ractor.
      #
      # Each calling thread has its own thread on the main Ractor. An operation
      # may wait for something that only another caller can release, such as a
      # connection or a row lock, so callers must not share a thread.
      module Dispatcher # :nodoc:
        THREAD_KEY = :active_record_ractor_dispatcher_port
        private_constant :THREAD_KEY

        # The ports of a worker Ractor by the calling thread
        class Ports # :nodoc:
          def initialize
            @ports = {}.compare_by_identity
            @lock = Mutex.new
          end

          def add(thread, port)
            @lock.synchronize { @ports[thread] = port }
          end

          def stop_dead_threads
            @lock.synchronize do
              @ports.delete_if do |thread, port|
                port << :stop unless alive = thread.alive?
                !alive
              end
            end
          end
        end

        class << self
          # Returns the result of `operation`, or an ErrorResponse. The operation
          # must be shareable.
          def run(operation)
            port = Thread.current.thread_variable_get(THREAD_KEY) || start
            reply_port = Ractor::Port.new
            begin
              port << [operation, reply_port].freeze
              reply_port.receive
            ensure
              reply_port.close
            end
          end

          # Starts a thread on the main Ractor and returns the port it serves.
          def serve
            port = Ractor::Port.new
            Thread.new do
              Thread.current.name = "ActiveRecord Ractor dispatcher"
              loop do
                operation, reply_port = port.receive
                # Anything but an operation says that the caller is gone: `:stop`,
                # or what `Ractor#monitor` sends when the Ractor terminates, which
                # is `:exited` on Ruby 4.0 and `[ractor, :exited]` since Ruby 4.1.
                break unless operation.is_a?(Proc)
                perform(operation, reply_port)
              end
              port.close
              Proxy.release_abandoned_connections
            end
            port
          end

          private
            def start
              ports = Ractor.store_if_absent(:active_record_ractor_dispatcher_ports) { Ports.new }
              ports.stop_dead_threads

              port = ActiveSupport::Ractors.on_main { Dispatcher.serve }
              Ractor.current.monitor(port)
              ports.add(Thread.current, port)
              Thread.current.thread_variable_set(THREAD_KEY, port)
              port
            end

            def perform(operation, reply_port)
              reply_port << operation.call
            rescue Ractor::ClosedError
              # The caller was interrupted and no longer waits for the result.
            rescue Exception => error
              begin
                reply_port << Proxy::ErrorResponse.new(error)
              rescue Ractor::ClosedError
              end
            end
        end
      end
    end
  end
end
