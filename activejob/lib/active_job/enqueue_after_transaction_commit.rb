# frozen_string_literal: true

module ActiveJob
  module EnqueueAfterTransactionCommit # :nodoc:
    class << self
      def included(base)
        ActiveJob.singleton_class.prepend(ActiveJobMethods)
      end
    end

    module ActiveJobMethods
      # Ensures perform_all_later respects each job's enqueue_after_transaction_commit configuration.
      # Jobs with enqueue_after_transaction_commit set to true are deferred and enqueued only after the transaction commits;
      # other jobs are enqueued immediately. This ensures enqueuing timing matches the per-job setting.
      def perform_all_later(*jobs)
        jobs.flatten!
        deferred_jobs, immediate_jobs = jobs.partition { |job| job.class.enqueue_after_transaction_commit }
        super(immediate_jobs) if immediate_jobs.any?
        if deferred_jobs.any?
          deferred_locale = I18n.locale
          ActiveRecord.after_all_transactions_commit do
            I18n.with_locale(deferred_locale) { super(deferred_jobs) }
          end
        end
        nil
      end
    end

    private
      def raw_enqueue
        if self.class.enqueue_after_transaction_commit
          self.successfully_enqueued = true
          deferred_scheduled_at = scheduled_at
          deferred_queue_name = queue_name
          deferred_priority = priority
          deferred_locale = I18n.locale
          ActiveRecord.after_all_transactions_commit do
            previous_scheduled_at, previous_queue_name, previous_priority = scheduled_at, queue_name, priority
            self.scheduled_at = deferred_scheduled_at
            self.queue_name = deferred_queue_name
            self.priority = deferred_priority
            self.successfully_enqueued = false
            I18n.with_locale(deferred_locale) { super }
          ensure
            self.scheduled_at = previous_scheduled_at
            self.queue_name = previous_queue_name
            self.priority = previous_priority
          end
          self
        else
          super
        end
      end
  end
end
