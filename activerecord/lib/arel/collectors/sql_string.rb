# frozen_string_literal: true

require "arel/collectors/plain_string"

module Arel # :nodoc: all
  module Collectors
    class SQLString < PlainString
      attr_accessor :preparable, :retryable

      def initialize(*)
        super
        @bind_index = 1
      end

      def add_bind(bind, &)
        self << yield(@bind_index)
        @bind_index += 1
        self
      end
      alias_method :add_bind_param, :add_bind

      def add_binds(binds, proc_for_binds = nil, &)
        bind_count = binds.size
        bind_index = @bind_index
        @bind_index += bind_count

        bind_count.times do |i|
          self << ", " unless i == 0
          self << yield(bind_index + i)
        end
        self
      end
    end
  end
end
