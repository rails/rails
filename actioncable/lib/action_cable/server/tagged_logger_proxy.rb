# frozen_string_literal: true

module ActionCable
  module Server
    # # Action Cable Connection TaggedLoggerProxy
    #
    # Allows the use of per-connection tags against the server logger. This wouldn't work using the traditional
    # ActiveSupport::TaggedLogging enhanced Rails.logger, as that logger will reset the tags between requests.
    # The connection is long-lived, so it needs its own set of tags for its independent duration.
    class TaggedLoggerProxy
      attr_reader :tags

      #: (Logger | ActiveSupport::BroadcastLogger, tags: Array[String]) -> void
      def initialize(logger, tags:)
        @logger = logger
        @tags = tags.flatten
      end

      def add_tags(*tags)
        @tags += tags.flatten
        @tags = @tags.uniq
      end

      def tag(logger, &block)
        if logger.respond_to?(:tagged)
          logger.tagged(*(tags - current_tags_for(logger)), &block)
        else
          yield
        end
      end

      %i( debug info warn error fatal unknown ).each do |severity|
        define_method(severity) do |message = nil, &block|
          log severity, message, &block
        end
      end

      private
        def current_tags_for(logger)
          formatter = logger.formatter
          formatter.respond_to?(:current_tags) ? formatter.current_tags : []
        end

        def log(type, message, &block) # :doc:
          # Skip the tags for debug messages that won't be logged, as there are some
          # for every message sent to a client.
          return true if type == :debug && @logger.respond_to?(:debug?) && !@logger.debug?

          tag(@logger) { @logger.send type, message, &block }
        end
    end
  end
end
