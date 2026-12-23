# frozen_string_literal: true

require "active_support/core_ext/hash/indifferent_access"
require "active_support/core_ext/object/duplicable"

module ActiveModel
  class AttributeMutationTracker # :nodoc:
    OPTION_NOT_GIVEN = Object.new.freeze

    def initialize(attributes)
      @attributes = attributes
    end

    def changed_attribute_names
      names = []
      each_attr_name { |attr_name| names << attr_name if changed?(attr_name) }
      names
    end

    def changed_values
      result = ActiveSupport::HashWithIndifferentAccess.new
      each_attr_name do |attr_name|
        if changed?(attr_name)
          result.store(attr_name, original_value(attr_name), convert_value: false)
        end
      end
      result
    end

    def changes
      result = ActiveSupport::HashWithIndifferentAccess.new
      each_attr_name do |attr_name|
        if change = change_to_attribute(attr_name)
          result.store(attr_name, change, convert_value: false)
        end
      end
      result
    end

    def change_to_attribute(attr_name)
      if changed?(attr_name)
        [original_value(attr_name), fetch_value(attr_name)]
      end
    end

    def any_changes?
      return false if !@forced_changes && attributes_unchanged_since_load?

      each_attr_name { |attr_name| return true if changed?(attr_name) }
      false
    end

    def changed?(attr_name, from: OPTION_NOT_GIVEN, to: OPTION_NOT_GIVEN)
      attribute_changed?(attr_name) &&
        (OPTION_NOT_GIVEN == from || original_value(attr_name) == type_cast(attr_name, from)) &&
        (OPTION_NOT_GIVEN == to || fetch_value(attr_name) == type_cast(attr_name, to))
    end

    def changed_in_place?(attr_name)
      attributes[attr_name].changed_in_place?
    end

    def forget_change(attr_name)
      attributes[attr_name] = attributes[attr_name].forgetting_assignment
      @forced_changes&.delete(attr_name)
    end

    def original_value(attr_name)
      attributes[attr_name].original_value
    end

    def force_change(attr_name)
      forced_changes[attr_name] = fetch_value(attr_name)
    end

    private
      attr_reader :attributes

      def forced_changes
        @forced_changes ||= {}
      end

      # Yields the names of the attributes to check for changes. Forced changes
      # are always among them, since #force_change reads the attribute.
      def each_attr_name(&block)
        if tracks_changes?
          attributes.each_changeable_name(&block)
        else
          attributes.keys.each(&block)
        end
      end

      def attributes_unchanged_since_load?
        # Standalone dirty models can keep their attributes in a plain Hash.
        attributes.respond_to?(:unchanged_since_load?) && attributes.unchanged_since_load?
      end

      # Whether `attributes` can be checked for changes without building the
      # ones that haven't been used.
      def tracks_changes?
        attributes.respond_to?(:each_changeable_name)
      end

      def attribute_changed?(attr_name)
        return true if @forced_changes&.include?(attr_name)

        if tracks_changes?
          attributes.attribute_changed?(attr_name)
        else
          !!attributes[attr_name].changed?
        end
      end

      def fetch_value(attr_name)
        attributes.fetch_value(attr_name)
      end

      def type_cast(attr_name, value)
        attributes[attr_name].type_cast(value)
      end
  end

  class ForcedMutationTracker < AttributeMutationTracker # :nodoc:
    def initialize(attributes)
      super
      @finalized_changes = nil
    end

    def any_changes?
      !forced_changes.empty?
    end

    def changed_in_place?(attr_name)
      false
    end

    def change_to_attribute(attr_name)
      if finalized_changes&.include?(attr_name)
        finalized_changes[attr_name].dup
      else
        super
      end
    end

    def forget_change(attr_name)
      forced_changes.delete(attr_name)
    end

    def original_value(attr_name)
      if changed?(attr_name)
        forced_changes[attr_name]
      else
        fetch_value(attr_name)
      end
    end

    def force_change(attr_name)
      forced_changes[attr_name] = clone_value(attr_name) unless attribute_changed?(attr_name)
    end

    def finalize_changes
      @finalized_changes = changes
    end

    private
      attr_reader :finalized_changes

      def each_attr_name(&block)
        forced_changes.keys.each(&block)
      end

      def attribute_changed?(attr_name)
        forced_changes.include?(attr_name)
      end

      def fetch_value(attr_name)
        attributes.send(:_read_attribute, attr_name)
      end

      def clone_value(attr_name)
        value = fetch_value(attr_name)
        value.duplicable? ? value.clone : value
      rescue TypeError, NoMethodError
        value
      end

      def type_cast(attr_name, value)
        value
      end
  end

  class NullMutationTracker # :nodoc:
    include Singleton

    def changed_attribute_names
      []
    end

    def changed_values
      {}
    end

    def changes
      {}
    end

    def change_to_attribute(attr_name)
    end

    def any_changes?
      false
    end

    def changed?(attr_name, **)
      false
    end

    def changed_in_place?(attr_name)
      false
    end

    def original_value(attr_name)
    end
  end
end
