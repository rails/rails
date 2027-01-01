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
        blanks = values.extract! { |v| normalized_to_nil?(attribute, v) } if attribute.type_caster.normalized?

        values_predicate =
          case values.length
          when 0 then NullPredicate
          when 1 then predicate_builder.build(attribute, values.first)
          else
            # Like a QueryAttribute, don't let the query change if a value is mutated later.
            values.map! { |v| v.frozen? ? v : v.deep_dup }
            Arel::Nodes::HomogeneousIn.new(values, attribute, :in)
          end

        if nils
          values_predicate = values_predicate.or(predicate_builder.build(attribute, nil))
        end

        # Values normalized to nil match only NULL, like a scalar blank value.
        # A raw nil that is also normalized to nil has already added IS NULL.
        if blanks.present? && !(nils && normalized_to_nil?(attribute, nil))
          values_predicate = values_predicate.or(predicate_builder.build(attribute, blanks.first))
        end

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

        def normalized_to_nil?(attribute, value)
          !Arel.arel_node?(value) && !value.is_a?(Relation) &&
            Relation::QueryAttribute.new(attribute.name, value, attribute.type_caster).nil?
        end

        module NullPredicate # :nodoc:
          def self.or(other)
            other
          end
        end
    end
  end
end
