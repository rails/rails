# frozen_string_literal: true

require_relative "abstract_unit"
require "active_support/core_ext/kernel/singleton_class"
require "active_support/testing/ractors_assertions"

module CallbacksTest
  class Record
    include ActiveSupport::Callbacks

    define_callbacks :save

    def self.before_save(*filters, &blk)
      set_callback(:save, :before, *filters, &blk)
    end

    def self.after_save(*filters, &blk)
      set_callback(:save, :after, *filters, &blk)
    end

    class << self
      def callback_symbol(callback_method)
        method_name = :"#{callback_method}_method"
        define_method(method_name) do
          history << [callback_method, :symbol]
        end
        method_name
      end

      def callback_proc(callback_method)
        Proc.new { |model| model.history << [callback_method, :proc] }
      end

      def callback_object(callback_method)
        klass = Class.new
        klass.define_method(callback_method) do |model|
          model.history << [:"#{callback_method}_save", :object]
        end
        klass.new
      end
    end

    def history
      @history ||= []
    end
  end

  class CallbackClass
    def self.before(model)
      model.history << [:before_save, :class]
    end

    def self.after(model)
      model.history << [:after_save, :class]
    end
  end

  class Person < Record
    attr_accessor :save_fails

    [:before_save, :after_save].each do |callback_method|
      callback_method_sym = callback_method.to_sym
      public_send(callback_method, callback_symbol(callback_method_sym))
      public_send(callback_method, callback_proc(callback_method_sym))
      public_send(callback_method, callback_object(callback_method_sym.to_s.gsub(/_save/, "")))
      public_send(callback_method, CallbackClass)
      public_send(callback_method) { |model| model.history << [callback_method_sym, :block] }
    end

    def save
      run_callbacks :save do
        raise "inside save" if save_fails
      end
    end
  end

  class PersonSkipper < Person
    skip_callback :save, :before, :before_save_method, if: :yes
    skip_callback :save, :after,  :after_save_method, unless: :yes
    skip_callback :save, :after,  :after_save_method, if: :no
    skip_callback :save, :before, :before_save_method, unless: :no
    skip_callback :save, :before, CallbackClass, if: :yes
    def yes; true; end
    def no; false; end
  end

  class PersonForProgrammaticSkipping < Person
  end

  class ParentController
    include ActiveSupport::Callbacks

    define_callbacks :dispatch

    set_callback :dispatch, :before, :log, unless: proc { |c| c.action_name == :index || c.action_name == :show }
    set_callback :dispatch, :after, :log2

    attr_reader :action_name, :logger
    def initialize(action_name)
      @action_name, @logger = action_name, []
    end

    def log
      @logger << action_name
    end

    def log2
      @logger << action_name
    end

    def dispatch
      run_callbacks :dispatch do
        @logger << "Done"
      end
      self
    end
  end

  class Child < ParentController
    skip_callback :dispatch, :before, :log, if: proc { |c| c.action_name == :update }
    skip_callback :dispatch, :after, :log2
  end

  class OneTimeCompile < Record
    @@starts_true, @@starts_false = true, false

    def initialize
      super
    end

    before_save Proc.new { |r| r.history << [:before_save, :starts_true, :if] }, if: :starts_true
    before_save Proc.new { |r| r.history << [:before_save, :starts_false, :if] }, if: :starts_false
    before_save Proc.new { |r| r.history << [:before_save, :starts_true, :unless] }, unless: :starts_true
    before_save Proc.new { |r| r.history << [:before_save, :starts_false, :unless] }, unless: :starts_false

    def starts_true
      if @@starts_true
        @@starts_true = false
        return true
      end
      @@starts_true
    end

    def starts_false
      unless @@starts_false
        @@starts_false = true
        return false
      end
      @@starts_false
    end

    def save
      run_callbacks :save
    end
  end

  class OneTimeCompileTest < ActiveSupport::TestCase
    def test_optimized_first_compile
      around = OneTimeCompile.new
      around.save
      assert_equal [
        [:before_save, :starts_true, :if],
        [:before_save, :starts_true, :unless]
      ], around.history
    end
  end

  class AfterSaveConditionalPerson < Record
    after_save Proc.new { |r| r.history << [:after_save, :string1] }
    after_save Proc.new { |r| r.history << [:after_save, :string2] }
    def save
      run_callbacks :save
    end
  end

  class AfterSaveConditionalPersonCallbackTest < ActiveSupport::TestCase
    def test_after_save_runs_in_the_reverse_order
      person = AfterSaveConditionalPerson.new
      person.save
      assert_equal [
        [:after_save, :string2],
        [:after_save, :string1]
      ], person.history
    end
  end

  class ConditionalPerson < Record
    # proc
    before_save Proc.new { |r| r.history << [:before_save, :proc] }, if: Proc.new { |r| true }
    before_save Proc.new { |r| r.history << "b00m" }, if: Proc.new { |r| false }
    before_save Proc.new { |r| r.history << [:before_save, :proc] }, unless: Proc.new { |r| false }
    before_save Proc.new { |r| r.history << "b00m" }, unless: Proc.new { |r| true }
    before_save Proc.new { |r| r.history << "b00m" }, unless: proc(&:history)
    before_save Proc.new { |r| r.history << "b00m" }, unless: lambda(&:history)
    # symbol
    before_save Proc.new { |r| r.history << [:before_save, :symbol] }, if: :yes
    before_save Proc.new { |r| r.history << "b00m" }, if: :no
    before_save Proc.new { |r| r.history << [:before_save, :symbol] }, unless: :no
    before_save Proc.new { |r| r.history << "b00m" }, unless: :yes
    # Combined if and unless
    before_save Proc.new { |r| r.history << [:before_save, :combined_symbol] }, if: :yes, unless: :no
    before_save Proc.new { |r| r.history << "b00m" }, if: :yes, unless: :yes

    def yes; true; end
    def no; false; end

    def save
      run_callbacks :save
    end
  end

  class CleanPerson < ConditionalPerson
    reset_callbacks :save
  end

  class MySuper
    include ActiveSupport::Callbacks
    define_callbacks :save
  end

  class MySlate < MySuper
    attr_reader :history
    attr_accessor :save_fails

    def initialize
      @history = []
    end

    def save
      run_callbacks :save do
        raise "inside save" if save_fails
        @history << "running"
      end
    end

    def no; false; end
    def yes; true; end

    def method_missing(sym, ...)
      case sym
      when /^log_(.*)/
        @history << $1
        nil
      when /^wrap_(.*)/
        @history << "wrap_#$1"
        yield
        @history << "unwrap_#$1"
        nil
      when /^double_(.*)/
        @history << "first_#$1"
        yield
        @history << "second_#$1"
        yield
        @history << "third_#$1"
      else
        super
      end
    end

    def respond_to_missing?(sym, include_private = false)
      sym.match?(/^(log|wrap)_/) || super
    end
  end

  class AroundPerson < MySlate
    set_callback :save, :before, :nope,           if: :no
    set_callback :save, :before, :nope,           unless: :yes
    set_callback :save, :after,  :tweedle
    set_callback :save, :before, proc { |m| m.history << "yup" }
    set_callback :save, :before, :nope,           if: proc { false }
    set_callback :save, :before, :nope,           unless: proc { true }
    set_callback :save, :before, :yup,            if: proc { true }
    set_callback :save, :before, :yup,            unless: proc { false }
    set_callback :save, :around, :tweedle_dum
    set_callback :save, :around, :w0tyes,         if: :yes
    set_callback :save, :around, :w0tno,          if: :no
    set_callback :save, :around, :tweedle_deedle

    def nope
      @history << "boom"
    end

    def yup
      @history << "yup"
    end

    def w0tyes
      @history << "w0tyes before"
      yield
      @history << "w0tyes after"
    end

    def w0tno
      @history << "boom"
      yield
    end

    def tweedle_dum
      @history << "tweedle dum pre"
      yield
      @history << "tweedle dum post"
    end

    def tweedle
      @history << "tweedle"
    end

    def tweedle_deedle
      @history << "tweedle deedle pre"
      yield
      @history << "tweedle deedle post"
    end
  end

  class AroundPersonResult < MySuper
    attr_reader :result

    set_callback :save, :after, :tweedle_1
    set_callback :save, :around, :tweedle_dum
    set_callback :save, :after, :tweedle_2

    def tweedle_dum
      @result = yield
    end

    def tweedle_1
      :tweedle_1
    end

    def tweedle_2
      :tweedle_2
    end

    def save
      run_callbacks :save do
        :running
      end
    end
  end

  class HyphenatedCallbacks
    include ActiveSupport::Callbacks
    define_callbacks :save
    attr_reader :stuff

    set_callback :save, :before, :action, if: :yes

    def yes() true end

    def action
      @stuff = "ACTION"
    end

    def save
      run_callbacks :save do
        @stuff
      end
    end
  end

  module ExtendModule
    def self.extended(base)
      base.class_eval do
        set_callback :save, :before, :record3
      end
    end
    def record3
      @recorder << 3
    end
  end

  module IncludeModule
    def self.included(base)
      base.class_eval do
        set_callback :save, :before, :record2
      end
    end
    def record2
      @recorder << 2
    end
  end

  class ExtendCallbacks
    include ActiveSupport::Callbacks

    define_callbacks :save
    set_callback :save, :before, :record1

    include IncludeModule

    def save
      run_callbacks :save
    end

    attr_reader :recorder

    def initialize
      @recorder = []
    end

    private
      def record1
        @recorder << 1
      end
  end

  class AroundCallbacksTest < ActiveSupport::TestCase
    def test_save_around
      around = AroundPerson.new
      around.save
      assert_equal [
        "yup", "yup",
        "tweedle dum pre",
        "w0tyes before",
        "tweedle deedle pre",
        "running",
        "tweedle deedle post",
        "w0tyes after",
        "tweedle dum post",
        "tweedle"
      ], around.history
    end
  end

  class DoubleYieldTest < ActiveSupport::TestCase
    class DoubleYieldModel < MySlate
      set_callback :save, :around, :wrap_outer
      set_callback :save, :around, :double_trouble
      set_callback :save, :around, :wrap_inner
    end

    def test_double_save
      double = DoubleYieldModel.new
      double.save
      assert_equal [
        "wrap_outer",
        "first_trouble",
        "wrap_inner",
        "running",
        "unwrap_inner",
        "second_trouble",
        "wrap_inner",
        "running",
        "unwrap_inner",
        "third_trouble",
        "unwrap_outer",
      ], double.history
    end
  end

  class CallStackTest < ActiveSupport::TestCase
    def test_tidy_call_stack
      around = AroundPerson.new
      around.save_fails = true

      exception = (around.save rescue $!)

      # Make sure we have the exception we're expecting
      assert_equal "inside save", exception.message

      call_stack = exception.backtrace_locations
      call_stack.pop caller_locations(0).size

      # Yes, this looks like an implementation test, but it's the least
      # obtuse way of asserting that there aren't a load of entries in
      # the call stack for each callback.
      #
      # If you've renamed a method, or squeezed more lines out, go ahead
      # and update this assertion. But if you're here because a
      # refactoring added new lines, please reconsider.

      # As shown here, our current budget is one line for run_callbacks
      # itself, plus N+1 lines where N is the number of :around
      # callbacks that have been invoked, if there are any (plus
      # whatever the callbacks do themselves, of course).

      if RUBY_VERSION >= "3.4"
        assert_equal [
          "block in CallbacksTest::MySlate#save",
          "block in ActiveSupport::Callbacks#run_callbacks",
          "CallbacksTest::AroundPerson#tweedle_deedle",
          "block in ActiveSupport::Callbacks#run_callbacks",
          "CallbacksTest::AroundPerson#w0tyes",
          "block in ActiveSupport::Callbacks#run_callbacks",
          "CallbacksTest::AroundPerson#tweedle_dum",
          "block in ActiveSupport::Callbacks#run_callbacks",
          "ActiveSupport::Callbacks#run_callbacks",
          "CallbacksTest::MySlate#save",
        ].join("\n"), call_stack.map(&:label).join("\n")
      else
        assert_equal [
          "block in save",
          "block in run_callbacks",
          "tweedle_deedle",
          "block in run_callbacks",
          "w0tyes",
          "block in run_callbacks",
          "tweedle_dum",
          "block in run_callbacks",
          "run_callbacks",
          "save",
        ].join("\n"), call_stack.map(&:label).join("\n")
      end
    end

    def test_short_call_stack
      person = Person.new
      person.save_fails = true

      exception = (person.save rescue $!)

      # Make sure we have the exception we're expecting
      assert_equal "inside save", exception.message

      call_stack = exception.backtrace_locations
      call_stack.pop caller_locations(0).size

      # This budget much simpler: with no :around callbacks invoked,
      # there should be just one line. run_callbacks yields directly
      # back to its caller.

      if RUBY_VERSION >= "3.4"
        assert_equal [
          "block in CallbacksTest::Person#save",
          "ActiveSupport::Callbacks#run_callbacks",
          "CallbacksTest::Person#save",
        ].join("\n"), call_stack.map(&:label).join("\n")
      else
        assert_equal [
          "block in save",
          "run_callbacks",
          "save",
        ].join("\n"), call_stack.map(&:label).join("\n")
      end
    end

    def test_before_and_after_callbacks_are_called_without_a_closure
      [:before, :after].each do |kind|
        callers = {}

        klass = Class.new do
          include ActiveSupport::Callbacks

          define_callbacks :save
          set_callback :save, kind, :callback, if: :yes, unless: :no

          define_method(:callback) { callers[:callback] = caller_locations(1, 1).first }
          define_method(:yes) { callers[:if] = caller_locations(1, 1).first; true }
          define_method(:no) { callers[:unless] = caller_locations(1, 1).first; false }
          def save; run_callbacks(:save); end
        end

        klass.new.save

        assert_equal [:if, :unless, :callback], callers.keys
        callers.each do |type, location|
          assert_equal "call", location.base_label, "#{kind} #{type}"
          assert_no_match(/block/, location.label, "#{kind} #{type}")
        end
      end
    end
  end

  class AroundCallbackResultTest < ActiveSupport::TestCase
    def test_save_around
      around = AroundPersonResult.new
      around.save
      assert_equal :running, around.result
    end
  end

  class SkipCallbacksTest < ActiveSupport::TestCase
    def test_skip_person
      person = PersonSkipper.new
      assert_equal [], person.history
      person.save
      assert_equal [
        [:before_save, :proc],
        [:before_save, :object],
        [:before_save, :block],
        [:after_save, :block],
        [:after_save, :class],
        [:after_save, :object],
        [:after_save, :proc],
        [:after_save, :symbol]
      ], person.history
    end

    def test_skip_person_programmatically
      PersonForProgrammaticSkipping._save_callbacks.each do |save_callback|
        if "before" == save_callback.kind.to_s
          PersonForProgrammaticSkipping.skip_callback("save", save_callback.kind, save_callback.filter)
        end
      end
      person = PersonForProgrammaticSkipping.new
      assert_equal [], person.history
      person.save
      assert_equal [
        [:after_save, :block],
        [:after_save, :class],
        [:after_save, :object],
        [:after_save, :proc],
        [:after_save, :symbol]
      ], person.history
    end
  end

  class TrueCondition
    class << self
      def before(_record); true; end
      def after(_record); true; end
    end
  end

  class CallbacksTest < ActiveSupport::TestCase
    include ActiveSupport::Testing::RactorsAssertions

    def test_save_person
      person = Person.new
      assert_equal [], person.history
      person.save
      assert_equal [
        [:before_save, :symbol],
        [:before_save, :proc],
        [:before_save, :object],
        [:before_save, :class],
        [:before_save, :block],
        [:after_save, :block],
        [:after_save, :class],
        [:after_save, :object],
        [:after_save, :proc],
        [:after_save, :symbol]
      ], person.history
    end

    if RUBY_VERSION >= "4.0"
      def test_callbacks_are_ractor_shareable
        [:raise, :warn].each do |unshareable_proc_action|
          ActiveSupport::Ractors.with(unshareable_proc_action:) do
            klass = Class.new do
              include ActiveSupport::Callbacks

              define_callbacks :save, terminator: ->(_target, result_lambda) { result_lambda.call == false }

              set_callback :save, :before, -> { events << :before }, if: -> { true }
              set_callback :save, :around, ->(_record, block) {
                events << :around_before
                block.call
                events << :around_after
              }
              set_callback :save, :after, ->(record) { record.events << :after }, unless: -> { false }

              attr_reader :events

              def initialize
                @events = []
              end

              def save
                run_callbacks(:save) { events << :save }
              end
            end

            assert_ractor_shareable klass

            assert_equal [:before, :around_before, :save, :after, :around_after], Ractor.new(klass) { |callback_class|
              record = callback_class.new
              record.save
              record.events
            }.value
          end
        end
      end

      def test_every_kind_of_callback_and_condition_is_ractor_shareable
        ActiveSupport::Ractors.with(unshareable_proc_action: :raise) do
          klass = Class.new(Record) do
            [:before, :after].each do |kind|
              filters = [
                :log_symbol,
                -> { history << :arity_0 },
                ->(record) { record.history << :arity_1 },
                CallbackClass
              ]

              set_callback :save, kind, *filters,
                if: [:yes, -> { yes }, ->(record) { record.yes }, TrueCondition],
                unless: [:no, -> { no }, ->(record) { record.no }]
              set_callback :save, kind, -> { history << :never }, unless: TrueCondition
            end

            def log_symbol; history << :symbol; end
            def yes; true; end
            def no; false; end

            def save
              run_callbacks(:save) { history << :save }
            end
          end

          assert_ractor_shareable klass
          assert_ractor_shareable klass._save_callbacks

          history = Ractor.new(klass) { |callback_class|
            record = callback_class.new
            record.save
            record.history
          }.value

          assert_equal [
            :symbol, :arity_0, :arity_1, [:before_save, :class],
            :save,
            [:after_save, :class], :arity_1, :arity_0, :symbol
          ], history
        end
      end

      def test_callbacks_can_be_made_shareable_without_an_unshareable_proc_action
        klass = Class.new(Record) do
          before_save :yes, if: :yes, unless: -> { false }
          after_save ->(record) { record.history << :after }

          def yes; true; end
        end

        assert_not_ractor_shareable klass._save_callbacks
        klass.freeze
        assert_ractor_shareable klass._save_callbacks
      end

      def test_halting_inside_a_ractor
        ActiveSupport::Ractors.with(unshareable_proc_action: :raise) do
          klass = Class.new(Record) do
            before_save -> { throw :abort }
            before_save -> { history << :before }
            after_save -> { history << :after }

            def save
              run_callbacks(:save) { history << :save }
            end
          end

          result = Ractor.new(klass) { |callback_class|
            record = callback_class.new
            [record.save, record.history]
          }.value

          assert_equal [false, [:after]], result
        end
      end

      def test_user_supplied_callback_procs_use_unshareable_proc_action
        ActiveSupport::Ractors.with(unshareable_proc_action: :raise) do
          object = Object.new

          assert_raises(Ractor::IsolationError) do
            Class.new do
              include ActiveSupport::Callbacks
              define_callbacks :save
              set_callback :save, :before, -> { object }
            end
          end
        end
      end

      def test_user_supplied_callback_condition_procs_use_unshareable_proc_action
        ActiveSupport::Ractors.with(unshareable_proc_action: :raise) do
          object = Object.new

          assert_raises(Ractor::IsolationError) do
            Class.new do
              include ActiveSupport::Callbacks
              define_callbacks :save
              set_callback :save, :before, :save, if: -> { object }
            end
          end
        end
      end

      def test_user_supplied_callback_terminator_procs_use_unshareable_proc_action
        ActiveSupport::Ractors.with(unshareable_proc_action: :raise) do
          object = Object.new

          assert_raises(Ractor::IsolationError) do
            Class.new do
              include ActiveSupport::Callbacks
              define_callbacks :save, terminator: ->(_target, _result_lambda) { object }
            end
          end
        end
      end

      def test_skip_callback_with_proc_filter_when_ractor_shareable
        ActiveSupport::Ractors.with(unshareable_proc_action: :raise) do
          filter_proc = ->(record) { record.events << :before_proc }

          klass = Class.new do
            include ActiveSupport::Callbacks
            define_callbacks :save
            set_callback :save, :before, filter_proc
            attr_accessor :events
            def initialize; @events = []; end
            def save; run_callbacks(:save) { @events << :save }; end
          end

          assert_ractor_shareable klass

          klass.skip_callback(:save, :before, filter_proc)

          assert_equal [:save], Ractor.new(klass) { |k|
            record = k.new
            record.save
            record.events
          }.value
        end
      end
    end
  end

  class ConditionalCallbackTest < ActiveSupport::TestCase
    def test_save_conditional_person
      person = ConditionalPerson.new
      person.save
      assert_equal [
        [:before_save, :proc],
        [:before_save, :proc],
        [:before_save, :symbol],
        [:before_save, :symbol],
        [:before_save, :combined_symbol],
      ], person.history
    end

    def test_frozen_array_of_conditions
      conditions = [:yes].freeze

      klass = Class.new(Record) do
        before_save Proc.new { |r| r.history << :if }, if: conditions
        before_save Proc.new { |r| r.history << "b00m" }, unless: conditions

        def yes; true; end

        def save
          run_callbacks :save
        end
      end

      person = klass.new
      person.save
      assert_equal [:if], person.history
    end
  end

  class ResetCallbackTest < ActiveSupport::TestCase
    def test_save_conditional_person
      person = CleanPerson.new
      person.save
      assert_equal [], person.history
    end
  end

  class AbstractCallbackTerminator
    include ActiveSupport::Callbacks

    def self.set_save_callbacks
      set_callback :save, :before, :first
      set_callback :save, :before, :second
      set_callback :save, :around, :around_it
      set_callback :save, :before, :third
      set_callback :save, :after, :first
      set_callback :save, :around, :around_it
      set_callback :save, :after, :third
    end

    attr_reader :history, :saved, :halted, :callback_name
    def initialize
      @history = []
    end

    def around_it
      @history << "around1"
      yield
      @history << "around2"
    end

    def first
      @history << "first"
    end

    def second
      @history << "second"
      :halt
    end

    def third
      @history << "third"
    end

    def save
      run_callbacks :save do
        @saved = true
      end
    end

    def halted_callback_hook(filter, name)
      @halted = filter
      @callback_name = name
    end
  end

  class CallbackTerminator < AbstractCallbackTerminator
    define_callbacks :save, terminator: ->(_, result_lambda) { result_lambda.call == :halt }
    set_save_callbacks
  end

  class CallbackTerminatorSkippingAfterCallbacks < AbstractCallbackTerminator
    define_callbacks :save, terminator: ->(_, result_lambda) { result_lambda.call == :halt },
                            skip_after_callbacks_if_terminated: true
    set_save_callbacks
  end

  # A terminator object implementing +call_direct+ receives the callback and
  # its arguments instead of a thunk.
  class DirectCallbackTerminator
    attr_reader :direct_calls

    def initialize
      @direct_calls = 0
    end

    def call(_target, _result_lambda)
      raise "the thunk-based interface must not be used when call_direct is available"
    end

    def call_direct(target, user_callback, value)
      @direct_calls += 1
      user_callback.call(target, value) == :halt
    end
  end

  class CallbackDirectTerminator < AbstractCallbackTerminator
    TERMINATOR = DirectCallbackTerminator.new
    define_callbacks :save, terminator: TERMINATOR
    set_save_callbacks
  end

  class CallbackDefaultTerminator < AbstractCallbackTerminator
    define_callbacks :save

    def second
      @history << "second"
      throw(:abort)
    end

    set_save_callbacks
  end

  class CallbackFalseTerminator < AbstractCallbackTerminator
    define_callbacks :save

    def second
      @history << "second"
      false
    end

    set_save_callbacks
  end

  class CallbackObject
    def before(caller)
      caller.record << "before"
    end

    def before_save(caller)
      caller.record << "before save"
    end

    def around(caller)
      caller.record << "around before"
      yield
      caller.record << "around after"
    end
  end

  class UsingObjectBefore
    include ActiveSupport::Callbacks

    define_callbacks :save
    set_callback :save, :before, CallbackObject.new

    attr_accessor :record
    def initialize
      @record = []
    end

    def save
      run_callbacks :save do
        @record << "yielded"
      end
    end
  end

  class UsingObjectAround
    include ActiveSupport::Callbacks

    define_callbacks :save
    set_callback :save, :around, CallbackObject.new

    attr_accessor :record
    def initialize
      @record = []
    end

    def save
      run_callbacks :save do
        @record << "yielded"
      end
    end
  end

  class CustomScopeObject
    include ActiveSupport::Callbacks

    define_callbacks :save, scope: [:kind, :name]
    set_callback :save, :before, CallbackObject.new

    attr_accessor :record
    def initialize
      @record = []
    end

    def save
      run_callbacks :save do
        @record << "yielded"
        "CallbackResult"
      end
    end
  end

  class OneTwoThreeSave
    include ActiveSupport::Callbacks

    define_callbacks :save

    attr_accessor :record

    def initialize
      @record = []
    end

    def save
      run_callbacks :save do
        @record << "yielded"
      end
    end

    def first
      @record << "one"
    end

    def second
      @record << "two"
    end

    def third
      @record << "three"
    end
  end

  class DuplicatingCallbacks < OneTwoThreeSave
    set_callback :save, :before, :first, :second
    set_callback :save, :before, :first, :third
  end

  class DuplicatingCallbacksInSameCall < OneTwoThreeSave
    set_callback :save, :before, :first, :second, :first, :third
  end

  class UsingObjectTest < ActiveSupport::TestCase
    def test_before_object
      u = UsingObjectBefore.new
      u.save
      assert_equal ["before", "yielded"], u.record
    end

    def test_around_object
      u = UsingObjectAround.new
      u.save
      assert_equal ["around before", "yielded", "around after"], u.record
    end

    def test_customized_object
      u = CustomScopeObject.new
      u.save
      assert_equal ["before save", "yielded"], u.record
    end

    def test_block_result_is_returned
      u = CustomScopeObject.new
      assert_equal "CallbackResult", u.save
    end
  end

  class CallbackTerminatorTest < ActiveSupport::TestCase
    def test_termination_skips_following_before_and_around_callbacks
      terminator = CallbackTerminator.new
      terminator.save
      assert_equal ["first", "second", "third", "first"], terminator.history
    end

    def test_termination_invokes_hook
      terminator = CallbackTerminator.new
      terminator.save
      assert_equal :second, terminator.halted
      assert_equal :save, terminator.callback_name
    end

    def test_block_never_called_if_terminated
      obj = CallbackTerminator.new
      obj.save
      assert_not obj.saved
    end
  end

  class CallbackTerminatorSkippingAfterCallbacksTest < ActiveSupport::TestCase
    def test_termination_skips_after_callbacks
      terminator = CallbackTerminatorSkippingAfterCallbacks.new
      terminator.save
      assert_equal ["first", "second"], terminator.history
    end
  end

  class CallbackDirectTerminatorTest < ActiveSupport::TestCase
    def test_direct_terminator_receives_the_callback_without_a_thunk
      terminator = CallbackDirectTerminator.new
      direct_calls_before = CallbackDirectTerminator::TERMINATOR.direct_calls
      terminator.save
      assert_equal ["first", "second", "third", "first"], terminator.history
      assert_equal 2, CallbackDirectTerminator::TERMINATOR.direct_calls - direct_calls_before
      assert_not terminator.saved
    end

    def test_direct_termination_invokes_hook
      terminator = CallbackDirectTerminator.new
      terminator.save
      assert_equal :second, terminator.halted
      assert_equal :save, terminator.callback_name
    end
  end

  class CallbackDefaultTerminatorTest < ActiveSupport::TestCase
    def test_default_termination
      terminator = CallbackDefaultTerminator.new
      terminator.save
      assert_equal ["first", "second", "third", "first"], terminator.history
    end

    def test_default_termination_invokes_hook
      terminator = CallbackDefaultTerminator.new
      terminator.save
      assert_equal :second, terminator.halted
    end

    def test_block_never_called_if_abort_is_thrown
      obj = CallbackDefaultTerminator.new
      obj.save
      assert_not obj.saved
    end
  end

  class CallbackFalseTerminatorTest < ActiveSupport::TestCase
    def test_returning_false_does_not_halt_callback
      obj = CallbackFalseTerminator.new
      obj.save
      assert_nil obj.halted
      assert obj.saved
    end
  end

  class HyphenatedKeyTest < ActiveSupport::TestCase
    def test_save
      obj = HyphenatedCallbacks.new
      obj.save
      assert_equal "ACTION", obj.stuff
    end
  end

  class WriterSkipper < Person
    attr_accessor :age
    skip_callback :save, :before, :before_save_method, if: -> { age > 21 }
  end

  class WriterCallbacksTest < ActiveSupport::TestCase
    def test_skip_writer
      writer = WriterSkipper.new
      writer.age = 18
      assert_equal [], writer.history
      writer.save
      assert_equal [
        [:before_save, :symbol],
        [:before_save, :proc],
        [:before_save, :object],
        [:before_save, :class],
        [:before_save, :block],
        [:after_save, :block],
        [:after_save, :class],
        [:after_save, :object],
        [:after_save, :proc],
        [:after_save, :symbol]
      ], writer.history
    end
  end

  class ExtendCallbacksTest < ActiveSupport::TestCase
    def test_save
      model = ExtendCallbacks.new.extend ExtendModule
      model.save
      assert_equal [1, 2, 3], model.recorder
    end
  end

  class ExcludingDuplicatesCallbackTest < ActiveSupport::TestCase
    def test_excludes_duplicates_in_separate_calls
      model = DuplicatingCallbacks.new
      model.save
      assert_equal ["two", "one", "three", "yielded"], model.record
    end

    def test_excludes_duplicates_in_one_call
      model = DuplicatingCallbacksInSameCall.new
      model.save
      assert_equal ["two", "one", "three", "yielded"], model.record
    end
  end

  class CallbackProcTest < ActiveSupport::TestCase
    def build_class(callback)
      Class.new {
        include ActiveSupport::Callbacks
        define_callbacks :foo
        set_callback :foo, :before, callback
        def run; run_callbacks :foo; end
      }
    end

    def test_proc_arity_0
      calls = []
      klass = build_class(->() { calls << :foo })
      klass.new.run
      assert_equal [:foo], calls
    end

    def test_proc_arity_1
      calls = []
      klass = build_class(->(o) { calls << o })
      instance = klass.new
      instance.run
      assert_equal [instance], calls
    end

    def test_proc_arity_2
      assert_raises(ArgumentError) do
        klass = build_class(->(x, y) { })
        klass.new.run
      end
    end

    def test_proc_negative_called_with_empty_list
      calls = []
      klass = build_class(->(*args) { calls << args })
      klass.new.run
      assert_equal [[]], calls
    end
  end

  class ConditionalTests < ActiveSupport::TestCase
    def build_class(callback)
      Class.new {
        include ActiveSupport::Callbacks
        define_callbacks :foo
        set_callback :foo, :before, :foo, if: callback
        def foo; end
        def run; run_callbacks :foo; end
      }
    end

    # FIXME: do we really want to support classes as conditionals?  There were
    # no tests for it previous to this.
    def test_class_conditional_with_scope
      z = []
      callback = Class.new {
        define_singleton_method(:foo) { |o| z << o }
      }
      klass = Class.new {
        include ActiveSupport::Callbacks
        define_callbacks :foo, scope: [:name]
        set_callback :foo, :before, :foo, if: callback
        def run; run_callbacks :foo; end

        private
          def foo; end
      }
      object = klass.new
      object.run
      assert_equal [object], z
    end

    # FIXME: do we really want to support classes as conditionals?  There were
    # no tests for it previous to this.
    def test_class
      z = []
      klass = build_class Class.new {
        define_singleton_method(:before) { |o| z << o }
      }
      object = klass.new
      object.run
      assert_equal [object], z
    end

    def test_proc_negative_arity # passes an empty list if *args
      z = []
      object = build_class(->(*args) { z << args }).new
      object.run
      assert_equal [], z.flatten
    end

    def test_proc_arity0
      z = []
      object = build_class(->() { z << 0 }).new
      object.run
      assert_equal [0], z
    end

    def test_proc_arity1
      z = []
      object = build_class(->(x) { z << x }).new
      object.run
      assert_equal [object], z
    end

    def test_proc_arity2
      assert_raises(ArgumentError) do
        object = build_class(->(a, b) { }).new
        object.run
      end
    end
  end

  class ResetCallbackTest < ActiveSupport::TestCase
    def build_class(memo)
      klass = Class.new {
        include ActiveSupport::Callbacks
        define_callbacks :foo
        set_callback :foo, :before, :hello
        def run; run_callbacks :foo; end
      }
      klass.class_eval {
        define_method(:hello) { memo << :hi }
      }
      klass
    end

    def test_reset_callbacks
      events = []
      klass = build_class events
      klass.new.run
      assert_equal 1, events.length

      klass.reset_callbacks :foo
      klass.new.run
      assert_equal 1, events.length
    end

    def test_reset_impacts_subclasses
      events = []
      klass = build_class events
      subclass = Class.new(klass) { set_callback :foo, :before, :world }
      subclass.class_eval { define_method(:world) { events << :world } }

      subclass.new.run
      assert_equal 2, events.length

      klass.reset_callbacks :foo
      subclass.new.run
      assert_equal 3, events.length
    end
  end

  class CallbackTypeTest < ActiveSupport::TestCase
    def build_class(callback, n = 10)
      Class.new {
        include ActiveSupport::Callbacks
        define_callbacks :foo
        n.times { set_callback :foo, :before, callback }
        def run; run_callbacks :foo; end
        def self.skip(*things); skip_callback :foo, :before, *things; end
      }
    end

    def test_add_class
      calls = []
      callback = Class.new {
        define_singleton_method(:before) { |o| calls << o }
      }
      build_class(callback).new.run
      assert_equal 10, calls.length
    end

    def test_add_lambda
      calls = []
      build_class(->(o) { calls << o }).new.run
      assert_equal 10, calls.length
    end

    def test_add_symbol
      calls = []
      klass = build_class(:bar)
      klass.class_eval { define_method(:bar) { calls << klass } }
      klass.new.run
      assert_equal 1, calls.length
    end

    def test_skip_class # removes one at a time
      calls = []
      callback = Class.new {
        define_singleton_method(:before) { |o| calls << o }
      }
      klass = build_class(callback)
      9.downto(0) { |i|
        klass.skip callback
        klass.new.run
        assert_equal i, calls.length
        calls.clear
      }
    end

    def test_skip_symbol # removes all
      calls = []
      klass = build_class(:bar)
      klass.class_eval { define_method(:bar) { calls << klass } }
      klass.skip :bar
      klass.new.run
      assert_equal 0, calls.length
    end

    def test_skip_string # raises error
      calls = []
      klass = build_class(:bar)
      klass.class_eval { define_method(:bar) { calls << klass } }
      assert_raises(ArgumentError) { klass.skip "bar" }
      klass.new.run
      assert_equal 1, calls.length
    end

    def test_skip_undefined_callback # raises error
      calls = []
      klass = build_class(:bar)
      klass.class_eval { define_method(:bar) { calls << klass } }
      assert_raises(ArgumentError) { klass.skip :qux }
      klass.new.run
      assert_equal 1, calls.length
    end

    def test_skip_without_raise # removes nothing
      calls = []
      klass = build_class(:bar)
      klass.class_eval { define_method(:bar) { calls << klass } }
      klass.skip :qux, raise: false
      klass.new.run
      assert_equal 1, calls.length
    end
  end

  class NotSupportedStringConditionalTest < ActiveSupport::TestCase
    def test_string_conditional_options
      klass = Class.new(Record)

      assert_raises(ArgumentError) { klass.before_save :tweedle, if: ["true"] }
      assert_raises(ArgumentError) { klass.before_save :tweedle, if: "true" }
      assert_raises(ArgumentError) { klass.after_save :tweedle, unless: "false" }
      assert_raises(ArgumentError) { klass.skip_callback :save, :before, :tweedle, if: "true" }
      assert_raises(ArgumentError) { klass.skip_callback :save, :after, :tweedle, unless: "false" }
    end
  end

  class NotPermittedStringCallbackTest < ActiveSupport::TestCase
    def test_passing_string_callback_is_not_permitted
      klass = Class.new(Record)

      assert_raises(ArgumentError) do
        klass.before_save "tweedle"
      end
    end
  end

  class AllSaveCallbacks
    include ActiveSupport::Callbacks

    attr_reader :history
    define_callbacks :save

    def initialize
      @history = []
    end

    set_callback :save, :before, :before_save_1
    set_callback :save, :before, :before_save_2
    set_callback :save, :around, :around_save_1
    set_callback :save, :around, :around_save_2
    set_callback :save, :after, :after_save_1
    set_callback :save, :after, :after_save_2

    def before_save_1
      @history << __method__.to_s
    end

    def before_save_2
      @history << __method__.to_s
    end

    def around_save_1
      @history << __method__.to_s + "_before"
      yield
      @history << __method__.to_s + "_after"
    end

    def around_save_2
      @history << __method__.to_s + "_before"
      yield
      @history << __method__.to_s + "_after"
    end

    def after_save_1
      @history << __method__.to_s
    end

    def after_save_2
      @history << __method__.to_s
    end
  end

  class RunSpecificCallbackTest < ActiveSupport::TestCase
    def test_run_callbacks_only_before
      klass = AllSaveCallbacks.new
      klass.run_callbacks :save, :before
      assert_equal ["before_save_1", "before_save_2"], klass.history
    end

    def test_run_callbacks_only_around
      klass = AllSaveCallbacks.new
      klass.run_callbacks :save, :around
      assert_equal [
        "around_save_1_before",
        "around_save_2_before",
        "around_save_2_after",
        "around_save_1_after"
        ],
        klass.history
    end

    def test_run_callbacks_only_after
      klass = AllSaveCallbacks.new
      klass.run_callbacks :save, :after
      assert_equal ["after_save_2", "after_save_1"], klass.history
    end
  end

  class HaltingTest < ActiveSupport::TestCase
    class HaltingRecord < Record
      class << self
        def build(**options, &block)
          Class.new(self) do
            define_callbacks :save, **options
            class_eval(&block)
          end.new
        end
      end

      def save
        run_callbacks(:save) do
          history << :saved
          :result
        end
      end

      def halt; throw :abort; end
      def pass; history << :pass; end
      def finish; history << :finish; end
      def condition; history << :condition; end

      def halted_callback_hook(filter, name)
        history << [:halted, filter, name]
      end
    end

    def test_halting_skips_the_remaining_before_callbacks_and_their_conditions
      record = HaltingRecord.build do
        before_save :pass
        before_save :halt
        before_save :finish, if: :condition
        before_save :finish, unless: :condition
        after_save :pass
      end

      assert_equal false, record.save
      assert_equal [:pass, [:halted, :halt, :save], :pass], record.history
    end

    def test_halting_skips_after_callbacks_when_configured_to
      record = HaltingRecord.build(skip_after_callbacks_if_terminated: true) do
        before_save :halt
        after_save :finish, if: :condition
      end

      assert_equal false, record.save
      assert_equal [[:halted, :halt, :save]], record.history
    end

    def test_a_callback_whose_conditions_are_not_met_does_not_halt
      record = HaltingRecord.build do
        before_save :halt, if: -> { false }
        before_save :halt, unless: -> { true }
        before_save :halt, if: -> { true }, unless: -> { true }
      end

      assert_equal :result, record.save
      assert_equal [:saved], record.history
    end

    def test_terminator_can_run_the_callback_any_number_of_times
      terminators = {
        ->(_, _callback) { false } => [:saved],
        ->(_, callback) { 2.times { callback.call }; false } => [:pass, :pass, :saved],
        ->(_, callback) { callback.call; 1 } => [:pass, [:halted, :pass, :save]],
        ->(_, callback) { callback.call; nil } => [:pass, :saved],
      }

      terminators.each do |terminator, history|
        record = HaltingRecord.build(terminator: terminator) { before_save :pass }
        record.save
        assert_equal history, record.history
      end
    end

    def test_terminator_receives_the_target_and_a_lambda
      arguments = nil
      terminator = ->(*args) { arguments = args; false }
      record = HaltingRecord.build(terminator: terminator) { before_save :pass }
      record.save

      target, callback = arguments
      assert_same record, target
      assert_predicate callback, :lambda?
      assert_equal 0, callback.arity
    end

    def test_halting_inside_an_around_callback
      record = HaltingRecord.build(skip_after_callbacks_if_terminated: true) do
        set_callback :save, :around, ->(record, block) {
          record.history << :around_before
          record.history << [:yielded, block.call]
        }
        before_save :halt
        before_save :finish
        set_callback :save, :around, ->(record, _block) { record.history << :skipped_around }
        after_save :finish
      end

      assert_equal false, record.save
      assert_equal [:around_before, [:halted, :halt, :save], [:yielded, false]], record.history
    end

    def test_chain_stays_halted_when_an_around_callback_rescues_the_halted_callback_hook
      record = HaltingRecord.build(skip_after_callbacks_if_terminated: true) do
        define_method(:halted_callback_hook) { |*| raise "halted" }

        after_save :finish
        set_callback :save, :around, ->(record, block) {
          begin
            block.call
          rescue => error
            record.history << error.message
          end
        }
        before_save :halt
      end

      assert_nil record.save
      assert_equal ["halted"], record.history
    end
  end

  class AroundYieldTest < ActiveSupport::TestCase
    def build_class(&around)
      Class.new(Record) do
        set_callback :save, :around, around
        before_save { |record| record.history << :before }
        after_save { |record| record.history << :after }

        def save
          run_callbacks(:save) do
            history << :saved
            history.count(:saved)
          end
        end
      end
    end

    def test_around_callback_that_does_not_yield
      record = build_class { |_record, _block| :ignored }.new

      assert_nil record.save
      assert_equal [], record.history
    end

    def test_around_callback_that_yields_more_than_once
      record = build_class { |_record, block| block.call; block.call; :ignored }.new

      assert_equal 2, record.save
      assert_equal [:before, :saved, :after, :before, :saved, :after], record.history
    end

    def test_around_callback_that_changes_the_receiver_of_its_block
      record = build_class { |_record, block| Object.new.instance_exec(&block) }.new

      assert_equal 1, record.save
      assert_equal [:before, :saved, :after], record.history
    end
  end

  # An around callback can store the block it's given, letting other callbacks
  # call it again while the chain is still running.
  class AroundReentryTest < ActiveSupport::TestCase
    class ReentrantRecord < Record
      class << self
        def build(**options, &block)
          Class.new(self) do
            define_callbacks :save, **options
            set_callback :save, :around, :store_continuation
            class_eval(&block)
          end.new
        end
      end

      def save
        run_callbacks(:save) do
          history << :saved
          history.count(:saved)
        end
      end

      def store_continuation(&block)
        @continuation = block
        block.call
      end

      def reenter
        return if @reentered

        @reentered = true
        history << :reenter
        @continuation.call.tap { history << :reentered }
      end

      # Only halts the chain when it's running for the second time.
      def halt_when_reentered
        throw :abort if history.last == :reenter
        history << :not_halted
      end

      def before; history << :before; end
      def after; history << :after; end
      def after_first_save; history << :after_first_save; end
      def after_second_save; history << :after_second_save; end

      def halted_callback_hook(filter, name)
        history << [:halted, filter, name]
      end
    end

    FIRST_SAVE = ActiveSupport::Callbacks::Conditionals::Value.new { |value| value == 1 }
    SECOND_SAVE = ActiveSupport::Callbacks::Conditionals::Value.new { |value| value == 2 }

    def test_chain_stays_halted_when_halted_by_reentering_from_a_before_condition
      record = ReentrantRecord.build do
        before_save :before, if: :reenter
        before_save :halt_when_reentered
        after_save :after
      end

      assert_equal false, record.save
      assert_equal [
        :reenter, [:halted, :halt_when_reentered, :save], :after, :reentered,
        :after
      ], record.history
    end

    def test_after_callbacks_observe_the_value_set_by_reentering_from_an_after_callback
      record = ReentrantRecord.build do
        after_save :after_first_save, if: FIRST_SAVE
        after_save :after_second_save, if: SECOND_SAVE
        after_save :reenter
      end

      assert_equal 2, record.save
      assert_equal [
        :saved, :reenter, :saved, :after_second_save, :reentered,
        :after_second_save
      ], record.history
    end

    def test_after_callbacks_are_skipped_when_halted_by_reentering_from_an_after_callback
      record = ReentrantRecord.build(skip_after_callbacks_if_terminated: true) do
        before_save :halt_when_reentered
        after_save :after
        after_save :reenter
      end

      assert_equal false, record.save
      assert_equal [
        :not_halted, :saved, :reenter, [:halted, :halt_when_reentered, :save], :reentered
      ], record.history
    end
  end

  class ConditionCombinationsTest < ActiveSupport::TestCase
    class Condition
      def initialize(result)
        @result = result
      end

      def before(_record); @result; end
      alias_method :after, :before
    end

    def conditions_returning(result)
      {
        symbol: result ? :yes : :no,
        proc: proc { result },
        lambda_arity_0: -> { result },
        lambda_arity_1: ->(record) { record.is_a?(Record) && result },
        lambda_splat: ->(*args) { args.empty? && result },
        object: Condition.new(result),
      }
    end

    def run_with(kind, **options)
      klass = Class.new(Record) do
        set_callback :save, kind, -> { history << :called }, **options

        def yes; true; end
        def no; false; end
      end

      record = klass.new
      record.run_callbacks(:save)
      record.history == [:called]
    end

    def test_if_and_unless_combinations
      [:before, :after].product([true, false], [true, false]).each do |kind, if_result, unless_result|
        ifs = conditions_returning(if_result)
        unlesses = conditions_returning(unless_result)

        ifs.each_key do |type|
          message = "#{kind} callback with #{type} conditions if: #{if_result}, unless: #{unless_result}"

          assert_equal if_result, run_with(kind, if: ifs[type]), message
          assert_equal !unless_result, run_with(kind, unless: unlesses[type]), message
          assert_equal if_result && !unless_result, run_with(kind, if: ifs[type], unless: unlesses[type]), message
        end
      end
    end

    def test_every_condition_must_be_met
      assert run_with(:before, if: [:yes, -> { true }], unless: [:no, -> { false }])
      assert_not run_with(:before, if: [:yes, -> { false }], unless: [:no, -> { false }])
      assert_not run_with(:before, if: [:yes, -> { true }], unless: [:no, -> { true }])
    end

    def test_conditions_with_arity_2_are_not_supported
      [:before, :after].each do |kind|
        assert_raises(ArgumentError) { run_with(kind, if: ->(_a, _b) { true }) }
        assert_raises(ArgumentError) { run_with(kind, unless: ->(_a, _b) { true }) }
      end
    end
  end

  class CallbackChainCompileTest < ActiveSupport::TestCase
    def setup
      @chain = Class.new(AllSaveCallbacks)._save_callbacks.dup
    end

    def test_compile_is_memoized
      [nil, :before, :after, :around].each do |type|
        assert_same @chain.compile(type), @chain.compile(type)
      end
    end

    def test_compile_is_memoized_when_frozen
      @chain.freeze

      [nil, :before, :after, :around].each do |type|
        assert_same @chain.compile(type), @chain.compile(type)
      end
    end

    def test_changing_the_chain_resets_the_compiled_sequences
      compiled = [nil, :before].index_with { |type| @chain.compile(type) }
      @chain.delete(@chain.first)

      compiled.each do |type, sequence|
        assert_not_same sequence, @chain.compile(type)
      end
    end

    def test_compile_on_a_frozen_clone
      clone = @chain.freeze.clone

      assert_predicate clone, :frozen?
      assert_predicate clone.compile(:before), :final?
      assert_not_predicate clone.compile(nil), :final?
    end
  end
end
