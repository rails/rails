# frozen_string_literal: true

require "arel/collectors/sql_string"

module Arel # :nodoc: all
  module Collectors
    class SQLStringWithBinds < SQLString # :nodoc:
      def initialize
        super
        @binds = []
      end

      def add_bind(bind, &)
        super
        @binds << bind
        self
      end
      alias_method :add_bind_param, :add_bind

      def add_binds(binds, proc_for_binds = nil, &)
        super
        if proc_for_binds
          binds.each { |bind| @binds << proc_for_binds.call(bind) }
        else
          @binds.concat(binds)
        end
        self
      end

      def value
        [super, @binds]
      end
    end
  end
end
