# frozen_string_literal: true

require_relative "abstract_unit"
require "active_support/core_ext/module/delegation"
require "active_support/testing/ractors_assertions"

module Notifications
  class TestCase < ActiveSupport::TestCase
    def setup
      @old_notifier = ActiveSupport::Notifications.notifier
      @notifier = ActiveSupport::Notifications::Fanout.new
      ActiveSupport::Notifications.notifier = @notifier
      @events = []
      @named_events = []
      @subscription = @notifier.subscribe { |*args| @events << event(*args) }
      @named_subscription = @notifier.subscribe("named.subscription") { |*args| @named_events << event(*args) }
    end

    def teardown
      ActiveSupport::Notifications.notifier = @old_notifier
    end

  private
    def event(*args)
      ActiveSupport::Notifications::Event.new(*args)
    end
  end

  class SubscribeEventObjectsTest < TestCase
    def test_subscribe_events
      events = []
      @notifier.subscribe do |event|
        events << event
      end

      ActiveSupport::Notifications.instrument("foo")
      event = events.first
      assert event, "should have an event"
      assert_operator event.allocations, :>, 0
      assert_operator event.cpu_time, :>, 0
      assert_operator event.idle_time, :>=, 0
      assert_operator event.duration, :>, 0
    end

    def test_subscribe_to_events_where_payload_is_changed_during_instrumentation
      @notifier.subscribe do |event|
        assert_equal "success!", event.payload[:my_key]
      end

      ActiveSupport::Notifications.instrument("foo") do |payload|
        payload[:my_key] = "success!"
      end
    end

    def test_prepend_subscribe
      calls = []
      @notifier.subscribe("foo") do |event|
        calls << :first
      end

      @notifier.subscribe("foo") do |event|
        calls << :second
      end

      @notifier.subscribe("foo", prepend: true) do |event|
        calls << :prepended
      end

      ActiveSupport::Notifications.instrument("foo") do |payload|
        payload[:my_key] = "success!"
      end

      assert_equal([:prepended, :first, :second], calls)
    end

    def test_subscribe_to_events_can_handle_nested_hashes_in_the_paylaod
      @notifier.subscribe do |event|
        assert_equal "success!", event.payload[:some_key][:key_one]
        assert_equal "great_success!", event.payload[:some_key][:key_two]
      end

      ActiveSupport::Notifications.instrument("foo", some_key: { key_one: "success!" }) do |payload|
        payload[:some_key][:key_two] = "great_success!"
      end
    end

    def test_subscribe_via_top_level_api
      old_notifier = ActiveSupport::Notifications.notifier
      ActiveSupport::Notifications.notifier = ActiveSupport::Notifications::Fanout.new

      event = nil
      ActiveSupport::Notifications.subscribe("foo") do |e|
        event = e
      end

      ActiveSupport::Notifications.instrument("foo") do
        100.times { Object.new } # allocate at least 100 objects
      end

      assert event
      assert_operator event.allocations, :>=, 100
    ensure
      ActiveSupport::Notifications.notifier = old_notifier
    end

    def test_subscribe_with_a_single_arity_lambda_listener
      event_name = nil
      listener = ->(event) do
        event_name = event.name
      end

      @notifier.subscribe(&listener)
      ActiveSupport::Notifications.instrument("event_name")

      assert_equal "event_name", event_name
    end

    def test_subscribe_with_a_single_arity_callable_listener
      event_name = nil
      listener = Class.new do
        define_method :call do |event|
          event_name = event.name
        end
      end

      @notifier.subscribe(nil, listener.new)
      ActiveSupport::Notifications.instrument("event_name")

      assert_equal "event_name", event_name
    end
  end

  class TimedAndMonotonicTimedSubscriberTest < TestCase
    def test_subscribe
      event_name = "foo"
      class_of_started = nil
      class_of_finished = nil

      ActiveSupport::Notifications.subscribe(event_name) do |name, started, finished, unique_id, data|
        class_of_started = started.class
        class_of_finished = finished.class
      end

      ActiveSupport::Notifications.instrument(event_name)

      assert_equal [Time, Time], [class_of_started, class_of_finished]
    end

    def test_monotonic_subscribe
      event_name = "foo"
      class_of_started = nil
      class_of_finished = nil

      ActiveSupport::Notifications.monotonic_subscribe(event_name) do |name, started, finished, unique_id, data|
        class_of_started = started.class
        class_of_finished = finished.class
      end

      ActiveSupport::Notifications.instrument(event_name)

      assert_equal [Float, Float], [class_of_started, class_of_finished]
    end
  end

  class BuildHandleTest < TestCase
    def test_interleaved_event
      event_name = "foo"
      actual_times = []

      ActiveSupport::Notifications.subscribe(event_name) do |name, started, finished, unique_id, data|
        actual_times << [started, finished]
      end

      times = (1..4).map { |s| Time.new(2020, 1, 1) + s }

      instrumenter = ActiveSupport::Notifications.instrumenter
      travel_to times[0]
      handle1 = instrumenter.build_handle(event_name, {})
      handle2 = instrumenter.build_handle(event_name, {})

      handle1.start
      travel_to times[1]
      handle2.start
      travel_to times[2]
      handle1.finish
      travel_to times[3]
      handle2.finish

      assert_equal [
        # from when start1 was returned, to when its state passed to finish
        [times[0], times[2]],
        # from when start2 was returned, to when its state passed to finish
        [times[1], times[3]],
      ], actual_times
    end

    def test_subscribed_interleaved_with_event
      instrumenter = ActiveSupport::Notifications.instrumenter

      name    = "foo"
      events1 = []
      events2 = []

      callback1 = lambda { |event| events1 << event }
      callback2 = lambda { |event| events2 << event }

      ActiveSupport::Notifications.subscribed(callback1, name) do
        handle = instrumenter.build_handle(name, {})
        handle.start

        ActiveSupport::Notifications.subscribed(callback2, name) do
          handle.finish
        end
      end

      assert_equal 1, events1.size
      assert_empty events2

      assert_equal name, events1[0].name
      assert events1[0].time
      assert events1[0].end
    end
  end

  # Events that only have subscribers taking an `Event` don't use groups.
  class EventObjectSubscribersTest < TestCase
    class ListenerError < Exception; end

    def setup
      super
      @notifier = ActiveSupport::Notifications.notifier = ActiveSupport::Notifications::Fanout.new
      @notifier.subscribe("foo") { |event| @events << event }
      @instrumenter = ActiveSupport::Notifications.instrumenter
    end

    def test_instrument_calls_the_subscribers_once_the_block_has_run
      @notifier.subscribe(/foo/) { |event| @named_events << event }
      payload = { key: :value }

      result = ActiveSupport::Notifications.instrument("foo", payload) do |yielded|
        assert_same payload, yielded
        assert_empty @events
        yielded[:other_key] = :other_value
        :result
      end

      assert_equal :result, result
      assert_equal 1, @events.size
      assert_same @events.first, @named_events.first

      event = @events.first
      assert_equal "foo", event.name
      assert_same payload, event.payload
      assert_equal({ key: :value, other_key: :other_value }, event.payload)
      assert_equal @instrumenter.id, event.transaction_id
      assert_operator event.end, :>=, event.time
    end

    def test_instrument_without_a_block
      assert_nil ActiveSupport::Notifications.instrument("foo", key: :value)
      assert_equal [{ key: :value }], @events.map(&:payload)
    end

    def test_instrument_when_the_block_raises
      [StandardError, NotImplementedError, SignalException].each do |error_class|
        @events.clear
        error = error_class.new("INT")

        raised = assert_raises(error_class) do
          ActiveSupport::Notifications.instrument("foo", key: :value) { raise error }
        end

        assert_same error, raised
        assert_equal 1, @events.size
        assert_equal({ key: :value, exception: [error_class.name, error.message], exception_object: error }, @events.first.payload)
        assert_operator @events.first.end, :>=, @events.first.time
      end
    end

    def test_instrument_when_the_block_exits_early
      assert_equal(:thrown, catch(:done) do
        ActiveSupport::Notifications.instrument("foo") { throw :done, :thrown }
      end)
      assert_equal [:broken], [1].map { ActiveSupport::Notifications.instrument("foo") { break :broken } }

      assert_equal [{}, {}], @events.map(&:payload)
    end

    def test_instrument_does_not_call_the_subscribers_with_an_unfinished_event
      event = ActiveSupport::Notifications::Event.new("foo", nil, nil, @instrumenter.id, nil)

      [:start!, :finish!].each do |interrupted|
        stub_any_instance(ActiveSupport::Notifications::Event, instance: event) do
          event.stub(interrupted, -> { raise ListenerError }) do
            assert_raises(ListenerError) { ActiveSupport::Notifications.instrument("foo") { } }
          end
        end
        assert_empty @events
      end
    end

    def test_subscribers_are_not_called_when_a_measurement_fails_while_finishing
      [:now_cpu, :now_gc, :now, :now_allocations].each do |measurement|
        each_way_to_instrument do |instrument|
          event = ActiveSupport::Notifications::Event.new("foo", nil, nil, @instrumenter.id, nil)
          calls = 0
          fail_on_finish = -> { (calls += 1) == 2 ? raise(ListenerError) : 1 }

          stub_any_instance(ActiveSupport::Notifications::Event, instance: event) do
            event.stub(measurement, fail_on_finish) do
              assert_raises(ListenerError, &instrument)
            end
          end

          assert_equal 2, calls
          assert_empty @events, "should not be called when `#{measurement}` fails"
          assert_nil event.end
        end
      end
    end

    def test_handle_calls_the_subscribers_when_finished
      payload = { key: :value }
      handle = @instrumenter.build_handle("foo", payload)
      handle.start
      payload[:other_key] = :other_value
      assert_empty @events

      handle.finish
      assert_equal 1, @events.size
      assert_same payload, @events.first.payload
      assert_equal @instrumenter.id, @events.first.transaction_id
      assert_operator @events.first.end, :>=, @events.first.time
    end

    def test_handle_must_be_started_and_finished_exactly_once
      event_object_handle = @instrumenter.build_handle("foo", {})
      @notifier.subscribe("foo") { |*args| }
      mixed_handle = @instrumenter.build_handle("foo", {})

      [event_object_handle, mixed_handle].each do |handle|
        @events.clear

        assert_invalid_state(:started, :initialized) { handle.finish }
        assert_invalid_state(:started, :initialized) { handle.finish_with_values("foo", "id", {}) }

        handle.start
        assert_invalid_state(:initialized, :started) { handle.start }
        assert_empty @events

        handle.finish
        assert_invalid_state(:initialized, :finished) { handle.start }
        assert_invalid_state(:started, :finished) { handle.finish }
        assert_invalid_state(:started, :finished) { handle.finish_with_values("foo", "id", {}) }
        assert_equal 1, @events.size
      end
    end

    def test_handle_cannot_be_finished_again_after_a_subscriber_raises
      @notifier.subscribe("foo") { |event| raise ListenerError }
      handle = @instrumenter.build_handle("foo", {})
      handle.start

      assert_raises(ListenerError) { handle.finish }
      assert_invalid_state(:started, :finished) { handle.finish }
      assert_equal 1, @events.size
    end

    def test_nested_start_and_finish_use_the_payload_given_to_finish
      outer, inner = { level: :outer }, { level: :inner }

      @instrumenter.start("foo", { level: :unused })
      @instrumenter.start("foo", { level: :unused })
      @instrumenter.finish("foo", inner)
      @instrumenter.finish_with_state(nil, "foo", outer)

      assert_equal 2, @events.size
      assert_same inner, @events.first.payload
      assert_same outer, @events.last.payload
      assert_operator @events.last.duration, :>=, @events.first.duration
    end

    def test_all_subscribers_are_called_when_one_raises
      notifier = ActiveSupport::Notifications.notifier = ActiveSupport::Notifications::Fanout.new
      notifier.subscribe("foo") { |event| raise ListenerError, "first" }
      notifier.subscribe("foo") { |event| @events << event }

      each_way_to_instrument do |instrument|
        error = assert_raises(ListenerError, &instrument)
        assert_equal "first", error.message
        assert_equal 1, @events.size
      end
    end

    def test_all_subscribers_are_called_when_several_raise
      notifier = ActiveSupport::Notifications.notifier = ActiveSupport::Notifications::Fanout.new
      notifier.subscribe("foo") { |event| raise ListenerError, "first" }
      notifier.subscribe("foo") { |event| raise ListenerError, "second" }
      notifier.subscribe("foo") { |event| @events << event }

      each_way_to_instrument do |instrument|
        error = assert_raises(ActiveSupport::Notifications::InstrumentationSubscriberError, &instrument)
        assert_equal ["first", "second"], error.exceptions.map(&:message)
        assert_same error.exceptions.first, error.cause
        assert_equal 1, @events.size
      end
    end

    def test_subscriber_errors_are_flattened_when_there_are_other_kinds_of_subscribers
      notifier = ActiveSupport::Notifications.notifier = ActiveSupport::Notifications::Fanout.new
      notifier.subscribe("foo") { |event| raise ListenerError, "first" }
      notifier.subscribe("foo") { |event| raise ListenerError, "second" }
      notifier.subscribe("foo") { |*args| raise ListenerError, "third" }
      notifier.subscribe("foo") { |event| @events << event }

      each_way_to_instrument do |instrument|
        error = assert_raises(ActiveSupport::Notifications::InstrumentationSubscriberError, &instrument)
        assert_equal ["first", "second", "third"], error.exceptions.map(&:message)
        assert_equal 1, @events.size
      end
    end

    def test_a_subscriber_error_replaces_the_error_from_the_block
      @notifier.subscribe("foo") { |event| raise ListenerError }

      error = assert_raises(ListenerError) do
        ActiveSupport::Notifications.instrument("foo") { raise ArgumentError }
      end

      assert_instance_of ArgumentError, error.cause
      assert_same error.cause, @events.first.payload[:exception_object]
    end

    def test_changing_subscribers_while_instrumenting_only_affects_later_events
      late_events = []

      ActiveSupport::Notifications.instrument("foo", level: :outer) do
        callback = ->(event) { late_events << event }
        ActiveSupport::Notifications.subscribed(callback, "foo") do
          ActiveSupport::Notifications.instrument("foo", level: :inner)
        end
        ActiveSupport::Notifications.unsubscribe("foo")
        ActiveSupport::Notifications.instrument("foo", level: :unsubscribed)
      end

      assert_equal [:inner, :outer], @events.map { |event| event.payload[:level] }
      assert_equal [:inner], late_events.map { |event| event.payload[:level] }
    end

    private
      def each_way_to_instrument
        [
          -> { ActiveSupport::Notifications.instrument("foo") { } },
          -> { ActiveSupport::Notifications.instrumenter.instrument("foo") { } },
          -> { ActiveSupport::Notifications.instrumenter.build_handle("foo", {}).tap(&:start).finish },
        ].each do |instrument|
          @events.clear
          yield instrument
        end
      end

      def assert_invalid_state(expected, actual, &block)
        error = assert_raises(ArgumentError, &block)
        assert_equal "expected state to be #{expected.inspect} but was #{actual.inspect}", error.message
      end
  end

  class SubscribedTest < TestCase
    def test_subscribed
      name     = "foo"
      name2    = name * 2
      expected = [name, name]

      events   = []
      callback = lambda { |*_| events << _.first }
      ActiveSupport::Notifications.subscribed(callback, name) do
        ActiveSupport::Notifications.instrument(name)
        ActiveSupport::Notifications.instrument(name2)
        ActiveSupport::Notifications.instrument(name)
      end
      assert_equal expected, events

      ActiveSupport::Notifications.instrument(name)
      assert_equal expected, events
    end

    def test_subscribed_all_messages
      name     = "foo"
      name2    = name * 2
      expected = [name, name2, name]

      events   = []
      callback = lambda { |*_| events << _.first }
      ActiveSupport::Notifications.subscribed(callback) do
        ActiveSupport::Notifications.instrument(name)
        ActiveSupport::Notifications.instrument(name2)
        ActiveSupport::Notifications.instrument(name)
      end
      assert_equal expected, events

      ActiveSupport::Notifications.instrument(name)
      assert_equal expected, events
    end

    def test_subscribing_to_instrumentation_while_inside_it
      # the repro requires that there are no evented subscribers for the "foo" event,
      # so we have to duplicate some of the setup code
      old_notifier = ActiveSupport::Notifications.notifier
      ActiveSupport::Notifications.notifier = ActiveSupport::Notifications::Fanout.new

      ActiveSupport::Notifications.subscribe("foo", TestSubscriber.new)

      assert_nothing_raised do
        ActiveSupport::Notifications.instrument("foo") do
          ActiveSupport::Notifications.subscribe("foo") { }
        end
      end
    ensure
      ActiveSupport::Notifications.notifier = old_notifier
    end

    def test_timed_subscribed
      event_name = "foo"
      class_of_started = nil
      class_of_finished = nil
      callback = lambda do |name, started, finished, unique_id, data|
        class_of_started = started.class
        class_of_finished = finished.class
      end

      ActiveSupport::Notifications.subscribed(callback, event_name) do
        ActiveSupport::Notifications.instrument(event_name)
      end

      ActiveSupport::Notifications.instrument(event_name)

      assert_equal [Time, Time], [class_of_started, class_of_finished]
    end

    def test_monotonic_timed_subscribed
      event_name = "foo"
      class_of_started = nil
      class_of_finished = nil
      callback = lambda do |name, started, finished, unique_id, data|
        class_of_started = started.class
        class_of_finished = finished.class
      end

      ActiveSupport::Notifications.subscribed(callback, event_name, monotonic: true) do
        ActiveSupport::Notifications.instrument(event_name)
      end

      ActiveSupport::Notifications.instrument(event_name)

      assert_equal [Float, Float], [class_of_started, class_of_finished]
    end
  end

  class InspectTest < TestCase
    def test_inspect_output_is_small
      expected = "#<ActiveSupport::Notifications::Fanout (2 patterns)>"
      assert_equal expected, @notifier.inspect
    end
  end

  class UnsubscribeTest < TestCase
    def test_unsubscribing_removes_a_subscription
      @notifier.publish :foo
      @notifier.wait
      assert_equal [[:foo]], @events
      @notifier.unsubscribe(@subscription)
      @notifier.publish :foo
      @notifier.wait
      assert_equal [[:foo]], @events
    end

    def test_unsubscribing_by_name_removes_a_subscription
      @notifier.publish "named.subscription", :foo
      @notifier.wait
      assert_equal [["named.subscription", :foo]], @named_events
      @notifier.unsubscribe("named.subscription")
      @notifier.publish "named.subscription", :foo
      @notifier.wait
      assert_equal [["named.subscription", :foo]], @named_events
    end

    def test_unsubscribing_by_name_leaves_the_other_subscriptions
      @notifier.publish "named.subscription", :foo
      @notifier.wait
      assert_equal [["named.subscription", :foo]], @events
      @notifier.unsubscribe("named.subscription")
      @notifier.publish "named.subscription", :foo
      @notifier.wait
      assert_equal [["named.subscription", :foo], ["named.subscription", :foo]], @events
    end

    def test_unsubscribing_by_name_leaves_regexp_matched_subscriptions
      @matched_events = []
      @notifier.subscribe(/subscription/) { |*args| @matched_events << event(*args) }
      @notifier.publish("named.subscription", :before)
      @notifier.wait
      [@events, @named_events, @matched_events].each do |collector|
        assert_includes(collector, ["named.subscription", :before])
      end
      @notifier.unsubscribe("named.subscription")
      @notifier.publish("named.subscription", :after)
      @notifier.publish("other.subscription", :after)
      @notifier.wait
      assert_includes(@events, ["named.subscription", :after])
      assert_includes(@events, ["other.subscription", :after])
      assert_includes(@matched_events, ["other.subscription", :after])
      assert_not_includes(@matched_events, ["named.subscription", :after])
      assert_not_includes(@named_events, ["named.subscription", :after])
    end

  private
    def event(*args)
      args
    end
  end

  class TestSubscriber
    attr_reader :starts, :finishes, :publishes

    def initialize
      @starts    = []
      @finishes  = []
      @publishes = []
    end

    def start(*args);  @starts << args; end
    def finish(*args); @finishes << args; end
    def publish(*args); @publishes << args; end
  end

  class SyncPubSubTest < TestCase
    def test_events_are_published_to_a_listener
      @notifier.publish :foo
      @notifier.wait
      assert_equal [[:foo]], @events
    end

    def test_publishing_multiple_times_works
      @notifier.publish :foo
      @notifier.publish :foo
      @notifier.wait
      assert_equal [[:foo], [:foo]], @events
    end

    def test_publishing_after_a_new_subscribe_works
      @notifier.publish :foo
      @notifier.publish :foo

      @notifier.subscribe("not_existent") { |event| @events << event }

      @notifier.publish :foo
      @notifier.publish :foo
      @notifier.wait

      assert_equal [[:foo]] * 4, @events
    end

    def test_log_subscriber_with_string
      events = []
      @notifier.subscribe("1") { |*args| events << args }

      @notifier.publish "1"
      @notifier.publish "1.a"
      @notifier.publish "a.1"
      @notifier.wait

      assert_equal [["1"]], events
    end

    def test_log_subscriber_with_pattern
      events = []
      @notifier.subscribe(/\d/) { |*args| events << args }

      @notifier.publish "1"
      @notifier.publish "a.1"
      @notifier.publish "1.a"
      @notifier.wait

      assert_equal [["1"], ["a.1"], ["1.a"]], events
    end

    def test_multiple_log_subscribers
      @another = []
      @notifier.subscribe { |*args| @another << args }
      @notifier.publish :foo
      @notifier.wait

      assert_equal [[:foo]], @events
      assert_equal [[:foo]], @another
    end

    def test_publish_with_subscriber
      subscriber = TestSubscriber.new
      @notifier.subscribe nil, subscriber
      @notifier.publish :foo

      assert_equal [[:foo]], subscriber.publishes
    end

    private
      def event(*args)
        args
      end
  end

  class InstrumentationTest < TestCase
    delegate :instrument, to: ActiveSupport::Notifications

    def test_instrument_returns_block_result
      assert_equal 2, instrument(:awesome) { 1 + 1 }
    end

    def test_instrument_yields_the_payload_for_further_modification
      assert_equal 2, instrument(:awesome) { |p| p[:result] = 1 + 1 }
      assert_equal 1, @events.size
      assert_equal :awesome, @events.first.name
      assert_equal Hash[result: 2], @events.first.payload
    end

    def test_instrumenter_exposes_its_id
      assert_equal 20, ActiveSupport::Notifications.instrumenter.id.size
    end

    def test_nested_events_can_be_instrumented
      instrument(:awesome, payload: "notifications") do
        instrument(:wot, payload: "child") do
          1 + 1
        end

        assert_equal 1, @events.size
        assert_equal :wot, @events.first.name
        assert_equal Hash[payload: "child"], @events.first.payload
      end

      assert_equal 2, @events.size
      assert_equal :awesome, @events.last.name
      assert_equal Hash[payload: "notifications"], @events.last.payload
    end

    def test_instrument_publishes_when_exception_is_raised
      begin
        instrument(:awesome, payload: "notifications") do
          raise "FAIL"
        end
      rescue RuntimeError => e
        assert_equal "FAIL", e.message
      end

      assert_equal 1, @events.size
      assert_equal Hash[payload: "notifications",
        exception: ["RuntimeError", "FAIL"], exception_object: e], @events.last.payload
    end

    def test_event_is_pushed_even_without_block
      instrument(:awesome, payload: "notifications")
      assert_equal 1, @events.size
      assert_equal :awesome, @events.last.name
      assert_equal Hash[payload: "notifications"], @events.last.payload
    end
  end

  class EventTest < TestCase
    def test_events_are_initialized_with_details
      time = Time.now.to_f
      event = event(:foo, time, time + 0.01, random_id, {})

      assert_equal :foo, event.name
      assert_in_epsilon 10.0, event.duration, 0.01
    end

    def test_event_cpu_time_does_not_raise_error_when_start_or_finished_not_called
      time = Time.now
      event = event(:foo, time, time + 0.01, random_id, {})

      assert_equal 0, event.cpu_time
    end

    def test_events_consumes_information_given_as_payload
      event = event(:foo, Process.clock_gettime(Process::CLOCK_MONOTONIC), Process.clock_gettime(Process::CLOCK_MONOTONIC) + 1, random_id, payload: :bar)
      assert_equal Hash[payload: :bar], event.payload
    end

    def test_subscribe_raises_error_on_non_supported_arguments
      notifier = ActiveSupport::Notifications::Fanout.new

      assert_raises ArgumentError do
        notifier.subscribe(:symbol) { |*_| }
      end
      assert_raises ArgumentError do
        notifier.subscribe(Object.new) { |*_| }
      end
    end

    private
      def random_id
        @random_id ||= SecureRandom.hex(10)
      end
  end

  class NotificationSubscriptionTest < TestCase
    include ActiveSupport::Testing::RactorsAssertions

    def setup
      super

      ActiveSupport::Notifications.unsubscribe(@subscription)
      ActiveSupport::Notifications.unsubscribe(@named_subscription)
      @old_proc_action = ActiveSupport::Ractors.unshareable_proc_action
      ActiveSupport::Ractors.unshareable_proc_action = :raise
    end

    def teardown
      ActiveSupport::Ractors.unshareable_proc_action = @old_proc_action

      super
    end

    test "instrumenting an event with no subscribers inside a Ractor" do
      ActiveSupport::Notifications.subscribe("subscribed.event") { }

      value = on_ractor do
        ActiveSupport::Notifications.instrument("unsubscribed.event") { :ran }
      end

      assert_equal :ran, value
    end

    test "record and set subscriptions" do
      ActiveSupport::Notifications.subscribe("active_record.sql") { |event| event.payload[:called] = true }

      value = on_ractor do
        payload = {}
        ActiveSupport::Notifications.instrument("active_record.sql", payload)
        payload
      end

      assert_equal({ called: true }, value)
    end

    test "record and set subscriptions when using a regexp" do
      ActiveSupport::Notifications.subscribe("active_record.sql") { }
      ActiveSupport::Notifications.subscribe(/.*/) { |event| event.payload[:called] = true }

      value = on_ractor do
        payload = {}
        ActiveSupport::Notifications.instrument("active_record.sql", payload)
        payload
      end

      assert_equal({ called: true }, value)
    end

    class SilenceableTagger
      def initialize(tag, silenced)
        @tag, @silenced = tag, silenced
      end

      def call(event)
        event.payload[@tag] = true
      end

      def silenced?(name)
        @silenced
      end
    end

    test "record and set silenceable subscriptions" do
      ActiveSupport::Notifications.subscribe("one.event", SilenceableTagger.new(:active, false))
      ActiveSupport::Notifications.subscribe("two.event", SilenceableTagger.new(:active, false))
      ActiveSupport::Notifications.subscribe("two.event", SilenceableTagger.new(:silenced, true))

      value = on_ractor do
        ["one.event", "two.event"].map do |name|
          {}.tap { |payload| ActiveSupport::Notifications.instrument(name, payload) }
        end
      end

      assert_equal [{ active: true }, { active: true }], value
    end

    test "instrumenting a block that raises inside a Ractor" do
      ActiveSupport::Notifications.subscribe("raising.event") { |event| event.payload[:called] = true }

      value = on_ractor do
        payload = {}
        begin
          ActiveSupport::Notifications.instrument("raising.event", payload) { raise "FAIL" }
        rescue RuntimeError
          payload.except(:exception_object)
        end
      end

      assert_equal({ exception: ["RuntimeError", "FAIL"], called: true }, value)
    end

    test "using a handle inside a Ractor" do
      ActiveSupport::Notifications.subscribe("handle.event") { |event| event.payload[:called] = true }

      value = on_ractor do
        {}.tap do |payload|
          handle = ActiveSupport::Notifications.instrumenter.build_handle("handle.event", payload)
          handle.start
          handle.finish
        end
      end

      assert_equal({ called: true }, value)
    end

    if RUBY_VERSION >= "4.0"
      test "subscribing inside a Ractor does not affect the main Ractor" do
        value = on_ractor do
          ActiveSupport::Notifications.subscribe("local.event") { |event| event.payload[:called] = true }
          {}.tap { |payload| ActiveSupport::Notifications.instrument("local.event", payload) }
        end
        assert_equal({ called: true }, value)

        payload = {}
        ActiveSupport::Notifications.instrument("local.event", payload)
        assert_empty payload
        assert_not ActiveSupport::Notifications.notifier.listening?("local.event")
      end

      test "creating a subscription that's not ractor shareable raises an error" do
        outer = []

        assert_raises(Ractor::IsolationError) do
          ActiveSupport::Notifications.subscribe("active_record.sql") { outer }
        end
      end
    end
  end

  class CustomNotifierTest < ActiveSupport::TestCase
    class MinimalNotifier
      attr_reader :published

      def initialize
        @published = []
      end

      def listening?(name); true; end
      def subscribe(pattern = nil, callable = nil, monotonic: false, prepend: false, &block); end
      def start(name, id, payload); end
      def finish(name, id, payload, listener_state = nil); @published << name; end
    end

    def setup
      @old_notifier = ActiveSupport::Notifications.notifier
    end

    def teardown
      ActiveSupport::Notifications.notifier = @old_notifier
    end

    test "assigning a notifier that does not implement the snapshot protocol does not raise" do
      notifier = MinimalNotifier.new
      assert_nothing_raised do
        ActiveSupport::Notifications.notifier = notifier
      end
      assert_same notifier, ActiveSupport::Notifications.notifier
    end

    test "instrumenting through a notifier without the snapshot protocol works" do
      notifier = MinimalNotifier.new
      ActiveSupport::Notifications.notifier = notifier

      ActiveSupport::Notifications.instrument("custom.event") { }

      assert_equal ["custom.event"], notifier.published
    end

    test "subscribe on a notifier without the snapshot protocol does not raise" do
      ActiveSupport::Notifications.notifier = MinimalNotifier.new
      assert_nothing_raised do
        ActiveSupport::Notifications.subscribe("custom.event") { }
      end
    end
  end

  class CustomFanoutTest < TestCase
    class DeafFanout < ActiveSupport::Notifications::Fanout
      def listening?(name)
        super && name != "ignored"
      end
    end

    class TaggingFanout < ActiveSupport::Notifications::Fanout
      def build_handle(name, id, payload)
        super(name, id, payload.merge!(tagged: true))
      end
    end

    class FilteringFanout < ActiveSupport::Notifications::Fanout
      def all_listeners_for(name)
        super.take(1)
      end
    end

    def test_overriding_listening
      events = subscribe_to(DeafFanout.new)

      assert_equal :result, ActiveSupport::Notifications.instrument("ignored") { :result }
      assert_empty events

      assert_equal :result, ActiveSupport::Notifications.instrument("foo") { :result }
      assert_equal ["foo"], events.map(&:name)
    end

    def test_overriding_build_handle
      events = subscribe_to(TaggingFanout.new)

      ActiveSupport::Notifications.instrument("foo", key: :value) { }
      assert_equal [{ key: :value, tagged: true }], events.map(&:payload)
    end

    def test_overriding_all_listeners_for
      first_events = subscribe_to(FilteringFanout.new)
      second_events = []
      ActiveSupport::Notifications.subscribe { |event| second_events << event }

      ActiveSupport::Notifications.instrument("foo") { }
      assert_equal ["foo"], first_events.map(&:name)
      assert_empty second_events

      handle = ActiveSupport::Notifications.instrumenter.build_handle("bar", {})
      handle.start
      handle.finish
      assert_equal ["foo", "bar"], first_events.map(&:name)
      assert_empty second_events
    end

    private
      def subscribe_to(notifier)
        ActiveSupport::Notifications.notifier = notifier
        [].tap do |events|
          ActiveSupport::Notifications.subscribe { |event| events << event }
        end
      end
  end

  class FanoutLockingTest < ActiveSupport::TestCase
    # Signals when a thread is about to wait for the lock.
    class SignalingMutex < Mutex
      attr_reader :waiting

      def initialize
        super
        @waiting = Queue.new
      end

      def synchronize
        @waiting << true if locked?
        super
      end
    end

    def test_groups_can_be_looked_up_while_subscribing
      notifier = ActiveSupport::Notifications::Fanout.new
      notifier.subscribe("foo") { |event| }
      mutex = SignalingMutex.new
      notifier.instance_variable_set(:@mutex, mutex)

      # The cache is cleared while holding the lock that protects subscriptions.
      # Don't clear it until the reader needs that lock too.
      clearing = Queue.new
      reader_waited = nil
      notifier.define_singleton_method(:clear_cache) do |*args|
        clearing << true
        reader_waited = mutex.waiting.pop(timeout: 5)
        super(*args)
      end

      writer = Thread.new { notifier.subscribe("foo") { |event| } }
      assert clearing.pop(timeout: 5), "subscribing should clear the cache"
      reader = Thread.new { notifier.groups_for("foo") }

      assert writer.join(5), "subscribing should not wait for the lookup"
      assert reader.join(5), "looking up should not wait forever"
      assert reader_waited, "looking up should wait for the lock"
      assert_equal 2, reader.value.values.sum(&:size)
      assert_equal 2, notifier.groups_for("foo").values.sum(&:size)
    ensure
      [writer, reader].compact.each(&:kill).each(&:join)
    end

    def test_subclass_groups_lookup_does_not_cache_stale_listeners_while_subscribing
      subclass = Class.new(ActiveSupport::Notifications::Fanout)
      notifier = subclass.new
      notifier.subscribe("foo") { |event| }
      assert_equal 1, notifier.all_listeners_for("foo").size

      mutex = SignalingMutex.new
      notifier.instance_variable_set(:@mutex, mutex)

      # Pause the writer after replacing @registry and before clear_cache.
      clearing = Queue.new
      reader_waited = nil
      notifier.define_singleton_method(:clear_cache) do |*args|
        clearing << true
        reader_waited = mutex.waiting.pop(timeout: 5)
        super(*args)
      end

      writer = Thread.new { notifier.subscribe("foo") { |event| } }
      assert clearing.pop(timeout: 5), "subscribing should clear the cache"
      reader = Thread.new { notifier.groups_for("foo") }

      assert writer.join(5), "subscribing should not wait for the lookup"
      assert reader.join(5), "looking up should not wait forever"
      assert reader_waited, "looking up should wait for the lock"
      assert_equal 2, reader.value.values.sum(&:size)
      assert_equal 2, notifier.groups_for("foo").values.sum(&:size)
    ensure
      [writer, reader].compact.each(&:kill).each(&:join)
    end
  end

  class FanoutCacheTest < TestCase
    def setup
      super
      @notifier = ActiveSupport::Notifications.notifier = ActiveSupport::Notifications::Fanout.new
      @notifier.subscribe("foo") { |event| @events << event }
      @notifier.subscribe(/^foo/) { |event| @named_events << event }
    end

    def test_unmatched_names_are_cached_once_without_any_wrapper
      ActiveSupport::Notifications.instrument("instrument") { }
      ActiveSupport::Notifications.instrumenter.instrument("instrumenter") { }
      ActiveSupport::Notifications.instrumenter.build_handle("handle", {})

      assert_empty cache(:@all_listeners_for).keys
      assert_equal ["handle", "instrument", "instrumenter"], cache(:@groups_for).keys.sort
      cache(:@groups_for).each_value do |groups|
        assert_same ActiveSupport::Notifications::Fanout::NO_GROUPS, groups
      end
    end

    def test_groups_are_cached_without_any_wrapper_unless_there_are_silenceable_subscribers
      ActiveSupport::Notifications.instrument("foo") { }

      assert_empty cache(:@all_listeners_for).keys
      assert_same @notifier.groups_for("foo"), cache(:@groups_for)["foo"]
    end

    def test_asking_whether_anyone_is_listening_does_not_look_up_the_groups
      assert_not @notifier.listening?("bar")
      assert @notifier.listening?("foo")

      assert_equal ["bar", "foo"], cache(:@all_listeners_for).keys.sort
      assert_empty cache(:@groups_for).keys
    end

    def test_unmatched_names_can_be_subscribed_to_later
      ["bar", /^bar/].each do |pattern|
        @events.clear
        ActiveSupport::Notifications.instrument("bar") { }
        assert_not @notifier.listening?("bar")

        subscription = @notifier.subscribe(pattern) { |event| @events << event }
        ActiveSupport::Notifications.instrument("bar") { }
        assert @notifier.listening?("bar")
        assert_equal ["bar"], @events.map(&:name)

        @notifier.unsubscribe(subscription)
        ActiveSupport::Notifications.instrument("bar") { }
        assert_not @notifier.listening?("bar")
        assert_equal ["bar"], @events.map(&:name)
      end
    end

    private
      def cache(name)
        @notifier.instance_variable_get(name)
      end
  end

  class SilencedSubscribersTest < TestCase
    class SilenceableSubscriber
      attr_accessor :silenced
      attr_reader :events

      def initialize
        @silenced = true
        @events = []
      end

      def call(event)
        @events << event
      end

      def silenced?(name)
        @silenced
      end
    end

    def test_silenced_subscribers_are_skipped_without_affecting_the_others
      silenceable = SilenceableSubscriber.new
      @notifier.subscribe("silence.me", silenceable)

      ActiveSupport::Notifications.instrument("silence.me")
      assert_empty silenceable.events
      assert_equal 1, @events.count { |event| event.name == "silence.me" }

      silenceable.silenced = false
      ActiveSupport::Notifications.instrument("silence.me")
      assert_equal ["silence.me"], silenceable.events.map(&:name)
      assert_equal 2, @events.count { |event| event.name == "silence.me" }
    end

    def test_nobody_is_listening_when_every_subscriber_is_silenced
      notifier = ActiveSupport::Notifications::Fanout.new
      silenceable = SilenceableSubscriber.new
      notifier.subscribe("silence.me", silenceable)

      assert_false notifier.listening?("silence.me")
      assert_empty notifier.listeners_for("silence.me")

      silenceable.silenced = false
      assert_true notifier.listening?("silence.me")
      assert_equal 1, notifier.listeners_for("silence.me").size
    end

    def test_groups_are_not_rebuilt_for_a_single_silenceable_subscriber
      silenceable = SilenceableSubscriber.new
      @notifier.subscribe("silence.me", silenceable)

      silenced_groups = @notifier.groups_for("silence.me")
      assert_same silenced_groups, @notifier.groups_for("silence.me")

      silenceable.silenced = false
      active_groups = @notifier.groups_for("silence.me")
      assert_not_equal silenced_groups, active_groups
      assert_same active_groups, @notifier.groups_for("silence.me")

      silenceable.silenced = true
      assert_same silenced_groups, @notifier.groups_for("silence.me")
    end

    def test_groups_are_frozen_and_not_rebuilt_without_silenceable_subscribers
      notifier = ActiveSupport::Notifications::Fanout.new
      assert_empty notifier.groups_for("foo")
      assert_same notifier.groups_for("foo"), notifier.groups_for("foo")

      notifier.subscribe("foo") { |event| }
      groups = notifier.groups_for("foo")
      assert_equal 1, groups.size
      assert_predicate groups, :frozen?
      assert_same groups, notifier.groups_for("foo")
    end

    def test_groups_are_not_rebuilt_when_all_silenceable_subscribers_are_silenced
      silenceables = Array.new(2) { SilenceableSubscriber.new }
      silenceables.each { |silenceable| @notifier.subscribe("silence.me", silenceable) }

      silenced_groups = @notifier.groups_for("silence.me")
      assert_predicate silenced_groups, :frozen?
      assert_same silenced_groups, @notifier.groups_for("silence.me")

      silenceables.last.silenced = false
      assert_not_same silenced_groups, @notifier.groups_for("silence.me")
      ActiveSupport::Notifications.instrument("silence.me")
      assert_equal [0, 1], silenceables.map { |silenceable| silenceable.events.size }

      silenceables.last.silenced = true
      assert_same silenced_groups, @notifier.groups_for("silence.me")
    end

    def test_silencing_is_only_checked_once_per_event
      [1, 2].each do |count|
        notifier = ActiveSupport::Notifications.notifier = ActiveSupport::Notifications::Fanout.new
        checks = 0
        silenceables = Array.new(count) do
          SilenceableSubscriber.new.tap do |silenceable|
            silenceable.define_singleton_method(:silenced?) { |name| checks += 1; super(name) }
            notifier.subscribe("silence.me", silenceable)
          end
        end

        [true, false].each do |silenced|
          silenceables.each { |silenceable| silenceable.silenced = silenced }
          checks = 0
          assert_equal :result, ActiveSupport::Notifications.instrument("silence.me") { :result }
          assert_equal count, checks
          assert_equal silenced, silenceables.all? { |silenceable| silenceable.events.empty? }
        end
      end
    end

    def test_silenceable_subscribers_are_called_after_the_others_of_their_kind
      notifier = ActiveSupport::Notifications.notifier = ActiveSupport::Notifications::Fanout.new
      calls = []
      silenceable = SilenceableSubscriber.new
      silenceable.define_singleton_method(:call) { |event| calls << :silenceable }

      notifier.subscribe("silence.me", silenceable)
      notifier.subscribe("silence.me") { |*args| calls << :timed }
      notifier.subscribe("silence.me") { |event| calls << :event_object }

      ActiveSupport::Notifications.instrument("silence.me")
      assert_equal [:timed, :event_object], calls

      calls.clear
      silenceable.silenced = false
      ActiveSupport::Notifications.instrument("silence.me")
      assert_equal [:timed, :event_object, :silenceable], calls
    end

    def test_silenceable_subscribers_are_silenced_independently
      first, second = SilenceableSubscriber.new, SilenceableSubscriber.new
      @notifier.subscribe("silence.me", first)
      ActiveSupport::Notifications.instrument("silence.me")
      second_subscription = @notifier.subscribe("silence.me", second)

      [true, false].repeated_permutation(2) do |silenced|
        first.silenced, second.silenced = silenced
        [first, second].each { |subscriber| subscriber.events.clear }

        ActiveSupport::Notifications.instrument("silence.me")
        assert_equal silenced, [first.events.empty?, second.events.empty?]
      end

      @notifier.unsubscribe(second_subscription)
      first.silenced = false
      ActiveSupport::Notifications.instrument("silence.me")
      assert_equal [2, 1], [first.events.size, second.events.size]
    end

    def test_silencing_is_decided_when_the_event_starts
      silenceable = SilenceableSubscriber.new
      @notifier.subscribe("silence.me", silenceable)

      ActiveSupport::Notifications.instrument("silence.me") { silenceable.silenced = false }
      assert_empty silenceable.events

      ActiveSupport::Notifications.instrument("silence.me") { silenceable.silenced = true }
      assert_equal 1, silenceable.events.size
    end

    def test_unsubscribing_a_silenceable_subscriber_while_instrumenting
      silenceable = SilenceableSubscriber.new
      silenceable.silenced = false
      subscription = @notifier.subscribe("silence.me", silenceable)

      ActiveSupport::Notifications.instrument("silence.me") { @notifier.unsubscribe(subscription) }
      assert_equal 1, silenceable.events.size

      ActiveSupport::Notifications.instrument("silence.me")
      assert_equal 1, silenceable.events.size
    end

    def test_nested_events_with_a_silenceable_subscriber
      silenceable = SilenceableSubscriber.new
      silenceable.silenced = false
      @notifier.subscribe("silence.me", silenceable)

      assert_raises(RuntimeError) do
        ActiveSupport::Notifications.instrument("silence.me", level: :outer) do
          ActiveSupport::Notifications.instrument("silence.me", level: :inner) { }
          raise "FAIL"
        end
      end

      inner, outer = silenceable.events
      assert_equal({ level: :inner }, inner.payload)
      assert_equal :outer, outer.payload[:level]
      assert_equal ["RuntimeError", "FAIL"], outer.payload[:exception]
      assert_operator outer.duration, :>=, inner.duration
    end
  end
end
