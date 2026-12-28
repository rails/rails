# frozen_string_literal: true

require "monitor"

module ActiveRecord
  module ConnectionAdapters
    class ConnectionPool
      # Active Record Connection Pool \Queue
      # ====================================
      #
      # Threadsafe, fair, LIFO queue.  Meant to be used by ConnectionPool
      # with which it shares a Monitor.
      class Queue
        #: (?(Monitor | MonitorMixin)) -> void
        def initialize(lock = Monitor.new)
          @lock = lock
          @cond = @lock.new_cond
          @num_waiting = 0
          @queue = []
        end

        # Test if any threads are currently waiting on the queue.
        #
        #: () -> bool
        def any_waiting?
          synchronize do
            @num_waiting > 0
          end
        end

        # Returns the number of threads currently waiting on this
        # queue.
        #
        #: () -> Integer
        def num_waiting
          synchronize do
            @num_waiting
          end
        end

        # Add `element` to the queue.  Never blocks.
        def add(element)
          synchronize do
            @queue.push element
            @cond.signal
          end
        end

        # Add `element` to the back of the queue.  Never blocks.
        def add_back(element)
          synchronize do
            @queue.unshift element
            @cond.signal
          end
        end

        # If `element` is in the queue, remove and return it, or `nil`.
        def delete(element)
          synchronize do
            @queue.delete(element)
          end
        end

        # Wake up every thread waiting on the queue, without adding an element.
        # Each one goes back to waiting, unless the block it gave to #poll
        # returns true.
        #
        #: () -> void
        def wake_all
          synchronize do
            @cond.broadcast
          end
        end

        # Remove all elements from the queue.
        #
        #: () -> void
        def clear
          synchronize do
            @queue.clear
          end
        end

        # Number of elements in the queue.
        #
        #: () -> Integer
        def size
          synchronize do
            @queue.size
          end
        end

        # Remove the head of the queue.
        #
        # If `timeout` is not given, remove and return the head of the
        # queue if the number of available elements is strictly
        # greater than the number of threads currently waiting (that
        # is, don't jump ahead in line).  Otherwise, return `nil`.
        #
        # If `timeout` is given, block if there is no element
        # available, waiting up to `timeout` seconds for an element to
        # become available.
        #
        # If a block is given as well, a waiting thread that is woken up while
        # no element is available calls it, and stops waiting and returns
        # `nil` when the block returns true.
        #
        # Raises:
        #
        # - ActiveRecord::ConnectionTimeoutError if `timeout` is given and no element
        #
        # becomes available within `timeout` seconds,
        def poll(timeout = nil, &block)
          synchronize { internal_poll(timeout, &block) }
        end

        private
          def internal_poll(timeout, &block)
            no_wait_poll || (timeout && wait_poll(timeout, &block))
          end

          def synchronize(&block)
            @lock.synchronize(&block)
          end

          # Test if the queue currently contains any elements.
          def any?
            !@queue.empty?
          end

          # A thread can remove an element from the queue without
          # waiting if and only if the number of currently available
          # connections is strictly greater than the number of waiting
          # threads.
          def can_remove_no_wait?
            @queue.size > @num_waiting
          end

          # Removes and returns the head of the queue if possible, or `nil`.
          def remove
            @queue.pop
          end

          # Remove and return the head of the queue if the number of
          # available elements is strictly greater than the number of
          # threads currently waiting.  Otherwise, return `nil`.
          def no_wait_poll
            remove if can_remove_no_wait?
          end

          # Waits on the queue up to `timeout` seconds, then removes and
          # returns the head of the queue.
          def wait_poll(timeout)
            @num_waiting += 1

            t0 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
            elapsed = 0
            loop do
              @cond.wait(timeout - elapsed)

              return remove if any?
              return if block_given? && yield

              elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - t0
              if elapsed >= timeout
                msg = "could not obtain a connection from the pool within %0.3f seconds (waited %0.3f seconds); all pooled connections were in use" %
                  [timeout, elapsed]
                raise ConnectionTimeoutError, msg
              end
            end
          ensure
            @num_waiting -= 1
          end
      end

      # Adds the ability to turn a basic fair FIFO queue into one
      # biased to some thread.
      module BiasableQueue # :nodoc:
        class BiasedConditionVariable # :nodoc:
          # semantics of condition variables guarantee that `broadcast`, `broadcast_on_biased`,
          # `signal` and `wait` methods are only called while holding a lock
          def initialize(lock, other_cond, preferred_thread)
            @real_cond = lock.new_cond
            @other_cond = other_cond
            @preferred_thread = preferred_thread
            @num_waiting_on_real_cond = 0
            @signals = 0
          end

          def broadcast
            broadcast_on_biased
            @other_cond.broadcast
          end

          def broadcast_on_biased
            @num_waiting_on_real_cond = 0
            @signals = 0
            @real_cond.broadcast
          end

          def signal
            if @num_waiting_on_real_cond > 0
              @num_waiting_on_real_cond -= 1
              @signals += 1
              @real_cond
            else
              @other_cond
            end.signal
          end

          def wait(timeout)
            if ActiveSupport::IsolatedExecutionState.context == @preferred_thread
              @num_waiting_on_real_cond += 1
              begin
                @real_cond.wait(timeout)
              ensure
                # A wait that timed out was not signalled: stop counting it, or
                # the next signal goes to nobody.
                if @signals > 0
                  @signals -= 1
                else
                  @num_waiting_on_real_cond -= 1 if @num_waiting_on_real_cond > 0
                end
              end
            else
              @other_cond.wait(timeout)
            end
          end
        end

        def with_a_bias_for(thread)
          previous_cond = nil
          new_cond      = nil
          synchronize do
            previous_cond = @cond
            @cond = new_cond = BiasedConditionVariable.new(@lock, @cond, thread)
          end
          yield
        ensure
          synchronize do
            @cond = previous_cond if previous_cond
            new_cond.broadcast_on_biased if new_cond # wake up any remaining sleepers
          end
        end
      end

      # Connections must be leased while holding the main pool mutex. This is
      # an internal subclass that also `.leases` returned connections while
      # still in queue's critical section (queue synchronizes with the same
      # `@lock` as the main pool) so that a returned connection is already
      # leased and there is no need to re-enter synchronized block.
      class ConnectionLeasingQueue < Queue # :nodoc:
        include BiasableQueue

        private
          def internal_poll(timeout, &block)
            conn = super
            conn.lease if conn
            conn
          end
      end
    end
  end
end
