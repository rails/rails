# frozen_string_literal: true

module ActiveSupport
  # Active Support Broadcast Logger
  # ===============================
  #
  # The Broadcast logger is a logger used to write messages to multiple IO. It is commonly used
  # in development to display messages on STDOUT and also write them to a file (development.log).
  # With the Broadcast logger, you can broadcast your logs to an unlimited number of sinks.
  #
  # The BroadcastLogger acts as a standard logger and all methods you are used to are available.
  # However, all the methods on this logger will propagate and be delegated to the other loggers
  # that are part of the broadcast.
  #
  # Broadcasting your logs.
  #
  # ```
  # stdout_logger = Logger.new(STDOUT)
  # file_logger   = Logger.new("development.log")
  # broadcast = BroadcastLogger.new(stdout_logger, file_logger)
  #
  # broadcast.info("Hello world!") # Writes the log to STDOUT and the development.log file.
  # ```
  #
  # Add a logger to the broadcast.
  #
  # ```
  # stdout_logger = Logger.new(STDOUT)
  # broadcast = BroadcastLogger.new(stdout_logger)
  # file_logger   = Logger.new("development.log")
  # broadcast.broadcast_to(file_logger)
  #
  # broadcast.info("Hello world!") # Writes the log to STDOUT and the development.log file.
  # ```
  #
  # Modifying the log level for all broadcasted loggers.
  #
  # ```
  # stdout_logger = Logger.new(STDOUT)
  # file_logger   = Logger.new("development.log")
  # broadcast = BroadcastLogger.new(stdout_logger, file_logger)
  #
  # broadcast.level = Logger::FATAL # Modify the log level for the whole broadcast.
  # ```
  #
  # Stop broadcasting log to a sink.
  #
  # ```
  # stdout_logger = Logger.new(STDOUT)
  # file_logger   = Logger.new("development.log")
  # broadcast = BroadcastLogger.new(stdout_logger, file_logger)
  # broadcast.info("Hello world!") # Writes the log to STDOUT and the development.log file.
  #
  # broadcast.stop_broadcasting_to(file_logger)
  # broadcast.info("Hello world!") # Writes the log *only* to STDOUT.
  # ```
  #
  # At least one sink has to be part of the broadcast. Otherwise, your logs will not
  # be written anywhere. For instance:
  #
  # ```
  # broadcast = BroadcastLogger.new
  # broadcast.info("Hello world") # The log message will appear nowhere.
  # ```
  #
  # If you are adding a custom logger with custom methods to the broadcast,
  # the `BroadcastLogger` will proxy them and return the raw value, or an array
  # of raw values, depending on how many loggers in the broadcasts responded to
  # the method:
  #
  # ```
  # class MyLogger < ::Logger
  #   def loggable?
  #     true
  #   end
  # end
  #
  # logger = BroadcastLogger.new
  # logger.loggable? # => A NoMethodError exception is raised because no loggers in the broadcasts could respond.
  #
  # logger.broadcast_to(MyLogger.new(STDOUT))
  # logger.loggable? # => true
  # logger.broadcast_to(MyLogger.new(STDOUT))
  # puts logger.broadcasts # => [MyLogger, MyLogger]
  # logger.loggable? # [true, true]
  # ```
  class BroadcastLogger
    include ActiveSupport::LoggerSilence

    # Returns all the logger that are part of this broadcast.
    attr_reader :broadcasts
    attr_accessor :progname

    def initialize(*loggers)
      @broadcasts = []
      @progname = "Broadcast"

      broadcast_to(*loggers)
    end

    # Add logger(s) to the broadcast.
    #
    # ```
    # broadcast_logger = ActiveSupport::BroadcastLogger.new
    # broadcast_logger.broadcast_to(Logger.new(STDOUT), Logger.new(STDERR))
    # ```
    def broadcast_to(*loggers)
      @broadcasts.concat(loggers)
    end

    # Remove a logger from the broadcast. When a logger is removed, messages sent to
    # the broadcast will no longer be written to its sink.
    #
    # ```
    # sink = Logger.new(STDOUT)
    # broadcast_logger = ActiveSupport::BroadcastLogger.new
    #
    # broadcast_logger.stop_broadcasting_to(sink)
    # ```
    def stop_broadcasting_to(logger)
      @broadcasts.delete(logger)
    end

    def local_level=(level)
      @broadcasts.each do |logger|
        logger.local_level = level if logger.respond_to?(:local_level=)
      end
    end

    def local_level
      loggers = @broadcasts.select { |logger| logger.respond_to?(:local_level) }

      loggers.map do |logger|
        logger.local_level
      end.first
    end

    LOGGER_METHODS = %w[
      << log add debug info warn error fatal unknown
      close formatter
    ].freeze # :nodoc:
    LOGGER_METHODS.each do |method|
      class_eval <<~RUBY, __FILE__, __LINE__ + 1
        def #{method}(...)
          return if @broadcasts.empty?

          # One logger can't execute a block twice, so it needs to be memoized
          # before being handed to more than one logger.
          return dispatch_block(:#{method}, ...) if block_given? && @broadcasts.size > 1

          # Call all loggers, but only return the first logger's value
          result = @broadcasts[0].#{method}(...)
          1.upto(@broadcasts.size - 1) { |i| @broadcasts[i].#{method}(...) }
          result
        end
      RUBY
    end

    def level=(level)
      @broadcasts.each { |logger| logger.level = level }
    end

    def sev_threshold=(level)
      @broadcasts.each { |logger| logger.sev_threshold = level }
    end

    def formatter=(formatter)
      @broadcasts.each { |logger| logger.formatter = formatter }
    end

    # Returns the lowest level of all the loggers in the broadcast.
    def level
      @broadcasts.map(&:level).min
    end

    # True if the log level allows entries with severity `Logger::DEBUG` to be written
    # to at least one broadcast. False otherwise.
    #
    #: () -> bool
    def debug?
      @broadcasts.any? { |logger| logger.debug? }
    end

    # Sets the log level to `Logger::DEBUG` for the whole broadcast.
    def debug!
      @broadcasts.each(&:debug!)
    end

    # True if the log level allows entries with severity `Logger::INFO` to be written
    # to at least one broadcast. False otherwise.
    #
    #: () -> bool
    def info?
      @broadcasts.any? { |logger| logger.info? }
    end

    # Sets the log level to `Logger::INFO` for the whole broadcast.
    def info!
      @broadcasts.each(&:info!)
    end

    # True if the log level allows entries with severity `Logger::WARN` to be written
    # to at least one broadcast. False otherwise.
    #
    #: () -> bool
    def warn?
      @broadcasts.any? { |logger| logger.warn? }
    end

    # Sets the log level to `Logger::WARN` for the whole broadcast.
    def warn!
      @broadcasts.each(&:warn!)
    end

    # True if the log level allows entries with severity `Logger::ERROR` to be written
    # to at least one broadcast. False otherwise.
    #
    #: () -> bool
    def error?
      @broadcasts.any? { |logger| logger.error? }
    end

    # Sets the log level to `Logger::ERROR` for the whole broadcast.
    def error!
      @broadcasts.each(&:error!)
    end

    # True if the log level allows entries with severity `Logger::FATAL` to be written
    # to at least one broadcast. False otherwise.
    #
    #: () -> bool
    def fatal?
      @broadcasts.any? { |logger| logger.fatal? }
    end

    # Sets the log level to `Logger::FATAL` for the whole broadcast.
    def fatal!
      @broadcasts.each(&:fatal!)
    end

    # Add the tags to every broadcast that supports tagged logging.
    #
    # Without a block, it returns a new BroadcastLogger whose tagging-capable
    # broadcasts are tagged, so the result can be logged to directly. Broadcasts
    # that don't support tagging are kept as-is so they keep receiving messages.
    #
    # ```
    # broadcast.tagged("BCX").info("Hello") # All broadcasts log "[BCX] Hello"
    # ```
    #
    # With a block, the tags are applied to every tagging-capable broadcast for
    # the duration of the block, which is yielded once with the broadcast logger.
    # ```
    # broadcast.tagged("BCX") { |logger| logger.info("Hello") }
    # ```
    def tagged(*tags, &block)
      if block
        tagging_loggers = @broadcasts.select { |logger| logger.respond_to?(:tagged) }

        _tagged(tagging_loggers, 0, tags, &block)
      else
        loggers = @broadcasts.map { |logger| logger.respond_to?(:tagged) ? logger.tagged(*tags) : logger }
        self.class.new(*loggers)
      end
    end

    # Push the tags onto every broadcast that supports tagged logging. Returns
    # the tags pushed onto the first of them, or an empty array if none does.
    def push_tags(*tags)
      dispatch_tag_stack(:push_tags, *tags)
    end

    # Pop the given number of tags from every broadcast that supports tagged
    # logging. Returns the tags popped from the first of them.
    def pop_tags(count = 1)
      dispatch_tag_stack(:pop_tags, count)
    end

    # Clear the tags of every broadcast that supports tagged logging.
    def clear_tags!
      dispatch_tag_stack(:clear_tags!)
    end

    def initialize_copy(other)
      @broadcasts = []
      @progname = other.progname.dup

      broadcast_to(*other.broadcasts.map(&:dup))
    end

    private
      # Complex dispatch for multiple loggers with a block given.
      # The first logger to yield executes the block as normal. Subsequent
      # loggers reuse the initial result
      def dispatch_block(method, *args, **kwargs)
        result = nil
        called, memo = false, nil

        @broadcasts.each_with_index do |logger, i|
          value = logger.send(method, *args, **kwargs) do |*args, **kwargs|
            if called
              memo
            else
              called = true
              memo = yield(*args, **kwargs)
            end
          end

          result = value if i.zero?
        end

        result
      end

      def _tagged(loggers, index, tags, &block)
        if index >= loggers.size
          yield self
        else
          loggers[index].tagged(*tags) do
            _tagged(loggers, index + 1, tags, &block)
          end
        end
      end

      # Callers size their pops by what the push returned, so a single logger's
      # result has to come back, not one per logger.
      def dispatch_tag_stack(method, *args)
        loggers = @broadcasts.select { |logger| logger.respond_to?(method) }
        loggers.map { |logger| logger.public_send(method, *args) }.first || []
      end

      def method_missing(name, ...)
        loggers = @broadcasts.select { |logger| logger.respond_to?(name) }

        if loggers.none?
          super
        elsif loggers.one?
          loggers.first.send(name, ...)
        else
          loggers.map { |logger| logger.send(name, ...) }
        end
      end

      def respond_to_missing?(method, include_all)
        @broadcasts.any? { |logger| logger.respond_to?(method, include_all) }
      end
  end
end
