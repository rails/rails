# frozen_string_literal: true

module ActiveRecord
  class PredicateBuilder
    class RelationHandler # :nodoc:
      def call(attribute, value)
        if value.eager_loading?
          value = value.instance_eval do
            relation = subquery_without_joins
            # DISTINCT is left out with the joins, but a limit has to count distinct values.
            # Only the primary keys are distinct already.
            if relation && arel_columns(select_values, references: false).any? { |column| column.name.to_s != primary_key }
              relation.distinct! if limits_distinct_values?
            end
            relation || apply_join_dependency
          end
        end

        if value.select_values.empty?
          model = value.model
          if model.composite_primary_key?
            raise ArgumentError, "Cannot map composite primary key #{model.primary_key} to #{attribute.name}"
          else
            value = value.select(value.table[model.primary_key])
          end
        end

        # Without a limit, the order doesn't change which values a column has.
        # SQL can select `ON (...)` though, which keeps the first row in that order.
        if value.distinct_value && !value.has_limit_or_offset? && value.selected_columns
          value = value.except(:order, :fallback_order)
        end

        query = value.arel
        if attribute.is_a?(ComparisonAttribute)
          query = query.clone
          query.projections = query.projections.map { |projection| comparison_projection(attribute, projection) }
        end

        attribute.in(query)
      end

      private
        def comparison_projection(attribute, projection)
          if projection.is_a?(Arel::Nodes::As)
            Arel::Nodes::As.new(attribute.comparison_expression(projection.left), projection.right)
          else
            attribute.comparison_expression(projection)
          end
        end
    end
  end
end
