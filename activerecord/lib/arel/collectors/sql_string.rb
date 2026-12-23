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

      def add_binds(binds, proc_for_binds = nil, &block)
        bind_count = binds.size
        bind_index = @bind_index
        @bind_index += bind_count

        if block.arity == 0 && bind_count > 0
          # Without the bind index, the placeholder is the same for every bind.
          self << ([yield] * bind_count).join(", ")
        else
          bind_count.times do |i|
            self << ", " unless i == 0
            self << yield(bind_index + i)
          end
        end
        self
      end
    end
  end
end
