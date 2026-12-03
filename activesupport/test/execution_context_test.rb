# frozen_string_literal: true

require_relative "abstract_unit"
require "active_support/execution_context/test_helper"
require "active_support/testing/ractors_assertions"

class ExecutionContextTest < ActiveSupport::TestCase
  # ExecutionContext is automatically reset in Rails app via executor hooks set in railtie
  # But not in Active Support's own test suite.
  include ActiveSupport::ExecutionContext::TestHelper
  include ActiveSupport::Testing::RactorsAssertions

  test "#set restore the modified keys when the block exits" do
    assert_nil ActiveSupport::ExecutionContext.to_h[:foo]
    ActiveSupport::ExecutionContext.set(foo: "bar") do
      assert_equal "bar", ActiveSupport::ExecutionContext.to_h[:foo]
      ActiveSupport::ExecutionContext.set(foo: "plop") do
        assert_equal "plop", ActiveSupport::ExecutionContext.to_h[:foo]
      end
      assert_equal "bar", ActiveSupport::ExecutionContext.to_h[:foo]

      ActiveSupport::ExecutionContext[:direct_assignment] = "present"
      ActiveSupport::ExecutionContext.set(multi_assignment: "present")
    end

    assert_nil ActiveSupport::ExecutionContext.to_h[:foo]

    assert_equal "present", ActiveSupport::ExecutionContext.to_h[:direct_assignment]
    assert_equal "present", ActiveSupport::ExecutionContext.to_h[:multi_assignment]
  end

  test "#set attaches the block's keys to an error that escapes it" do
    error = assert_raises(RuntimeError) do
      ActiveSupport::ExecutionContext.set(foo: "bar") { raise "boom" }
    end

    assert_nil ActiveSupport::ExecutionContext.to_h[:foo]
    assert_equal({ foo: "bar" }, ActiveSupport::ExecutionContext.attached_to(error))
    assert_empty error.instance_variables
  end

  test "#set attaches the innermost block's keys first when an error escapes nested blocks" do
    error = assert_raises(RuntimeError) do
      ActiveSupport::ExecutionContext.set(foo: "outer", baz: 1) do
        ActiveSupport::ExecutionContext.set(foo: "inner") { raise "boom" }
      end
    end

    assert_equal({ foo: "inner", baz: 1 }, ActiveSupport::ExecutionContext.attached_to(error))
  end

  test "#attached_to follows the error's cause, nearest error first" do
    error = assert_raises(RuntimeError) do
      ActiveSupport::ExecutionContext.set(foo: "outer") do
        ActiveSupport::ExecutionContext.set(foo: "inner", baz: 1) { raise "boom" }
      rescue
        raise "wrapper"
      end
    end

    assert_equal({ foo: "outer", baz: 1 }, ActiveSupport::ExecutionContext.attached_to(error))
  end

  test "#set attaches inside a non-main Ractor" do
    attached = on_ractor do
      error = begin
        ActiveSupport::ExecutionContext.set(foo: "bar") { raise "boom" }
      rescue => e
        e
      end
      ActiveSupport::ExecutionContext.attached_to(error)
    end

    assert_equal({ foo: "bar" }, attached)
  end

  test "#pop after #flush does not corrupt execution context" do
    ActiveSupport::ExecutionContext.with(nestable: true) do
      # simulate executor hooks from active_support/railtie.rb
      executor = Class.new(ActiveSupport::Executor)

      executor.to_run do
        ActiveSupport::ExecutionContext.push
      end
      executor.to_complete do
        ActiveSupport::ExecutionContext.pop
      end
      executor.wrap do
        # simulate app.reloader.before_class_unload hooks from active_support/railtie.rb
        ActiveSupport::ExecutionContext.flush
      end

      assert_equal({}, ActiveSupport::ExecutionContext.to_h)
    end
  end

  test "#set coerce keys to symbol" do
    ActiveSupport::ExecutionContext.set("foo" => "bar") do
      assert_equal "bar", ActiveSupport::ExecutionContext.to_h[:foo]
    end
  end

  test "#[]= coerce keys to symbol" do
    ActiveSupport::ExecutionContext["symbol_key"] = "symbolized"
    assert_equal "symbolized", ActiveSupport::ExecutionContext.to_h[:symbol_key]
  end

  test "#to_h returns a copy of the context" do
    ActiveSupport::ExecutionContext[:foo] = 42
    context = ActiveSupport::ExecutionContext.to_h
    context[:foo] = 43
    assert_equal 42, ActiveSupport::ExecutionContext.to_h[:foo]
  end

  test "callbacks are ractor safe" do
    ActiveSupport::ExecutionContext.with(after_change_callbacks: [].freeze) do
      ActiveSupport::ExecutionContext.after_change(&ActiveSupport::Ractors.shareable_proc { })

      assert_ractor_shareable ActiveSupport::ExecutionContext.after_change_callbacks
    end
  end
end
