# frozen_string_literal: true

module ActiveJob
  # Raised during job payload deserialization when it references an uninitialized job class.
  class UnknownJobClassError < NameError
    #: (String) -> void
    def initialize(job_class_name)
      super("Failed to instantiate job, class `#{job_class_name}` doesn't exist", job_class_name)
    end
  end

  # Active Job \Core
  # ================
  #
  # Provides general behavior that will be included into every Active Job
  # object that inherits from ActiveJob::Base.
  module Core
    extend ActiveSupport::Concern

    # Job arguments
    attr_accessor :arguments
    attr_writer :serialized_arguments

    # Time when the job should be performed
    attr_accessor :scheduled_at

    # Job Identifier
    attr_writer :job_id

    # Queue in which the job will reside.
    attr_writer :queue_name

    # Priority that the job will have (lower is more priority).
    attr_writer :priority

    # ID optionally provided by adapter
    attr_accessor :provider_job_id

    # Number of times this job has been executed (which increments on every retry, like after an exception).
    attr_accessor :executions

    # Hash that contains the number of times this job handled errors for each specific retry_on declaration.
    # Keys are the string representation of the exceptions listed in the retry_on declaration,
    # while its associated value holds the number of executions where the corresponding retry_on
    # declaration handled one of its listed exceptions.
    attr_accessor :exception_executions

    # I18n.locale to be used during the job.
    attr_accessor :locale

    # Timezone to be used during the job.
    attr_accessor :timezone

    # Track when a job was enqueued
    attr_accessor :enqueued_at

    # Track whether the adapter received the job successfully.
    attr_writer :successfully_enqueued # :nodoc:

    def successfully_enqueued?
      @successfully_enqueued
    end

    # Track any exceptions raised by the backend so callers can inspect the errors.
    attr_accessor :enqueue_error

    # These methods will be included into any Active Job object, adding
    # helpers for de/serialization and creation of job instances.
    module ClassMethods
      # Creates a new job instance from a hash created with `serialize`
      def deserialize(job_data)
        job_class = job_data["job_class"].safe_constantize
        raise UnknownJobClassError, job_data["job_class"] unless job_class

        job = job_class.new
        job.deserialize(job_data)
        job
      end

      # Creates a job preconfigured with the given options. You can call
      # perform_later with the job arguments to enqueue the job with the
      # preconfigured options
      #
      # #### Options
      #
      # * `:wait` - Enqueues the job with the specified delay
      # * `:wait_until` - Enqueues the job at the time specified
      # * `:queue` - Enqueues the job on the specified queue
      # * `:priority` - Enqueues the job with the specified priority
      #
      # #### Examples
      #
      # ```
      # VideoJob.set(queue: :some_queue).perform_later(Video.last)
      # VideoJob.set(wait: 5.minutes).perform_later(Video.last)
      # VideoJob.set(wait_until: Time.now.tomorrow).perform_later(Video.last)
      # VideoJob.set(queue: :some_queue, wait: 5.minutes).perform_later(Video.last)
      # VideoJob.set(queue: :some_queue, wait_until: Time.now.tomorrow).perform_later(Video.last)
      # VideoJob.set(queue: :some_queue, wait: 5.minutes, priority: 10).perform_later(Video.last)
      # ```
      def set(options = {})
        ConfiguredJob.new(self, options)
      end
    end

    # Creates a new job instance. Takes the arguments that will be
    # passed to the perform method.
    def initialize(*arguments, **kwargs)
      arguments << Arguments::KeywordArguments[kwargs] unless kwargs.empty?
      @arguments  = arguments
      @queue_name = self.class.queue_name
      @scheduled_at = nil
      @priority   = self.class.priority
      @executions = 0
      @exception_executions = {}
      @timezone   = Time.zone&.name
    end

    def initialize_copy(other) # :nodoc:
      @job_id = other.job_id
      super
    end

    # Generated when it's first read, so that jobs loaded from a queue, which
    # have one already, don't generate another.
    def job_id
      return @job_id if defined?(@job_id)
      @job_id = SecureRandom.uuid
    end

    def freeze # :nodoc:
      job_id
      super
    end

    # Returns a hash with the job data that can safely be passed to the
    # queuing adapter.
    def serialize
      {
        "job_class"  => self.class.name,
        "job_id"     => job_id,
        "provider_job_id" => provider_job_id,
        "queue_name" => queue_name,
        "priority"   => priority,
        "arguments"  => serialize_arguments_if_needed(arguments),
        "executions" => executions,
        "exception_executions" => exception_executions,
        "locale"     => locale || I18n.locale.to_s,
        "timezone"   => timezone,
        "enqueued_at" => Time.now.utc.iso8601(9),
        "scheduled_at" => scheduled_at ? scheduled_at.getutc.iso8601(9) : nil,
      }
    end

    # Attaches the stored job data to the current instance. Receives a hash
    # returned from `serialize`
    #
    # #### Examples
    #
    # ```
    # class DeliverWebhookJob < ActiveJob::Base
    #   attr_writer :attempt_number
    #
    #   def attempt_number
    #     @attempt_number ||= 0
    #   end
    #
    #   def serialize
    #     super.merge('attempt_number' => attempt_number + 1)
    #   end
    #
    #   def deserialize(job_data)
    #     super
    #     self.attempt_number = job_data['attempt_number']
    #   end
    #
    #   rescue_from(Timeout::Error) do |exception|
    #     raise exception if attempt_number > 5
    #     retry_job(wait: 10)
    #   end
    # end
    # ```
    def deserialize(job_data)
      self.job_id               = job_data["job_id"]
      self.provider_job_id      = job_data["provider_job_id"]
      self.queue_name           = job_data["queue_name"]
      self.priority             = job_data["priority"]
      self.serialized_arguments = job_data["arguments"]
      self.executions           = job_data["executions"]
      self.exception_executions = job_data["exception_executions"].dup
      self.locale               = job_data["locale"] || I18n.locale.to_s
      self.timezone             = job_data["timezone"] || Time.zone&.name
      self.enqueued_at          = deserialize_time(job_data["enqueued_at"]) if job_data["enqueued_at"]
      self.scheduled_at         = deserialize_time(job_data["scheduled_at"]) if job_data["scheduled_at"]
    end

    # Configures the job with the given options.
    def set(options = {}) # :nodoc:
      if options[:wait]
        wait = options[:wait].is_a?(ActiveSupport::Duration) ? options[:wait] : options[:wait].seconds
        self.scheduled_at = wait.from_now
      end
      self.scheduled_at = options[:wait_until] if options[:wait_until]
      self.queue_name   = self.class.queue_name_from_part(options[:queue]) if options[:queue]
      self.priority     = options[:priority].to_i if options[:priority]

      self
    end

    private
      def serialize_arguments_if_needed(arguments)
        if arguments_serialized?
          @serialized_arguments
        else
          serialize_arguments(arguments)
        end
      end

      def deserialize_arguments_if_needed
        if arguments_serialized?
          @arguments = deserialize_arguments(@serialized_arguments)
          @serialized_arguments = nil
        end
      end

      def serialize_arguments(arguments)
        Arguments.serialize(arguments)
      end

      def deserialize_arguments(serialized_args)
        Arguments.deserialize(serialized_args)
      end

      def arguments_serialized?
        @serialized_arguments
      end

      # The times that #serialize writes: in UTC and with nanoseconds. Only lists
      # existing dates and times, as +Time.new+ doesn't check them like +iso8601+.
      SERIALIZED_TIME = /\A\d{4}-
        (?:
          (?:0[1-9]|1[0-2])-(?:0[1-9]|1\d|2[0-8]) |
          (?:0[13-9]|1[0-2])-(?:29|30) |
          (?:0[13578]|1[02])-31
        )
        T(?:[01]\d|2[0-3]):[0-5]\d:[0-5]\d\.\d{9}Z\z/x
      private_constant :SERIALIZED_TIME

      def deserialize_time(time)
        if time.is_a?(Time)
          time
        elsif time.is_a?(String) && SERIALIZED_TIME.match?(time)
          Time.at(Time.new(time)).utc
        else
          Time.iso8601(time)
        end
      end
  end
end
