# frozen_string_literal: true

module ActiveJob
  module ErrorContext # :nodoc:
    class JobAttachment # :nodoc:
      attr_reader :job

      def initialize(job)
        @job = job
      end

      # The job is left out: an app's `serialize` and `deserialize` can depend on
      # the current tenant or on a record another process doesn't have.
      def marshal_dump
      end

      def marshal_load(_)
      end
    end

    def self.attach(error, job)
      return if error.frozen? || error.instance_variable_defined?(:@__active_job)

      error.instance_variable_set(:@__active_job, JobAttachment.new(job))
    end

    def self.call(error, context:, **)
      return context unless context[:job].nil?

      while error
        if attachment = error.instance_variable_get(:@__active_job)
          context[:job] = attachment.job
          break
        end
        error = error.cause
      end

      context
    end
  end
end
