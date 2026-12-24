# frozen_string_literal: true

module Arel # :nodoc: all
  module Nodes
    class StringJoin < Arel::Nodes::Join
      # The string given for the join. `left` also has the conditions that an
      # association scope adds to it.
      attr_reader :string

      def initialize(left, right = nil)
        super
        @string = left
      end
    end
  end
end
