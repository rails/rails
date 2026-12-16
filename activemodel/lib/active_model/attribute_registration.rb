# frozen_string_literal: true

require "active_support/core_ext/class/subclasses"
require "active_model/attribute_set"
require "active_model/attribute/user_provided_default"

module ActiveModel
  module AttributeRegistration # :nodoc:
    extend ActiveSupport::Concern

    included do
      @pending_attribute_modifications = []
      @has_delegated_attributes = false
      @delegated_attribute_types = nil
    end

    module ClassMethods # :nodoc:
      def inherited(base)
        super
        base.instance_variable_set(:@pending_attribute_modifications, [])
        base.instance_variable_set(:@has_delegated_attributes, false)
        base.instance_variable_set(:@delegated_attribute_types, nil)
      end

      def attribute(name, type = nil, default: (no_default = true), **options)
        name = resolve_attribute_name(name)
        type = resolve_type_name(type, **options) if type.is_a?(Symbol)
        type = hook_attribute_type(name, type) if type

        add_pending_attribute_modification(PendingType.new(name, type)) if type || no_default
        add_pending_attribute_modification(PendingDefault.new(name, default)) unless no_default

        reset_default_attributes
      end

      def delegated_attribute(name, type) # :nodoc:
        @has_delegated_attributes = true
        add_pending_attribute_modification(PendingDelegatedType.new(name.to_s, type))

        reset_default_attributes
      end

      # An +outermost+ decoration, like encryption, keeps wrapping the decorations declared after it. Its type
      # exposes what it wraps with +cast_type+ and rewraps another type with +with_cast_type+. A +delegated+
      # decoration also applies to delegated attribute types.
      def decorate_attributes(names = nil, decorator = nil, outermost: false, delegated: false, &block) # :nodoc:
        names = names&.map { |name| resolve_attribute_name(name) }
        decorator ||= block

        add_pending_attribute_modification(PendingDecorator.new(names, decorator, outermost, delegated))

        reset_default_attributes
      end

      #: () -> AttributeSet
      def _default_attributes # :nodoc:
        @default_attributes ||= AttributeSet.new(IndexedRow::Mutable[apply_pending_attribute_modifications({})])
      end

      def attribute_types # :nodoc:
        @attribute_types ||= _default_attributes.cast_types.tap do |hash|
          hash.default = Type.default_value
          ActiveSupport::Ractors.try_make_shareable(hash)
          delegated_attribute_types
        end
      end

      def delegated_attribute_types # :nodoc:
        return {}.freeze unless has_delegated_attributes?

        @delegated_attribute_types ||= build_delegated_attribute_types
      end

      def type_for_delegated_attribute(attribute_name) # :nodoc:
        return unless has_delegated_attributes?

        delegated_attribute_types[attribute_name.to_s]
      end

      def type_for_attribute(attribute_name, &block)
        attribute_name = resolve_attribute_name(attribute_name)

        if block
          attribute_types.fetch(attribute_name, &block)
        else
          attribute_types[attribute_name]
        end
      end

      # Applies this class's (and its ancestors') attribute declarations to
      # +attributes+, a hash of name => Attribute, and returns it.
      def apply_pending_attribute_modifications(attributes) # :nodoc:
        if has_delegated_attributes?
          apply_pending_attribute_modifications_with_delegated(attributes)
        else
          each_pending_attribute_modification { |modification| modification.apply_to(attributes) }
        end

        attributes
      end

      def make_pending_attribute_modifications_shareable # :nodoc:
        if superclass.respond_to?(:make_pending_attribute_modifications_shareable, true)
          superclass.send(:make_pending_attribute_modifications_shareable)
        end

        @pending_attribute_modifications = ActiveSupport::Ractors.try_make_shareable(@pending_attribute_modifications)
        delegated_attribute_types
      end

      private
        PendingType = Struct.new(:name, :type) do # :nodoc:
          def apply_to(attributes)
            attribute = attributes[name] || Attribute.null(name)
            attributes[name] = attribute.with_type(type ? type_under_outermost(attribute.type) : attribute.type)
          end

          private
            # A redeclared type replaces the decorations declared before it, but not the outermost ones.
            def type_under_outermost(previous_type)
              if previous_type.respond_to?(:with_cast_type)
                previous_type.with_cast_type(type_under_outermost(previous_type.cast_type))
              else
                type
              end
            end
        end

        PendingDefault = Struct.new(:name, :default) do # :nodoc:
          def apply_to(attributes)
            attribute = attributes[name] || Attribute.null(name)
            attributes[name] = attribute.with_user_default(default)
          end
        end

        PendingDelegatedType = Struct.new(:name, :type) # :nodoc:

        PendingDecorator = Struct.new(:names, :decorator, :outermost, :delegated) do # :nodoc:
          def apply_to(attributes, decorator_created: nil)
            (names || attributes.keys.select { |name| attributes[name].initialized? }).each do |name|
              existed = attributes.key?(name)
              attribute = attributes[name] || Attribute.null(name)
              type = outermost ? decorator.call(name, attribute.type) : decorate_under_outermost(name, attribute.type)
              if type
                attributes[name] = attribute.with_type(type)
                decorator_created[name] = true if decorator_created && !existed
              end
            end
          end

          private
            def decorate_under_outermost(name, type)
              if type.respond_to?(:with_cast_type)
                cast_type = decorate_under_outermost(name, type.cast_type)
                type.with_cast_type(cast_type) if cast_type
              else
                decorator.call(name, type)
              end
            end
        end

        attr_reader :pending_attribute_modifications

        def each_pending_attribute_modification(&block)
          if superclass.respond_to?(:each_pending_attribute_modification, true)
            superclass.send(:each_pending_attribute_modification, &block)
          end

          pending_attribute_modifications.each(&block)
        end

        def has_delegated_attributes?
          @has_delegated_attributes ||
            (superclass.respond_to?(:has_delegated_attributes?, true) && superclass.send(:has_delegated_attributes?))
        end

        def apply_pending_attribute_modifications_with_delegated(attributes)
          delegated = {}
          decorator_created = {}

          each_pending_attribute_modification do |modification|
            case modification
            when PendingDelegatedType
              delegated[modification.name] = true
            when PendingDecorator
              modification.apply_to(attributes, decorator_created: decorator_created)
            else
              decorator_created.delete(modification.name) if modification.respond_to?(:name)
              modification.apply_to(attributes)
            end
          end

          delegated.each_key do |name|
            attributes.delete(name) if decorator_created[name]
          end
        end

        def build_delegated_attribute_types
          delegated_types = {}
          effective_decorators = {}

          each_pending_attribute_modification do |modification|
            case modification
            when PendingDelegatedType
              name = modification.name
              type = modification.type
              effective_decorators.delete(name)&.each do |decorator|
                type = decorator.call(name, type) || type
              end
              delegated_types[name] = type
            when PendingDecorator
              next unless modification.delegated && modification.names

              modification.names.each do |name|
                if delegated_types.key?(name)
                  decorated = modification.decorator.call(name, delegated_types[name])
                  delegated_types[name] = decorated if decorated
                else
                  (effective_decorators[name] ||= []) << modification.decorator
                end
              end
            when PendingType
              effective_decorators.delete(modification.name) if modification.type
            end
          end

          ActiveSupport::Ractors.try_make_shareable(delegated_types.freeze)
        end

        def add_pending_attribute_modification(modification)
          @pending_attribute_modifications = [*@pending_attribute_modifications, modification]
        end

        def reset_default_attributes
          reset_default_attributes!
          subclasses.each { |subclass| subclass.send(:reset_default_attributes) }
        end

        def reset_default_attributes!
          @default_attributes = nil
          @attribute_types = nil
          @delegated_attribute_types = nil
        end

        def resolve_attribute_name(name)
          name.to_s
        end

        def resolve_type_name(name, **options)
          Type.lookup(name, **options)
        end

        # Hook for other modules to override. The attribute type is passed
        # through this method immediately after it is resolved, before any type
        # decorations are applied.
        def hook_attribute_type(attribute, type)
          type
        end
    end
  end
end
