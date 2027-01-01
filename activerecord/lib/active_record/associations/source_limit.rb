# frozen_string_literal: true

module ActiveRecord
  module Associations
    # Picking the records that the source of a `through` association reads for
    # each record in between, for a query that joins them.
    module SourceLimit # :nodoc:
      include RowNumbering

      private
        # The name a subquery of this one's goes by. An alias carries no schema
        # of its own, so a table read under one is named without it here.
        def subquery_name(outer, picked)
          "#{outer.name.tr(".", "_")}_#{picked}"
        end

        # The aliases for a query whose joins take an alias for the tables in `names`.
        def aliases_without(names)
          names.each_with_object(Hash.new(0)) { |name, counts| counts[name] = 1 }
        end

        # The query for the keys of the records that a subquery picks.
        def select_keys(inner, keys, table)
          inner.reselect(keys.map { |key| table[key] }).drop_global_optimizer_hints!
        end

        def picks_records_of_next_link?(reflection)
          reflection.limits_records_of_next_link?
        end

        # The records the source association reads for each record in between,
        # read by a query of its own: the join around it reads every one of them.
        def match_source_records(scope, reflection, outer, next_reflection, foreign_table, owner = nil)
          return unless picks_records_of_next_link?(reflection)

          keys = reflection.key_columns
          return if keys.empty?

          # The query is correlated to the record in between, which the join
          # reads outside it. Its own `FROM` hides the table of the association
          # there, so it reads it unaliased, the way its own SQL names it.
          #
          # The records are picked before the ones of a `source_type` are kept.
          reflection = reflection.without_source_type
          klass = reflection.klass
          table = klass.arel_table
          predicate_builder = klass.predicate_builder.with(TableMetadata.new(klass, table))
          inner = reflection.merged_join_scope(table, next_reflection.klass, predicate_builder, owner)
          reflection.add_sti_type_condition(inner, klass, table)

          # Without an order, a `has_one` source reads whichever record the join reaches.
          if reflection.innermost_source_reflection.reads_one_record?
            return unless inner.has_limit_or_offset? || !inner.effective_order_values.empty?

            inner.limit!(1)
          end

          # The query reads the row outside it where a `LATERAL` subquery can
          # be run, and numbers the rows of each record in between where one
          # cannot, as the joins that read them pick between the two.
          picks = klass.with_connection do |connection|
            if connection.supports_lateral_joins?
              :lateral
            elsif connection.supports_window_functions? && inner.groupable_distinct?
              :row_number
            end
          end
          return unless picks

          inner = select_keys(inner, keys, table)

          if picks == :lateral
            # The tie comes after the scopes, so that an `unscope` of their own
            # does not take it away, as it does not in `join_scope`.
            reflection.join_correlation(table, foreign_table, next_reflection.klass, predicate_builder).each do |predicate|
              inner.where!(predicate)
            end
            # Keep the scope's joins from hiding the outer table.
            query = inner.arel(aliases_without([foreign_table.name]))
          else
            # Conditions on the tables outside hold for all the records of a
            # record in between or for none, and the query around applies them.
            # Not every database reads those tables from inside a derived table.
            inner.where_clause -= inner.where_clause.only_on_others(table) unless inner.joins_tables?

            # The numbers stand in for the `LIMIT`, which the rows of every
            # record in between are read under rather than the one row's.
            partitions = reflection.association_route_for_join(next_reflection.klass).each_match.map { |_origin_column, destination_column| table[destination_column] }
            numbered = number_rows(inner, partitions, "__row_number")
            picked = Arel::Nodes::TableAlias.new(Arel::Nodes::Grouping.new(numbered), subquery_name(outer, "picked"))
            query = Arel::SelectManager.new(picked).project(*keys.map { |key| picked[key] })
            query = query.where(Arel::Nodes::And.new(number_range(picked["__row_number"], inner)))
          end
          scope.where!(reflection.key_value(outer).in(query))
        end
    end
  end
end
