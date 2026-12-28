# frozen_string_literal: true

require "active_support/core_ext/module/attribute_accessors"
require "active_support/testing/parallelization/test_distributor"
require "active_support/testing/parallelization/thread_pool_executor"

module ActiveSupport
  module Testing
    class Parallelization # :nodoc:
      # Process parallelization runs over DRb, so the server and worker (and
      # DRb) load only when it starts.
      autoload :Server, "active_support/testing/parallelization/server"
      autoload :Worker, "active_support/testing/parallelization/worker"

      @@before_fork_hooks = []

      def self.before_fork_hook(&blk)
        @@before_fork_hooks << blk
      end

      cattr_reader :before_fork_hooks

      @@after_fork_hooks = []

      def self.after_fork_hook(&blk)
        @@after_fork_hooks << blk
      end

      cattr_reader :after_fork_hooks

      # Run once in each worker, with the worker number, before the worker exits.
      @@run_cleanup_hooks = []

      def self.run_cleanup_hook(&blk)
        @@run_cleanup_hooks << blk
      end

      cattr_reader :run_cleanup_hooks

      # Run once in the parent process, after every worker has exited.
      @@shutdown_hooks = []

      def self.shutdown_hook(&blk)
        @@shutdown_hooks << blk
      end

      cattr_reader :shutdown_hooks

      def initialize(worker_count, work_stealing: false)
        @worker_count = worker_count

        distributor = (work_stealing ? RoundRobinWorkStealingDistributor : RoundRobinDistributor).new \
          worker_count: worker_count

        @queue_server = Server.new(distributor: distributor)
        @worker_pool = []
        @url = DRb.start_service("drbunix:", @queue_server).uri
      end

      def before_fork
        Parallelization.before_fork_hooks.each(&:call)
      end

      def start
        before_fork
        @worker_pool = @worker_count.times.map do |number|
          worker = Worker.new(number, @url)
          pid = worker.start

          # Register the worker from its fork, not only once it calls
          # start_worker itself: a worker that dies before that call would
          # otherwise be unknown to the server, which then waits forever for
          # the tests in its queue. The worker may have called start_worker,
          # or died, by now, so this registration is idempotent, and a dead
          # pid is reaped while the server waits.
          @queue_server.start_worker(worker.id, pid)
          pid
        end
      end

      def <<(work)
        @queue_server << work
      end

      def size
        @worker_count
      end

      def shutdown
        dead_worker_pids = @worker_pool.select do |pid|
          @queue_server.reap_worker(pid, Process::WNOHANG)
        end
        @queue_server.remove_dead_workers(dead_worker_pids)

        begin
          @queue_server.shutdown
          @worker_pool.each do |pid|
            @queue_server.reap_worker(pid)
          end

          # A worker that exits with a non-zero status failed after its
          # last result was recorded, without reporting why: an exception
          # that is not a StandardError in its parallelize_teardown hooks,
          # exit!, or a crash. Fail the run instead of passing silently.
          @worker_pool.each_with_index do |pid, number|
            report_failed_exit(number, @queue_server.worker_exit_status(pid))
          end

          # All workers have exited by now, so every cleanup failure has
          # been reported. Record them before the run is reported.
          @queue_server.record_worker_errors
        ensure
          DRb.stop_service

          Parallelization.shutdown_hooks.each(&:call)
        end
      end

      private
        def report_failed_exit(worker_number, status)
          return if status.nil? || status.success?

          error = RuntimeError.new("worker exited unexpectedly (#{status})")
          error.set_backtrace([""])
          @queue_server.report_worker_error(worker_number, error)
        end
    end
  end
end
