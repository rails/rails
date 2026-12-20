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

      def compile(mod)
        super
        ObjectSpace.define_finalizer(self, Finalizer[method_name, mod])
      end
    end
  end
end
