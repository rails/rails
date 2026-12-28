# frozen_string_literal: true

require_relative "abstract_unit"

class RactorsTest < ActiveSupport::TestCase
  include ActiveSupport::Testing::Isolation

  def test_main_is_true_on_the_main_ractor
    assert ActiveSupport::Ractors.main?
  end

  if defined?(Ractor)
    def test_main_is_false_on_a_non_main_ractor
      ractor = Ractor.new do
        ActiveSupport::Ractors.main?
      end
      value = ractor.respond_to?(:value) ? ractor.value : ractor.take

      assert_not value
    end
  end

  def test_store_if_absent_computes_once_and_returns_the_stored_value
    calls = 0
    first  = ActiveSupport::Ractors.store_if_absent(:as_ractors_test_once) { calls += 1; +"value" }
    second = ActiveSupport::Ractors.store_if_absent(:as_ractors_test_once) { calls += 1; +"other" }

    assert_equal "value", first
    assert_same first, second
    assert_equal 1, calls
  end

  def test_ractor_local_storage_get_and_set
    ActiveSupport::Ractors[:as_ractors_test_storage] = "value"
    assert_equal "value", ActiveSupport::Ractors[:as_ractors_test_storage]
  end

  if defined?(Ractor) && RUBY_VERSION >= "4.0"
    def test_on_main_runs_block_on_main_ractor
      value = Ractor.new do
        ActiveSupport::Ractors.on_main { Ractor.main? }
      end.value

      assert value
    end

    def test_on_main_evaluates_block_against_object
      object = Class.new do
        self.singleton_class.attr_accessor :foo
        self.foo = :foo
      end
      Ractor.new(object) do |obj|
        ActiveSupport::Ractors.on_main(obj) { @foo = :bar }
      end.join

      assert_equal :bar, object.foo
    end

    def test_on_main_while_another_ractor_loads_ractor_dispatch
      late = Ractor.new do
        nil until defined?(Ractor::Dispatch)
        ActiveSupport::Ractors.on_main { :late }
      end
      first = Ractor.new { ActiveSupport::Ractors.on_main { :first } }

      assert_equal [:first, :late], [first.value, late.value]
    end

    def test_non_main_ractors_cannot_read_the_event_reporter_before_it_is_shareable
      error = Ractor.new do
        ActiveSupport.event_reporter
        nil
      rescue Ractor::IsolationError => e
        e
      end.value

      assert_kind_of Ractor::IsolationError, error
    end

    def test_cell_in_a_shareable_object_can_still_be_written_on_the_main_ractor
      holder = ActiveSupport::Ractors.make_shareable([ActiveSupport::Ractors::Cell.new])
      cell = holder.first
      assert_nil Ractor.new(holder) { |h| h.first.value }.value

      cell.value = ActiveSupport::Ractors.make_shareable(["loaded"])

      assert_equal ["loaded"], Ractor.new(holder) { |h| h.first.value }.value
    end

    def test_cell_cannot_be_written_on_a_non_main_ractor
      cell = ActiveSupport::Ractors::Cell.new
      error = Ractor.new(cell) do |c|
        c.value = 1
        nil
      rescue Ractor::IsolationError => e
        e
      end.value

      assert_kind_of Ractor::IsolationError, error
      assert_nil cell.value
    end

    def test_ractor_make_shareable_returns_a_shareable_object
      string = +"hello"
      assert_not ActiveSupport::Ractors.shareable?(string)

      shareable_string = ActiveSupport::Ractors.make_shareable(string)

      assert_same string, shareable_string
      assert ActiveSupport::Ractors.shareable?(string)
    end

    def test_ractor_shareable_proc_returns_a_shareable_proc_that_runs_the_block
      proc = ActiveSupport::Ractors.shareable_proc { 1 + 1 }

      assert ActiveSupport::Ractors.shareable?(proc)
      assert_equal 2, proc.call
    end

    def test_ractor_shareable_proc_with_self
      bar = 2
      proc = ActiveSupport::Ractors.shareable_proc(self: bar) { to_s }

      assert ActiveSupport::Ractors.shareable?(proc)
      assert_equal "2", proc.call
    end

    def test_ractor_shareable_lambda_returns_a_shareable_lambda_that_runs_the_block
      lambda = ActiveSupport::Ractors.shareable_lambda { 1 + 1 }

      assert_predicate lambda, :lambda?
      assert ActiveSupport::Ractors.shareable?(lambda)
      assert_equal 2, lambda.call
    end

    def test_ractor_shareable_lambda_with_self
      bar = 2
      lambda = ActiveSupport::Ractors.shareable_lambda(self: bar) { to_s }

      assert ActiveSupport::Ractors.shareable?(lambda)
      assert_equal "2", lambda.call
    end

    def test_try_shareable_proc_when_action_is_nil
      old = ActiveSupport::Ractors.unshareable_proc_action
      ActiveSupport::Ractors.unshareable_proc_action = nil

      proc = -> { }
      attempted = ActiveSupport::Ractors.try_shareable_proc(proc)

      assert_same(proc, attempted)
    ensure
      ActiveSupport::Ractors.unshareable_proc_action = old
    end

    def test_try_shareable_proc_creates_a_shareable_proc
      old = ActiveSupport::Ractors.unshareable_proc_action
      ActiveSupport::Ractors.unshareable_proc_action = :raise

      proc = -> { }
      attempted = ActiveSupport::Ractors.try_shareable_proc(proc)

      assert_not_same(proc, attempted)
      assert ActiveSupport::Ractors.shareable?(attempted)
    ensure
      ActiveSupport::Ractors.unshareable_proc_action = old
    end

    def test_try_shareable_proc_raises
      old = ActiveSupport::Ractors.unshareable_proc_action
      ActiveSupport::Ractors.unshareable_proc_action = :raise

      outer = []
      proc = -> { outer }

      assert_raises(Ractor::IsolationError) do
        ActiveSupport::Ractors.try_shareable_proc(proc)
      end
    ensure
      ActiveSupport::Ractors.unshareable_proc_action = old
    end

    def test_try_shareable_proc_warns
      old = ActiveSupport::Ractors.unshareable_proc_action
      ActiveSupport::Ractors.unshareable_proc_action = :warn

      outer = []
      proc = -> { outer }

      assert_deprecated(/Rails attempted to make a Proc .* Ractor shareable/, ActiveSupport.deprecator) do
        attempted = ActiveSupport::Ractors.try_shareable_proc(proc)
        assert_same(proc, attempted)
      end
    ensure
      ActiveSupport::Ractors.unshareable_proc_action = old
    end

    def test_try_make_shareable_when_action_is_nil
      old = ActiveSupport::Ractors.unshareable_proc_action
      ActiveSupport::Ractors.unshareable_proc_action = nil

      obj = +"hello"
      attempted = ActiveSupport::Ractors.try_make_shareable(obj)

      assert_same(obj, attempted)
      assert_not ActiveSupport::Ractors.shareable?(obj)
    ensure
      ActiveSupport::Ractors.unshareable_proc_action = old
    end

    def test_try_make_shareable_makes_the_object_shareable
      old = ActiveSupport::Ractors.unshareable_proc_action
      ActiveSupport::Ractors.unshareable_proc_action = :raise

      obj = +"hello"
      attempted = ActiveSupport::Ractors.try_make_shareable(obj)

      assert_same(obj, attempted)
      assert ActiveSupport::Ractors.shareable?(attempted)
    ensure
      ActiveSupport::Ractors.unshareable_proc_action = old
    end

    def test_try_make_shareable_raises
      old = ActiveSupport::Ractors.unshareable_proc_action
      ActiveSupport::Ractors.unshareable_proc_action = :raise

      obj = proc { }

      assert_raises(Ractor::IsolationError) do
        ActiveSupport::Ractors.try_make_shareable(obj)
      end
    ensure
      ActiveSupport::Ractors.unshareable_proc_action = old
    end

    def test_try_make_shareable_warns
      old = ActiveSupport::Ractors.unshareable_proc_action
      ActiveSupport::Ractors.unshareable_proc_action = :warn

      obj = proc { }

      assert_deprecated(/Rails attempted to make an object .* Ractor shareable/, ActiveSupport.deprecator) do
        attempted = ActiveSupport::Ractors.try_make_shareable(obj)
        assert_same(obj, attempted)
      end
    ensure
      ActiveSupport::Ractors.unshareable_proc_action = old
    end

    def test_try_make_shareable_warns_when_a_nested_make_shareable_in_freeze_fails
      unshareable = proc { }
      obj = Class.new { define_method(:freeze) { ActiveSupport::Ractors.make_shareable(unshareable) } }.new

      ActiveSupport::Ractors.with(unshareable_proc_action: :warn) do
        assert_deprecated(/Rails attempted to make an object .* Ractor shareable/, ActiveSupport.deprecator) do
          attempted = ActiveSupport::Ractors.try_make_shareable(obj)
          assert_same(obj, attempted)
        end
      end
    end

    def test_store_if_absent_is_ractor_local
      main_value = ActiveSupport::Ractors.store_if_absent(:as_ractors_test_local) { "main" }
      worker_value = Ractor.new do
        ActiveSupport::Ractors.store_if_absent(:as_ractors_test_local) { "worker" }
      end.value

      assert_equal "main", main_value
      assert_equal "worker", worker_value
    end

    def test_ractor_local_storage_is_ractor_local
      ActiveSupport::Ractors[:as_ractors_test_storage_local] = "main"
      worker_value = Ractor.new do
        ActiveSupport::Ractors[:as_ractors_test_storage_local] = "worker"
        ActiveSupport::Ractors[:as_ractors_test_storage_local]
      end.value

      assert_equal "worker", worker_value
      assert_equal "main", ActiveSupport::Ractors[:as_ractors_test_storage_local]
    end
  end
end
