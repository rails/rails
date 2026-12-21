# frozen_string_literal: true

require "drb"
require "drb/unix" unless Gem.win_platform?

module ActiveSupport
  module Testing
    class Parallelization # :nodoc:
      class Worker
        attr_reader :id

        #: (Integer, String) -> void
        def initialize(number, url)
          @id = SecureRandom.uuid
          @number = number
          @url = url
          @setup_exception = nil
        end

        def start
          fork do
            set_process_title("(starting)")

            DRb.stop_service

            @queue = DRbObject.new_with_uri(@url)
            @queue.start_worker(@id, Process.pid)

            begin
              after_fork
            rescue => @setup_exception; end

            work_from_queue
          rescue Interrupt
            @queue.interrupt
          rescue Exception => stopped_early
            # Reported below, so it does not fail the run a second time
            # through the worker's exit status.
          ensure
            set_process_title("(stopping)")

            begin
              run_cleanup
            rescue => error
              report_cleanup_error(error)
            ensure
              if stopped_early
                # The server would wait forever for the tests left in the
                # queue of a worker that stopped. Report why, and let the
                # server find this worker as one that died.
                report_cleanup_error(stopped_early)
              else
                @queue.stop_worker(@id)
              end
            end
          end
        end

        def work_from_queue
          while job = @queue.pop(@number)
            perform_job(job)
          end
        end

        def perform_job(job)
          klass    = job[0]
          method   = job[1]
          reporter = job[2]

          set_process_title("#{klass}##{method}")

          result = klass.with_info_handler reporter do
            if Minitest.respond_to?(:run_one_method) then
              Minitest.run_one_method(klass, method)
            else
              klass.new(method).run
            end
          end

          safe_record(reporter, result)
        end

        def safe_record(reporter, result)
          add_setup_exception(result) if @setup_exception

          begin
            @queue.record(reporter, result)
          rescue DRb::DRbConnError
            result.failures.map! do |failure|
              if failure.respond_to?(:error)
                # minitest >5.14.0
                error = DRb::DRbRemoteError.new(failure.error)
              else
                error = DRb::DRbRemoteError.new(failure.exception)
              end
              Minitest::UnexpectedError.new(error)
            end
            @queue.record(reporter, result)
          end

          set_process_title("(idle)")
        end

        def after_fork
          ActiveSupport::TestCase.parallel_worker_id = @number

          Parallelization.after_fork_hooks.each do |cb|
            cb.call(@number)
          end
        end

        def run_cleanup
          Parallelization.run_cleanup_hooks.each do |cb|
            cb.call(@number)
          end
        end

        private
          def report_cleanup_error(error)
            @queue.report_worker_error(@number, error)
          rescue DRb::DRbConnError, TypeError
            # The original exception could not cross the DRb connection (for
            # example, it cannot be unmarshalled in the parent process). Retry
            # with a plain RuntimeError so the failure is still reported.
            reported_error = RuntimeError.new("#{error.class}: #{error.message}")
            reported_error.set_backtrace(error.backtrace)
            @queue.report_worker_error(@number, reported_error)
          end

          def add_setup_exception(result)
            result.failures.prepend Minitest::UnexpectedError.new(@setup_exception)
          end

          def set_process_title(status)
            Process.setproctitle("Rails test worker #{@number} - #{status}")
          end
      end
    end
  end
end
