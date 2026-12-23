# frozen_string_literal: true

require "active_support/error_reporter"
require "active_support/callbacks"

module ActiveSupport
  class ExecutionWrapper
    include ActiveSupport::Callbacks

    Null = Object.new # :nodoc:
    def Null.complete! # :nodoc:
    end
    Null.freeze

    define_callbacks :run
    define_callbacks :complete

    class << self
      attr_reader :active_key # :nodoc:
    end

    attr_reader :deadline # :nodoc:

    def self.inherited(subclass)
      subclass.class_eval { @active_key = :"active_execution_wrapper_#{object_id}" }
    end

    def self.to_run(*args, &block)
      set_callback(:run, *args, &block)
    end

    def self.to_complete(*args, &block)
      set_callback(:complete, *args, &block)
    end

    RunHook = Struct.new(:hook) do # :nodoc:
      def before(target)
        hook_state = target.send(:hook_state)
        hook_state[hook] = hook.run
      end
    end

    CompleteHook = Struct.new(:hook) do # :nodoc:
      def before(target)
        hook_state = target.send(:hook_state)
        if hook_state.key?(hook)
          hook.complete hook_state[hook]
        end
      end
      alias after before
    end

    # Register an object to be invoked during both the `run` and
    # `complete` steps.
    #
    # `hook.complete` will be passed the value returned from `hook.run`,
    # and will only be invoked if `run` has previously been called.
    # (Mostly, this means it won't be invoked if an exception occurs in
    # a preceding `to_run` block; all ordinary `to_complete` blocks are
    # invoked in that situation.)
    def self.register_hook(hook, outer: false)
      if outer
        to_run RunHook.new(hook), prepend: true
        to_complete :after, CompleteHook.new(hook)
      else
        to_run RunHook.new(hook)
        to_complete CompleteHook.new(hook)
      end
    end

    # Run this execution.
    #
    # Returns an instance, whose `complete!` method **must** be invoked
    # after the work has been performed.
    #
    # Where possible, prefer `wrap`.
    def self.run!(reset: false, timeout: nil)
      if reset
        lost_instance = IsolatedExecutionState.delete(active_key)
        lost_instance&.complete!
      else
        return Null if active?
      end

      new.tap do |instance|
        success = nil
        begin
          instance.run!(timeout: timeout)
          success = true
        ensure
          instance.complete! unless success
        end
      end
    end

    # Perform the work in the supplied block as an execution.
    #
    # `timeout` is the number of seconds the execution is given to complete,
    # exposed through ActiveSupport.deadline. Defaults to `nil`, no limit.
    # When nested in another execution, `timeout` can only shorten the current deadline.
    def self.wrap(source: "application.active_support", timeout: nil, &block)
      return with_nested_timeout(timeout, &block) if active?

      instance = run!(timeout: timeout)
      begin
        yield
      rescue Exception => error
        error_reporter&.report(error, handled: false, source: source)
        raise
      ensure
        instance.complete!
      end
    end

    def self.with_nested_timeout(timeout, &block) # :nodoc:
      return yield unless timeout

      deadline = Deadline.new([timeout, ActiveSupport.deadline.remaining].min)
      ActiveSupport.with_deadline(deadline, &block)
    ensure
      deadline&.close
    end

    def self.perform # :nodoc:
      instance = new
      instance.run
      begin
        yield
      ensure
        instance.complete
      end
    end

    def self.error_reporter # :nodoc:
      ActiveSupport.error_reporter
    end

    def self.active? # :nodoc:
      IsolatedExecutionState.key?(active_key)
    end

    def self.deadline # :nodoc:
      IsolatedExecutionState[active_key]&.deadline
    end

    def run!(timeout: nil) # :nodoc:
      @deadline = timeout ? Deadline.new(timeout) : Deadline::Null
      IsolatedExecutionState[self.class.active_key] = self
      run
    end

    def run # :nodoc:
      run_callbacks(:run)
    end

    # Complete this in-flight execution. This method **must** be called
    # exactly once on the result of any call to `run!`.
    #
    # Where possible, prefer `wrap`.
    #
    #: () -> void
    def complete!
      complete
    ensure
      @deadline.close
      IsolatedExecutionState.delete(self.class.active_key)
    end

    def complete # :nodoc:
      run_callbacks(:complete)
    end

    private
      def hook_state
        @_hook_state ||= {}
      end
  end
end
