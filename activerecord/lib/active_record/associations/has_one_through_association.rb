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

      def load_target
        if (!loaded? || @inferred_target) && (records = target_from_through_records)
          @target = records.first
          @inferred_target = true
          loaded!
          target
        else
          super
        end
      end

      # An inferred target follows the through records while the owner is new,
      # and is read from the database once the owner is saved.
      def stale_target?
        (loaded? && @inferred_target) || super
      end

      def reset
        super
        @inferred_target = false
      end

      def target=(record)
        @inferred_target = false
        super
      end

      def inferred_from_through_records?(record) # :nodoc:
        @inferred_target && record.equal?(target)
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
          through_record = owner.association(reflection.through_reflection.name).reader
          record = through_record&.association(source_reflection.name)&.reader
          record if record.is_a?(klass)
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
