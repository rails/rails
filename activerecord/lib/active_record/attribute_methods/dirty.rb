# frozen_string_literal: true

require "active_support/core_ext/module/attribute_accessors"

module ActiveRecord
  module AttributeMethods
    # Active Record Attribute Methods \Dirty
    # ======================================
    #
    # Provides a way to track changes in your Active Record models. It adds all
    # methods from ActiveModel::Dirty and adds database-specific methods.
    #
    # A newly created `Person` object is unchanged:
    #
    # ```
    # class Person < ActiveRecord::Base
    # end
    #
    # person = Person.create(name: "Allison")
    # person.changed? # => false
    # ```
    #
    # Change the name:
    #
    # ```
    # person.name = 'Alice'
    # person.name_in_database          # => "Allison"
    # person.will_save_change_to_name? # => true
    # person.name_change_to_be_saved   # => ["Allison", "Alice"]
    # person.changes_to_save           # => {"name"=>["Allison", "Alice"]}
    # ```
    #
    # Save the changes:
    #
    # ```
    # person.save
    # person.name_in_database        # => "Alice"
    # person.saved_change_to_name?   # => true
    # person.saved_change_to_name    # => ["Allison", "Alice"]
    # person.name_before_last_save   # => "Allison"
    # ```
    #
    # Similar to ActiveModel::Dirty, methods can be invoked as
    # `saved_change_to_name?` or by passing an argument to the generic method
    # `saved_change_to_attribute?("name")`.
    module Dirty
      extend ActiveSupport::Concern

      include ActiveModel::Dirty

      included do
        if self < ::ActiveRecord::Timestamp
          raise "You cannot include Dirty after Timestamp"
        end

        class_attribute :partial_updates, instance_writer: false, default: true
        class_attribute :partial_inserts, instance_writer: false, default: true

        ##
        # :method: saved_change_to_*?
        #
        # :call-seq: saved_change_to_*?(**options)
        #
        # This method is generated for each attribute.
        #
        # Returns true if the attribute changed when the record was last saved.
        # It is useful in after callbacks to determine if an attribute was
        # changed during the save that triggered the callbacks to run.
        #
        # ```
        # person = Person.create(name: "Allison")
        # person.name = "Alice"
        # person.save
        # person.saved_change_to_name? # => true
        # person.saved_change_to_name?(from: "Allison", to: "Alice") # => true
        # ```

        ##
        # :method: saved_change_to_*
        #
        # This method is generated for each attribute.
        #
        # Returns the change to the attribute during the last save, as an array
        # containing the original value and the saved value, or nil if the
        # attribute did not change.
        #
        # ```
        # person = Person.create(name: "Allison")
        # person.name = "Alice"
        # person.save
        # person.saved_change_to_name # => ["Allison", "Alice"]
        # ```

        ##
        # :method: *_before_last_save
        #
        # This method is generated for each attribute.
        #
        # Returns the original value of the attribute before the last save.
        #
        # ```
        # person = Person.create(name: "Allison")
        # person.name = "Alice"
        # person.save
        # person.name_before_last_save # => "Allison"
        # ```

        # Attribute methods for "changed in last call to save?"
        attribute_method_affix(prefix: "saved_change_to_", suffix: "?", parameters: "**options")
        attribute_method_prefix("saved_change_to_", parameters: false)
        attribute_method_suffix("_before_last_save", parameters: false)

        ##
        # :method: will_save_change_to_*?
        #
        # :call-seq: will_save_change_to_*?(**options)
        #
        # This method is generated for each attribute.
        #
        # Returns true if the attribute will change the next time the record is
        # saved. It is useful in validations and before callbacks to determine
        # if the next call to `save` will change a particular attribute.
        #
        # ```
        # person = Person.create(name: "Allison")
        # person.name = "Alice"
        # person.will_save_change_to_name? # => true
        # person.will_save_change_to_name?(from: "Allison", to: "Alice") # => true
        # ```

        ##
        # :method: *_change_to_be_saved
        #
        # This method is generated for each attribute.
        #
        # Returns the change to the attribute that will be persisted during the
        # next save, as an array containing the original value and the new
        # value, or nil if the attribute will not change.
        #
        # ```
        # person = Person.create(name: "Allison")
        # person.name = "Alice"
        # person.name_change_to_be_saved # => ["Allison", "Alice"]
        # ```

        ##
        # :method: *_in_database
        #
        # This method is generated for each attribute.
        #
        # Returns the value of the attribute in the database, as opposed to the
        # in-memory value that will be persisted the next time the record is
        # saved.
        #
        # ```
        # person = Person.create(name: "Allison")
        # person.name = "Alice"
        # person.name_in_database # => "Allison"
        # ```

        # Attribute methods for "will change if I call save?"
        attribute_method_affix(prefix: "will_save_change_to_", suffix: "?", parameters: "**options")
        attribute_method_suffix("_change_to_be_saved", "_in_database", parameters: false)
      end

      # `reload` the record and clears changed attributes.
      def reload(*)
        super.tap do
          @mutations_before_last_save = nil
          @mutations_from_database = nil
        end
      end

      # Did this attribute change when we last saved?
      #
      # This method is useful in after callbacks to determine if an attribute
      # was changed during the save that triggered the callbacks to run. It can
      # be invoked as `saved_change_to_name?` instead of
      # `saved_change_to_attribute?("name")`.
      #
      # #### Options
      #
      # `from`
      # :   When specified, this method will return `false` unless the original
      # value is equal to the given value.
      #
      # `to`
      # :   When specified, this method will return `false` unless the value will be
      # changed to the given value.
      #
      #: (String | Symbol, **untyped) -> bool
      def saved_change_to_attribute?(attr_name, **options)
        attr_name = attr_name.name if attr_name.is_a?(Symbol)
        mutations_before_last_save.changed?(attr_name.to_s, **options)
      end

      # Returns the change to an attribute during the last save. If the
      # attribute was changed, the result will be an array containing the
      # original value and the saved value.
      #
      # This method is useful in after callbacks, to see the change in an
      # attribute during the save that triggered the callbacks to run. It can be
      # invoked as `saved_change_to_name` instead of
      # `saved_change_to_attribute("name")`.
      #
      #: (String | Symbol) -> [ top, top ]?
      def saved_change_to_attribute(attr_name)
        attr_name = attr_name.name if attr_name.is_a?(Symbol)
        mutations_before_last_save.change_to_attribute(attr_name.to_s)
      end

      # Returns the original value of an attribute before the last save.
      #
      # This method is useful in after callbacks to get the original value of an
      # attribute before the save that triggered the callbacks to run. It can be
      # invoked as `name_before_last_save` instead of
      # `attribute_before_last_save("name")`.
      #
      #: (String | Symbol) -> top
      def attribute_before_last_save(attr_name)
        attr_name = attr_name.name if attr_name.is_a?(Symbol)
        mutations_before_last_save.original_value(attr_name.to_s)
      end

      # Did the last call to `save` have any changes to change?
      #: () -> bool
      def saved_changes?
        mutations_before_last_save.any_changes?
      end

      # Returns a hash containing all the changes that were just saved.
      #: () -> (ActiveSupport::HashWithIndifferentAccess | Hash[String, [ untyped, untyped ]])
      def saved_changes
        mutations_before_last_save.changes
      end

      # Will this attribute change the next time we save?
      #
      # This method is useful in validations and before callbacks to determine
      # if the next call to `save` will change a particular attribute. It can be
      # invoked as `will_save_change_to_name?` instead of
      # `will_save_change_to_attribute?("name")`.
      #
      # #### Options
      #
      # `from`
      # :   When specified, this method will return `false` unless the original
      # value is equal to the given value.
      #
      # `to`
      # :   When specified, this method will return `false` unless the value will be
      # changed to the given value.
      #
      #: (String | Symbol, **untyped) -> bool
      def will_save_change_to_attribute?(attr_name, **options)
        attr_name = attr_name.name if attr_name.is_a?(Symbol)
        mutations_from_database.changed?(attr_name.to_s, **options)
      end

      # Returns the change to an attribute that will be persisted during the
      # next save.
      #
      # This method is useful in validations and before callbacks, to see the
      # change to an attribute that will occur when the record is saved. It can
      # be invoked as `name_change_to_be_saved` instead of
      # `attribute_change_to_be_saved("name")`.
      #
      # If the attribute will change, the result will be an array containing the
      # original value and the new value about to be saved.
      #
      #: (String | Symbol) -> [ top, top ]?
      def attribute_change_to_be_saved(attr_name)
        attr_name = attr_name.name if attr_name.is_a?(Symbol)
        mutations_from_database.change_to_attribute(attr_name.to_s)
      end

      # Returns the value of an attribute in the database, as opposed to the
      # in-memory value that will be persisted the next time the record is
      # saved.
      #
      # This method is useful in validations and before callbacks, to see the
      # original value of an attribute prior to any changes about to be
      # saved. It can be invoked as `name_in_database` instead of
      # `attribute_in_database("name")`.
      #
      #: (String | Symbol) -> top
      def attribute_in_database(attr_name)
        attr_name = attr_name.name if attr_name.is_a?(Symbol)
        mutations_from_database.original_value(attr_name.to_s)
      end

      # Will the next call to `save` have any changes to persist?
      #: () -> bool
      def has_changes_to_save?
        mutations_from_database.any_changes?
      end

      # Returns a hash containing all the changes that will be persisted during
      # the next save.
      #: () -> ActiveSupport::HashWithIndifferentAccess
      def changes_to_save
        mutations_from_database.changes
      end

      # Returns an array of the names of any attributes that will change when
      # the record is next saved.
      #: () -> Array[String]
      def changed_attribute_names_to_save
        mutations_from_database.changed_attribute_names
      end

      # Returns a hash of the attributes that will change when the record is
      # next saved.
      #
      # The hash keys are the attribute names, and the hash values are the
      # original attribute values in the database (as opposed to the in-memory
      # values about to be saved).
      #: () -> ActiveSupport::HashWithIndifferentAccess
      def attributes_in_database
        mutations_from_database.changed_values
      end

      def init_attributes(other) # :nodoc:
        attrs = super

        # The duplicate has to insert every value the row had, also when the
        # record was destroyed. A new record already tracks what it has to insert.
        unless other.new_record?
          # Mutate the copied attributes rather than calling `map` on the
          # defaults, to keep the "LazyIndexedAttributeSet" type.
          self.class._default_attributes.values.each do |attr|
            attrs[attr.name] = attr.with_value_from_user(attrs.fetch_value(attr.name))
          end
        end

        attrs
      end

      private
        def init_internals
          super
          @mutations_before_last_save = nil
          @mutations_from_database = nil
        end

        def _touch_row(attribute_names, time)
          # Adds the locking column to `attribute_names` if it is incremented,
          # and the columns the database returned.
          affected_rows = super

          if applying_deferred_touch?
            clear_attribute_changes(attribute_names)
            return affected_rows
          end

          changes = {}
          @attributes.keys.each do |attr_name|
            next if attribute_names.include?(attr_name)

            if attribute_changed?(attr_name)
              changes[attr_name] = _read_attribute(attr_name)
              @attributes.write_from_user(attr_name, attribute_was(attr_name))
              clear_attribute_change(attr_name)
            end
          end

          log_write.replace_attributes(attribute_names)
          changes_applied
          changes.each { |attr_name, value| @attributes.write_from_user(attr_name, value) }

          affected_rows
        end

        def _update_record(attribute_names = attribute_names_for_partial_updates)
          affected_rows = super
          log_write.replace_attributes(attribute_names)
          changes_applied
          affected_rows
        end

        def _create_record(attribute_names = attribute_names_for_partial_inserts)
          id = super
          log_write.replace_attributes(self.attribute_names)
          changes_applied
          id
        end

        def attribute_names_for_partial_updates
          partial_updates? ? changed_attribute_names_to_save : attribute_names
        end

        def attribute_names_for_partial_inserts
          if partial_inserts?
            names = changed_attribute_names_to_save | attribute_names_to_always_insert
            self.class.mapped_table.nullable_default_function_columns.each do |name|
              names << name if user_provided_nil?(name) && !names.include?(name)
            end
            names
          else
            attribute_names.reject do |attr_name|
              column = column_for_attribute(attr_name)
              if column.auto_populated_on_insert?
                !attribute_changed?(attr_name) && !(column.null && user_provided_nil?(attr_name))
              elsif self.class.counter_cache_column?(attr_name)
                !attribute_changed?(attr_name) && !user_provided_nil?(attr_name)
              end
            end
          end
        end

        def user_provided_nil?(attr_name)
          attribute_came_from_user?(attr_name) &&
            _read_attribute(attr_name).nil?
        end
    end
  end
end
