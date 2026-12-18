# frozen_string_literal: true

module Arel # :nodoc: all
  module Nodes
    # A table of literal `rows` for a query to join against, aliased to `name`
    # and with its columns named after `columns`. Each row is an array of
    # nodes, one per column.
    class ValuesTable < Arel::Nodes::Node
      attr_reader :name, :columns, :rows

      def initialize(name, columns, rows)
        super()
        @name = name
        @columns = columns
        @rows = rows
      end

      def hash
        [self.class, name, columns, rows].hash
      end

      def eql?(other)
        self.class == other.class &&
          name == other.name &&
          columns == other.columns &&
          rows == other.rows
      end
      alias :== :eql?
    end
  end
end
