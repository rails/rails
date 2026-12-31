# frozen_string_literal: true

require "active_support/core_ext/class/subclasses"
require "active_model/attribute_set"
require "active_model/attribute/user_provided_default"

module ActiveModel
  module AttributeRegistration # :nodoc:
    extend ActiveSupport::Concern

    included do
      class_attribute :registered_accessor_types, instance_accessor: false, default: {}.freeze # :nodoc:
      @pending_attribute_modifications = []
      @pending_accessor_modifications = []
    end

    module ClassMethods # :nodoc:
      def inherited(base)
        super
        base.instance_variable_set(:@pending_attribute_modifications, [])
        base.instance_variable_set(:@pending_accessor_modifications, [])
      end

      def attribute(name, type = nil, default: (no_default = true), **options)
        name = resolve_attribute_name(name)
        type = resolve_type_name(type, **options) if type.is_a?(Symbol)
        type = hook_attribute_type(name, type) if type

        add_pending_attribute_modification(PendingType.new(name, type)) if type || no_default
        add_pending_attribute_modification(PendingDefault.new(name, default)) unless no_default

        reset_default_attributes
      end

      # An +outermost+ decoration, like encryption, keeps wrapping the decorations declared after it. Its type
      # exposes what it wraps with +cast_type+ and rewraps another type with +with_cast_type+. Pass what it's for, like
      # +:encryption+: declared again after a new type, it replaces the earlier ones for the same thing.
      def decorate_attributes(names = nil, decorator = nil, outermost: nil, &block) # :nodoc:
        names = names&.map { |name| resolve_attribute_name(name) }
        decorator ||= block

        add_pending_attribute_modification(PendingDecorator.new(names, decorator, outermost))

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
        end
      end

      def type_for_attribute(attribute_name, &block)
        attribute_name = resolve_attribute_name(attribute_name)

        if block
          attribute_types.fetch(attribute_name, &block)
        else
          attribute_types[attribute_name]
        end
      end

      # Registers the types that accessors which aren't attributes cast with, like the keys of a JSON attribute.
      # Modules can override it to reject names they don't support.
      def register_accessor_types(types) # :nodoc:
        add_pending_accessor_modifications(types.map { |name, type| PendingType.new(name.to_s, type) })
      end

      # Like +decorate_attributes+, but a name with a registered accessor type gets that type decorated instead
      # of the attribute's.
      def decorate_accessors(names, &decorator) # :nodoc:
        accessors, attributes = names.partition { |name| registered_accessor_types.key?(resolve_attribute_name(name)) }

        if accessors.any?
          accessors.map! { |name| resolve_attribute_name(name) }
          add_pending_accessor_modifications([PendingDecorator.new(accessors, decorator, false)])
        end

        decorate_attributes(attributes, decorator) if attributes.any?
      end

      # The type a value goes through when it's assigned with the accessor of that name.
      def type_for_accessor(name) # :nodoc:
        registered_accessor_types[resolve_attribute_name(name)] || type_for_attribute(name)
      end

      # Applies this class's (and its ancestors') attribute declarations to
      # +attributes+, a hash of name => Attribute, and returns it.
      def apply_pending_attribute_modifications(attributes) # :nodoc:
        modifications = inherited_pending_attribute_modifications

        modifications.each.with_index(1) do |modification, index|
          modification.apply_to(attributes) unless replaced_after_new_type?(modification, modifications.drop(index))
        end

        attributes
      end

      def make_pending_attribute_modifications_shareable # :nodoc:
        if superclass.respond_to?(:make_pending_attribute_modifications_shareable, true)
          superclass.send(:make_pending_attribute_modifications_shareable)
        end

        @pending_attribute_modifications = ActiveSupport::Ractors.try_make_shareable(@pending_attribute_modifications)
        ActiveSupport::Ractors.try_make_shareable(registered_accessor_types)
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

        PendingDecorator = Struct.new(:names, :decorator, :outermost) do # :nodoc:
          def apply_to(attributes)
            (names || attributes.keys.select { |name| attributes[name].initialized? }).each do |name|
              attribute = attributes[name] || Attribute.null(name)
              type = outermost ? decorator.call(name, attribute.type) : decorate_under_outermost(name, attribute.type)
              attributes[name] = attribute.with_type(type) if type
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

        def inherited_pending_attribute_modifications
          return pending_attribute_modifications unless superclass.respond_to?(:inherited_pending_attribute_modifications, true)

          superclass.send(:inherited_pending_attribute_modifications) + pending_attribute_modifications
        end

        # Whether an outermost decoration is followed by a new type for its attribute, and then by another one for the
        # same thing.
        def replaced_after_new_type?(modification, later)
          return false unless PendingDecorator === modification && modification.outermost

          after_new_type = later.drop_while { |other| !(PendingType === other && other.type && modification.names == [other.name]) }
          after_new_type.any? do |other|
            PendingDecorator === other && other.names == modification.names && other.outermost == modification.outermost
          end
        end

        def add_pending_accessor_modifications(modifications)
          @pending_accessor_modifications += modifications
          reset_accessor_types
          reset_default_attributes
        end

        def reset_accessor_types
          types = apply_pending_accessor_modifications({}).transform_values(&:type)
          self.registered_accessor_types = ActiveSupport::Ractors.try_make_shareable(types.freeze)
          subclasses.each { |subclass| subclass.send(:reset_accessor_types) }
        end

        # Replays the declarations from the parent down, so accessor types follow the same rules as attributes
        # when a parent class declares something after its subclasses.
        def apply_pending_accessor_modifications(accessors)
          if superclass.respond_to?(:apply_pending_accessor_modifications, true)
            superclass.send(:apply_pending_accessor_modifications, accessors)
          end

          @pending_accessor_modifications.each { |modification| modification.apply_to(accessors) }
          accessors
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
