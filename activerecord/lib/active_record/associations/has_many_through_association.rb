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

        if needs_save?(record)
          return unless super
        end

        save_through_record(record)

        record
      end

      def records
        super
        records_in_memory
      end

      # Records found in memory aren't kept in `@target`, since autosave would
      # build a second through record for each of them.
      def records_in_memory
        return super unless target_in_memory?

        records = difference(find_target_in_memory, target)
        return target if records.empty?

        # Read them from the database once the owner is saved. Added records
        # must stay loaded, or a read during the save could drop them.
        @loaded = false if target.empty?
        target + records
      end

      # There is nothing to read from the database.
      def loaded?
        super || target_in_memory?
      end

      def size
        target_in_memory? ? records_in_memory.size : super
      end

      def include?(record)
        target_in_memory? ? records_in_memory.include?(record) : super
      end

      private
        # Scopes can't be checked in memory.
        def target_in_memory?
          null_scope? && reflection.chain.none?(&:scope)
        end

        def find_target_in_memory
          association = owner.association(reflection.through_reflection.name)
          association.reader if association.stale_target?
          # Don't mark the through association as loaded, unless it has to be
          # read through another one itself.
          through_records = association.is_a?(ThroughAssociation) ? read_records(association) : association.target
          through_records = Array.wrap(through_records)
          preload_source_records(through_records)

          through_records.flat_map do |through_record|
            Array.wrap(read_records(through_record.association(source_reflection.name))).grep(klass)
          end
        end

        # Through records built with only a foreign key would otherwise load their
        # source records one by one.
        def preload_source_records(through_records)
          return unless source_reflection.belongs_to?

          records = through_records.reject do |through_record|
            association = through_record.association(source_reflection.name)
            association.loaded? || association.violates_strict_loading?
          end

          if records.many?
            Preloader.new(records: records, associations: source_reflection.name).call
          end
        end

        def read_records(association)
          association.reader if association.stale_target?

          # Loading an association of a new record would hide rows inserted after the save.
          if association.null_scope?
            return association.records_in_memory if association.reflection.collection?
            return association.target if association.instance_of?(HasOneAssociation)
          end

          association.reflection.collection? ? association.records : association.load_target
        end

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

        # Without autosave, changes nested in the record are not a reason to save it.
        def needs_save?(record)
          if options[:autosave]
            record.changed_for_autosave?
          else
            record.new_record? || record.has_changes_to_save?
          end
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
          attributes = scope.where_clause.to_h(through_association.reflection.klass.table_name, equality_only: true)
          except_keys = [
            *Array(through_association.reflection.foreign_key),
            through_association.reflection.klass.inheritance_column
          ]
          attributes.except!(*except_keys)
        end

        # Conditions other than equality aren't attributes for a new join record, but
        # they still restrict which join records to delete.
        def through_scope_conditions(through_records)
          through_klass = through_association.reflection.klass
          # In a self-join, the conditions are on the target.
          return Relation::WhereClause.empty if through_klass.table_name == klass.table_name

          (through_scope || scope).where_clause.only_on(through_klass.arel_table) - through_records.where_clause
        end

        # The through association picks its records before they are filtered, or
        # the filter could make it pick others.
        def pick_through_records(through_records)
          return unless through_reflection.limits_per_record? && through_records.has_limit_or_offset?
          # Without an order, a `has_one` reads whichever record the join reaches.
          return unless through_reflection.collection? || through_records.effective_order_values.any?

          keys = through_reflection.key_columns
          return if keys.empty?

          table = through_records.table
          picked = through_records.reselect(keys.map { |key| table[key] })
          through_records.unscope!(:limit, :offset)
          through_records.where!(through_reflection.key_value(table).in(picked.arel))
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
          ensure_not_nested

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
          delete_records(records, method)
        end

        def delete_records(records, method)
          ensure_not_nested

          scope = through_association.scope
          if records.empty?
            scope.none!
          else
            pick_through_records(scope)
            scope.where! construct_join_attributes(*records, query: true)
          end
          scope = scope.where(through_scope_attributes)
          scope.where_clause += through_scope_conditions(scope)

          if method != :destroy && source_reflection.options[:counter_cache]
            source_counts = through_record_counts(scope, records)
          end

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

          if count > 0 && source_counts
            counter = source_reflection.counter_cache_column
            source_counts.group_by { |_, record_count| record_count || count }.each do |difference, group|
              klass.decrement_counter(counter, group.map { |record, _| record.id }, by: difference)
            end
          end

          if through_reflection.collection? && update_through_counter?(method)
            update_counter(-count, through_reflection)
          else
            update_counter(-count)
          end

          count
        end

        # A record can have several through records in the scope, or none. Returns nil
        # for a single record, whose count is the number of deleted rows.
        def through_record_counts(scope, records)
          records = records.uniq
          return { records.first => nil } if records.one?

          route = reflection.source_association_route
          types = route.origin_key.map { |column| scope.model.type_for_attribute(column) }
          primary_key = Array(scope.model.primary_key)
          rows = scope.pluck(*primary_key, *route.origin_key).map { |row| Array(row) }
          # A join in the scope can repeat a through record.
          rows.uniq! if primary_key.any?
          counts = rows.map { |row| row.drop(primary_key.size) }.tally

          records.index_with do |record|
            key = route.destination_key.map.with_index { |column, index| types[index].cast(record.read_attr(column)) }
            counts[key]
          end.compact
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
          ensure_mutable
          candidates = Array.wrap(through_association.target)
          if record.new_record?
            attributes = construct_join_attributes(record)
            candidates.find_all do |candidate|
              attributes.all? { |key, value| candidate.public_send(key) == value }
            end
          else
            route = reflection.source_association_route
            fixed_values = if options[:source_type]
              { source_reflection.foreign_type => options[:source_type] }
            else
              route.origin_fixed_values
            end
            route.each_matching_origin(candidates, record).find_all do |candidate|
              fixed_values.all? { |column, value| candidate.read_attr(column) == value }
            end
          end
        end

        def delete_through_records(records)
          records.each do |record|
            through_records = through_records_for(record)

            if through_reflection.collection?
              through_records.each { |r| through_association.target.delete(r) }
            else
              if through_records.include?(through_association.target)
                through_association.target = nil
              end
            end

            @through_records&.delete(record)
          end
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
