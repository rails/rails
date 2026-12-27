# frozen_string_literal: true

module ActiveRecord
  module Associations
    # Numbering the rows of each record, for a query that keeps the ones a
    # scope's `limit` and `offset` leave where it cannot be run once per record.
    module RowNumbering # :nodoc:
      private
        # Each owner's rows numbered in the scope's order, for the query to
        # pick from: the limit and the offset are applied by what reads it.
        def number_rows(scope, partitions, aliases, name, owners = nil)
          # Rows a scope rolls up are rolled up before they are numbered,
          # so what one of them stands for has to be one owner's.
          ast = scope.unscope(:limit, :offset).group_rows_by(partitions).arel(aliases).ast

          window = Arel::Nodes::Window.new
          window.partitions = partitions
          window.orders = ast.orders
          ast.cores.first.projections << window.row_number(name)

          # A key the owner is matched by is on a link of the chain, which the
          # join around this reads under the one name the subquery has.
          owners&.each_with_index { |owner, index| ast.cores.first.projections << partitions[index].as(owner.name) }
          ast
        end

        # The numbers the scope's limit and offset leave, counted from one.
        def number_range(number, scope)
          offset = scope.offset_value
          range = []
          range << number.gt(offset) if offset
          range << number.lteq(offset.to_i + scope.limit_value) if scope.limit_value
          range
        end
    end
  end
end
