# frozen_string_literal: true

module ActiveJob
  module ErrorContext # :nodoc:
    class Attachment
      attr_reader :job

      def initialize(job)
        @job = job
      end

      def marshal_dump
        @job.serialize
      rescue SerializationError
        { "job_class" => @job.class.name, "job_id" => @job.job_id }
      end

      def marshal_load(job_data)
        @job = ActiveJob::Base.deserialize(job_data)
      end
    end

    class << self
      def attach(error, job)
        return if error.frozen? || error.instance_variable_defined?(:@__active_job)

        error.instance_variable_set(:@__active_job, Attachment.new(job))
      end

      def call(error, context:, **)
        if context[:job].nil? && (attachment = attachment_for(error))
          context[:job] = attachment.job
        end
        context
      end

      private
        def attachment_for(error)
          while error
            attachment = error.instance_variable_get(:@__active_job)
            return attachment if attachment

            error = error.cause
          end
        end
    end
  end
end
