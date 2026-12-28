# frozen_string_literal: true

module Arel # :nodoc: all
  module Nodes
    # Wraps the `OR` of one condition per tuple. Visitors can write the tuples
    # as a list of rows, `(a, b) IN ((1, 2), (3, 4))`.
    class RowValueIn < Unary
      def fetch_attribute(&block)
        expr.fetch_attribute(&block)
      end
    end
  end
end
