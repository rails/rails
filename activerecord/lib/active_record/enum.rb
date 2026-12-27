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
  # When an array is used on a string, text or database enum column, the values
  # are stored by name, the same as the hash above, if
  # `config.active_record.enum_array_uses_column_type` is enabled:
  #
  # ```
  # class Conversation < ActiveRecord::Base
  #   enum :status, [ :active, :archived ] # `status` is a string column
  # end
  #
  # Conversation.statuses # => { "active" => "active", "archived" => "archived" }
  # ```
  #
  # On other columns, the implicit mapping from the values to database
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
  # conversation.status = :unknown # :unknown is not a valid status (ArgumentError)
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
    # The column types whose values are stored as names by an enum declared
    # with an Array, when `enum_array_uses_column_type` is enabled.
    STRING_COLUMN_TYPES = [:string, :text, :citext, :enum].freeze # :nodoc:

    def self.extended(base) # :nodoc:
      base.class_attribute(:_enum_mappings, instance_accessor: false, default: {})
      base.delegate :defined_enums, to: :class
    end

    class EnumType < Type::Value # :nodoc:
      include Type::QueryPredicates::Decorator

      delegate :type, :binary?, to: :subtype

      def initialize(name, mapping, subtype, raise_on_invalid_values: true)
        @name = name
        @mapping = mapping
        @subtype = subtype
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
        mapping.key(subtype.deserialize(value))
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
          raise ArgumentError, "#{value.inspect} is not a valid #{name}. Valid values are: #{mapping.keys.map(&:inspect).join(", ")}"
        end
      end

      attr_reader :subtype, :mapping

      private
        attr_reader :name
    end

    def enum(name, values = nil, **options)
      values, options = options, {} unless values
      _enum(name, values, **options)
    end

    # Returns a hash of the enums of the model, from each name to its mapping,
    # as returned by the pluralized class method, e.g. `Conversation.statuses`.
    #
    # ```
    # Conversation.defined_enums # => { "status" => { "active" => 0, "archived" => 1 } }
    # ```
    #
    # The mapping of an enum declared with an Array on a column whose values
    # are stored as names depends on the column type, so this method loads
    # the schema of the model when it has one.
    #
    #: () -> Hash[String, ActiveSupport::HashWithIndifferentAccess]
    def defined_enums
      _enum_mappings.to_h { |name, mapping| [name, mapping.for_model(self, name)] }
    end

    # Whether an enum declared with an Array stores the names of its values,
    # which it does on a string column.
    def enum_stores_names?(name) # :nodoc:
      STRING_COLUMN_TYPES.include?(type_for_attribute(name).type)
    end

    private
      def _enum(enum_name, values, prefix: nil, suffix: nil, scopes: true, instance_methods: true, validate: false, **options)
        values = assert_valid_enum_definition_values(values)
        assert_valid_enum_options(options)

        name = enum_name.to_s.freeze
        mapping = build_enum_mapping(values)

        # def self.statuses() statuses end
        detect_enum_conflict!(name, name.pluralize, true)
        singleton_class.define_method(name.pluralize) { mapping.for_model(self, name) }
        _enum_mappings[name] = mapping

        # Every subclass holds its own copy of the enums, so pass the new one
        # down unless a subclass defines that name itself.
        descendants.each do |subclass|
          subclass._enum_mappings[name] = mapping unless subclass._enum_mappings.key?(name)
        end

        detect_enum_conflict!(name, name)
        detect_enum_conflict!(name, "#{name}=")

        attribute(name, **options)

        # The decorator is made Ractor-shareable by ractorize!, which refuses a
        # block whose outer variables may be reassigned: don't reassign `name`,
        # `mapping` or `validate` in this method.
        decorate_attributes([name]) do |_name, subtype|
          if subtype == ActiveModel::Type.default_value
            raise "Undeclared attribute type for enum '#{name}' in #{self.name}. Enums must be" \
              " backed by a database column or declared with an explicit type" \
              " via `attribute`."
          end

          subtype = subtype.subtype if EnumType === subtype
          deprecate_enum_array_on_string_column(name, mapping.labels) if mapping.deprecated_on?(subtype)

          enum_type = EnumType.new(name, mapping.for_type(subtype), subtype, raise_on_invalid_values: !validate)
          subtype.frozen? ? enum_type.freeze : enum_type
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
              label = label.to_s

              value_method_name = "#{prefix}#{label}#{suffix}"
              # The predicate methods are only defined when the batch is done,
              # so a conflict with the alias of an earlier label is not seen
              # by detect_enum_conflict!.
              if instance_methods && value_method_names.include?(value_method_name)
                klass.send(:raise_conflict_error, name, "#{value_method_name}?", "an instance", source: "another enum")
              end
              value_method_names << value_method_name
              define_enum_methods(code_generator, mapping, name, value_method_name, label, value, scopes, instance_methods)

              method_friendly_label = label.gsub(/[\W&&[:ascii:]]+/, "_")
              value_method_alias = "#{prefix}#{method_friendly_label}#{suffix}"

              if value_method_alias != value_method_name && !value_method_names.include?(value_method_alias)
                value_method_names << value_method_alias
                define_enum_methods(code_generator, mapping, name, value_method_alias, label, value, scopes, instance_methods)
              end
            end
          end
        end
        detect_negative_enum_conditions!(value_method_names) if scopes

        if validate
          validation_options = Hash === validate ? validate : {}
          validates_inclusion_of name, in: mapping.labels, **validation_options
        end
      end

      def inherited(base)
        base._enum_mappings = _enum_mappings.deep_dup
        super
      end

      def build_enum_mapping(values)
        if Hash === values
          return FixedMapping.new(values: values.with_indifferent_access.freeze, declared_with_array: false)
        end

        labels = values.map { |label| -label.to_s }
        positions = labels.each_with_index.to_h.with_indifferent_access.freeze

        if ActiveRecord.enum_array_uses_column_type
          ColumnTypeMapping.new(positions: positions, names: labels.index_with(&:itself).with_indifferent_access.freeze)
        else
          FixedMapping.new(values: positions, declared_with_array: true)
        end
      end

      def deprecate_enum_array_on_string_column(name, labels)
        # The decorator runs each time the attributes of this model or of a
        # subclass are built, first on the main Ractor when the schema loads,
        # so warn once per enum from there.
        return unless ActiveSupport::Ractors.main?

        @_deprecated_enum_arrays ||= Set.new
        return unless @_deprecated_enum_arrays.add?(name)

        positions = labels.each_with_index.map { |label, index| "#{label}: #{index}" }.join(", ")
        names = labels.map { |label| "#{label}: #{label.dump}" }.join(", ")
        ActiveRecord.deprecator.warn(<<~MSG.squish)
          The `#{name}` enum of #{self.name} is declared with an Array on a column
          that stores strings, so it stores the position of each value ("0", "1", ...)
          instead of its name. This behavior is deprecated and in Rails 8.3 the
          names will be stored. To opt in to the new behavior now, set
          `config.active_record.enum_array_uses_column_type = true`. To keep
          storing positions, declare the enum with a Hash: `enum :#{name}, { #{positions} }`.
          To store names now, update the stored values and declare it with a Hash
          of names: `enum :#{name}, { #{names} }`.
        MSG
      end

      # The mapping of an enum declared with a Hash, or with an Array when
      # `enum_array_uses_column_type` is disabled, which stores the positions.
      FixedMapping = Data.define(:values, :declared_with_array) do # :nodoc:
        def labels = values.keys
        def for_type(subtype) = values
        def for_model(model, name) = values
        def deprecated_on?(subtype) = declared_with_array && STRING_COLUMN_TYPES.include?(subtype.type)

        def method_key(name, label, value) = "#{name}\0#{value.inspect}"
        def predicate_source(label, value) = "attribute.type.value_for_enum_predicate(attribute) == #{value.inspect}"
        def stored_value_source(name, label, value) = value.inspect
        def stored_value(model, name, label, value) = value

        # Each subclass gets a copy of the values it can change, as it got when
        # the mapping was a Hash.
        def deep_dup = with(values: values.deep_dup)
      end

      # The mapping of an enum declared with an Array when
      # `enum_array_uses_column_type` is enabled, which stores the names on a
      # string column and the positions otherwise. The column type isn't known
      # until the schema loads, so the generated methods choose at runtime.
      ColumnTypeMapping = Data.define(:positions, :names) do # :nodoc:
        def labels = names.keys
        def for_type(subtype) = STRING_COLUMN_TYPES.include?(subtype.type) ? names : positions
        def for_model(model, name) = model.enum_stores_names?(name) ? names : positions
        def deprecated_on?(subtype) = false

        def method_key(name, label, value) = "#{name}\0#{value.inspect}\0#{label}"
        def predicate_source(label, value) = "value = attribute.type.value_for_enum_predicate(attribute);value == #{value.inspect} || value == #{label.dump}"
        def stored_value_source(name, label, value) = "self.class.enum_stores_names?(#{name.dump}) ? #{label.dump} : #{value.inspect}"
        def stored_value(model, name, label, value) = model.enum_stores_names?(name) ? label : value
      end

      class EnumMethods < Module # :nodoc:
        def initialize(klass)
          @klass = klass
        end

        private
          attr_reader :klass

          def define_enum_methods(code_generator, mapping, name, value_method_name, label, value, scopes, instance_methods)
            if instance_methods
              # Non-finite floats have no literal representation.
              compilable = !(Float === value && !value.finite?)

              # def active?
              #   attribute = @attributes[resolve_alias("status")]
              #   attribute.type.value_for_enum_predicate(attribute) == 0
              # end
              #
              # or, mapped by the column type:
              #
              # def active?
              #   attribute = @attributes[resolve_alias("status")]
              #   value = attribute.type.value_for_enum_predicate(attribute)
              #   value == 0 || value == "active"
              # end
              klass.send(:detect_enum_conflict!, name, "#{value_method_name}?")
              if compilable
                define_enum_method(code_generator, mapping, name, label, value, "?", as: "#{value_method_name}?") do |batch, method_name|
                  batch << "def #{method_name}" <<
                    "attribute = @attributes[resolve_alias(#{name.dump})]" <<
                    mapping.predicate_source(label, value) <<
                    "end"
                end
              else
                define_method("#{value_method_name}?") do
                  attribute = @attributes[resolve_alias(name)]
                  attribute.type.value_for_enum_predicate(attribute) == value
                end
              end

              # def active!() update!(status: 0) end
              #
              # or, mapped by the column type:
              #
              # def active!() update!("status" => self.class.enum_stores_names?("status") ? "active" : 0) end
              klass.send(:detect_enum_conflict!, name, "#{value_method_name}!")
              if compilable
                define_enum_method(code_generator, mapping, name, label, value, "!", as: "#{value_method_name}!") do |batch, method_name|
                  batch << "def #{method_name}" << "update!(#{name.dump} => #{mapping.stored_value_source(name, label, value)})" << "end"
                end
              else
                define_method("#{value_method_name}!") { update!(name => value) }
              end
            end

            if scopes
              # scope :active, -> { where(status: 0) }
              #
              # or, mapped by the column type:
              #
              # scope :active, -> { where("status" => model.enum_stores_names?("status") ? "active" : 0) }
              klass.send(:detect_enum_conflict!, name, value_method_name, true)
              klass.scope value_method_name, -> { where(name => mapping.stored_value(model, name, label, value)) }

              # scope :not_active, -> { where(predicate_builder["status", 0, :is_distinct_from]) }
              #
              # or, mapped by the column type:
              #
              # scope :not_active, -> do
              #   value = model.enum_stores_names?("status") ? "active" : 0
              #   where(predicate_builder["status", value, :is_distinct_from])
              # end
              klass.send(:detect_enum_conflict!, name, "not_#{value_method_name}", true)
              klass.scope "not_#{value_method_name}", -> do
                where(predicate_builder[name, mapping.stored_value(model, name, label, value), :is_distinct_from])
              end
            end
          end

          # The generated body only depends on what the key encodes, so the
          # method is shared by every model with the same enum value.
          def define_enum_method(code_generator, mapping, name, label, value, suffix, as:)
            method_name = "__temp__#{mapping.method_key(name, label, value).unpack1("h*")}#{suffix}"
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
