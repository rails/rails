# frozen_string_literal: true

require "drb"
require "drb/unix" unless Gem.win_platform?
require "concurrent/array"

module ActiveSupport
  module Testing
    class Parallelization # :nodoc:
      PrerecordResultClass = Struct.new(:name)

      class Server
        include DRb::DRbUndumped
        #: (distributor: ActiveSupport::Testing::Parallelization::TestDistributor) -> void
        def initialize(distributor:)
          @distributor = distributor
          @worker_pids = Concurrent::Map.new
          @worker_exit_statuses = Concurrent::Map.new
          @in_flight = Concurrent::Map.new
          @worker_errors = Concurrent::Array.new
          @reporter = nil
          @worker_died = false
          @progress = Queue.new
        end

        def record(reporter, result)
          @reporter = reporter

          raise DRb::DRbConnError if result.is_a?(DRb::DRbUnknown)

          @in_flight.delete([result.klass, result.name])

          reporter.synchronize do
            reporter.prerecord(PrerecordResultClass.new(result.klass), result.name)
            reporter.record(result)
          end
        end

        def <<(o)
          o[2] = DRbObject.new(o[2]) if o
          @distributor.add_test(o)
        end

        def pop(worker_id)
          if test = @distributor.take(worker_id: worker_id)
            @in_flight[[test[0].to_s, test[1]]] = test
            @progress << true unless @distributor.pending?
          end

          test
        end

        def start_worker(worker_id, worker_pid)
          # A worker is active while it has a pid here. Parallelization#start
          # also registers each worker it forks, which can race with the
          # worker's own calls, so each of these is a single write.
          @worker_pids[worker_id] = worker_pid
        end

        def stop_worker(worker_id)
          @worker_pids.delete(worker_id)
          @progress << true
        end

        # Records an error raised by a worker's parallelize_teardown hooks.
        # The error is reported as a failed result by #record_worker_errors,
        # so the test run fails instead of passing silently.
        def report_worker_error(worker_number, error)
          raise DRb::DRbConnError if error.is_a?(DRb::DRbUnknown)

          @worker_errors << [worker_number, error]
          nil
        end

        # Records each worker cleanup failure as a failed result, so the
        # run is reported as failed. If no test result was ever recorded
        # there is no reporter to record the failures with, so raise
        # instead: the run must not pass silently.
        def record_worker_errors
          # Must be called after all workers have exited (see
          # Parallelization#shutdown): a worker that has not finished its
          # cleanup yet may still report an error.
          return if @worker_errors.empty?

          if @reporter.nil?
            failures = @worker_errors.map { |worker_number, error|
              "worker #{worker_number}: #{error.class}: #{error.message}"
            }.join("; ")
            raise "parallelize_teardown failed (#{failures})"
          end

          @worker_errors.each do |(worker_number, error)|
            result = Minitest::Result.new("parallelize_teardown")
            result.klass = "Parallelization worker #{worker_number}"
            result.time = 0
            # Rails::TestUnitReporter builds its rerun snippet from the
            # result's source location, so give these synthetic results one
            # instead of leaving it nil (see Minitest::Result.from).
            result.source_location = ["unknown", -1]
            result.failures << Minitest::UnexpectedError.new(error)
            @reporter.synchronize do
              @reporter.prerecord(PrerecordResultClass.new(result.klass), result.name)
              @reporter.record(result)
            end
          end
        end

        # Waits for the worker process +pid+ (without blocking when +flags+ is
        # Process::WNOHANG) and returns whether it has exited. Every worker
        # is reaped here, so its exit status is kept for #worker_exit_status
        # whichever wait reaps it first.
        def reap_worker(pid, flags = 0)
          return true if @worker_exit_statuses.key?(pid)

          if result = Process.waitpid2(pid, flags)
            @worker_exit_statuses[pid] = result.last
            true
          end
        rescue Errno::ECHILD
          # Not a child of this process, so its exit status is unknown.
          @worker_exit_statuses[pid] = nil
          true
        end

        # The Process::Status of a worker reaped by #reap_worker, or nil.
        def worker_exit_status(pid)
          @worker_exit_statuses[pid]
        end

        def remove_dead_workers(dead_pids)
          dead_pids.each do |dead_pid|
            if worker_id = @worker_pids.key(dead_pid)
              @worker_pids.delete(worker_id)
              @worker_died = true
            end
          end
        end

        #: () -> bool
        def active_workers?
          @worker_pids.size > 0
        end

        def interrupt
          @distributor.interrupt
        end

        def shutdown
          # Wait for initial queue to drain. Tests queued for a worker that
          # died would never drain, so stop waiting once one dies: closing the
          # distributor still lets living workers take what is left to them.
          while @distributor.pending? && !@worker_died
            reap_dead_workers
            wait_for_progress
          end

          @distributor.close

          wait_for_active_workers

          @in_flight.values.each do |(klass, name, reporter)|
            @reporter = reporter
            result = Minitest::Result.from(klass.new(name))
            result.time = 0
            error = RuntimeError.new("result not reported")
            error.set_backtrace([""])
            result.failures << Minitest::UnexpectedError.new(error)
            reporter.synchronize do
              reporter.record(result)
            end
          end
        rescue Interrupt
          warn "Interrupted. Exiting..."

          @distributor.close

          wait_for_active_workers
        end

        private
          def wait_for_active_workers
            while active_workers?
              reap_dead_workers
              wait_for_progress
            end
          end

          # Returns once the queue has drained or a worker has stopped. A worker
          # that died says nothing, so also return every 0.1 seconds to look.
          def wait_for_progress
            @progress.pop(timeout: 0.1)
          end

          def reap_dead_workers
            dead_pids = @worker_pids.values.select do |pid|
              reap_worker(pid, Process::WNOHANG)
            end

            remove_dead_workers(dead_pids)
          end
      end
    end
  end
end
