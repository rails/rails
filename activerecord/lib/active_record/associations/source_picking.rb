# frozen_string_literal: true

module ActiveRecord
  module Associations
    # The scope of a link of a `through` chain can join a table that the chain
    # reads too. A column that SQL names without its table is then ambiguous, so
    # the scope picks the link's records in a query of its own instead.
    module SourcePicking # :nodoc:
      private
        # Whether `clauses`, the conditions and orders of the links, name such a
        # column of one of the `klasses` that the chain reads.
        def ambiguous_columns?(joined_names, klasses, clauses)
          columns = klasses.select { |klass| joined_names.include?(klass.table_name) }.flat_map(&:column_names)
          columns.any? && clauses.any? { |clause| clause.names_bare_columns?(columns) }
        end

        # Whether the scope's order reads a table that only its joins have.
        def orders_by_joins?(scope, joined_names)
          Relation::WhereClause.new(scope.effective_order_values).may_reference_tables?(joined_names)
        end

        # The query for the keys of the records that the scope, built on the table
        # by its own name, picks.
        def picked_keys(scope, keys)
          associations = scope.references_values.empty? ? [] : scope.eager_load_values | scope.includes_values
          joins = scope.construct_join_dependency(associations, Arel::Nodes::OuterJoin) unless associations.empty?

          scope = scope.only(:where, :joins, :left_outer_joins, :references)
          scope.joins!(joins) if joins
          scope.reselect(keys.map { |key| scope.table[key] }).arel
        end
    end
  end
end
