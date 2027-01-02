# frozen_string_literal: true

module ActiveRecord
  module Associations
    class DisableJoinsAssociationScope < AssociationScope # :nodoc:
      # The ids a link of the chain is looked up by, plucked from the previous
      # link, and how strongly that link ordered them.
      Lookup = Data.define(:ids, :order_rank) # :nodoc:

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

          ordered = order_rank(scope) < lookup.order_rank
          return scope unless ordered || lookup.ids.uniq.size < lookup.ids.size

          split_scope = DisableJoinsAssociationRelation.create(scope.model, key, lookup.ids, ordered: ordered)
          split_scope.where_clause += scope.where_clause
          # `unscope` is already applied to the where clause.
          split_scope.merge!(scope.except(:where, :unscope, *([:order, :fallback_order, :reordering] if ordered)))
          split_scope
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
