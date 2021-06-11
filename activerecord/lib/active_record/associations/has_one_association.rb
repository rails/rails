# frozen_string_literal: true

module ActiveRecord
  module Associations
    # Active Record Has One Association
    # =================================
    class HasOneAssociation < SingularAssociation # :nodoc:
      include ForeignAssociation

      def handle_dependency
        case options[:dependent]
        when :restrict_with_exception
          raise ActiveRecord::DeleteRestrictionError.new(reflection.name) if load_target

        when :restrict_with_error
          if load_target
            association_name = owner.class.human_attribute_name(reflection.name)
            owner.errors.add(:base, :'restrict_dependent_destroy.has_one', record: association_name.downcase, association_name: association_name)
            throw(:abort)
          end

        else
          delete
        end
      end

      def delete(method = options[:dependent])
        if load_target
          case method
          when :delete
            target.delete
          when :destroy
            target.destroyed_by_association = reflection
            target.destroy
            throw(:abort) unless target.destroyed?
          when :destroy_async
            if target.class.query_constraints_list
              primary_key_column = target.class.query_constraints_list
              id = primary_key_column.map { |col| target.public_send(col) }
            else
              primary_key_column = target.class.primary_key
              id = target.public_send(primary_key_column)
            end

            enqueue_destroy_association(
              owner_model_name: owner.class.to_s,
              owner_id: owner.id,
              association_class: reflection.klass.to_s,
              association_ids: [id],
              association_primary_key_column: primary_key_column,
              ensuring_owner_was_method: options.fetch(:ensuring_owner_was, nil)
            )
          when :nullify
            target.update_columns(nullified_owner_attributes) if target.persisted?
          end
        end
      end

      def reference_changed_for_autosave?(record)
        route = reflection.association_route(origin_class: owner.class, destination_class: record.class)
        route.reference_needs_update?(owner, record) || reference_key_changed_for_save?(record)
      end

      def synchronize_reference(record)
        route = reflection.association_route(origin_class: owner.class, destination_class: record.class)
        route.write(owner, record, force: false)
        set_inverse_instance(record)
      end

      private
        def reference_key_changed_for_save?(record)
          # Through reflections have no single route to take the key from.
          if reflection.through_reflection?
            reflection.foreign_key_definition.any? do |key|
              record.will_save_change_to_attribute?(record.class.attribute_aliases[key] || key)
            end
          else
            route = reflection.association_route(origin_class: owner.class, destination_class: record.class)
            route._reference_destination_key.any? do |key|
              record.will_save_change_to_attribute?(key)
            end
          end
        end

        def replace(record, save = true)
          raise_on_type_mismatch!(record) if record

          return target unless load_target || record

          assigning_another_record = target != record
          if assigning_another_record || record.has_changes_to_save?
            save &&= owner.persisted?

            transaction_if(save) do
              remove!(target, options[:dependent]) if target && !target.destroyed? && assigning_another_record

              if record
                set_owner_attributes(record)
                set_inverse_instance(record)

                if save && !record.save
                  nullify_owner_attributes(record)
                  set_owner_attributes(target) if target
                  raise RecordNotSaved.new("Failed to save the new associated #{reflection.name}.", record)
                end
              end
            end
          end

          self.target = record
        end

        # The reason that the save param for replace is false, if for create (not just build),
        # is because the setting of the foreign keys is actually handled by the scoping when
        # the record is instantiated, and so they are set straight away and do not need to be
        # updated within replace.
        def set_new_record(record)
          replace(record, false)
        end

        def remove!(record, method)
          case method
          when :delete
            record.delete
          when :destroy
            record.destroyed_by_association = reflection
            if record.persisted?
              record.destroy
            end
          when :destroy_async
            record.destroyed_by_association = reflection

            if record.persisted?
              primary_key_column = record.class.primary_key.to_sym
              id = record.public_send(primary_key_column)

              enqueue_destroy_association(
                owner_model_name: owner.class.to_s,
                owner_id: owner.id,
                association_class: reflection.klass.to_s,
                association_ids: [id],
                association_primary_key_column: primary_key_column,
                ensuring_owner_was_method: options.fetch(:ensuring_owner_was, nil),
                ensuring_owner_destroyed: false
              )
            end
          else
            nullify_owner_attributes(record)
            remove_inverse_instance(record)

            if record.persisted? && owner.persisted? && !record.save
              set_owner_attributes(record)
              raise RecordNotSaved.new(
                "Failed to remove the existing associated #{reflection.name}. " \
                "The record failed to save after its foreign key was set to nil.",
                record
              )
            end
          end
        end

        def nullify_owner_attributes(record)
          route = reflection.association_route(origin_class: owner.class, destination_class: record.class)
          primary_key = record.class.primary_key_definition
          foreign_key = route._reference_destination_key

          # Preserve shared primary key columns only if another foreign key
          # column can be cleared to disassociate the record.
          preserve_primary_key = foreign_key.any? { |key| !primary_key.include?(key) }

          route.clear_reference(record, preserve: (primary_key if preserve_primary_key))
        end

        def transaction_if(value, &block)
          if value
            reflection.klass.transaction(&block)
          else
            yield
          end
        end

        def _create_record(attributes, raise_error = false, &block)
          unless owner.persisted?
            raise ActiveRecord::RecordNotSaved.new("You cannot call create unless the parent is saved", owner)
          end

          super
        end
    end
  end
end
