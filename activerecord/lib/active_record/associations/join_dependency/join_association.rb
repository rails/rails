# frozen_string_literal: true

require "active_record/associations/join_dependency/join_part"
require "active_support/core_ext/array/extract"

module ActiveRecord
  module Associations
    class JoinDependency # :nodoc:
      class JoinAssociation < JoinPart # :nodoc:
        attr_reader :reflection, :tables
        attr_accessor :table

        def initialize(reflection, children)
          super(reflection.klass, children)

          @reflection = reflection
        end

        def match?(other)
          return true if self == other
          super && reflection == other.reflection
        end

        def join_constraints(foreign_table, foreign_klass, join_type, alias_tracker)
          joins = []
          chain = []

          reflection_chain = reflection.chain
          reflection_chain.each_with_index do |reflection, index|
            table, terminated = yield reflection, reflection_chain.drop(index)
            @table ||= table

            if terminated
              foreign_table, foreign_klass = table, reflection.klass
              break
            end

            chain << [reflection, table]
          end

          # The nearest table toward the owner wins when a name repeats in the chain.
          joined_tables = { real_table_name(foreign_table) => foreign_table }

          # The chain starts with the target table, but we want to end with it here (makes
          # more sense in this context), so we reverse
          chain.reverse_each do |reflection, table|
            klass = reflection.klass

            scope = reflection.join_scope(table, foreign_table, foreign_klass)

            unless scope.references_values.empty?
              associations = scope.eager_load_values | scope.includes_values

              unless associations.empty?
                scope.joins! scope.construct_join_dependency(associations, Arel::Nodes::OuterJoin)
              end
            end

            # Build the scope with a copy of the aliases, and keep the copy only
            # if its joins are used below. Otherwise the tables of the unused
            # joins would make later joins of the same tables use an alias.
            aliases = alias_tracker.aliases
            unless scope.joins_values.empty? && scope.left_outer_joins_values.empty?
              aliases = aliases.dup
            end
            arel = scope.arel(aliases)
            nodes = arel.constraints.first

            if nodes.is_a?(Arel::Nodes::And)
              others = nodes.children.extract! do |node|
                !Arel.fetch_attribute(node) { |attr| attr.relation.name == table.name }
              end
              tables = joined_tables.merge(real_table_name(table) => table)
              others.map! { |node| rebind_table_references(node, tables) }
            end

            joins << join_type.new(table, Arel::Nodes::On.new(nodes))

            if others && !others.empty?
              joins.concat arel.join_sources
              append_constraints(joins.last, others)
              alias_tracker.aliases.replace(aliases) unless aliases.equal?(alias_tracker.aliases)
            end

            # The current table in this iteration becomes the foreign table in the next
            joined_tables[real_table_name(table)] = table
            foreign_table, foreign_klass = table, klass
          end

          joins
        end

        # Columns on the associated table used to detect a match in an outer join.
        def destination_key(parent_klass)
          first, adjacent = reflection.chain
          first.association_route_for_join(adjacent&.klass || parent_klass, destination_class: base_klass).destination_key
        end

        def readonly?
          return @readonly if defined?(@readonly)

          @readonly = reflection.scope && reflection.scope_for(base_klass.unscoped).readonly_value
        end

        def strict_loading?
          return @strict_loading if defined?(@strict_loading)

          @strict_loading = reflection.scope && reflection.scope_for(base_klass.unscoped).strict_loading_value
        end

        private
          def append_constraints(join, constraints)
            if join.is_a?(Arel::Nodes::StringJoin)
              join_string = Arel::Nodes::And.new(constraints.unshift join.left)
              join.left = join_string
            else
              right = join.right
              right.expr = Arel::Nodes::And.new(constraints.unshift right.expr)
            end
          end

          # A scope can reference a join table by its real name (for example
          # `-> { where(memberships: { favorite: true }) }`). When that table is
          # already joined the chain aliases it, so return a copy of the node with
          # such references rebound to the alias; nodes without one are returned as is.
          def rebind_table_references(node, tables)
            case node
            when ActiveRecord::PredicateBuilder::ComparisonAttribute
              attribute = rebind_table_references(node.attribute, tables)
              attribute.equal?(node.attribute) ? node : node.class.new(attribute, node.type_caster)
            when Arel::Attributes::Attribute
              aliased = tables[node.relation.name] if node.relation.is_a?(Arel::Table) && node.relation.table_alias.nil?
              aliased.is_a?(Arel::Nodes::TableAlias) ? node.class.new(aliased, node.name) : node
            when Arel::Nodes::Binary
              left = rebind_table_references(node.left, tables)
              right = rebind_table_references(node.right, tables)
              left.equal?(node.left) && right.equal?(node.right) ? node : node.dup.tap { |copy| copy.left = left; copy.right = right }
            when Arel::Nodes::Unary
              expr = rebind_table_references(node.expr, tables)
              expr.equal?(node.expr) ? node : node.dup.tap { |copy| copy.expr = expr }
            when Arel::Nodes::Nary
              children = node.children.map { |child| rebind_table_references(child, tables) }
              children.each_with_index.all? { |child, index| child.equal?(node.children[index]) } ? node : node.class.new(children)
            when Arel::Nodes::HomogeneousIn
              attribute = rebind_table_references(node.attribute, tables)
              attribute.equal?(node.attribute) ? node : node.class.new(node.values, attribute, node.type)
            else
              node
            end
          end

          def real_table_name(table)
            table.is_a?(Arel::Nodes::TableAlias) ? table.table_name : table.name
          end
      end
    end
  end
end
