# frozen_string_literal: true

require "active_support/core_ext/class/attribute"
require "active_support/notifications"

module ActiveSupport
  # Active Support \Subscriber
  # ==========================
  #
  # `ActiveSupport::Subscriber` is an object set to consume
  # ActiveSupport::Notifications. The subscriber dispatches notifications to
  # a registered object based on its given namespace.
  #
  # An example would be an Active Record subscriber responsible for collecting
  # statistics about queries:
  #
  # ```
  # module ActiveRecord
  #   class StatsSubscriber < ActiveSupport::Subscriber
  #     attach_to :active_record
  #
  #     def sql(event)
  #       Statsd.timing("sql.#{event.payload[:name]}", event.duration)
  #     end
  #   end
  # end
  # ```
  #
  # After configured, whenever a `"sql.active_record"` notification is
  # published, it will properly dispatch the event
  # (ActiveSupport::Notifications::Event) to the `sql` method.
  #
  # We can detach a subscriber as well:
  #
  # ```
  # ActiveRecord::StatsSubscriber.detach_from(:active_record)
  # ```
  class Subscriber
    class << self
      # Attach the subscriber to a namespace.
      def attach_to(namespace, subscriber = new, notifier = ActiveSupport::Notifications, inherit_all: false)
        @namespace  = namespace
        @subscriber = subscriber
        @notifier   = notifier

        subscribers << subscriber

        # Add event subscribers for all existing methods on the class.
        fetch_public_methods(subscriber, inherit_all).each do |event|
          add_event_subscriber(event)
        end
      end

      # Detach the subscriber from a namespace.
      def detach_from(namespace, notifier = ActiveSupport::Notifications)
        @namespace  = namespace
        @subscriber = find_attached_subscriber
        @notifier   = notifier

        return unless subscriber

        subscribers.delete(subscriber)

        # Remove event subscribers of all existing methods on the class.
        fetch_public_methods(subscriber, true).each do |event|
          remove_event_subscriber(event)
        end

        # Reset notifier so that event subscribers will not add for new methods added to the class.
        @notifier = nil
      end

      # Adds event subscribers for all new methods added to the class.
      def method_added(event)
        super
        # Only public methods are added as subscribers, and only if a notifier
        # has been set up. This means that subscribers will only be set up for
        # classes that call #attach_to.
        if public_method_defined?(event) && notifier
          add_event_subscriber(event)
        end
      end

      def subscribers
        @@subscribers ||= []
      end

      # Method names for the String patterns attached on this class, frozen and
      # replaced on change so that it can be read concurrently and from other
      # Ractors.
      attr_reader :event_method_names # :nodoc:

      private
        attr_reader :subscriber, :notifier, :namespace

        def add_event_subscriber(event) # :doc:
          return if invalid_event?(event)

          pattern = prepare_pattern(event)

          # Don't add multiple subscribers (e.g. if methods are redefined).
          return if pattern_subscribed?(pattern)

          if pattern.instance_of?(String) && (dot = pattern.index("."))
            @event_method_names = (@event_method_names || {}).merge(pattern => pattern[0, dot].to_sym).freeze
          end
          subscriber.patterns[pattern] = notifier.subscribe(pattern, subscriber)
        end

        def remove_event_subscriber(event) # :doc:
          return if invalid_event?(event)

          pattern = prepare_pattern(event)

          return unless pattern_subscribed?(pattern)

          notifier.unsubscribe(subscriber.patterns[pattern])
          subscriber.patterns.delete(pattern)
          @event_method_names = @event_method_names.except(pattern).freeze if @event_method_names&.key?(pattern)
        end

        def find_attached_subscriber
          subscribers.find { |attached_subscriber| attached_subscriber.instance_of?(self) }
        end

        def invalid_event?(event)
          %i{ start finish }.include?(event.to_sym)
        end

        def prepare_pattern(event)
          "#{event}.#{namespace}"
        end

        def pattern_subscribed?(pattern)
          subscriber.patterns.key?(pattern)
        end

        def fetch_public_methods(subscriber, inherit_all)
          subscriber.public_methods(inherit_all) - Subscriber.public_instance_methods(true)
        end
    end

    # Whether the handlers only read the wall clock and GC times of events,
    # not their CPU time or allocations, which then aren't measured.
    class_attribute :wall_clock_events, instance_writer: false, default: false # :nodoc:

    attr_reader :patterns # :nodoc:

    #: () -> void
    def initialize
      @patterns  = {}
      super
    end

    def call(event)
      name = event.name
      send(self.class.event_method_names&.[](name) || name[0, name.index(".")], event)
    end
  end
end
