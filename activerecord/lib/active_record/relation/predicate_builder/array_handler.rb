# frozen_string_literal: true

require "active_support/core_ext/array/extract"

module ActiveRecord
  class PredicateBuilder
    class ArrayHandler # :nodoc:
      def initialize(predicate_builder)
        @predicate_builder = predicate_builder
      end

      def call(attribute, value)
        return attribute.in([]) if value.empty?

        values = value.map { |x| x.respond_to?(:id) ? x.id : x }
        nils = values.compact!
        ranges = values.extract! { |v| v.is_a?(Range) } if values.any? { |v| v.is_a?(Range) }

        values_predicate = build_values_predicate(attribute, values, nils)

        if ranges.nil?
          values_predicate
        else
          array_predicates = ranges.map! { |range| predicate_builder.build(attribute, range) }
          values_predicate.or(
            Arel::Nodes::Grouping.new Arel::Nodes::Or.new(array_predicates)
          )
        end
      end

      private
        attr_reader :predicate_builder

        def build_values_predicate(attribute, values, nils)
          if values.empty?
            return nils ? predicate_builder.build(attribute, nil) : NullPredicate
          end

          if values.length == 1
            predicate = predicate_builder.build(attribute, values.first)
            return predicate unless nils
          end

          if Type.normalized?(attribute.type_caster) && (!predicate || bound_equality?(predicate))
            values[0] = predicate.right.value_before_type_cast if predicate
            values << nil if nils
            return Arel::Nodes::HomogeneousIn.new(values, attribute, :in, match_nulls: true)
          end

          predicate ||= Arel::Nodes::HomogeneousIn.new(values, attribute, :in)
          nils ? predicate.or(predicate_builder.build(attribute, nil)) : predicate
        end

        def bound_equality?(predicate)
          predicate.is_a?(Arel::Nodes::Equality) &&
            (predicate.right.is_a?(Relation::QueryAttribute) || predicate.right.is_a?(ComparisonValue))
        end

        module NullPredicate # :nodoc:
          def self.or(other)
            other
          end
        end
    end
  end
end
