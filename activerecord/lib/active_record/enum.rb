# frozen_string_literal: true

require "active_support/core_ext/object/deep_dup"

module ActiveRecord
  # Declare an enum attribute where the values map to integers in the database,
  # but can be queried by name. Example:
  #
  # ```
  # class Conversation < ActiveRecord::Base
  #   enum :status, [ :active, :archived ]
  # end
  #
  # # conversation.update! status: 0
  # conversation.active!
  # conversation.active? # => true
  # conversation.status  # => "active"
  #
  # # conversation.update! status: 1
  # conversation.archived!
  # conversation.archived? # => true
  # conversation.status    # => "archived"
  #
  # # conversation.status = 1
  # conversation.status = "archived"
  #
  # conversation.status = nil
  # conversation.status.nil? # => true
  # conversation.status      # => nil
  # ```
  #
  # Scopes based on the allowed values of the enum field will be provided
  # as well. With the above example:
  #
  # ```
  # Conversation.active
  # Conversation.not_active
  # Conversation.archived
  # Conversation.not_archived
  # ```
  #
  # Of course, you can also query them directly if the scopes don't fit your
  # needs:
  #
  # ```
  # Conversation.where(status: [:active, :archived])
  # Conversation.where.not(status: :active)
  # ```
  #
  # Defining scopes can be disabled by setting `:scopes` to `false`.
  #
  # ```
  # class Conversation < ActiveRecord::Base
  #   enum :status, [ :active, :archived ], scopes: false
  # end
  # ```
  #
  # You can set the default enum value by setting `:default`, like:
  #
  # ```
  # class Conversation < ActiveRecord::Base
  #   enum :status, [ :active, :archived ], default: :active
  # end
  #
  # conversation = Conversation.new
  # conversation.status # => "active"
  # ```
  #
  # It's possible to explicitly map the relation between attribute and
  # database integer with a hash:
  #
  # ```
  # class Conversation < ActiveRecord::Base
  #   enum :status, active: 0, archived: 1
  # end
  # ```
  #
  # Finally it's also possible to use a string column to persist the enumerated value.
  # Note that this will likely lead to slower database queries:
  #
  # ```
  # class Conversation < ActiveRecord::Base
  #   enum :status, active: "active", archived: "archived"
  # end
  # ```
  #
  # Note that when an array is used, the implicit mapping from the values to database
  # integers is derived from the order the values appear in the array. In the example,
  # `:active` is mapped to `0` as it's the first element, and `:archived`
  # is mapped to `1`. In general, the `i`-th element is mapped to `i-1` in the
  # database.
  #
  # Therefore, once a value is added to the enum array, its position in the array must
  # be maintained, and new values should only be added to the end of the array. To
  # remove unused values, the explicit hash syntax should be used.
  #
  # In rare circumstances you might need to access the mapping directly.
  # The mappings are exposed through a class method with the pluralized attribute
  # name, which return the mapping in an ActiveSupport::HashWithIndifferentAccess :
  #
  # ```
  # Conversation.statuses[:active]    # => 0
  # Conversation.statuses["archived"] # => 1
  # ```
  #
  # Use that class method when you need to know the ordinal value of an enum.
  # For example, you can use that when manually building SQL strings:
  #
  # ```
  # Conversation.where("status <> ?", Conversation.statuses[:archived])
  # ```
  #
  # You can use the `:prefix` or `:suffix` options when you need to define
  # multiple enums with same values. If the passed value is `true`, the methods
  # are prefixed/suffixed with the name of the enum. It is also possible to
  # supply a custom value:
  #
  # ```
  # class Conversation < ActiveRecord::Base
  #   enum :status, [ :active, :archived ], suffix: true
  #   enum :comments_status, [ :active, :inactive ], prefix: :comments
  # end
  # ```
  #
  # With the above example, the bang and predicate methods along with the
  # associated scopes are now prefixed and/or suffixed accordingly:
  #
  # ```
  # conversation.active_status!
  # conversation.archived_status? # => false
  #
  # conversation.comments_inactive!
  # conversation.comments_active? # => false
  # ```
  #
  # If you want to disable the auto-generated methods on the model, you can do
  # so by setting the `:instance_methods` option to false:
  #
  # ```
  # class Conversation < ActiveRecord::Base
  #   enum :status, [ :active, :archived ], instance_methods: false
  # end
  # ```
  #
  # By default, an `ArgumentError` will be raised when assigning an invalid value:
  #
  # ```
  # class Conversation < ActiveRecord::Base
  #   enum :status, [ :active, :archived ]
  # end
  #
  # conversation = Conversation.new
  #
  # conversation.status = :unknown # 'unknown' is not a valid status (ArgumentError)
  # ```
  #
  # If, instead, you want the enum value to be validated before saving, use the
  # `:validate` option:
  #
  # ```
  # class Conversation < ActiveRecord::Base
  #   enum :status, [ :active, :archived ], validate: true
  # end
  #
  # conversation = Conversation.new
  #
  # conversation.status = :unknown
  # conversation.valid? # => false
  #
  # conversation.status = nil
  # conversation.valid? # => false
  #
  # conversation.status = :active
  # conversation.valid? # => true
  # ```
  #
  # You may also pass additional validation options:
  #
  # ```
  # class Conversation < ActiveRecord::Base
  #   enum :status, [ :active, :archived ], validate: { allow_nil: true }
  # end
  #
  # conversation = Conversation.new
  #
  # conversation.status = :unknown
  # conversation.valid? # => false
  #
  # conversation.status = nil
  # conversation.valid? # => true
  #
  # conversation.status = :active
  # conversation.valid? # => true
  # ```
  module Enum
    def self.extended(base) # :nodoc:
      base.class_attribute(:defined_enums, instance_writer: false, default: {})
      base.singleton_class.prepend(AttributeMethodGeneration)
    end

    module AttributeMethodGeneration # :nodoc:
      # After the methods of an attribute or of an alias are defined, redefine
      # the predicates of an encrypted enum attribute.
      def define_attribute_method(attr_name, ...)
        result = super
        define_encrypted_enum_predicates(attr_name.to_s) unless defined_enums.empty?
        result
      end

      def generate_alias_attribute_methods(code_generator, new_name, old_name)
        result = super
        define_encrypted_enum_predicates(old_name.to_s) unless defined_enums.empty?
        result
      end

      private
        def define_encrypted_enum_predicates(attr_name)
          return unless enum_attribute?(attr_name) && PredicateType.for(type_for_attribute(attr_name))

          ancestors.grep(EnumMethods).each do |mod|
            mod.send(:define_encrypted_predicates, attr_name, attribute_aliases)
          end
        end

        def enum_attribute?(attr_name)
          defined_enums.key?(attr_name) ||
            (!attribute_aliases.empty? && defined_enums.each_key.any? { |name| attribute_aliases[name] == attr_name })
        end
    end
    private_constant :AttributeMethodGeneration

    # The type that predicates of an encrypted enum attribute serialize its
    # value with: the same type without encryption. `nil` when the attribute
    # isn't encrypted.
    module PredicateType # :nodoc:
      @types = ObjectSpace::WeakMap.new

      def self.for(type)
        return @types[type] if @types.key?(type)
        @types[type] = build(type)
      end

      def self.build(type)
        case type
        when Encryption::EncryptedAttributeType
          self.for(type.cast_type) || type.cast_type
        when EnumType
          type.predicate_type
        when Type::Serialized
          subtype = self.for(type.subtype)
          Type::Serialized.new(subtype, type.coder) if subtype
        when ActiveModel::Attributes::Normalization::NormalizedValueType
          cast_type = self.for(type.cast_type)
          type.class.new(cast_type: cast_type, normalizer: type.normalizer, normalize_nil: type.normalize_nil) if cast_type
        end
      end
      private_class_method :build
    end

    class EnumType < Type::Value # :nodoc:
      include Type::QueryPredicates::Decorator

      delegate :type, to: :subtype

      # For an attribute declared with +encrypts+ before +enum+.
      delegate :encrypted?, :deterministic?, :previous_types, to: :subtype

      def initialize(name, mapping, subtype, raise_on_invalid_values: true)
        @name = name
        @mapping = mapping
        @subtype = subtype
        @predicate_subtype = PredicateType.for(subtype)
        if @predicate_subtype
          @predicate_type = EnumType.new(name, mapping, @predicate_subtype, raise_on_invalid_values: raise_on_invalid_values)
          @predicate_type.freeze if mapping.frozen? && @predicate_subtype.frozen?
        end
        @_raise_on_invalid_values = raise_on_invalid_values
      end

      def cast(value)
        if mapping.has_key?(value)
          value.to_s
        elsif mapping.has_value?(value)
          mapping.key(value)
        else
          value.presence
        end
      end

      def deserialize(value)
        value = subtype.deserialize(value)
        mapping.key(value) || (key_for_predicate_value(value) unless value.nil?)
      end

      def serialize(value)
        subtype.serialize(mapping.fetch(value, value))
      end

      def serializable?(value, &block)
        subtype.serializable?(mapping.fetch(value, value), &block)
      end

      def assert_valid_value(value)
        return unless @_raise_on_invalid_values

        unless value.blank? || mapping.has_key?(value) || mapping.has_value?(value)
          raise ArgumentError, "'#{value}' is not a valid #{name}. Valid values are: #{mapping.keys.map(&:inspect).join(", ")}"
        end
      end

      attr_reader :subtype, :predicate_type

      private
        attr_reader :name, :mapping

        # When this enum redefines an encrypted enum of a parent class, its
        # subtype deserializes to the label of the parent's enum, e.g.
        # "hardcover" for `{ hardcover: "H" }`, so it's serialized back to "H".
        def key_for_predicate_value(value)
          return unless @predicate_subtype && @predicate_subtype.serializable?(value)
          value = @predicate_subtype.serialize(value)
          mapping.key(value) unless value.nil?
        end
    end

    def enum(name, values = nil, **options)
      values, options = options, {} unless values
      _enum(name, values, **options)
    end

    private
      def _enum(name, values, prefix: nil, suffix: nil, scopes: true, instance_methods: true, validate: false, **options)
        values = assert_valid_enum_definition_values(values)
        assert_valid_enum_options(options)

        # statuses = { }
        enum_values = ActiveSupport::HashWithIndifferentAccess.new
        name = name.to_s.freeze

        # def self.statuses() statuses end
        detect_enum_conflict!(name, name.pluralize, true)
        singleton_class.define_method(name.pluralize) { enum_values }
        defined_enums[name] = enum_values

        # Every subclass holds its own copy of the enums, so pass the new one
        # down unless a subclass defines that name itself.
        descendants.each do |subclass|
          subclass.defined_enums[name] = enum_values unless subclass.defined_enums.key?(name)
        end

        detect_enum_conflict!(name, name)
        detect_enum_conflict!(name, "#{name}=")

        attribute(name, **options)

        decorate_attributes([name]) do |_name, subtype|
          if subtype == ActiveModel::Type.default_value
            raise "Undeclared attribute type for enum '#{name}' in #{self.name}. Enums must be" \
              " backed by a database column or declared with an explicit type" \
              " via `attribute`."
          end

          subtype = subtype.subtype if EnumType === subtype
          enum_type = EnumType.new(name, enum_values, subtype, raise_on_invalid_values: !validate)
          enum_values.frozen? && subtype.frozen? ? enum_type.freeze : enum_type
        end

        value_method_names = []
        _enum_methods_module.module_eval do
          prefix = if prefix
            prefix == true ? "#{name}_" : "#{prefix}_"
          end

          suffix = if suffix
            suffix == true ? "_#{name}" : "_#{suffix}"
          end

          pairs = values.respond_to?(:each_pair) ? values.each_pair : values.each_with_index
          ActiveSupport::CodeGenerator.batch(self, __FILE__, __LINE__) do |code_generator|
            pairs.each do |label, value|
              enum_values[label] = value
              label = label.to_s

              value_method_name = "#{prefix}#{label}#{suffix}"
              value_method_names << value_method_name
              define_enum_methods(code_generator, name, value_method_name, value, scopes, instance_methods)

              method_friendly_label = label.gsub(/[\W&&[:ascii:]]+/, "_")
              value_method_alias = "#{prefix}#{method_friendly_label}#{suffix}"

              if value_method_alias != value_method_name && !value_method_names.include?(value_method_alias)
                value_method_names << value_method_alias
                define_enum_methods(code_generator, name, value_method_alias, value, scopes, instance_methods)
              end
            end
          end
        end
        detect_negative_enum_conditions!(value_method_names) if scopes

        if validate
          validate = {} unless Hash === validate
          validates_inclusion_of name, in: enum_values.keys, **validate
        end

        enum_values.freeze
      end

      def inherited(base)
        base.defined_enums = defined_enums.deep_dup
        super
      end

      class EnumMethods < Module # :nodoc:
        def initialize(klass)
          @klass = klass
          @predicate_definitions = {}
          @encrypted_predicates = {}
        end

        private
          attr_reader :klass

          def define_enum_methods(code_generator, name, value_method_name, value, scopes, instance_methods)
            if instance_methods
              # Non-finite floats have no literal representation.
              compilable = !(Float === value && !value.finite?)

              klass.send(:detect_enum_conflict!, name, "#{value_method_name}?")
              predicate = "#{value_method_name}?"
              @predicate_definitions[predicate] = [name, value]
              define_enum_predicate(code_generator, name, predicate, value, encrypted: @encrypted_predicates.key?(predicate))

              # def active!() update!(status: 0) end
              klass.send(:detect_enum_conflict!, name, "#{value_method_name}!")
              if compilable
                define_enum_method(code_generator, name, value, "!", as: "#{value_method_name}!") do |batch, method_name|
                  batch << "def #{method_name}" << "update!(#{name.dump} => #{value.inspect})" << "end"
                end
              else
                define_method("#{value_method_name}!") { update!(name => value) }
              end
            end

            if scopes
              # scope :active, -> { where(status: 0) }
              klass.send(:detect_enum_conflict!, name, value_method_name, true)
              klass.scope value_method_name, -> { where(name => value) }

              # scope :not_active, -> { where.not(status: 0) }
              klass.send(:detect_enum_conflict!, name, "not_#{value_method_name}", true)
              klass.scope "not_#{value_method_name}", -> { where(predicate_builder[name, value, :is_distinct_from]) }
            end
          end

          def define_enum_predicate(code_generator, name, predicate, value, encrypted:)
            reader = "#{name}_for_database"
            reader_call = if ActiveModel::AttributeMethods::CALL_COMPILABLE_REGEXP.match?(reader)
              "self.#{reader}"
            else
              "public_send(#{reader.to_sym.inspect})"
            end

            literal = if Float === value && !value.finite?
              constant = "::Float::#{value.nan? ? "NAN" : "INFINITY"}"
              value.negative? ? "-#{constant}" : constant
            else
              value.inspect
            end
            # def active?() status_for_database == 0 end
            #
            # For an encrypted attribute, the value for database is the
            # ciphertext, so its value is serialized without encryption instead.
            key = encrypted ? "#{name}\0encrypted" : name
            define_enum_method(code_generator, key, value, "?", as: predicate) do |batch, method_name|
              batch << "def #{method_name}"
              if encrypted
                batch << "attribute = @attributes[resolve_alias(#{name.dump})]" <<
                  "enum_value = if predicate_type = ::ActiveRecord::Enum::PredicateType.for(attribute.type)" <<
                  "predicate_type.serialize(attribute.value)" <<
                  "else" << reader_call << "end"
              end
              batch << "#{encrypted ? "enum_value" : reader_call} == #{literal}" << "end"
            end
          end

          # Redefines the predicates of an attribute that turned out to be
          # encrypted, in the module that declared them so that overrides and
          # `super` keep working. They are never redefined back, as records
          # loaded before keep their encrypted type.
          def define_encrypted_predicates(attr_name, aliases)
            predicates = @predicate_definitions.select do |predicate, (name, _)|
              !@encrypted_predicates.key?(predicate) && (aliases[name] || name) == attr_name
            end
            return if predicates.empty?

            ActiveSupport::CodeGenerator.batch(self, __FILE__, __LINE__) do |code_generator|
              predicates.each do |predicate, (name, value)|
                define_enum_predicate(code_generator, name, predicate, value, encrypted: true)
                @encrypted_predicates[predicate] = true
              end
            end
          end

          # The generated body only depends on the attribute name and value, so
          # the canonical name encodes both and the method is shared by every
          # model with the same enum value.
          def define_enum_method(code_generator, name, value, suffix, as:)
            method_name = "__temp__#{"#{name}\0#{value.inspect}".unpack1("h*")}#{suffix}"
            code_generator.define_cached_method(method_name, as: as, namespace: :active_record_enum) do |batch|
              yield batch, method_name
            end
          end
      end
      private_constant :EnumMethods

      def _enum_methods_module
        @_enum_methods_module ||= begin
          mod = EnumMethods.new(self)
          include mod
          mod
        end
      end

      def assert_valid_enum_definition_values(values)
        case values
        when Hash
          if values.empty?
            raise ArgumentError, "Enum values #{values} must not be empty."
          end

          if values.keys.any?(&:blank?)
            raise ArgumentError, "Enum values #{values} must not contain a blank name."
          end

          values = values.transform_values do |value|
            value.is_a?(Symbol) ? value.name : value
          end

          values.each_value do |value|
            case value
            when String, Integer, Float, true, false, nil
              # noop
            else
              raise ArgumentError, "Enum values #{values} must be only booleans, integers, floats, symbols or strings, got: #{value.class}"
            end
          end

        when Array
          if values.empty?
            raise ArgumentError, "Enum values #{values} must not be empty."
          end

          unless values.all?(Symbol) || values.all?(String)
            raise ArgumentError, "Enum values #{values} must only contain symbols or strings."
          end

          if values.any?(&:blank?)
            raise ArgumentError, "Enum values #{values} must not contain a blank name."
          end
        else
          raise ArgumentError, "Enum values #{values} must be either a non-empty hash or an array."
        end

        values
      end

      def assert_valid_enum_options(options)
        invalid_keys = options.keys & %i[_prefix _suffix _scopes _default _instance_methods]
        unless invalid_keys.empty?
          raise ArgumentError, "invalid option(s): #{invalid_keys.map(&:inspect).join(", ")}. Valid options are: :prefix, :suffix, :scopes, :default, :instance_methods, and :validate."
        end
      end

      ENUM_CONFLICT_MESSAGE = \
        "You tried to define an enum named \"%{enum}\" on the model \"%{klass}\", but " \
        "this will generate %{type} method \"%{method}\", which is already defined " \
        "by %{source}."
      private_constant :ENUM_CONFLICT_MESSAGE

      def detect_enum_conflict!(enum_name, method_name, klass_method = false)
        if klass_method && dangerous_class_method?(method_name)
          raise_conflict_error(enum_name, method_name, "a class")
        elsif klass_method && method_defined_within?(method_name, Relation)
          raise_conflict_error(enum_name, method_name, "a class", source: Relation.name)
        elsif klass_method && method_name.to_sym == :id
          raise_conflict_error(enum_name, method_name, "an instance")
        elsif !klass_method && dangerous_attribute_method?(method_name)
          raise_conflict_error(enum_name, method_name, "an instance")
        elsif !klass_method && method_defined_within?(method_name, _enum_methods_module, Module)
          raise_conflict_error(enum_name, method_name, "an instance", source: "another enum")
        end
      end

      def raise_conflict_error(enum_name, method_name, type, source: "Active Record")
        raise ArgumentError, ENUM_CONFLICT_MESSAGE % {
          enum: enum_name,
          klass: name,
          type: type,
          method: method_name,
          source: source
        }
      end

      def detect_negative_enum_conditions!(method_names)
        return unless logger

        method_names.select { |m| m.start_with?("not_") }.each do |potential_not|
          inverted_form = potential_not.sub("not_", "")
          if method_names.include?(inverted_form)
            logger.warn "Enum element '#{potential_not}' in #{self.name} uses the prefix 'not_'." \
              " This has caused a conflict with auto generated negative scopes." \
              " Avoid using enum elements starting with 'not' where the positive form is also an element."
          end
        end
      end
  end
end
