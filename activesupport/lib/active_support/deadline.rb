# frozen_string_literal: true

module ActiveSupport
  # Active Support \Deadline
  # =======================
  #
  # A utility class to help cooperatively timeout an execution unit.
  #
  # When a unit of work must respect an overall timeout, but calls
  # into multiple sub-units with their own timeout, it may be impossible
  # to ensure the overall timeout is respected.
  #
  # Deadlines are a way to pass along the overall timeout and allow
  # sub-units to dynamically adjust their own timeout as to respect
  # the imposed deadline.
  #
  # ```
  # deadline = ActiveSupport::Deadline.new(10)
  # deadline.clamp(5) # => 5.0
  # # 8 seconds later
  # deadline.clamp(5) # => 2.0
  # # 2 more seconds later
  # deadline.clamp(5) # => raises ActiveSupport::Deadline::Exceeded
  # ```
  #
  # A typical usage is to adjust a client timeout before querying it:
  #
  # ```
  # client.timeout = deadline.clamp(DEFAULT_TIMEOUT, minimum: 0.5, error: MyClient::TimeoutError)
  # client.query(...)
  # ```
  #
  # In a Rails application, each request or job gets a deadline based on
  # `config.action_dispatch.request_timeout` or `config.active_job.execution_timeout`,
  # accessible through ActiveSupport.deadline.
  class Deadline
    # Included in every error raised because a deadline was exceeded, so that
    # they can all be rescued together:
    #
    # ```
    # rescue ActiveSupport::Deadline::Error
    # ```
    #
    # Clients raising their own error through `error:` can include it too.
    module Error
    end

    # Raised when the deadline is exceeded, unless another error is provided through `error:`.
    class Exceeded < StandardError
      include Error
    end

    module Null # :nodoc:
      class << self
        def clamp(maximum, minimum: nil, error: nil)
          maximum && Float(maximum)
        end

        def remaining(minimum: nil, error: nil)
          Float::INFINITY
        end

        def check!(minimum: nil, error: nil)
          self
        end

        def exceeded?(minimum: nil)
          false
        end

        def close
        end
      end
    end

    #: (Integer | Float) -> void
    def initialize(timeout)
      @timeout = timeout
      @started_at = now
      @ends_at = @started_at + timeout
    end

    # Returns the number of seconds remaining before the deadline is exceeded,
    # or raises if the deadline is already exceeded.
    #
    # ```
    # client.with_deadline(deadline.remaining) do
    #   client.query(...)
    # end
    # ```
    #
    # The error to raise in case of exceeded deadline can be provided through the
    # `error:` keyword argument.
    def remaining(minimum: 0.0, error: Exceeded)
      remaining = @ends_at - now
      if remaining <= Float(minimum)
        raise error, "Deadline exceeded"
      end
      remaining
    end

    # Returns a suitable timeout to use, or raises if the
    # deadline is already exceeded.
    #
    # ```
    # deadline = ActiveSupport::Deadline.new(5)
    # deadline.clamp(10) # => 5.0
    # deadline.clamp(10, minimum: 6) # => raises ActiveSupport::Deadline::Exceeded
    # ```
    #
    # A `nil` maximum means no limit, so the remaining time is returned.
    # Clients that use another value to mean no limit, such as `0`, must convert it to `nil` first.
    #
    # The error to raise in case of exceeded deadline can be provided through the
    # `error:` keyword argument.
    def clamp(maximum, minimum: 0.0, error: Exceeded)
      remaining = @ends_at - now
      if remaining <= minimum
        raise error, "Deadline exceeded"
      end
      maximum.nil? ? remaining : [Float(maximum), remaining].min
    end

    # Marks the deadline as terminated, ensuring any further
    # uses will result in a Deadline::Exceeded error.
    def close
      @ends_at = -1.0
      nil
    end

    # Raises if the deadline is already exceeded.
    #
    # Can be used as an alternative to #clamp when the client doesn't allow updating
    # an existing connection's timeouts. While it won't prevent going past the deadline,
    # it at least prevents doing any more blocking calls when it is already exceeded.
    #
    # ```
    # deadline.check!
    # client.query(...)
    # ```
    #
    # The error to raise in case of exceeded deadline can be provided through the
    # `error:` keyword argument.
    def check!(minimum: 0.0, error: Exceeded)
      raise error, "Deadline exceeded" if exceeded?(minimum:)
      self
    end

    # Returns whether the deadline is exceeded, or less than `minimum` seconds remain.
    #
    # ```
    # client.flush_metrics unless deadline.exceeded?
    # ```
    def exceeded?(minimum: 0.0)
      @ends_at - now <= Float(minimum)
    end

    private
      def now
        Process.clock_gettime(Process::CLOCK_MONOTONIC)
      end
  end
end
