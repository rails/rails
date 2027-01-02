# frozen_string_literal: true

require_relative "abstract_unit"
require "active_support/testing/event_reporter_assertions"

class StructuredEventSubscriberTest < ActiveSupport::TestCase
  include ActiveSupport::Testing::EventReporterAssertions

  class TestEventReporterSubscriber
    def emit(payload)
    end
  end

  class TestSubscriber < ActiveSupport::StructuredEventSubscriber
    class DebugOnlyError < StandardError
    end

    def event(event)
      emit_event("test.event", **event.payload)
    end

    def debug_only_event(event)
      raise DebugOnlyError
    end
    debug_only :debug_only_event
  end

  setup do
    @subscriber = TestSubscriber.new
    @old_debug_mode = ActiveSupport.event_reporter.debug_mode?
    ActiveSupport.event_reporter.debug_mode = false
  end

  teardown do
    ActiveSupport.event_reporter.debug_mode = @old_debug_mode
    TestSubscriber.detach_from :test
    ActiveSupport::StructuredEventSubscriber.detach_from :test
  end

  def test_silenced
    reporter = ActiveSupport::EventReporter.new(raise_on_error: true)
    reporter.debug_mode = false

    ActiveSupport.stub(:event_reporter, reporter) do
      assert_true @subscriber.silenced?("event.test")

      reporter.subscribe(TestEventReporterSubscriber.new)
      assert_false @subscriber.silenced?("event.test")

      @subscriber.silenced_events = { "debug_only_event.test" => true }
      assert_true @subscriber.silenced?("debug_only_event.test")

      reporter.debug_mode = true
      assert_false @subscriber.silenced?("debug_only_event.test")
    end
  end

  def test_emitting
    reporter = ActiveSupport::EventReporter.new(raise_on_error: true)

    ActiveSupport.stub(:event_reporter, reporter) do
      assert_false @subscriber.emitting?("test.event")

      reporter.subscribe(TestEventReporterSubscriber.new)
      assert_true @subscriber.emitting?("test.event")
    end
  end

  def test_emit_event_calls_event_reporter_notify
    event = assert_event_reported("test.event", payload: { key: "value" }) do
      @subscriber.emit_event("test.event", { key: "value" })
    end

    assert_equal "test.event", event[:name]
    assert_equal({ key: "value" }, event[:payload])
  end

  def test_emit_debug_event_calls_event_reporter_debug
    with_debug_event_reporting do
      assert_event_reported("test.debug", payload: { debug: "info" }) do
        @subscriber.emit_debug_event("test.debug", { debug: "info" })
      end
    end
  end

  def test_emit_event_handles_errors
    ActiveSupport.event_reporter.stub(:notify, proc { raise StandardError, "event error" }) do
      error_report = assert_error_reported(StandardError) do
        @subscriber.emit_event("test.error")
      end
      assert_equal "test.error", error_report.source
      assert_equal "event error", error_report.error.message
    end
  end

  def test_emit_debug_event_handles_errors
    ActiveSupport.event_reporter.stub(:debug, proc { raise StandardError, "debug error" }) do
      error_report = assert_error_reported(StandardError) do
        @subscriber.emit_debug_event("test.debug_error")
      end
      assert_equal "test.debug_error", error_report.source
      assert_equal "debug error", error_report.error.message
    end
  end

  def test_call_handles_errors
    ActiveSupport::StructuredEventSubscriber.attach_to :test, @subscriber

    event = ActiveSupport::Notifications::Event.new("error_event.test", Time.current, Time.current, "123", {})

    error_report = assert_error_reported(NoMethodError) do
      @subscriber.call(event)
    end
    assert_match(/undefined method (`|')error_event'/, error_report.error.message)
    assert_equal "error_event.test", error_report.source
  end

  def test_debug_only_methods
    TestSubscriber.attach_to :test, @subscriber

    event_reporter_subscriber = TestEventReporterSubscriber.new
    ActiveSupport.event_reporter.subscribe(event_reporter_subscriber)

    assert_no_error_reported do
      ActiveSupport::Notifications.instrument("debug_only_event.test")
    end

    assert_error_reported(TestSubscriber::DebugOnlyError) do
      with_debug_event_reporting do
        ActiveSupport::Notifications.instrument("debug_only_event.test")
      end
    end
  ensure
    ActiveSupport.event_reporter.unsubscribe(event_reporter_subscriber)
  end

  def test_debug_only_does_not_leak_across_subclasses
    base_methods = ActiveSupport::StructuredEventSubscriber.debug_methods.dup

    subscriber_a = Class.new(ActiveSupport::StructuredEventSubscriber) do
      def foo(event); end
      debug_only :foo
    end

    subscriber_b = Class.new(ActiveSupport::StructuredEventSubscriber) do
      def bar(event); end
      debug_only :bar
    end

    assert_equal [:foo], subscriber_a.debug_methods
    assert_equal [:bar], subscriber_b.debug_methods
    assert_equal base_methods, ActiveSupport::StructuredEventSubscriber.debug_methods
  end

  class ConsumingSubscriber
    def initialize(names)
      @names = names
    end

    def emit(event)
    end

    def consumes?(name)
      @names.include?(name)
    end
  end

  class EmittingSubscriber < ActiveSupport::StructuredEventSubscriber
    attr_reader :handled

    def initialize
      super
      @handled = []
    end

    def declared(event)
      @handled << :declared
      emit_event("test.declared")
    end
    emits :declared, "test.declared"

    def other_declared(event)
      @handled << :other_declared
      emit_event("test.other_declared")
    end
    emits :other_declared, "test.other_declared"

    def undeclared(event)
      @handled << :undeclared
      emit_event("test.undeclared")
    end
  end

  def test_emits_silences_handlers_while_no_subscriber_consumes_their_event
    subscriber = EmittingSubscriber.new
    EmittingSubscriber.attach_to :test, subscriber

    with_event_reporter_subscribers(ConsumingSubscriber.new([])) do
      assert subscriber.silenced?("declared.test")
      assert_not subscriber.silenced?("undeclared.test")

      ActiveSupport::Notifications.instrument("declared.test")
      ActiveSupport::Notifications.instrument("undeclared.test")
      assert_equal [:undeclared], subscriber.handled
    end

    with_event_reporter_subscribers(ConsumingSubscriber.new(["test.declared"])) do
      assert_not subscriber.silenced?("declared.test")

      ActiveSupport::Notifications.instrument("declared.test")
      assert_equal [:undeclared, :declared], subscriber.handled
    end
  ensure
    EmittingSubscriber.detach_from :test
  end

  def test_emits_does_not_silence_handlers_for_subscribers_that_consume_every_event
    subscriber = EmittingSubscriber.new
    EmittingSubscriber.attach_to :test, subscriber

    with_event_reporter_subscribers(ConsumingSubscriber.new([]), TestEventReporterSubscriber.new) do
      assert_not subscriber.silenced?("declared.test")
    end
  ensure
    EmittingSubscriber.detach_from :test
  end

  def test_emits_skips_checks_for_a_while_after_an_event_is_consumed
    subscriber = EmittingSubscriber.new
    EmittingSubscriber.attach_to :test, subscriber

    with_event_reporter_subscribers(ConsumingSubscriber.new(["test.declared"])) do
      assert_not subscriber.silenced?("declared.test")
    end

    with_event_reporter_subscribers(ConsumingSubscriber.new([])) do
      ActiveSupport::StructuredEventSubscriber::CHECKS_SKIPPED_WHILE_CONSUMED.times do
        assert_not subscriber.silenced?("declared.test")
      end
      assert subscriber.silenced?("declared.test")
      assert subscriber.silenced?("declared.test")
    end
  ensure
    EmittingSubscriber.detach_from :test
  end

  def test_emits_skips_checks_per_event
    subscriber = EmittingSubscriber.new
    EmittingSubscriber.attach_to :test, subscriber

    with_event_reporter_subscribers(ConsumingSubscriber.new(["test.declared"])) do
      assert_not subscriber.silenced?("declared.test")
      assert subscriber.silenced?("other_declared.test")
    end
  ensure
    EmittingSubscriber.detach_from :test
  end

  def test_undeclared_handlers
    subscriber_class = Class.new(ActiveSupport::StructuredEventSubscriber) do
      def declared(event); end
      emits :declared, "test.declared"

      def debug(event); end
      debug_only :debug

      def undeclared(event); end

      private
        def helper; end
    end

    assert_equal [:undeclared], subscriber_class.undeclared_handlers
  end

  def test_emits_raises_for_undefined_handler
    assert_raises(NameError) do
      Class.new(ActiveSupport::StructuredEventSubscriber) do
        emits :missing, "test.missing"
      end
    end

    assert_raises(NameError) do
      Class.new(ActiveSupport::StructuredEventSubscriber) do
        private def helper(event); end
        emits :helper, "test.helper"
      end
    end
  end

  def test_emits_does_not_silence_handlers_of_frozen_subscribers
    subscriber = EmittingSubscriber.new
    EmittingSubscriber.attach_to :test, subscriber
    subscriber.freeze

    with_event_reporter_subscribers(ConsumingSubscriber.new([])) do
      assert_not subscriber.silenced?("declared.test")
    end
  ensure
    EmittingSubscriber.detach_from :test
  end

  def test_emits_does_not_silence_handlers_when_a_subscription_filter_raises
    subscriber = EmittingSubscriber.new
    EmittingSubscriber.attach_to :test, subscriber

    with_event_reporter_subscribers do
      ActiveSupport.event_reporter.subscribe(ConsumingSubscriber.new([])) { |event| raise "filter error" }

      assert_nothing_raised { assert_not subscriber.silenced?("declared.test") }
    end
  ensure
    EmittingSubscriber.detach_from :test
  end

  def test_emits_applies_to_the_namespace_attached_to
    subscriber = EmittingSubscriber.new
    EmittingSubscriber.attach_to :other, subscriber

    with_event_reporter_subscribers(ConsumingSubscriber.new([])) do
      assert subscriber.silenced?("declared.other")
      assert_not subscriber.silenced?("declared.test")
    end
  ensure
    EmittingSubscriber.detach_from :other
  end

  def test_emits_does_not_leak_across_subclasses
    base_events = ActiveSupport::StructuredEventSubscriber.emitted_events

    subscriber_a = Class.new(ActiveSupport::StructuredEventSubscriber) do
      def foo(event); end
      emits :foo, "a.foo"
    end

    subscriber_b = Class.new(ActiveSupport::StructuredEventSubscriber) do
      def bar(event); end
      emits :bar, "b.bar"
    end

    assert_equal({ foo: "a.foo" }, subscriber_a.emitted_events)
    assert_equal({ bar: "b.bar" }, subscriber_b.emitted_events)
    assert_equal base_events, ActiveSupport::StructuredEventSubscriber.emitted_events
  end

  def test_no_event_reporter_subscribers
    ActiveSupport::StructuredEventSubscriber.attach_to :test, @subscriber

    old_subscribers = ActiveSupport.event_reporter.subscribers.dup
    ActiveSupport.event_reporter.subscribers.clear

    assert_not_called @subscriber, :emit_event do
      ActiveSupport::Notifications.instrument("event.test")
    end
  ensure
    ActiveSupport.event_reporter.subscribers.push(*old_subscribers)
  end

  def test_emit_event_does_not_filter_payload
    old_filter_parameters = ActiveSupport.filter_parameters
    ActiveSupport.filter_parameters = [:name, :url, :message, :description]
    ActiveSupport.event_reporter.reload_payload_filter

    event = assert_event_reported("test.event", payload: { name: "Person Load", url: "/test", message: "hello", description: "a thing" }) do
      @subscriber.emit_event("test.event", name: "Person Load", url: "/test", message: "hello", description: "a thing")
    end

    assert_equal "Person Load", event[:payload][:name]
    assert_equal "/test", event[:payload][:url]
    assert_equal "hello", event[:payload][:message]
    assert_equal "a thing", event[:payload][:description]
  ensure
    ActiveSupport.filter_parameters = old_filter_parameters
    ActiveSupport.event_reporter.reload_payload_filter
  end

  def test_emit_debug_event_does_not_filter_payload
    old_filter_parameters = ActiveSupport.filter_parameters
    ActiveSupport.filter_parameters = [:name]
    ActiveSupport.event_reporter.reload_payload_filter

    with_debug_event_reporting do
      event = assert_event_reported("test.debug", payload: { name: "Person Load" }) do
        @subscriber.emit_debug_event("test.debug", name: "Person Load")
      end

      assert_equal "Person Load", event[:payload][:name]
    end
  ensure
    ActiveSupport.filter_parameters = old_filter_parameters
    ActiveSupport.event_reporter.reload_payload_filter
  end

  private
    def with_event_reporter_subscribers(*subscribers)
      old_subscribers = ActiveSupport.event_reporter.subscribers.dup
      ActiveSupport.event_reporter.subscribers.clear
      subscribers.each { |subscriber| ActiveSupport.event_reporter.subscribe(subscriber) }
      yield
    ensure
      ActiveSupport.event_reporter.subscribers.replace(old_subscribers)
    end
end
