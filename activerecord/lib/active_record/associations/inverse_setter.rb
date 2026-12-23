# frozen_string_literal: true

module ActiveRecord
  module Associations
    # Sets the inverse association of the records loaded for an association,
    # like Association#set_inverse_instance, but finds it once per class.
    #
    # The records were matched to their owners by the keys of +route+. If the
    # inverse is a belongs_to association with the same keys, they are in place
    # already, and their values are its stale state. So it's enough to leave a
    # PreloadedInverse in the record.
    class InverseSetter # :nodoc:
      def initialize(reflection, route, owner_class, klass)
        @reflection = reflection
        @route = route
        @owner_class = owner_class
        @klass = klass
        @inverses = {}
      end

      # +key+ is the value of the key of +record+, if it's known to match the owner's.
      def set(owner, record, key = nil)
        inverse_to_set(owner, record, key)&.inversed_from(owner)
      end

      def set_from_queries(owner, record)
        inverse_to_set(owner, record)&.inversed_from_queries(owner)
      end

      private
        # Returns the inverse association, unless a PreloadedInverse was enough.
        def inverse_to_set(owner, record, key = nil)
          name, keys_match, type_column, type = @inverses[record.class] ||= find_inverse(owner, record)

          if keys_match && owner.class.equal?(@owner_class) && (key ||= matching_key(owner, record)) &&
              (type_column.nil? || record._read_attribute(type_column) == type)
            record.set_preloaded_inverse(name, owner, type_column ? [key, type] : key)
            nil
          elsif name
            record.association(name)
          end
        end

        def find_inverse(owner, record)
          name = owner.association(@reflection.name).inverse_name_for(record)
          inverse = record.class._reflect_on_association(name) if name
          return [name] unless inverse&.belongs_to? && record.class.equal?(@klass) && keys_match?(inverse)

          # The association is built when it's read, so check it can be now.
          inverse.check_validity!
          if inverse.polymorphic?
            type = inverse_route(inverse).origin_fixed_values.fetch(inverse.foreign_type)
            [name, true, @klass.resolve_alias(inverse.foreign_type), type]
          else
            [name, true]
          end
        end

        def keys_match?(inverse)
          return false if @route.match_normalizers(origin_class: @owner_class, destination_class: @klass).any?

          route = inverse_route(inverse)
          foreign_key = inverse.association_route(origin_class: @klass)._reference_origin_key
          fixed_columns = route.origin_fixed_values.keys
          (fixed_columns.empty? || inverse.polymorphic? && fixed_columns == [inverse.foreign_type]) &&
            foreign_key.columns == @route._destination_key.columns &&
            route._reference_origin_key.columns == @route._destination_key.columns &&
            route._reference_destination_key.columns == @route._origin_key.columns
        end

        def inverse_route(inverse)
          inverse.association_route(origin_class: @klass, destination_class: @owner_class)
        end

        def matching_key(owner, record)
          key = @route._destination_key._value_of(record)
          key if key == @route._origin_key._value_of(owner)
        end
    end
  end
end
