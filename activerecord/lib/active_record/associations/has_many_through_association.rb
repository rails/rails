# frozen_string_literal: true

module ActiveRecord
  module Associations
    # Active Record Has Many Through Association
    # ==========================================
    class HasManyThroughAssociation < HasManyAssociation # :nodoc:
      include ThroughAssociation

      def initialize(owner, reflection)
        super
        @through_records = nil
      end

      def concat(*records)
        unless owner.new_record?
          records.flatten.each do |record|
            raise_on_type_mismatch!(record)
          end
        end

        super
      end

      def insert_record(record, validate = true, raise = false)
        ensure_not_nested

        if record.changed_for_autosave?
          return unless super
        end

        save_through_record(record)

        record
      end

      private
        def concat_records(records)
          ensure_not_nested

          records = super(records, true)

          if owner.new_record? && records
            records.flatten.each do |record|
              build_through_record(record)
            end
          end

          records
        end

        # The through record (built with build_record) is temporarily cached
        # so that it may be reused if insert_record is subsequently called.
        #
        # However, after insert_record has been called, the cache is cleared in
        # order to allow multiple instances of the same record in an association.
        def build_through_record(record)
          @through_records ||= {}.compare_by_identity
          @through_records[record] ||= begin
            ensure_mutable

            attributes = through_scope_attributes
            attributes[source_reflection.name] = record

            through_association.build(attributes).tap do |new_record|
              new_record.send("#{source_reflection.foreign_type}=", options[:source_type]) if options[:source_type]
            end
          end
        end

        attr_reader :through_scope

        def through_scope_attributes
          scope = through_scope || self.scope
          attributes = scope.where_values_hash(through_association.reflection.klass.table_name)
          except_keys = [
            *Array(through_association.reflection.foreign_key),
            through_association.reflection.klass.inheritance_column
          ]
          attributes.except!(*except_keys)
        end

        def save_through_record(record)
          association = build_through_record(record)
          if association.changed?
            association.save!
          end
        ensure
          @through_records&.delete(record)
        end

        def build_record(attributes)
          ensure_not_nested

          @through_scope = scope
          record = super

          inverse =
            if source_reflection.polymorphic?
              source_reflection.polymorphic_inverse_of(record.class)
            else
              source_reflection.inverse_of
            end

          if inverse
            if inverse.collection?
              record.send(inverse.name) << build_through_record(record)
            elsif inverse.has_one?
              record.send("#{inverse.name}=", build_through_record(record))
            end
          end

          record
        ensure
          @through_scope = nil
        end

        def remove_records(existing_records, records, method)
          super
          delete_through_records(records)
        end

        def target_reflection_has_associated_record?
          !(through_reflection.belongs_to? && Array(through_reflection.foreign_key).all? { |foreign_key_column| owner.read_attr(foreign_key_column).blank? })
        end

        def update_through_counter?(method)
          case method
          when :destroy
            !through_reflection.inverse_updates_counter_cache?
          when :nullify
            false
          else
            true
          end
        end

        def delete_or_nullify_all_records(method)
          delete_records(load_target, method)
        end

        def delete_records(records, method)
          ensure_not_nested

          scope = through_association.scope
          if records.empty?
            scope.none!
          else
            scope.where! construct_join_attributes(*records, query: true)
          end
          scope = scope.where(through_scope_attributes)

          case method
          when :destroy
            if scope.model.primary_key
              count = scope.destroy_all.count(&:destroyed?)
            else
              scope.each(&:_run_destroy_callbacks)
              count = scope.delete_all
            end
          when :nullify
            count = scope.update_all(reflection.source_association_route.reference_origin_key.index_with(nil))
          else
            count = scope.delete_all
          end

          delete_through_records(records)

          if source_reflection.options[:counter_cache] && method != :destroy
            counter = source_reflection.counter_cache_column
            klass.decrement_counter counter, records.map(&:id)
          end

          if through_reflection.collection? && update_through_counter?(method)
            update_counter(-count, through_reflection)
          else
            update_counter(-count)
          end

          count
        end

        def difference(a, b)
          distribution = distribution(b)

          a.reject { |record| mark_occurrence(distribution, record) }
        end

        def intersection(a, b)
          distribution = distribution(b)

          a.select { |record| mark_occurrence(distribution, record) }
        end

        def mark_occurrence(distribution, record)
          distribution[record] > 0 && distribution[record] -= 1
        end

        def distribution(array)
          array.each_with_object(Hash.new(0)) do |record, distribution|
            distribution[record] += 1
          end
        end

        def through_records_for(record)
          candidates = Array.wrap(through_association.target)
          if record.new_record?
            attributes = construct_join_attributes(record)
            candidates.find_all do |candidate|
              attributes.all? { |key, value| candidate.public_send(key) == value }
            end
          else
            route = reflection.source_association_route
            fixed_values = through_record_conditions(route)
            route.each_matching_origin(candidates, record).find_all do |candidate|
              fixed_values.all? { |column, value| candidate.read_attr(column) == value }
            end
          end
        end

        def through_record_conditions(route)
          return route.origin_fixed_values unless options[:source_type]

          { source_reflection.foreign_type => options[:source_type] }
        end

        def delete_through_records(records)
          return records if records.empty?
          ensure_mutable

          unless records.size > 1 && through_reflection.collection? && delete_through_records_in_bulk(records)
            records.each do |record|
              through_records = through_records_for(record)

              if through_reflection.collection?
                through_records.each { |r| through_association.target.delete(r) }
              else
                if through_records.include?(through_association.target)
                  through_association.target = nil
                end
              end
            end
          end

          records.each { |record| @through_records.delete(record) } if @through_records
          records
        end

        def delete_through_records_in_bulk(records)
          return false if records.any?(&:new_record?)

          candidates = through_association.target
          return true if candidates.empty?

          # A single pair of normalizers only applies to one pair of classes.
          route = reflection.source_association_route
          origin_class = candidates.first.class
          destination_class = records.first.class
          origin_normalizers, destination_normalizers = route.match_normalizers(
            origin_class: origin_class, destination_class: destination_class
          )

          keys = Set.new
          records.each do |record|
            return false unless record.instance_of?(destination_class)
            key = route.destination_key.value_of(record, destination_normalizers)
            return false unless indexable_key?(key)
            keys << key
          end

          fixed_values = through_record_conditions(route)
          matches = Set.new
          candidates.each do |candidate|
            return false unless candidate.instance_of?(origin_class)
            key = route.origin_key.value_of(candidate, origin_normalizers)
            return false unless indexable_key?(key)
            if keys.include?(key) && fixed_values.all? { |column, value| candidate.read_attr(column) == value }
              matches << candidate
            end
          end

          candidates.delete_if { |candidate| matches.include?(candidate) } unless matches.empty?
          true
        end

        # Set membership must agree with the == comparison used by the route.
        def indexable_key?(key)
          key.instance_of?(Integer) || key.instance_of?(String) || key.nil? ||
            (key.instance_of?(Array) && key.all? { |part| part.instance_of?(Integer) || part.instance_of?(String) || part.nil? })
        end

        def find_target(async: false)
          raise NotImplementedError, "No async loading for HasManyThroughAssociation yet" if async
          return [] unless target_reflection_has_associated_record?
          return scope.to_a if disable_joins
          super
        end

        # NOTE - not sure that we can actually cope with inverses here
        def invertible_for?(record)
          false
        end
    end
  end
end
