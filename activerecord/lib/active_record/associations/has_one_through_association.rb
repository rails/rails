# frozen_string_literal: true

module ActiveRecord
  module Associations
    # Active Record Has One Through Association
    # =========================================
    class HasOneThroughAssociation < HasOneAssociation # :nodoc:
      include ThroughAssociation

      def reference_changed_for_autosave?(record)
        inverse_type_changed = if reflection.inverse_of&.polymorphic?
          record.read_attr(reflection.inverse_of.foreign_type) != reflection.active_record.polymorphic_name
        end
        inverse_type_changed || reference_key_changed_for_save?(record)
      end

      def synchronize_reference(_record)
      end

      # The records it goes through can still be added to a new owner.
      def load_target
        was_loaded = loaded?
        super
        @loaded = false if !was_loaded && target.nil? && null_scope?
        target
      end

      private
        def find_target?
          super || (!loaded? && klass && target_in_memory?)
        end

        def find_target(async: false)
          if target_in_memory?
            record = find_target_in_memory
            async ? Promise::Complete.new(record) : record
          else
            super
          end
        end

        # Scopes can't be checked in memory.
        def target_in_memory?
          owner.new_record? && !foreign_key_present? &&
            !reflection.through_reflection.collection? &&
            reflection.chain.none?(&:scope)
        end

        def find_target_in_memory
          through_record = read_record(owner.association(reflection.through_reflection.name))
          record = read_record(through_record.association(source_reflection.name)) if through_record
          record if record.is_a?(klass)
        end

        # Loading a `has_one` of a new record would hide a row inserted after the save.
        def read_record(association)
          if association.instance_of?(HasOneAssociation) && association.null_scope?
            association.target
          else
            association.reader
          end
        end

        def replace(record, save = true)
          create_through_record(record, save)
          self.target = record
        end

        def create_through_record(record, save)
          ensure_not_nested

          through_proxy  = through_association
          through_record = through_proxy.load_target

          if through_record && !record
            through_record.destroy
          elsif record
            attributes = construct_join_attributes(record)

            if through_record && through_record.destroyed?
              through_record = through_proxy.tap(&:reload).target
            end

            if through_record
              if through_record.new_record?
                through_record.assign_attributes(attributes)
              else
                through_record.update(attributes)
              end
            elsif owner.new_record? || !save
              through_proxy.build(attributes)
            else
              through_proxy.create(attributes)
            end
          end
        end
    end
  end
end
