# frozen_string_literal: true

module ActiveRecord
  module AttributeMethods
    # Active Record Attribute Methods Primary Key
    # ===========================================
    module PrimaryKey
      extend ActiveSupport::Concern

      # Returns this record's primary key value wrapped in an array if one is
      # available.
      #
      #: () -> Array[top]?
      def to_key
        key = id
        Array(key) if key
      end

      # Returns the primary key column's value. If the primary key is composite,
      # returns an array of the primary key column values.
      #
      #: () -> top
      def id
        _read_attribute(@primary_key)
      end

      def primary_key_values_present? # :nodoc:
        !!id
      end

      # Sets the primary key column's value. If the primary key is composite,
      # raises TypeError when the set value not enumerable.
      #
      #: (top) -> void
      def id=(value)
        _write_attribute(@primary_key, value)
      end

      # Queries the primary key column's value. If the primary key is composite,
      # all primary key column values must be queryable.
      def id?
        _query_attribute(@primary_key)
      end

      # Returns the primary key column's value before type cast. If the primary key is composite,
      # returns an array of primary key column values before type cast.
      #
      #: () -> top
      def id_before_type_cast
        attribute_before_type_cast(@primary_key)
      end

      # Returns the primary key column's previous value. If the primary key is composite,
      # returns an array of primary key column previous values.
      #
      #: () -> top
      def id_was
        attribute_was(@primary_key)
      end

      # Returns the primary key column's value from the database. If the primary key is composite,
      # returns an array of primary key column values from database.
      #
      #: () -> top
      def id_in_database
        attribute_in_database(@primary_key)
      end

      def id_for_database # :nodoc:
        @attributes[@primary_key].value_for_database
      end

      private
        def primary_key_is_composite?
          false
        end

        def attribute_method?(attr_name)
          attr_name == "id" || super
        end

        module ClassMethods
          ID_ATTRIBUTE_METHODS = %w(id id= id? id_before_type_cast id_was id_in_database id_for_database).to_set.freeze

          def instance_method_already_implemented?(method_name)
            super || primary_key && ID_ATTRIBUTE_METHODS.include?(method_name)
          end

          def dangerous_attribute_method?(method_name)
            super && !ID_ATTRIBUTE_METHODS.include?(method_name)
          end

          # Defines the primary key field -- can be overridden in subclasses.
          # Overwriting will negate any effect of the `primary_key_prefix_type`
          # setting, though.
          #
          #: () -> (String | Array[String])?
          def primary_key
            if table = loaded_mapped_table
              table._primary_key
            elsif @schema_context
              schema_context.primary_key
            elsif definition = configured_primary_key_definition
              definition.name
            else
              schema_context.primary_key
            end
          end

          def composite_primary_key? # :nodoc:
            primary_key_definition&.composite?
          end

          def primary_key_definition # :nodoc:
            if table = loaded_mapped_table
              return table.primary_key_definition
            end

            definition =
              if @schema_context
                schema_context.primary_key_definition
              else
                configured_primary_key_definition || schema_context.primary_key_definition
              end
            key = primary_key
            return definition if key == definition.name

            definition = ActiveRecord::Key.for(key)
            include CompositePrimaryKey if definition.composite?
            definition
          end

          def declared_primary_key_definition # :nodoc:
            @primary_key_definition || (superclass.declared_primary_key_definition unless self == Base)
          end

          def configured_primary_key_definition # :nodoc:
            if definition = declared_primary_key_definition
              definition
            elsif key = primary_key_from_prefix(base_class.name)
              ActiveRecord::Key.for(key)
            end
          end

          # Returns a quoted version of the primary key name.
          #
          #: () -> String
          def quoted_primary_key
            adapter_class.quote_column_name(primary_key)
          end

          def reset_primary_key # :nodoc:
            ActiveSupport::Ractors.on_main(self) do
              @primary_key_definition = nil
              reload_schema_from_cache
              primary_key
            end
          end

          # Sets the name of the primary key column.
          #
          # ```
          # class Project < ActiveRecord::Base
          #   self.primary_key = 'sysid'
          # end
          # ```
          #
          #: (String | Symbol | Array[String | Symbol]) -> void
          def primary_key=(value)
            definition = ActiveRecord::Key.for(value)
            @primary_key_definition = definition
            include CompositePrimaryKey if definition.composite?
            reload_schema_from_cache
            # Regenerate so the id_value reader is replaced by an alias.
            if definition.composite?
              ([self] + descendants).each do |model|
                model.undefine_attribute_methods if model.attribute_methods_generated?
              end
            end
          end

          def primary_key_from_prefix(base_name) # :nodoc:
            if base_name && primary_key_prefix_type == :table_name
              base_name.foreign_key(false)
            elsif base_name && primary_key_prefix_type == :table_name_with_underscore
              base_name.foreign_key
            end
          end
        end
    end
  end
end
