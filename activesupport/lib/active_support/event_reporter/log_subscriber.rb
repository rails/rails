# frozen_string_literal: true

require "concurrent/map"
require "active_support/core_ext/class/attribute"

module ActiveSupport
  class EventReporter
    class LogSubscriber
      include ColorizeLogging

      LOG_LEVELS = [:debug, :info, :warn, :error].freeze

      class << self
        def event_method_for(name) # :nodoc:
          methods = event_methods
          methods[name] || begin
            event_method = name[(name.index(".") || -1) + 1, name.length].freeze
            methods.compute_if_absent(-name.to_s) { event_method }
          end
        end

        # Event name => event method name, shared across subclasses: the mapping
        # is derived from the name alone, and computing it allocates a substring.
        def event_methods
          ActiveSupport::Ractors.store_if_absent(:active_support_event_log_subscriber_event_methods) { Concurrent::Map.new }
        end
        private :event_methods

        # Sets the level an event is logged at. With +if+, the event is only
        # logged while the condition returns true.
        #
        #   event_log_level :fragment_cache, :info, if: -> { ActionController::Base.enable_fragment_cache_logging }
        def event_log_level(method_name, level, if: nil)
          self.log_levels = log_levels.merge(method_name.to_s => level).freeze
          condition = binding.local_variable_get(:if)
          self.log_conditions = ActiveSupport::Ractors.try_make_shareable(log_conditions.merge(method_name.to_s => condition)).freeze
        end

        def logger
          @logger || default_logger
        end

        def default_logger
          raise NotImplementedError
        end

        attr_writer :logger
        attr_accessor :namespace

        def subscription_filter
          NamespaceFilter.new(namespace)
        end
      end

      class_attribute :log_levels, default: {}.freeze # :nodoc:
      class_attribute :log_conditions, default: {}.freeze # :nodoc:

      # Set to `false` in subclasses that never read `event[:source_location]`, so
      # the event reporter can skip capturing it.
      class_attribute :needs_source_location, default: true, instance_writer: false

      def emit(event)
        event_method = self.class.event_method_for(event[:name])

        public_send(event_method, event) if log_level_satisfied?(event_method)
      end

      # Whether an event with this name would currently be logged, so that
      # the event reporter can skip building events this subscriber would
      # discard. Deliberately not memoized: the answer changes with the
      # logger's level.
      def consumes?(name)
        log_level_satisfied?(self.class.event_method_for(name))
      end

      def logger
        self.class.logger
      end

      private
        def namespace
          self.class.namespace
        end

        def log_level_satisfied?(event_method)
          return false unless logger = self.logger

          condition = log_conditions[event_method]
          return false if condition && !condition.call

          case log_levels[event_method]
          when :debug then logger.debug?
          when :info then logger.info?
          when :warn then logger.warn?
          when :error then logger.error?
          else false
          end
        end
    end
  end
end
