# frozen_string_literal: true

module ActiveRecord::Associations::Builder # :nodoc:
  class BelongsTo < SingularAssociation # :nodoc:
    def self.macro
      :belongs_to
    end

    def self.valid_options(options)
      valid = super + [:polymorphic, :counter_cache, :optional, :default]
      valid << :class_name unless options[:polymorphic]
      valid << :foreign_type if options[:polymorphic]
      valid << :ensuring_owner_was if options[:dependent] == :destroy_async
      valid
    end

    def self.valid_dependent_options
      [:destroy, :delete, :destroy_async]
    end

    def self.build(model, name, scope, options, &block)
      reflection = super
      define_polymorphic_types(model, reflection)
      reflection
    end

    # A Hash given as `polymorphic:` maps each class the association may hold to the value its
    # type column stores, defined as an enum on that column.
    def self.define_polymorphic_types(model, reflection)
      types = reflection.options[:polymorphic]
      return unless types.is_a?(Hash)

      model.enum reflection.foreign_type, types, scopes: false, instance_methods: false, validate: { allow_nil: true }
    end

    def self.define_callbacks(model, reflection)
      super
      add_counter_cache_callbacks(model, reflection) if reflection.options[:counter_cache]
      add_touch_callbacks(model, reflection)         if reflection.options[:touch]
      add_default_callbacks(model, reflection)       if reflection.options[:default]
    end

    def self.add_counter_cache_callbacks(model, reflection)
      cache_column = reflection.counter_cache_column

      name = reflection.name
      model.after_update lambda { |record|
        association = association(name)

        if association.saved_change_to_target?
          association.increment_counters
          association.decrement_counters_before_last_save
        end
      }

      klass = reflection.class_name.safe_constantize
      klass._counter_cache_columns = (klass._counter_cache_columns | [cache_column]).freeze if klass && klass.respond_to?(:_counter_cache_columns)
      model.counter_cached_association_names = (model.counter_cached_association_names | [reflection.name]).freeze
    end

    def self.touch_record(o, change_method, name, touch) # :nodoc:
      association = o.association(name)
      foreign_key = association.foreign_key

      if foreign_key.any? { |key| o.public_send(change_method, key) }
        read_old = lambda do |column|
          change = o.public_send(change_method, column)
          change ? change.first : o._read_attribute(column)
        end
        old_reference = foreign_key.map_value { |key| read_old.call(key) }

        if old_reference
          reflection = association.reflection
          if reflection.polymorphic?
            type = read_old.call(association.foreign_type) || o.public_send(association.foreign_type)
            klass = o.class.polymorphic_class_for(type)
          else
            klass = association.klass
          end

          old_route = reflection.association_route(origin_class: o.class, destination_class: klass)
          old_origin_id = old_route._origin_key.map_value { |key| read_old.call(key) }
          unless foreign_key.composite? && old_origin_id.any?(nil)
            old_record = klass.find_by(old_route.destination_key.name => [old_origin_id])
          end

          if old_record
            if touch != true
              old_record.touch_later(touch)
            else
              old_record.touch_later
            end
          end
        end
      end

      record = o.public_send name
      if record && record.persisted?
        if touch != true
          record.touch_later(touch)
        else
          record.touch_later
        end
      end
    end

    def self.add_touch_callbacks(model, reflection)
      name  = reflection.name
      touch = reflection.options[:touch]

      callback = lambda { |change_method| lambda { |record|
        BelongsTo.touch_record(record, change_method, name, touch)
      }}

      if reflection.counter_cache_column
        update_callback = lambda { |record|
          unless association(name).saved_change_to_target?
            BelongsTo.touch_record(record, :saved_change_to_attribute, name, touch)
          end
        }
        model.after_update update_callback, if: :saved_changes?
      else
        model.after_create callback.(:saved_change_to_attribute), if: :saved_changes?
        model.after_update callback.(:saved_change_to_attribute), if: :saved_changes?
        model.after_destroy callback.(:attribute_change_to_be_saved)
      end

      model.after_touch callback.(:attribute_change_to_be_saved), unless: :applying_deferred_touch?
    end

    def self.add_default_callbacks(model, reflection)
      name = reflection.name
      default = ActiveSupport::Ractors.try_shareable_proc(reflection.options[:default])
      model.before_validation lambda { |o|
        o.association(name).default(&default)
      }
    end

    def self.add_destroy_callbacks(model, reflection)
      name = reflection.name

      if reflection.deprecated?
        # If :dependent is set, destroying the record has some side effect that
        # would no longer happen if the association is removed.
        model.before_destroy do
          report_deprecated_association(model._reflect_on_association(name), context: ":dependent has a side effect here")
        end
      end

      model.after_destroy lambda { |o| o.association(name).handle_dependency }
    end

    def self.define_validations(model, reflection)
      if reflection.options.key?(:required)
        reflection.options[:optional] = !reflection.options.delete(:required)
      end

      if reflection.options[:optional].nil?
        required = model.belongs_to_required_by_default
      else
        required = !reflection.options[:optional]
      end

      super

      if required
        if ActiveRecord.belongs_to_required_validates_foreign_key
          model.validates_presence_of reflection.name, message: :required
        else
          name = reflection.name
          polymorphic = reflection.polymorphic?
          condition = lambda { |record|
            association = record.association(name)

            fk_missing_or_changed = association.foreign_key.any? do |fk|
              record._read_attribute(fk).nil? || record.attribute_changed?(fk)
            end

            fk_missing_or_changed ||
              (polymorphic && (record._read_attribute(association.foreign_type).nil? || record.attribute_changed?(association.foreign_type)))
          }

          model.validates_presence_of reflection.name, message: :required, if: condition
        end
      end
    end

    def self.define_change_tracking_methods(model, reflection, mixin)
      name = reflection.name

      mixin.define_cached_method(:"#{name}_changed?", namespace: :association_changed) do |batch|
        batch << <<~RUBY
          def #{name}_changed?
            association = association(:#{name})
            deprecated_associations_api_guard(association, :#{name}_changed?)
            association.target_changed?
          end
        RUBY
      end

      mixin.define_cached_method(:"#{name}_previously_changed?", namespace: :association_previously_changed) do |batch|
        batch << <<~RUBY
          def #{name}_previously_changed?
            association = association(:#{name})
            deprecated_associations_api_guard(association, :#{name}_previously_changed?)
            association.target_previously_changed?
          end
        RUBY
      end
    end

    private_class_method :macro, :valid_options, :valid_dependent_options, :define_callbacks,
      :define_validations, :define_change_tracking_methods, :add_counter_cache_callbacks,
      :add_touch_callbacks, :add_default_callbacks, :add_destroy_callbacks
  end
end
