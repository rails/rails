# frozen_string_literal: true

require "active_support/concern"
require "logger"

module ActiveSupport
  module LoggerThreadSafeLevel # :nodoc:
    extend ActiveSupport::Concern

    def initialize(...)
      super
      @local_level_key = :"logger_thread_safe_level_#{object_id}"
    end

    def initialize_copy(other)
      super
      @local_level_key = :"logger_thread_safe_level_#{object_id}"
    end

    def local_level
      IsolatedExecutionState[local_level_key]
    end

    def local_level=(level)
      case level
      when Integer
      when Symbol
        level = Logger::Severity.const_get(level.to_s.upcase)
      when nil
      else
        raise ArgumentError, "Invalid log level: #{level.inspect}"
      end
      if level.nil?
        IsolatedExecutionState.delete(local_level_key)
      else
        IsolatedExecutionState[local_level_key] = level
      end
    end

    def level
      # Logger looks up an override for the current Fiber (see Logger#with_level),
      # which is slow, even when there are none.
      IsolatedExecutionState[@local_level_key] || (@level_override&.empty? ? @level : super)
    end

    # Change the thread-local level for the duration of the given block.
    def log_at(level)
      old_local_level, self.local_level = local_level, level
      yield
    ensure
      self.local_level = old_local_level
    end

    private
      attr_reader :local_level_key
  end
end
