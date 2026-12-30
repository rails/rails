# frozen_string_literal: true

require "logger"
require "active_support/logger_silence"

module ActiveSupport
  # Active Support Proxy Logger
  # ===========================
  #
  # The proxy logger, is a logger that forwards all received logs to another
  # logger, but has its own independent severity level.
  #
  # This is useful when you want some library you have no control over to use
  # the same logger as the rest of your application, but to have a different severity
  # level because it is logging too much:
  #
  # ```
  # SomeLibrary.logger = ActiveSupport::ProxyLogger.new(Rails.logger, :error)
  # ```
  #
  # It can also ignore individual messages matching given patterns, when a
  # library is only noisy on some logs your application doesn't care about:
  #
  # ```
  # SomeLibrary.logger = ActiveSupport::ProxyLogger.new(Rails.logger).ignore(/Noisy/)
  # ```
  #
  # Almost all of the standard Logger interface is supported.
  #
  # Note that the proxy logger can only suppress some logs, if the proxy severity is lower
  # than the severity of the proxied logger, the logs won't be emitted.
  class ProxyLogger
    include LoggerSilence
    include ::Logger::Severity

    def initialize(logger, level = ::Logger::DEBUG)
      super()
      @logger = logger
      @level = ::Logger::Severity.coerce(level)
      @ignored_patterns = []
      @ignored = nil
    end

    # Registers patterns of messages to ignore. Ignored messages aren't
    # forwarded to the underlying logger, whatever their severity. Returns
    # `self`, so it can be chained on the constructor.
    #
    # Regexps are matched against the message, strings are matched literally:
    #
    # ```
    # logger.ignore(/Noisy/, 'Also noisy')
    # logger.error('Noisy message') # not forwarded
    # logger.error('Also noisy')    # not forwarded
    # ```
    #
    # Patterns are matched against `message.to_s`, so lazily generated messages
    # are evaluated even when they end up ignored.
    def ignore(*patterns)
      return self if patterns.empty?

      @ignored_patterns.concat(patterns)
      @ignored = Regexp.union(@ignored_patterns)
      self
    end

    # Logging severity threshold (e.g. `Logger::INFO`).
    #
    #: () -> Integer
    def level
      local_level || @level
    end

    # Sets the log level; returns `severity`.
    #
    # Argument `severity` may be an integer, a string, or a symbol:
    #
    # ```
    # logger.level = Logger::ERROR # => 3
    # logger.level = 3             # => 3
    # logger.level = 'error'       # => "error"
    # logger.level = :error        # => :error
    # ```
    #
    #: (Integer | String | Symbol) -> void
    def level=(severity)
      @level = ::Logger::Severity.coerce(severity)
    end

    # Closes the logger. Further logs won't be emitted.
    #
    #: () -> void
    def close
      @logger = nil
    end

    # Change the underlying logger.
    def reopen(logger)
      @logger = logger
    end

    # Returns `true` if the log level allows entries with severity
    # Logger::DEBUG to be written, `false` otherwise.
    #
    #: () -> bool
    def debug?; level <= DEBUG; end

    # Sets the log level to Logger::DEBUG.
    #
    #: () -> void
    def debug!; self.level = DEBUG; end

    # Returns `true` if the log level allows entries with severity
    # Logger::INFO to be written, `false` otherwise.
    #
    #: () -> bool
    def info?; level <= INFO; end

    # Sets the log level to Logger::INFO.
    #
    #: () -> void
    def info!; self.level = INFO; end

    # Returns `true` if the log level allows entries with severity
    # Logger::WARN to be written, `false` otherwise.
    #
    #: () -> bool
    def warn?; level <= WARN; end

    # Sets the log level to Logger::WARN.
    #
    #: () -> void
    def warn!; self.level = WARN; end

    # Returns `true` if the log level allows entries with severity
    # Logger::ERROR to be written, `false` otherwise.
    #
    #: () -> bool
    def error?; level <= ERROR; end

    # Sets the log level to Logger::ERROR.
    #
    #: () -> void
    def error!; self.level = ERROR; end

    # Returns `true` if the log level allows entries with severity
    # Logger::FATAL to be written, `false` otherwise.
    #
    #: () -> bool
    def fatal?; level <= FATAL; end

    # Sets the log level to Logger::FATAL.
    #
    #: () -> void
    def fatal!; self.level = FATAL; end

    # Creates a log entry, which may or may not be written to the log,
    # depending on the entry's severity and on the log level.
    #
    # Examples:
    #
    # ```
    # logger = ActiveSupport::ProxyLogger.new(Logger.new($stderr), :error)
    # logger.add(Logger::INFO, 'Will not show')
    # logger.add(Logger::ERROR, 'No good')
    # logger.add(Logger::ERROR, 'No good', 'gnum')
    # ```
    #
    # Output:
    #
    # ```
    # E, [2022-05-12T16:25:55.349414 #36328] ERROR -- mung: No good
    # E, [2022-05-12T16:26:35.841134 #36328] ERROR -- gnum: No good
    # ```
    #
    # These convenience methods have implicit severity:
    #
    # - #debug.
    # - #info.
    # - #warn.
    # - #error.
    # - #fatal.
    # - #unknown.
    #
    def add(severity, message = nil, progname = nil, &block)
      severity ||= UNKNOWN
      return true unless @logger && severity >= level

      if @ignored
        if message.nil?
          if block_given?
            message = yield
            block = nil
          else
            message = progname
            progname = nil
          end
        end

        text = message.to_s
        return true if text.valid_encoding? && Encoding.compatible?(@ignored, text) && @ignored.match?(text)
      end

      @logger.add(severity, message, progname, &block)
    end
    alias_method :log, :add

    # Forward the given `msg` to the underlying logger with no formatting
    # returns the number of characters written,
    # or `nil` if the underlying logger is `nil`:
    #
    # ```
    # logger = ProxyLogger.new(Logger.new($stderr))
    # logger << 'My message.' # => 10
    # ```
    #
    # Output:
    #
    # ```
    # My message.
    # ```
    #
    #: (String) -> Integer?
    def <<(msg)
      if @logger
        @logger << msg
      end
    end

    # Equivalent to calling #add with severity `Logger::DEBUG`.
    def debug(progname = nil, &block)
      add(DEBUG, nil, progname, &block)
    end

    # Equivalent to calling #add with severity `Logger::INFO`.
    def info(progname = nil, &block)
      add(INFO, nil, progname, &block)
    end

    # Equivalent to calling #add with severity `Logger::WARN`.
    #
    def warn(progname = nil, &block)
      add(WARN, nil, progname, &block)
    end

    # Equivalent to calling #add with severity `Logger::ERROR`.
    #
    def error(progname = nil, &block)
      add(ERROR, nil, progname, &block)
    end

    # Equivalent to calling #add with severity `Logger::FATAL`.
    #
    def fatal(progname = nil, &block)
      add(FATAL, nil, progname, &block)
    end

    # Equivalent to calling #add with severity `Logger::UNKNOWN`.
    #
    def unknown(progname = nil, &block)
      add(UNKNOWN, nil, progname, &block)
    end
  end
end
