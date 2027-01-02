# frozen_string_literal: true

module ActiveRecord
  module Associations
    class DisableJoinsAssociationScope < AssociationScope # :nodoc:
      # The ids a link of the chain is looked up by, plucked from the previous
      # link, and how strongly that link ordered them.
      Lookup = Data.define(:ids, :order_rank) # :nodoc:

      # The position of an id in a lookup. `first` is that of the first of the same
      # ids, which is one per record, for `DISTINCT` to keep.
      class Position < Arel::Nodes::Grouping # :nodoc:
        attr_reader :first

        def initialize(expr, first = expr)
          super(expr)
          @first = first
        end
      end

      def scope(association, routes = nil)
        source_reflection = association.reflection
        owner = association.owner
        unscoped = association.klass.unscoped
        routes ||= source_reflection.association_route_chain(origin_class: owner.class, destination_class: association.klass)
        reverse_chain = get_chain(source_reflection, association, unscoped, routes).reverse

        first_route = reverse_chain.first.association_route
        lookup = Lookup.new(ids: [first_route.origin_key.value_of(owner)], order_rank: 0)

        reverse_chain.each_cons(2) do |reflection, next_reflection|
          records = add_constraints(reflection, lookup, owner, head: false)
          lookup = Lookup.new(
            ids: records.pluck(next_reflection.association_route.origin_key.name),
            order_rank: [order_rank(records), lookup.order_rank].max
          )
        end

        scope = add_constraints(reverse_chain.last, lookup, owner, head: true)
        # As in AssociationScope, a singular association reads one record.
        scope.limit!(1) if scope.limit_value && !source_reflection.collection?
        scope
      end

      private
        def add_constraints(reflection, lookup, owner, head:)
          route = reflection.association_route
          key = route.destination_key.name
          scope = reflection.build_scope(reflection.aliased_table)
          predicate = scope.where(key => lookup.ids).where_clause.ast
          scope._where!(query_constraint(predicate))
          key_clause = scope.where_clause

          route.destination_fixed_values.each do |column, value|
            scope._where!(column => value)
          end
          type_clause = scope.where_clause - key_clause

          relation = reflection.klass.scope_for_association
          scope.merge!(
            relation.except(:select, :create_with, :includes, :preload, :eager_load, :joins, :left_outer_joins)
          )

          scope = reflection.constraints.inject(scope) do |memo, scope_chain_item|
            item = eval_scope(reflection, scope_chain_item, owner)
            # As in AssociationScope, the rest of the association's own scope goes to
            # the query that loads the records, which is that of the last link here.
            if head && scope_chain_item == reflection.scope
              scope.merge! item.except(:where, :includes, :unscope, :order)
            end
            scope.includes_values |= item.includes_values if head
            scope.unscope!(*item.unscope_values)
            scope.where_clause += item.where_clause
            scope.order_values = item.order_values | scope.order_values
            scope.fallback_order_values = item.fallback_order_values | scope.fallback_order_values
            scope
          end
          reflection.keep_owner_conditions(scope, key_clause, type_clause)
          reflection.keep_sti_type_condition(scope, scope.model, scope.table)

          # The join leaves the same records as the `IN` of the ids.
          scope.where_clause -= key_clause if join_lookup(scope, Array(key), lookup)
          scope
        end

        # Joins the ids with their positions if the records depend on them, to return
        # a record once for each time it was looked up, and to sort by the positions.
        # Returns whether it did.
        def join_lookup(scope, key, lookup)
          ordered = order_rank(scope) < lookup.order_rank
          scope.order_values = scope.fallback_order_values = [] if ordered

          ids = lookup.ids.compact
          repeated = ids.uniq.size != ids.size
          return false if ids.size < 2 || !ordered && !repeated

          joined = scope.model.with_connection(&:supports_values_table?)
          if joined
            table = Arel::Table.new(name: "__lookup")
            positions = [table["__position"], (table["__first_position"] if repeated)].compact
            position = Position.new(positions.first, positions.last)

            values = Arel::Nodes::ValuesTable.new(table.name, [*key, *positions.map(&:name)], lookup_rows(scope, key, ids, repeated))
            on = key.map { |column| scope.table[column].eq(table[column]) }.inject(:and)
            scope.joins!(Arel::Nodes::InnerJoin.new(values, Arel::Nodes::On.new(on)))
          elsif ordered
            position = Position.new(position_case(scope, key, ids.uniq))
          end

          if ordered
            lookup.order_rank == 2 ? scope.order!(position.asc) : scope.fallback_order!(position.asc)
          end
          joined
        end

        # Sorts as `in_order_of` does, which doesn't take a composite key, for the
        # databases that can't join the ids. These return a repeated record once.
        def position_case(scope, key, ids)
          ids.each_with_index.inject(Arel::Nodes::Case.new) do |node, (id, position)|
            values = key.one? ? [id] : id
            node.when(key.zip(values).map { |column, value| scope.table[column].eq(value) }.inject(:and)).then(position)
          end
        end

        # There can be many ids, so all rows but the first, which names and types the
        # columns, are written as one literal each.
        def lookup_rows(scope, key, ids, repeated)
          types = key.map { |column| scope.table.type_for_attribute(column) }
          first_positions = {}

          scope.model.with_connection do |connection|
            rows = ids.each_with_index.map do |id, position|
              row = key.one? ? [types.first.serialize(id)] : types.zip(id).map { |type, value| type.serialize(value) }
              row.map! { |value| connection.quote(value) }
              row << position
              row << (first_positions[id] ||= position) if repeated
              row
            end

            first_row = rows.shift
            key.each_with_index do |column, i|
              type = connection.values_table_cast_type(scope.model.columns_hash[column.to_s].sql_type)
              first_row[i] = "CAST(#{first_row[i]} AS #{type})" if type
            end

            rows.map! { |row| [Arel.sql(row.join(", "), retryable: true)] }
            rows.unshift(first_row.map { |value| Arel.sql(value.to_s, retryable: true) })
          end
        end

        # How strongly a link is ordered: not at all, only by a fallback order, or by
        # an explicit one. A link keeps the order of the previous one unless it is
        # ordered at least as strongly, as an explicit order on any link of a joined
        # chain takes over from the default ones.
        def order_rank(scope)
          if !scope.order_values.empty?
            2
          elsif !scope.fallback_order_values.empty?
            1
          else
            0
          end
        end
    end
  end
end
