# frozen_string_literal: true

module ActiveSupport
  module Concurrency
    class ThreadMonitor # :nodoc:
      EXCEPTION_NEVER = { Exception => :never }.freeze
      private_constant :EXCEPTION_NEVER

      def initialize
        @owner = nil
        @count = 0
        @mutex = Mutex.new
      end

      # Entering and exiting are masked, so an interrupt cannot leave the
      # monitor held or its count wrong. The block runs under the caller's
      # mask: a caller that masked interrupts keeps them masked inside.
      def synchronize
        entered = false

        begin
          Thread.handle_interrupt(EXCEPTION_NEVER) do
            mon_enter
            entered = true
          end

          yield
        ensure
          begin
            Thread.handle_interrupt(EXCEPTION_NEVER) do
              if entered
                mon_exit
                entered = false
              end
            end
          rescue Exception
            # Interrupted before the exit was masked.
            Thread.handle_interrupt(EXCEPTION_NEVER) { mon_exit if entered }
            raise
          end
        end
      end

      private
        def mon_try_enter
          if @owner != Thread.current
            return false unless @mutex.try_lock
            @owner = Thread.current
          end
          @count += 1
        end

        def mon_enter
          @mutex.lock if @owner != Thread.current
          @owner = Thread.current
          @count += 1
        end

        def mon_exit
          unless @owner == Thread.current
            raise ThreadError, "current thread not owner"
          end

          @count -= 1
          return unless @count == 0
          @owner = nil
          @mutex.unlock
        end
    end
  end
end
