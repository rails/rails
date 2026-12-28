# frozen_string_literal: true

require "active_record/associations"

module ActiveRecord::Associations::Builder # :nodoc:
  class CollectionAssociation < Association # :nodoc:
    CALLBACKS = [:before_add, :after_add, :before_remove, :after_remove].freeze

    def self.valid_options(options)
      super + [:class_name, :before_add, :after_add, :before_remove, :after_remove, :extend, :limits_per_record]
    end

    def self.define_callbacks(model, reflection)
      super
      name    = reflection.name
      options = reflection.options
      CALLBACKS.each { |callback_name|
        define_callback(model, callback_name, name, options)
      }
    end

    def self.define_extensions(model, name, &block)
      if block_given?
        extension_module_name = "#{name.to_s.camelize}AssociationExtension"
        extension = Module.new(&block)
        model.const_set(extension_module_name, extension)
      end
    end

    def self.define_callback(model, callback_name, name, options)
      full_callback_name = "#{callback_name}_for_#{name}"

      callback_values = ActiveSupport::Ractors.try_make_shareable(Array(options[callback_name.to_sym]))
      method_defined = model.respond_to?(full_callback_name)

      # If there are no callbacks, we must also check if a superclass had
      # previously defined this association
      return if callback_values.empty? && !method_defined

      unless method_defined
        model.class_attribute(full_callback_name, instance_accessor: false, instance_predicate: false)
      end

      callbacks = callback_values.map do |callback|
        case callback
        when Symbol
          ->(method, owner, record) { owner.send(callback, record) }
        when Proc
          ->(method, owner, record) { callback.call(owner, record) }
        else
          ->(method, owner, record) { callback.send(method, owner, record) }
        end
      end
      model.send "#{full_callback_name}=", ActiveSupport::Ractors.try_make_shareable(callbacks)
    end

    # Defines the setter and getter methods for the collection_singular_ids.
    def self.define_accessors(model, reflection, mixin)
      super
      name = reflection.name
      singular = name.to_s.singularize

      mixin.define_cached_method(:"_#{name}_ids", as: :"#{singular}_ids", namespace: :association_ids) do |batch|
        batch << <<~RUBY
          def _#{name}_ids
            association = association(:#{name})
            deprecated_associations_api_guard(association, :#{singular}_ids)
            association.ids_reader
          end
        RUBY
      end

      mixin.define_cached_method(:"_#{name}_ids=", as: :"#{singular}_ids=", namespace: :association_ids) do |batch|
        batch << <<~RUBY
          def _#{name}_ids=(ids)
            association = association(:#{name})
            deprecated_associations_api_guard(association, :#{singular}_ids=)
            association.ids_writer(ids)
          end
        RUBY
      end
    end

    private_class_method :valid_options, :define_callback, :define_extensions, :define_accessors
  end
end
