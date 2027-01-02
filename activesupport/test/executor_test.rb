# frozen_string_literal: true

require_relative "abstract_unit"
require "active_support/core_ext/object/with"
require "active_support/dependencies"

class ExecutorTest < ActiveSupport::TestCase
  class DummyError < Exception
  end

  class ErrorSubscriber
    attr_reader :events

    def initialize
      @events = []
    end

    def report(error, handled:, severity:, source:, context:)
      @events << [error, handled, severity, source, context]
    end
  end

  def test_wrap_report_errors
    subscriber = ErrorSubscriber.new
    executor.error_reporter.subscribe(subscriber)
    error = DummyError.new("Oops")
    assert_raises DummyError do
      executor.wrap do
        raise error
      end
    end
    assert_equal [error, false, :error, "application.active_support", {}], subscriber.events.last

    error = DummyError.new("Oops")
    assert_raises DummyError do
      executor.wrap(source: "custom") do
        raise error
      end
    end
    assert_equal [error, false, :error, "custom", {}], subscriber.events.last
  end

  def test_wrap_invokes_callbacks
    called = []
    executor.to_run { called << :run }
    executor.to_complete { called << :complete }

    executor.wrap do
      called << :body
    end

    assert_equal [:run, :body, :complete], called
  end

  def test_callbacks_share_state
    result = false
    executor.to_run { @foo = true }
    executor.to_complete { result = @foo }

    executor.wrap { }

    assert result
  end

  def test_separated_calls_invoke_callbacks
    called = []
    executor.to_run { called << :run }
    executor.to_complete { called << :complete }

    state = executor.run!
    called << :body
    state.complete!

    assert_equal [:run, :body, :complete], called
  end

  def test_run_with_reset_invokes_callbacks_within_wrap
    called = []
    executor.to_run { called << :run }
    executor.to_complete { called << :complete }
    executor.wrap do
      called << :before_reset
      executor.run!(reset: true)
      called << :after_reset
    end
    assert_equal [:run, :before_reset, :complete, :run, :after_reset, :complete], called
  end

  def test_exceptions_unwind
    called = []
    executor.to_run { called << :run_1 }
    executor.to_run { raise DummyError }
    executor.to_run { called << :run_2 }
    executor.to_complete { called << :complete }

    assert_raises(DummyError) do
      executor.wrap { called << :body }
    end

    assert_equal [:run_1, :complete], called
  end

  def test_avoids_double_wrapping
    called = []
    executor.to_run { called << :run }
    executor.to_complete { called << :complete }

    executor.wrap do
      called << :early
      executor.wrap do
        called << :body
      end
      called << :late
    end

    assert_equal [:run, :early, :body, :late, :complete], called
  end

  def test_hooks_carry_state
    supplied_state = :none

    hook = Class.new do
      define_method(:run) do
        :some_state
      end

      define_method(:complete) do |state|
        supplied_state = state
      end
    end.new

    executor.register_hook(hook)

    executor.wrap { }

    assert_equal :some_state, supplied_state
  end

  def test_hook_can_release_interlock_from_another_fiber
    ActiveSupport::IsolatedExecutionState.with(isolation_level: :fiber) do
      interlock = ActiveSupport::Dependencies::Interlock.new

      hook = Class.new do
        define_method(:run) do
          interlock.start_running
        end

        define_method(:complete) do |owner|
          interlock.done_running(owner)
        end
      end.new

      executor.register_hook(hook)

      request_fiber = Fiber.new { executor.run! }
      state = request_fiber.resume
      assert_not request_fiber.alive?

      Fiber.new { state.complete! }.resume

      interlock.raw_state do |owners|
        assert_empty owners
      end
    end
  end

  def test_nil_state_is_sufficient
    supplied_state = :none

    hook = Class.new do
      define_method(:run) do
        nil
      end

      define_method(:complete) do |state|
        supplied_state = state
      end
    end.new

    executor.register_hook(hook)

    executor.wrap { }

    assert_nil supplied_state
  end

  def test_exception_skips_uninvoked_hook
    supplied_state = :none

    hook = Class.new do
      define_method(:run) do
        :some_state
      end

      define_method(:complete) do |state|
        supplied_state = state
      end
    end.new

    executor.to_run do
      raise DummyError
    end
    executor.register_hook(hook)

    assert_raises(DummyError) do
      executor.wrap { }
    end

    assert_equal :none, supplied_state
  end

  def test_exception_unwinds_invoked_hook
    supplied_state = :none

    hook = Class.new do
      define_method(:run) do
        :some_state
      end

      define_method(:complete) do |state|
        supplied_state = state
      end
    end.new

    executor.register_hook(hook)
    executor.to_run do
      raise DummyError
    end

    assert_raises(DummyError) do
      executor.wrap { }
    end

    assert_equal :some_state, supplied_state
  end

  def test_hook_insertion_order
    invoked = []
    supplied_state = []

    hook_class = Class.new do
      attr_accessor :letter

      define_method(:initialize) do |letter|
        self.letter = letter
      end

      define_method(:run) do
        invoked << :"run_#{letter}"
        :"state_#{letter}"
      end

      define_method(:complete) do |state|
        invoked << :"complete_#{letter}"
        supplied_state << state
      end
    end

    executor.register_hook(hook_class.new(:a))
    executor.register_hook(hook_class.new(:b))
    executor.register_hook(hook_class.new(:c), outer: true)
    executor.register_hook(hook_class.new(:d))

    executor.wrap { }

    assert_equal [:run_c, :run_a, :run_b, :run_d, :complete_a, :complete_b, :complete_d, :complete_c], invoked
    assert_equal [:state_a, :state_b, :state_d, :state_c], supplied_state
  end

  def test_separate_classes_can_wrap
    other_executor = Class.new(ActiveSupport::Executor)

    called = []
    executor.to_run { called << :run }
    executor.to_complete { called << :complete }
    other_executor.to_run { called << :other_run }
    other_executor.to_complete { called << :other_complete }

    executor.wrap do
      other_executor.wrap do
        called << :body
      end
    end

    assert_equal [:run, :other_run, :body, :other_complete, :complete], called
  end

  def test_deadline_is_null_without_timeout
    executor.wrap do
      assert_same ActiveSupport::Deadline::Null, executor.deadline
    end
  end

  def test_deadline_uses_the_execution_timeout
    executor.wrap(timeout: 10) do
      assert_kind_of ActiveSupport::Deadline, executor.deadline
      assert_operator executor.deadline.remaining, :<=, 10
    end
  end

  def test_run_uses_the_execution_timeout
    instance = executor.run!(timeout: 10)
    assert_operator executor.deadline.remaining, :<=, 10
  ensure
    instance&.complete!
  end

  def test_nested_executions_keep_the_outer_deadline_without_a_timeout
    ActiveSupport.with(executor: executor) do
      executor.wrap(timeout: 10) do
        outer_deadline = ActiveSupport.deadline
        executor.wrap { assert_same outer_deadline, ActiveSupport.deadline }
      end
    end
  end

  def test_nested_executions_can_shorten_the_deadline
    ActiveSupport.with(executor: executor) do
      executor.wrap(timeout: 10) do
        outer_deadline = ActiveSupport.deadline
        nested_deadline = executor.wrap(timeout: 1) do
          assert_operator ActiveSupport.deadline.remaining, :<=, 1
          ActiveSupport.deadline
        end

        assert_same outer_deadline, ActiveSupport.deadline
        assert_raises(ActiveSupport::Deadline::Exceeded) { nested_deadline.check! }
        assert_nothing_raised { outer_deadline.check! }
      end
    end
  end

  def test_nested_executions_cannot_extend_the_deadline
    ActiveSupport.with(executor: executor) do
      executor.wrap(timeout: 1) do
        executor.wrap(timeout: 10) do
          assert_operator ActiveSupport.deadline.remaining, :<=, 1
        end
      end
    end
  end

  def test_nested_executions_apply_their_timeout_without_an_outer_deadline
    ActiveSupport.with(executor: executor) do
      executor.wrap do
        executor.wrap(timeout: 10) do
          assert_operator ActiveSupport.deadline.remaining, :<=, 10
        end
      end
    end
  end

  def test_each_execution_gets_a_new_deadline
    first_deadline = executor.wrap(timeout: 10) { executor.deadline }
    executor.wrap(timeout: 10) do
      assert_not_same first_deadline, executor.deadline
      assert_nothing_raised { executor.deadline.check! }
    end
  end

  def test_deadline_is_closed_when_execution_completes
    deadline = executor.wrap(timeout: 10) { executor.deadline }
    assert_raises(ActiveSupport::Deadline::Exceeded) { deadline.check! }
  end

  def test_deadline_is_closed_even_if_a_complete_hook_raises
    executor.to_complete { raise DummyError }

    deadline = nil
    assert_raises(DummyError) do
      executor.wrap(timeout: 10) { deadline = executor.deadline }
    end
    assert_raises(ActiveSupport::Deadline::Exceeded) { deadline.check! }
  end

  def test_active_support_deadline_returns_the_current_execution_deadline
    ActiveSupport.with(executor: executor) do
      assert_same ActiveSupport::Deadline::Null, ActiveSupport.deadline

      executor.wrap(timeout: 10) do
        assert_same executor.deadline, ActiveSupport.deadline
      end

      assert_same ActiveSupport::Deadline::Null, ActiveSupport.deadline
    end
  end

  def test_with_deadline_overrides_the_current_execution_deadline
    deadline = ActiveSupport::Deadline.new(5)

    ActiveSupport.with(executor: executor) do
      executor.wrap(timeout: 10) do
        execution_deadline = ActiveSupport.deadline

        ActiveSupport.with_deadline(deadline) do
          assert_same deadline, ActiveSupport.deadline
        end

        assert_same execution_deadline, ActiveSupport.deadline
      end

      ActiveSupport.with_deadline(deadline) do
        assert_same deadline, ActiveSupport.deadline
      end
      assert_same ActiveSupport::Deadline::Null, ActiveSupport.deadline
    end
  end

  def test_with_deadline_is_restored_when_the_block_raises
    deadline = ActiveSupport::Deadline.new(5)

    assert_raises(RuntimeError) do
      ActiveSupport.with_deadline(deadline) { raise "boom" }
    end
    assert_same ActiveSupport::Deadline::Null, ActiveSupport.deadline
  end

  private
    def executor
      @executor ||= Class.new(ActiveSupport::Executor)
    end
end
