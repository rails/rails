# frozen_string_literal: true

require "active_support/core_ext/numeric/time"

module ActiveJob
  # Provides behavior for retrying and discarding jobs on exceptions.
  module Exceptions
    extend ActiveSupport::Concern

    included do
      class_attribute :retry_jitter, instance_accessor: false, instance_predicate: false, default: 0.0
      class_attribute :after_discard_procs, default: [].freeze
    end

    module ClassMethods
      # Catch the exception and reschedule job for re-execution after so many seconds, for a specific number of attempts.
      # If the exception keeps getting raised beyond the specified number of attempts, the exception is allowed to
      # bubble up to the underlying queuing system, which may have its own retry mechanism or place it in a
      # holding queue for inspection.
      #
      # You can also pass a block that'll be invoked if the retry attempts fail for custom logic rather than letting
      # the exception bubble up. This block is yielded with the job instance as the first and the error instance as the second parameter.
      #
      # `retry_on` and `discard_on` handlers are searched from bottom to top, and up the class hierarchy. The handler of the first class for
      # which `exception.is_a?(klass)` holds true is the one invoked, if any.
      #
      # #### Options
      #
      # * `:wait` - Re-enqueues the job with a delay specified either in seconds (default: 3 seconds),
      #   as a computing proc that takes the number of executions so far as an argument (and optionally the error),
      #   or as a symbol reference of
      #   `:polynomially_longer`, which applies the wait algorithm of `((executions**4) + (Kernel.rand * (executions**4) * jitter)) + 2`
      #   (first wait ~3s, then ~18s, then ~83s, etc)
      # * `:attempts` - Enqueues the job the specified number of times (default: 5 attempts) or a symbol reference of `:unlimited`
      #   to retry the job until it succeeds. The number of attempts includes the original job execution.
      # * `:queue` - Re-enqueues the job on a different queue
      # * `:priority` - Re-enqueues the job with a different priority
      # * `:jitter` - A random delay of wait time used when calculating backoff. The default is 15% (0.15) which represents the upper bound of possible wait time (expressed as a percentage)
      # * `:report` - Errors will be reported to the Rails.error reporter before being retried
      #
      # #### Examples
      #
      # ```
      # class RemoteServiceJob < ActiveJob::Base
      #   retry_on CustomAppException # defaults to ~3s wait, 5 attempts
      #   retry_on AnotherCustomAppException, wait: ->(executions) { executions * 2 }
      #   retry_on ThirdCustomAppException, wait: ->(executions, error) { error.retry_after || executions * 2 }
      #   retry_on CustomInfrastructureException, wait: 5.minutes, attempts: :unlimited
      #
      #   retry_on ActiveRecord::Deadlocked, wait: 5.seconds, attempts: 3
      #   retry_on Net::OpenTimeout, Timeout::Error, wait: :polynomially_longer, attempts: 10 # retries at most 10 times for Net::OpenTimeout and Timeout::Error combined
      #   # To retry at most 10 times for each individual exception:
      #   # retry_on Net::OpenTimeout, wait: :polynomially_longer, attempts: 10
      #   # retry_on Net::ReadTimeout, wait: 5.seconds, jitter: 0.30, attempts: 10
      #   # retry_on Timeout::Error, wait: :polynomially_longer, attempts: 10
      #
      #   retry_on YetAnotherCustomAppException, report: true
      #   retry_on EvenWorseCustomAppException do |job, error|
      #     CustomErrorHandlingCode.handle(job, error)
      #   end
      #
      #   def perform(*args)
      #     # Might raise CustomAppException, AnotherCustomAppException, or YetAnotherCustomAppException for something domain specific
      #     # Might raise ActiveRecord::Deadlocked when a local db deadlock is detected
      #     # Might raise Net::OpenTimeout or Timeout::Error when the remote service is down
      #   end
      # end
      # ```
      def retry_on(*exceptions, wait: 3.seconds, attempts: 5, queue: nil, priority: nil, jitter: JITTER_DEFAULT, report: false, &block)
        case wait
        when :polynomially_longer, Integer, Float, ActiveSupport::Duration, Proc
          # Supported wait type, continue.
        else
          raise ArgumentError, "Unsupported argument type for :wait, expected an Integer, Float, " \
            "ActiveSupport::Duration, Proc, or :polynomially_longer, but got #{wait.inspect}"
        end

        wait = wait.is_a?(Proc) ? ActiveSupport::Ractors.try_shareable_proc(wait) : ActiveSupport::Ractors.try_make_shareable(wait)
        block = ActiveSupport::Ractors.try_shareable_proc(block) if block
        rescue_from(*exceptions, &retry_on_handler(exceptions.freeze, wait, attempts, queue, priority, jitter, report, block))
      end

      # Discard the job with no attempts to retry, if the exception is raised. This is useful when the subject of the job,
      # like an Active Record, is no longer available, and the job is thus no longer relevant.
      #
      # Passing the `:report` option reports the error through the error reporter before discarding the job.
      #
      # You can also pass a block that'll be invoked. This block is yielded with the job instance as the first and the error instance as the second parameter.
      #
      # `retry_on` and `discard_on` handlers are searched from bottom to top, and up the class hierarchy. The handler of the first class for
      # which `exception.is_a?(klass)` holds true is the one invoked, if any.
      #
      # #### Example
      #
      # ```
      # class SearchIndexingJob < ActiveJob::Base
      #   discard_on ActiveJob::DeserializationError::RecordNotFound
      #   discard_on CustomAppException, report: true
      #   discard_on(AnotherCustomAppException) do |job, error|
      #     CustomErrorHandlingCode.handle(job, error)
      #   end
      #
      #   def perform(record)
      #     # Will raise ActiveJob::DeserializationError::RecordNotFound if the record can't be found
      #     # Might raise CustomAppException for something domain specific
      #   end
      # end
      # ```
      def discard_on(*exceptions, report: false, &block)
        block = ActiveSupport::Ractors.try_shareable_proc(block) if block
        rescue_from(*exceptions, &discard_on_handler(report, block))
      end

      # A block to run when a job is about to be discarded for any reason.
      #
      # #### Example
      #
      # ```
      # class WorkJob < ActiveJob::Base
      #   after_discard do |job, exception|
      #     ExceptionNotifier.report(exception)
      #   end
      #
      #   ...
      #
      # end
      # ```
      def after_discard(&blk)
        self.after_discard_procs = [*after_discard_procs, ActiveSupport::Ractors.try_shareable_proc(blk)].freeze
      end

      private
        def retry_on_handler(exceptions, wait, attempts, queue, priority, jitter, report, block)
          proc do |error|
            executions = executions_for(exceptions)
            if attempts == :unlimited || executions < attempts
              ActiveSupport.error_reporter.report(error, source: "application.active_job") if report
              retry_job wait: determine_delay(seconds_or_duration_or_algorithm: wait, executions: executions, error: error, jitter: jitter), queue: queue, priority: priority, error: error
            else
              if block
                instrument :retry_stopped, error: error do
                  block.call(self, error)
                end
                run_after_discard_procs(error)
              else
                instrument :retry_stopped, error: error
                run_after_discard_procs(error)
                raise error
              end
            end
          end
        end

        def discard_on_handler(report, block)
          proc do |error|
            instrument :discard, error: error do
              ActiveSupport.error_reporter.report(error, source: "application.active_job") if report
              block.call(self, error) if block
              run_after_discard_procs(error)
            end
          end
        end
    end

    # Reschedules the job to be re-executed. This is useful in combination with
    # [rescue_from](rdoc-ref:ActiveSupport::Rescuable::ClassMethods#rescue_from).
    # When you rescue an exception from your job you can ask Active Job to retry
    # performing your job.
    #
    # #### Options
    #
    # * `:wait` - Enqueues the job with the specified delay in seconds
    # * `:wait_until` - Enqueues the job at the time specified
    # * `:queue` - Enqueues the job on the specified queue
    # * `:priority` - Enqueues the job with the specified priority
    #
    # #### Examples
    #
    # ```
    # class SiteScraperJob < ActiveJob::Base
    #   rescue_from(ErrorLoadingSite) do
    #     retry_job queue: :low_priority
    #   end
    #
    #   def perform(*args)
    #     # raise ErrorLoadingSite if cannot scrape
    #   end
    # end
    # ```
    #
    # Raises ActiveJob::EnqueueError if the queue adapter fails to enqueue the
    # job, so that the queuing system sees the execution as failed.
    def retry_job(options = {})
      enqueued = instrument :enqueue_retry, options.slice(:error, :wait) do
        scheduled_at, queue_name, priority = self.scheduled_at, self.queue_name, self.priority
        enqueue options
      ensure
        self.scheduled_at, self.queue_name, self.priority = scheduled_at, queue_name, priority
      end

      # Unlike after perform_later, nobody is going to check the job for an
      # enqueue error, and the failed execution would pass for a success.
      raise enqueue_error if enqueue_error

      enqueued
    end

    private
      JITTER_DEFAULT = Object.new.freeze
      private_constant :JITTER_DEFAULT

      def determine_delay(seconds_or_duration_or_algorithm:, executions:, error: nil, jitter: JITTER_DEFAULT)
        jitter = jitter == JITTER_DEFAULT ? self.class.retry_jitter : (jitter || 0.0)

        case seconds_or_duration_or_algorithm
        when  :polynomially_longer
          # This delay uses a polynomial backoff strategy, which was previously misnamed as exponential
          delay = executions**4
          delay_jitter = determine_jitter_for_delay(delay, jitter)
          delay + delay_jitter + 2
        when ActiveSupport::Duration, Integer, Float
          delay = seconds_or_duration_or_algorithm.to_f
          delay_jitter = determine_jitter_for_delay(delay, jitter)
          delay + delay_jitter
        when Proc
          algorithm = seconds_or_duration_or_algorithm
          algorithm.arity == 2 || algorithm.arity < -1 ? algorithm.call(executions, error) : algorithm.call(executions)
        else
          raise "Couldn't determine a delay based on #{seconds_or_duration_or_algorithm.inspect}"
        end
      end

      def determine_jitter_for_delay(delay, jitter)
        return 0.0 if jitter.zero?
        Kernel.rand * delay * jitter
      end

      def executions_for(exceptions)
        if exception_executions
          exception_executions[exceptions.to_s] = (exception_executions[exceptions.to_s] || 0) + 1
        else
          # Guard against jobs that were persisted before we started having individual executions counters per retry_on
          executions
        end
      end

      def run_after_discard_procs(exception)
        exceptions = []
        after_discard_procs.each do |blk|
          instance_exec(self, exception, &blk)
        rescue StandardError => e
          exceptions << e
        end
        raise exceptions.last unless exceptions.empty?
      end
  end
end
