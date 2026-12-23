# frozen_string_literal: true

require "concurrent/map"
require "active_support/core_ext/object/try"
require "active_support/ractors"

module ActiveSupport
  module Notifications
    class InstrumentationSubscriberError < RuntimeError
      attr_reader :exceptions

      #: (Array[Exception]) -> void
      def initialize(exceptions)
        @exceptions = exceptions
        exception_class_names = exceptions.map { |e| e.class.name }
        super "Exception(s) occurred within instrumentation subscribers: #{exception_class_names.join(', ')}"
      end
    end

    module FanoutIteration # :nodoc:
      private
        def iterate_guarding_exceptions(collection)
          case collection.size
          when 0
          when 1
            yield collection.first
          else
            exceptions = nil

            collection.each do |s|
              yield s
            rescue Exception => e
              exceptions ||= []
              exceptions << e
            end

            if exceptions
              exceptions = exceptions.flat_map do |exception|
                exception.is_a?(InstrumentationSubscriberError) ? exception.exceptions : [exception]
              end
              if exceptions.size == 1
                raise exceptions.first
              else
                raise InstrumentationSubscriberError.new(exceptions), cause: exceptions.first
              end
            end
          end

          collection
        end
    end

    # This is a default queue implementation that ships with Notifications.
    # It just pushes events to all registered log subscribers.
    #
    # This class is thread safe. All methods are reentrant.
    class Fanout
      # An immutable set of subscriptions, replaced rather than mutated, so that
      # it can be shared with other Ractors as a whole.
      class Registry # :nodoc:
        NO_PATTERNS = {}.freeze
        NO_SUBSCRIBERS = [].freeze

        attr_reader :string_subscribers, :other_subscribers

        def initialize(string_subscribers = NO_PATTERNS, other_subscribers = NO_SUBSCRIBERS)
          @string_subscribers = string_subscribers
          @other_subscribers = other_subscribers
          freeze
        end

        def [](pattern)
          @string_subscribers[pattern] || NO_SUBSCRIBERS
        end

        def size
          @string_subscribers.size + @other_subscribers.size
        end

        def add(subscriber, prepend: false)
          pattern = subscriber.pattern

          if String === pattern
            listeners = self[pattern]
            with_pattern(pattern, prepend ? [subscriber, *listeners] : [*listeners, subscriber])
          else
            with_other_subscribers([*@other_subscribers, subscriber])
          end
        end

        def delete(subscriber)
          pattern = subscriber.try(:pattern)

          if String === pattern
            with_pattern(pattern, self[pattern] - [subscriber])
          else
            with_other_subscribers(@other_subscribers - [subscriber])
          end
        end

        def delete_pattern(pattern)
          with_pattern(pattern, NO_SUBSCRIBERS)
        end

        private
          def with_pattern(pattern, listeners)
            string_subscribers =
              if listeners.empty?
                @string_subscribers.except(pattern)
              else
                @string_subscribers.merge(pattern => listeners.freeze)
              end

            Registry.new(string_subscribers.freeze, @other_subscribers)
          end

          def with_other_subscribers(other_subscribers)
            Registry.new(@string_subscribers, other_subscribers.freeze)
          end
      end

      #: () -> void
      def initialize
        @mutex = Mutex.new
        @registry = Registry.new
        @all_listeners_for = Concurrent::Map.new
        @groups_for = Concurrent::Map.new
      end

      def to_ractor_snapshot # :nodoc:
        @registry
      end

      def load_ractor_snapshot(registry) # :nodoc:
        @mutex.synchronize do
          @registry = registry
          clear_cache
        end
      end

      def inspect # :nodoc:
        "#<#{self.class} (#{@registry.size} patterns)>"
      end

      def subscribe(pattern = nil, callable = nil, monotonic: false, prepend: false, &block)
        block = ActiveSupport::Ractors.try_shareable_proc(block) if block

        subscriber = Subscribers.new(pattern, callable || block, monotonic)
        @mutex.synchronize do
          case pattern
          when String
            @registry = @registry.add(subscriber, prepend: prepend)
            clear_cache(pattern)
          when NilClass, Regexp
            if prepend
              raise ArgumentError, "Cannot prepend Regex subscribers"
            end
            @registry = @registry.add(subscriber)
            clear_cache
          else
            raise ArgumentError,  "pattern must be specified as a String, Regexp or empty"
          end
        end
        subscriber
      end

      def unsubscribe(subscriber_or_name)
        @mutex.synchronize do
          case subscriber_or_name
          when String
            @registry = @registry.delete_pattern(subscriber_or_name)
            @registry.other_subscribers.each { |sub| sub.unsubscribe!(subscriber_or_name) }
            clear_cache(subscriber_or_name)
          else
            pattern = subscriber_or_name.try(:pattern)
            pattern = nil unless String === pattern

            @registry = @registry.delete(subscriber_or_name)
            clear_cache(pattern)
          end
        end
      end

      def clear_cache(key = nil) # :nodoc:
        if key
          @all_listeners_for.delete(key)
          @groups_for.delete(key)
        else
          @all_listeners_for.clear
          @groups_for.clear
        end
      end

      class BaseGroup # :nodoc:
        include FanoutIteration

        def initialize(listeners, name, id, payload)
          @listeners = listeners
        end

        def each(&block)
          iterate_guarding_exceptions(@listeners, &block)
        end
      end

      class BaseTimeGroup < BaseGroup # :nodoc:
        def start(name, id, payload)
          @start_time = now
        end

        def finish(name, id, payload)
          stop_time = now
          each do |listener|
            listener.call(name, @start_time, stop_time, id, payload)
          end
        end
      end

      class MonotonicTimedGroup < BaseTimeGroup # :nodoc:
        private
          def now
            Process.clock_gettime(Process::CLOCK_MONOTONIC)
          end
      end

      class TimedGroup < BaseTimeGroup # :nodoc:
        private
          def now
            Time.now
          end
      end

      class EventedGroup < BaseGroup # :nodoc:
        def start(name, id, payload)
          each do |s|
            s.start(name, id, payload)
          end
        end

        def finish(name, id, payload)
          each do |s|
            s.finish(name, id, payload)
          end
        end
      end

      class EventObjectGroup < BaseGroup # :nodoc:
        def start(name, id, payload)
          @event = build_event(name, id)
          @event.start!
        end

        def finish(name, id, payload)
          @event.payload = payload
          @event.finish!

          each do |s|
            s.call(@event)
          end
        end

        private
          def build_event(name, id)
            ActiveSupport::Notifications::Event.new name, nil, nil, id, nil
          end
      end

      class WallClockEventObjectGroup < EventObjectGroup # :nodoc:
        private
          def build_event(name, id)
            ActiveSupport::Notifications::WallClockEvent.new name, nil, nil, id, nil
          end
      end

      def group_listeners(listeners) # :nodoc:
        listeners.group_by(&:group_class).transform_values do |s|
          s.map(&:delegate).freeze
        end.freeze
      end

      def groups_for(name) # :nodoc:
        silenceable_groups, groups, sole_silenceable, all_groups = @groups_for.compute_if_absent(name) do
          silenceable, others = all_listeners_for(name).partition(&:silenceable)
          grouped = [group_listeners(silenceable), group_listeners(others)]
          if silenceable.size == 1
            grouped.push(silenceable.first.delegate, group_listeners(others + silenceable))
          end
          grouped
        end

        # Few events have more than one silenceable subscriber. With only one,
        # the result is either of two sets of groups, so both are built upfront.
        if sole_silenceable
          return sole_silenceable.silenced?(name) ? groups : all_groups
        end

        unless silenceable_groups.empty?
          silenceable_groups.each do |group_class, subscriptions|
            # Built in a single pass so that events whose silenceable
            # subscribers are all silenced (debug-level subscribers in
            # production, on every SQL and render event) allocate nothing.
            active_subscriptions = nil
            subscriptions.each do |s|
              (active_subscriptions ||= []) << s unless s.silenced?(name)
            end

            if active_subscriptions
              groups = groups.dup if groups.frozen?
              base_groups = groups[group_class]
              groups[group_class] = base_groups ? base_groups + active_subscriptions : active_subscriptions
            end
          end
        end

        groups
      end

      # A `Handle` is used to record the start and finish time of event.
      #
      # Both #start and #finish must each be called exactly once.
      #
      # Where possible, it's best to use the block form: ActiveSupport::Notifications.instrument.
      # `Handle` is a low-level API intended for cases where the block form can't be used.
      #
      # ```
      # handle = ActiveSupport::Notifications.instrumenter.build_handle("my.event", {})
      # begin
      #   handle.start
      #   # work to be instrumented
      # ensure
      #   handle.finish
      # end
      # ```
      class Handle
        include FanoutIteration

        def initialize(name, id, groups, payload) # :nodoc:
          @name = name
          @id = id
          @payload = payload
          @groups = groups
          @state = :initialized
        end

        def start
          ensure_state! :initialized
          @state = :started

          iterate_guarding_exceptions(@groups) do |group|
            group.start(@name, @id, @payload)
          end
        end

        def finish
          finish_with_values(@name, @id, @payload)
        end

        def finish_with_values(name, id, payload) # :nodoc:
          ensure_state! :started
          @state = :finished

          iterate_guarding_exceptions(@groups) do |group|
            group.finish(name, id, payload)
          end
        end

        private
          def ensure_state!(expected)
            if @state != expected
              raise ArgumentError, "expected state to be #{expected.inspect} but was #{@state.inspect}"
            end
          end
      end

      module NullHandle # :nodoc:
        extend self

        def start
        end

        def finish
        end

        def finish_with_values(_name, _id, _payload)
        end
      end

      include FanoutIteration

      def build_handle(name, id, payload)
        groups = groups_for(name)

        if groups.empty?
          NullHandle
        else
          instances = []
          groups.each do |group_klass, grouped_listeners|
            instances << group_klass.new(grouped_listeners, name, id, payload)
          end
          Handle.new(name, id, instances, payload)
        end
      end

      def start(name, id, payload)
        handle_stack = (IsolatedExecutionState[:_fanout_handle_stack] ||= [])
        handle = build_handle(name, id, payload)
        handle_stack << handle
        handle.start
      end

      def finish(name, id, payload, listeners = nil)
        handle_stack = IsolatedExecutionState[:_fanout_handle_stack]
        handle = handle_stack.pop
        handle.finish_with_values(name, id, payload)
      end

      def publish(name, ...)
        iterate_guarding_exceptions(listeners_for(name)) { |s| s.publish(name, ...) }
      end

      def publish_event(event)
        iterate_guarding_exceptions(listeners_for(event.name)) { |s| s.publish_event(event) }
      end

      def all_listeners_for(name)
        # this is correctly done double-checked locking (Concurrent::Map's lookups have volatile semantics)
        @all_listeners_for[name] || @mutex.synchronize do
          # use synchronisation when accessing @registry
          @all_listeners_for[name] ||=
            @registry[name] + @registry.other_subscribers.select { |s| s.subscribed_to?(name) }
        end
      end

      def listeners_for(name)
        all_listeners_for(name).reject { |s| s.silenced?(name) }
      end

      #: (String) -> bool
      def listening?(name)
        all_listeners_for(name).any? { |s| !s.silenced?(name) }
      end

      # This is a sync queue, so there is no waiting.
      def wait
      end

      module Subscribers # :nodoc:
        def self.new(pattern, listener, monotonic)
          subscriber_class = monotonic ? MonotonicTimed : Timed

          if listener.respond_to?(:start) && listener.respond_to?(:finish)
            subscriber_class = Evented
          else
            # Doing this to detect a single argument block or callable
            # like `proc { |x| }` vs `proc { |*x| }`, `proc { |**x| }`,
            # or `proc { |x, **y| }`
            procish = listener.respond_to?(:parameters) ? listener : listener.method(:call)

            if procish.arity == 1 && procish.parameters.length == 1
              subscriber_class = EventObject
            end
          end

          subscriber_class.new(pattern, listener)
        end

        class Matcher # :nodoc:
          attr_reader :pattern, :exclusions

          def self.wrap(pattern)
            if String === pattern
              pattern
            elsif pattern.nil?
              AllMessages.new
            else
              new(pattern)
            end
          end

          def initialize(pattern)
            @pattern = pattern
            @exclusions = Set.new
          end

          def unsubscribe!(name)
            exclusions << -name if pattern === name
          end

          def ===(name)
            pattern === name && !exclusions.include?(name)
          end

          class AllMessages
            def ===(name)
              true
            end

            def unsubscribe!(*)
              false
            end
          end
        end

        class Evented # :nodoc:
          attr_reader :pattern, :delegate, :silenceable

          def initialize(pattern, delegate)
            @pattern = Matcher.wrap(pattern)
            @delegate = delegate
            @silenceable = delegate.respond_to?(:silenced?)
            @can_publish = delegate.respond_to?(:publish)
            @can_publish_event = delegate.respond_to?(:publish_event)
          end

          def group_class
            EventedGroup
          end

          def publish(...)
            if @can_publish
              @delegate.publish(...)
            end
          end

          def publish_event(event)
            if @can_publish_event
              @delegate.publish_event event
            else
              publish(event.name, event.time, event.end, event.transaction_id, event.payload)
            end
          end

          def silenced?(name)
            @silenceable && @delegate.silenced?(name)
          end

          def subscribed_to?(name)
            pattern === name
          end

          def unsubscribe!(name)
            pattern.unsubscribe!(name)
          end
        end

        class Timed < Evented # :nodoc:
          def group_class
            TimedGroup
          end

          def publish(...)
            @delegate.call(...)
          end
        end

        class MonotonicTimed < Timed # :nodoc:
          def group_class
            MonotonicTimedGroup
          end
        end

        class EventObject < Evented
          attr_reader :group_class

          def initialize(pattern, delegate)
            super
            # Subscribers that only read the wall clock and GC times of events
            # get events that don't measure CPU time and allocations.
            wall_clock = delegate.respond_to?(:wall_clock_events?) && delegate.wall_clock_events?
            @group_class = wall_clock ? WallClockEventObjectGroup : EventObjectGroup
          end

          def publish_event(event)
            @delegate.call event
          end
        end
      end
    end
  end
end
