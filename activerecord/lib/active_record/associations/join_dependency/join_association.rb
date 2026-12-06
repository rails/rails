# frozen_string_literal: true

require "active_record/associations/join_dependency/join_part"

module ActiveRecord
  module Associations
    class JoinDependency # :nodoc:
      class JoinAssociation < JoinPart # :nodoc:
        attr_reader :reflection, :tables, :alias_name
        attr_accessor :table

        def initialize(reflection, children, alias_name = nil)
          super(reflection.klass, children)

          @reflection = reflection
          @alias_name = alias_name
        end

        def match?(other)
          return true if self == other
          super && reflection == other.reflection && alias_name == other.alias_name
        end

        # The name of the table at `index` of the reflection chain when the
        # join has an explicit alias: the alias for the associated table, and
        # names derived from it for the tables a through association goes
        # through.
        def explicit_table_name(index)
          case index
          when 0 then alias_name
          when 1 then "#{alias_name}_join"
          else "#{alias_name}_join_#{index}"
          end
        end

        def explicit_table_names
          reflection.chain.each_index.map { |index| explicit_table_name(index) }
        end

        # The model of the table that the join, which has an explicit alias,
        # joins as `name`: the associated model for the alias, and the model
        # of a table a through association goes through for a name derived
        # from the alias.
        def explicit_table_klass(name)
          return unless name.start_with?(alias_name)
          return base_klass if name == alias_name

          chain = reflection.chain
          index = (1...chain.size).find { |i| explicit_table_name(i) == name }
          chain[index].klass if index
        end

        def join_constraints(foreign_table, foreign_klass, join_type, alias_tracker)
          joins = []
          chain = []

          reflection_chain = reflection.chain
          reflection_chain.each_with_index do |reflection, index|
            table, terminated = yield reflection, reflection_chain.drop(index), index
            @table ||= table

            if terminated
              foreign_table, foreign_klass = table, reflection.klass
              break
            end

            chain << [reflection, table]
          end

          # The chain starts with the target table, but we want to end with it here (makes
          # more sense in this context), so we reverse
          chain.reverse_each do |reflection, table|
            klass = reflection.klass

            scope = reflection.join_scope(table, foreign_table, foreign_klass)

            if scope.distinct_on_values.any?
              raise ArgumentError, "Cannot join or eager load the association '#{reflection.name}', its scope uses distinct_on. Use preload instead."
            end

            unless scope.references_values.empty?
              associations = scope.eager_load_values | scope.includes_values

              unless associations.empty?
                scope.joins! scope.construct_join_dependency(associations, Arel::Nodes::OuterJoin)
              end
            end

            lateral = lateral_join?(scope, table, alias_tracker)

            # The fallback order picks the rows the `LIMIT` keeps, in the subquery.
            if lateral && (fallback_order = reflection.options[:fallback_order]).present?
              scope = scope.fallback_order(fallback_order)
            end

            # A plain join takes only the scope's `ON` clause, so a `lock` of its
            # own never reached the query. Leave it behind here too, rather than
            # start locking rows the same query did not lock before.
            scope = scope.except(:lock) if lateral && scope.lock_value

            # Build the scope with a copy of the aliases, and keep the copy only
            # if its joins are used below. Otherwise the tables of the unused
            # joins would make later joins of the same tables use an alias.
            aliases = alias_tracker.aliases
            unless scope.joins_values.empty? && scope.left_outer_joins_values.empty?
              aliases = aliases.dup
            end

            # The predicates not on this table, such as the ones on the tables of
            # the joins of the scope, are appended to the last of those joins.
            # A `LATERAL` subquery takes the scope whole, so they stay in it.
            scope.where_clause, others = scope.where_clause.partition_by_table(table) unless lateral

            if lateral
              # The chain's links are joined to the owner's table, outside this
              # subquery: take them in, to correlate the whole chain to the owner.
              # One that keeps rows without a link drops them here all the same.
              scope = scope.joins(*joins) unless joins.empty?

              # An `ON` clause cannot express a `LIMIT`/`OFFSET` per owner. Run
              # the whole scope once per row of the foreign table instead,
              # correlated on the join keys, so its `ORDER BY` comes along.
              joins = [join_type.new(
                Arel::Nodes::TableAlias.new(Arel::Nodes::Lateral.new(scope.arel(aliases).ast), table.name),
                Arel::Nodes::On.new(Arel::Nodes::True.new)
              )]
            else
              arel = scope.arel(aliases)

              joins << join_type.new(table, Arel::Nodes::On.new(arel.constraints.first))

              unless others.empty?
                joins.concat arel.join_sources
                append_constraints(joins.last, [others.ast])
                alias_tracker.aliases.replace(aliases) unless aliases.equal?(alias_tracker.aliases)
              end
            end

            # The current table in this iteration becomes the foreign table in the next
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
          # Running the scope once per owner takes a `LATERAL` subquery it can
          # be put in whole. Without one the join drops its `LIMIT` as before.
          def lateral_join?(scope, table, alias_tracker)
            return false unless reflection.limits_per_record?
            return false unless scope.limit_value || scope.offset_value

            # A query of ours that opted out: the limit is applied where the
            # records it picks for are loaded.
            return false unless alias_tracker.limits_per_record?

            reason = no_lateral_join_reason(alias_tracker)
            return true unless reason

            Associations.warn_scope_limits_ignored(reason)
            false
          end

          def no_lateral_join_reason(alias_tracker)
            unless alias_tracker.supports_lateral_joins?
              return "#{base_klass.with_connection(&:adapter_name)} has no LATERAL subquery to apply it with"
            end

            association = "#{reflection.active_record.name}##{reflection.name}"

            # An association joined through this one shares its join, and a
            # chain's middle records are not what this limit picks for.
            if alias_tracker.joined_through?(reflection)
              return "another association is joined through #{association}"
            end

            if reflection.through_reflection?
              # A `limit` of a link of the chain, or of its source, is merged
              # in here, but loading the association leaves it behind too.
              unless own_limits?
                return "the limit of #{association} is on a link of its chain"
              end

              # Preloading reads the records back under the key of the record
              # in between, which several of an owner's share here, so it
              # cannot apply the limit. Leave it to the two of them alike.
              if reflection.source_reflection.belongs_to?
                return "the source of #{association} is a belongs_to association"
              end
            end

            nil
          end

          # Whether the `limit` is the association's own. The scope takes no
          # argument here: `check_eager_loadable!` has run.
          def own_limits?
            return @own_limits if defined?(@own_limits)

            scope = reflection.scope && reflection.scope_for(base_klass.unscoped)
            @own_limits = !!(scope && (scope.limit_value || scope.offset_value))
          end

          def append_constraints(join, constraints)
            if join.is_a?(Arel::Nodes::StringJoin)
              join_string = Arel::Nodes::And.new(constraints.unshift join.left)
              join.left = join_string
            else
              right = join.right
              right.expr = Arel::Nodes::And.new(constraints.unshift right.expr)
            end
          end
      end
    end
  end
end
