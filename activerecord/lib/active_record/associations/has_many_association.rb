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
        # If the association has a counter cache it gets that value. Otherwise
        # it will attempt to do a count via SQL, bounded to `:limit` if
        # there's one. Some configuration options like :group make it impossible
        # to do an SQL count, in those cases the array count will be used.
        #
        # That does not depend on whether the collection has already been loaded
        # or not. The `size` method is the one that takes the loaded flag into
        # account and delegates to `count_records` if needed.
        #
        # If the collection is empty the target is set to an empty array and
        # the loaded flag is set to true as well.
        def count_records
          count = if reflection.has_active_cached_counter?
            owner.read_attr(reflection.counter_cache_column).to_i
          else
            scope.count(:all)
          end

          # If there's nothing in the database, @target should only contain new
          # records or be an empty array. This is a documented side-effect of
          # the method that may avoid an extra SELECT. A cached counter can be
          # stale or not selected, so only a count from the database is used.
          if count == 0 && !reflection.has_active_cached_counter?
            target.select!(&:new_record?)
            loaded!
          end

          [association_scope.limit_value, count].compact.min
        end

        def update_counter(difference, reflection = reflection())
          if reflection.has_cached_counter?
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
          count = delete_count(method, scope)
          update_counter(-count)
          count
        end

        # Deletes the records according to the `:dependent` option.
        def delete_records(records, method)
          if method == :destroy
            records.each(&:destroy!)
            update_counter(-records.length) unless reflection.inverse_updates_counter_cache?
          elsif method == :destroy_async
            enqueue_destroy_association_for(records, association_scope_attributes(records.first.class))
            update_counter(-records.length) unless reflection.inverse_updates_counter_cache?
          else
            query_constraints = reflection.klass.composite_query_constraints_list
            values = records.map { |r| query_constraints.map { |col| r.read_attr(col) } }
            scope = self.scope.where(query_constraints => values)
            update_counter(-delete_count(method, scope))
          end
        end

        def concat_records(records, *)
          update_counter_if_success(super, records.length)
        end

        def _create_record(attributes, *)
          if attributes.is_a?(Array)
            super
          else
            update_counter_if_success(super, 1)
          end
        end

        def update_counter_if_success(saved_successfully, difference)
          if saved_successfully
            update_counter_in_memory(difference)
          end
          saved_successfully
        end

        def difference(a, b)
          a - b
        end

        def intersection(a, b)
          a & b
        end

        def association_scope_attributes(association_class)
          route = reflection.association_route(origin_class: owner.class, destination_class: association_class)
          attributes = route.reference_destination_key.zip(route.reference_origin_key).to_h do |destination_key, owner_key|
            [destination_key, owner.read_attr(owner_key)]
          end
          attributes.merge!(route.destination_fixed_values)
        end

        def enqueue_destroy_association_for(records, scope_attributes = nil)
          return if records.empty?

          association_class = records.first.class
          if association_class.query_constraints_list
            primary_key_column = association_class.query_constraints_list
            ids = records.collect { |assoc| primary_key_column.map { |col| assoc.read_attr(col) } }
          else
            primary_key_column = association_class.primary_key
            ids = records.collect { |assoc| assoc.public_send(primary_key_column) }
          end

          ids.each_slice(owner.class.destroy_association_async_batch_size || ids.size) do |ids_batch|
            job_arguments = {
              owner_model_name: owner.class.to_s,
              owner_id: owner.id,
              association_class: reflection.klass.to_s,
              association_ids: ids_batch,
              association_primary_key_column: primary_key_column,
              ensuring_owner_was_method: options.fetch(:ensuring_owner_was, nil)
            }
            job_arguments[:association_scope_attributes] = scope_attributes if scope_attributes

            if scope_attributes
              job_class = owner.class.destroy_association_async_job
              if job_class
                reflection.klass.current_transaction.after_commit do
                  job_class.perform_later(**job_arguments)
                end
              end
            else
              enqueue_destroy_association(job_arguments)
            end
          end
        end
    end
  end
end
