# frozen_string_literal: true

module ActionView # :nodoc:
  class Template # :nodoc:
    class Inline < Template # :nodoc:
      # Ruby never frees the Symbol a method is named with, and every inline
      # template compiles a method with a new name. The finalizer queues the
      # name of a collected template once its method is removed, so the next
      # inline template can reuse it instead of creating another Symbol.
      MethodNames = Thread::Queue.new # :nodoc:

      # This finalizer is needed (and exactly with a proc inside another proc)
      # otherwise templates leak in development.
      Finalizer = proc do |method_name, mod| # :nodoc:
        proc do
          mod.module_eval do
            remove_possible_method method_name
          end
          MethodNames << method_name
        end
      end

      def method_name # :nodoc:
        @method_name ||= MethodNames.pop(timeout: 0) || super
      end

      # The finalizer is on the name, which copies of a template share, so the
      # name is only queued once all of them are collected. It is defined before
      # compiling, so that a failed compilation gives its name back, and replaces
      # the one of an earlier attempt, so that a name is never queued twice.
      def compile(mod)
        ObjectSpace.undefine_finalizer(method_name)
        ObjectSpace.define_finalizer(method_name, Finalizer[method_name.dup, mod])
        super
      end
    end
  end
end
