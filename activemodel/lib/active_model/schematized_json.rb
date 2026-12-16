# frozen_string_literal: true

require "active_support/core_ext/hash/reverse_merge"
require "active_support/core_ext/string/filters"
require "active_support/core_ext/symbol/starts_ends_with"

module ActiveModel
  module SchematizedJson
    extend ActiveSupport::Concern
    include ActiveModel::AttributeRegistration

    included do
      class_attribute :schematized_json_attributes, instance_accessor: false, default: [].freeze # :nodoc:
    end

    module ClassMethods
      # Provides a schema-enforced access object for a JSON attribute. This allows you to assign values
      # directly from the UI as strings, and still have them set with the correct JSON type in the database.
      #
      # Only the three basic JSON types are supported: boolean, integer, and string. No nesting either.
      # These types can either be set by referring to them by their symbol or by setting a default value.
      # Anything else raises an ArgumentError when the schema is declared.
      # Default values are filled in when the attribute is loaded or assigned.
      #
      # Examples:
      #
      # ```
      # class Account < ApplicationRecord
      #   has_json :settings, restrict_creation_to_admins: true, max_invites: 10, greeting: "Hello!"
      #   has_json :flags, beta: false, staff: :boolean
      # end
      #
      # a = Account.new
      # a.settings.restrict_creation_to_admins? # => true
      # a.settings.max_invites = "100" # => Set to integer 100
      # a.settings = { "restrict_creation_to_admins" => "false", "max_invites" => "500", "greeting" => "goodbye" }
      # a.settings.greeting # => "goodbye"
      # a.flags.staff # => nil
      # a.flags.staff? # => false
      # a.flags.to_h # => { "beta" => false, "staff" => nil }
      # ```
      def has_json(attr, **schema)
        types = schema.to_h { |key, declaration| [ key.to_s, SchematizedJson.type_for(declaration) ] }

        define_json_attribute(attr, schema) { types }
      end

      # Like `has_json` but each schema key also becomes its own set of accessor methods.
      #
      # Each key is declared as an attribute with the schema's type, so `normalizes` applies to it however
      # the key is assigned.
      #
      # ```
      # class Account < ApplicationRecord
      #   has_delegated_json :flags, beta: false, staff: :boolean, nickname: :string
      #   normalizes :nickname, with: -> nickname { nickname.strip }
      # end
      #
      # a = Account.new
      # a.beta? # => false
      # a.beta = true
      # a.beta # => true
      # a.flags = { nickname: " Bob " }
      # a.nickname # => "Bob"
      # ```
      def has_delegated_json(attr, **schema)
        keys = schema.keys.map(&:to_s)
        schema.each { |key, declaration| attribute key, SchematizedJson.type_for(declaration) }

        # The values live in the JSON attribute, so the keys stay out of the record's own attributes.
        include(Module.new do
          define_method(:attributes)      { super().except(*keys) }
          define_method(:attribute_names) { super() - keys }
        end)

        # Looked up on read to pick up decorations declared later, like normalizes.
        define_json_attribute(attr, schema) { self.class.attribute_types.slice(*keys) }

        keys.each do |key|
          define_method(key)       { public_send(attr).public_send(key) }
          define_method("#{key}?") { public_send(attr).public_send("#{key}?") }
          define_method("#{key}=") { |value| public_send(attr).public_send("#{key}=", value) }
        end
      end

      def apply_pending_attribute_modifications(attributes) # :nodoc:
        if superclass.respond_to?(:apply_pending_attribute_modifications, true)
          superclass.send(:apply_pending_attribute_modifications, attributes)
        end

        wrapped_defaults = nil
        attributes.each do |name, attribute|
          if attribute.type.is_a?(ActiveModel::SchematizedJson::SchemaDefaultsType)
            (wrapped_defaults ||= {})[name] = attribute.type.defaults
            attributes[name] = attribute.with_type(attribute.type.__getobj__)
          end
        end

        pending_attribute_modifications.each do |modification|
          modification.apply_to(attributes)
        end

        if defined?(@schematized_json_defaults)
          wrapped_defaults = wrapped_defaults ? wrapped_defaults.merge(@schematized_json_defaults) : @schematized_json_defaults
        end

        wrapped_defaults&.each do |name, defaults|
          attribute = attributes[name] || ActiveModel::Attribute.null(name)
          attributes[name] = attribute.with_type(ActiveModel::SchematizedJson::SchemaDefaultsType.new(attribute.type, defaults))
        end

        attributes
      end

      private
        def define_json_attribute(attr, schema, &types)
          attr_name = attr.to_s
          # Types declared by symbol have no default, so they're nulled out.
          defaults = schema.to_h { |key, declaration| [ key.to_s, (declaration.dup.freeze unless declaration.is_a?(Symbol)) ] }.freeze

          @schematized_json_defaults = (defined?(@schematized_json_defaults) ? @schematized_json_defaults : {}).merge(attr_name => defaults).freeze
          reset_default_attributes

          define_method(attr) do
            data = respond_to?(:_read_attribute!, true) ? _read_attribute!(attr_name) : attribute(attr_name)
            if data.nil?
              if frozen?
                data = @attributes[attr_name].type.deserialize(nil)
              else
                # Plain Active Model attributes without a default start as nil and skip casting, so load them as if
                # nothing was stored to pick up the defaults without counting as a change.
                @attributes.write_from_database(attr_name, nil)
                data = attribute(attr_name)
              end
            end

            # No memoization used in order to stay compatible with #reload (and because it's such a thin accessor).
            ActiveModel::SchematizedJson::DataAccessor.new(instance_exec(&types), data: data)
          end

          define_method("#{attr}=") do |data|
            if data.nil?
              # Reset the attribute to the schema defaults.
              _write_attribute(attr_name, nil)
            else
              public_send(attr).assign_data_with_type_casting(data)
            end
          end

          ActiveSupport::ClassAttribute.update(self, :schematized_json_attributes) do |attributes|
            (attributes | [attr_name]).freeze
          end
        end
    end

    # Types are declared by symbol, like :boolean, or by a default value of that type, like true.
    def self.type_for(declaration) # :nodoc:
      case declaration
      when :boolean, :integer, :string
        ActiveModel::Type.lookup declaration
      when true, false
        ActiveModel::Type.lookup :boolean
      when Integer
        ActiveModel::Type.lookup :integer
      when String
        ActiveModel::Type.lookup :string
      when Hash
        raise ArgumentError, "Nested objects are not supported in JSON schemas"
      else
        raise ArgumentError, "Only boolean, integer, or strings are allowed as JSON schema types"
      end
    end

    # :nodoc:
    class DataAccessor
      include ActiveModel::ForbiddenAttributesProtection

      def initialize(types, data:)
        @types, @data = types, data
      end

      def assign_data_with_type_casting(new_data)
        sanitize_for_mass_assignment(new_data).each { |k, v| public_send "#{k}=", v }
      end

      def as_json(options = nil)
        @data.as_json(options)
      end

      def to_h
        @data.dup
      end

      private
        def method_missing(method_name, *args, **kwargs)
          key = method_name.name.remove(/[?=]\z/)

          if @types.key? key
            if method_name.ends_with?("?")
              @data[key].present?
            elsif method_name.ends_with?("=")
              @data[key] = @types[key].cast(args.first)
            else
              @data[key]
            end
          else
            super
          end
        end

        def respond_to_missing?(method_name, include_private = false)
          @types.key?(method_name.name.remove(/[?=]\z/)) || super
        end
    end

    # :nodoc:
    class SchemaDefaultsType < ActiveSupport::Delegation::DelegateClass(ActiveModel::Type::Value)
      attr_reader :defaults

      def initialize(cast_type, defaults)
        super(cast_type)
        @defaults = defaults
      end

      def cast(value)
        with_defaults(super)
      end

      def deserialize(value)
        with_defaults(super)
      end

      # Defaults alone never count as a change, so compare against the stored value with defaults applied.
      def changed_in_place?(raw_old_value, new_value)
        deserialize(raw_old_value) != new_value
      end

      private
        # Anything other than an object, like legacy data or a serialized string, is left alone.
        def with_defaults(value)
          case value
          when nil  then @defaults.transform_values(&:dup)
          when Hash then value.reverse_merge(@defaults.transform_values(&:dup))
          else value
          end
        end
    end

    private
      def attribute_names_to_always_insert
        # Defaults alone are not a change, so the has_json attributes are always inserted to persist them.
        self.class.schematized_json_attributes
      end
  end
end
