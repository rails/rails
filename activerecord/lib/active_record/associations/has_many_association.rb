# frozen_string_literal: true

module ActiveRecord
  module Associations
    # Active Record Has Many Association
    # ==================================
    #
    # This is the proxy that handles a has many association.
    #
    # If the association has a `:through` option further specialization
    # is provided by its child HasManyThroughAssociation.
    class HasManyAssociation < CollectionAssociation # :nodoc:
      include ForeignAssociation

      def handle_dependency
        case options[:dependent]
        when :restrict_with_exception
          raise ActiveRecord::DeleteRestrictionError.new(reflection.name) unless empty?

        when :restrict_with_error
          unless empty?
            association_name = owner.class.human_attribute_name(reflection.name)
            owner.errors.add(:base, :'restrict_dependent_destroy.has_many', record: association_name.downcase, association_name: association_name)
            throw(:abort)
          end

        when :destroy
          # No point in executing the counter update since we're going to destroy the parent anyway
          with_destroyed_by_association(load_target) { destroy_all }
        when :destroy_async
          association_class = scope.model
          primary_key_column = association_class.query_constraints_list || Array(association_class.primary_key)

          each_destroy_async_batch(scope, primary_key_column) do |batch_ids|
            enqueue_destroy_association(
              owner_model_name: owner.class.to_s,
              owner_id: owner.id,
              association_class: association_class.to_s,
              association_ids: batch_ids,
              association_primary_key_column: primary_key_column,
              ensuring_owner_was_method: options.fetch(:ensuring_owner_was, nil)
            )
          end
        else
          delete_all
        end
      end

      def insert_record(record, validate = true, raise = false)
        set_owner_attributes(record)
        super
      end

      def reset
        super
        @records_removed = false
      end

      private
        def each_destroy_async_batch(relation, primary_key, &block)
          batch_size = owner.class.destroy_association_async_batch_size

          if relation.limit_value || !batch_size
            ids = relation.pluck(*primary_key)
            ids.each_slice(batch_size || ids.size, &block) unless ids.empty?
          else
            relation = relation.except(:order, :fallback_order)
            relation.in_batches(of: batch_size || relation.count, cursor: primary_key) do |batch|
              yield batch.pluck(*primary_key)
            end
          end
        end

        # Returns the number of records in this collection.
        #
        # If the association has a counter cache it gets that value, unless
        # changes to the collection may have left it outdated. Otherwise
        # it will attempt to do a count via SQL, bounded to `:limit` if
        # there's one. Some configuration options like :group make it impossible
        # to do an SQL count, in those cases the array count will be used.
        #
        # That does not depend on whether the collection has already been loaded
        # or not. The `size` method is the one that takes the loaded flag into
        # account and delegates to `count_records` if needed.
        #
        # If the collection is empty, only new records and saved ones with unsaved
        # changes stay in the target. The loaded flag is set to true as well,
        # unless there are such saved records.
        def count_records
          count = if reflection.has_active_cached_counter? && !cached_counter_outdated?
            owner.read_attr(reflection.counter_cache_column).to_i
          else
            scope.count(:all)
          end
          # With a grouped `default_scope`, the count is a hash with one entry per
          # group, and each group is one record of the collection.
          count = count.size if count.is_a?(Hash)

          # If there's nothing in the database, @target should only contain new
          # records, and saved ones with changes that autosave may still save.
          # Marking it as loaded is a documented side-effect of the method that
          # may avoid an extra SELECT, but `size` would then count the saved ones
          # too. A cached counter can be stale or not selected, so only a count
          # from the database is used.
          if count == 0 && !reflection.has_active_cached_counter?
            target.select!(&:changed_for_autosave?)
            loaded! if target.all?(&:new_record?)
          end

          [association_scope.limit_value, count].compact.min
        end

        # Without a detected inverse, saving or removing a record may change the
        # counter in the database and not the one in memory.
        def cached_counter_outdated?
          !reflection.inverse_updates_counter_in_memory? &&
            (@records_removed || !target.all?(&:new_record?))
        end

        def remove_records(...)
          @records_removed = true
          # A callback can remove other records.
          nullified_records_were, @nullified_records = @nullified_records, []
          # The callbacks may still read the key.
          super.tap { @nullified_records.each { |record| nullify_reference_in_memory(record) } }
        ensure
          @nullified_records = nullified_records_were
        end

        def update_counter(difference, reflection = reflection())
          if reflection.has_cached_counter?
            return if difference.zero? && owner.new_record?

            owner.increment!(reflection.counter_cache_column, difference)
          end
        end

        def update_counter_in_memory(difference, reflection = reflection())
          if reflection.counter_must_be_updated_by_has_many?
            counter = reflection.counter_cache_column
            owner.increment(counter, difference)
            owner.send(:"clear_#{counter}_change")
          end
        end

        def delete_count(method, scope)
          if method == :delete_all
            scope.delete_all
          else
            scope.update_all(nullified_owner_attributes)
          end
        end

        def delete_or_nullify_all_records(method)
          records = target.select(&:persisted?)
          count = delete_count(method, scope)
          if method != :delete_all && nullified_all?(records, count)
            records.each { |record| nullify_reference_in_memory(record) }
          end
          update_counter(-count)
          count
        end

        # A scope can leave out records that were added although they don't match it.
        def nullified_all?(records, count)
          if reflection.scope || klass.default_scopes?
            loaded? && records.size == count
          else
            true
          end
        end

        # Otherwise the record still has the key of the owner, and adding it to the owner
        # again isn't a change to save.
        def nullify_reference_in_memory(record)
          route = reflection.association_route(origin_class: owner.class, destination_class: klass)
          reference = route.destination_attributes(owner).to_h do |name, value|
            [klass.resolve_alias(name.to_s), klass.type_for_attribute(name.to_s).cast(value)]
          end

          record.reference_nullified(reference)
        end

        # Deletes the records according to the `:dependent` option.
        def delete_records(records, method)
          if method == :destroy
            records.each(&:destroy!)
            update_counter(-records.length) unless reflection.inverse_updates_counter_cache?
          else
            query_constraints = reflection.klass.composite_query_constraints_list
            values = records.map { |r| query_constraints.map { |col| r.read_attr(col) } }
            scope = self.scope.where(query_constraints => values)
            count = delete_count(method, scope)
            if method != :delete_all && count == records.uniq.size
              @nullified_records.concat(records)
            end
            update_counter(-count)
          end
        end

        def concat_records(records, *)
          super.tap { update_counter_in_memory(records.length) }
        end

        def _create_record(attributes, *)
          if attributes.is_a?(Array)
            super
          else
            super.tap { |record| update_counter_in_memory(1) if record.persisted? }
          end
        end

        def difference(a, b)
          a - b
        end

        def intersection(a, b)
          a & b
        end
    end
  end
end
