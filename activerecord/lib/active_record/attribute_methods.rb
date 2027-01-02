# frozen_string_literal: true

require "active_support/core_ext/enumerable"

module ActiveRecord
  # Active Record Attribute Methods
  # ===============================
  module AttributeMethods
    extend ActiveSupport::Concern
    include ActiveModel::AttributeMethods

    included do
      initialize_generated_modules
      include Read
      include Write
      include BeforeTypeCast
      include Query
      include PrimaryKey
      include TimeZoneConversion
      include Dirty
      include Serialization
    end

    # This gets overridden on models that use attribute aliases.
    # Internal, don't call it!
    def resolve_alias(attr_name) # :nodoc:
      attr_name
    end

    # Included by +alias_attribute+, so only models with aliases pay for the lookup.
    module AliasResolution # :nodoc:
      def resolve_alias(attr_name)
        self.class.attribute_aliases[attr_name] || attr_name
      end
    end

    RESTRICTED_CLASS_METHODS = %w(private public protected allocate new name superclass).freeze

    class GeneratedAttributeMethods < Module # :nodoc:
      LOCK = Monitor.new
    end

    class << self
      def dangerous_attribute_methods # :nodoc:
        @dangerous_attribute_methods ||= (
          Base.instance_methods +
          Base.private_instance_methods -
          Base.superclass.instance_methods -
          Base.superclass.private_instance_methods +
          %i[__id__ dup freeze frozen? hash class clone]
        ).map { |m| -m.to_s }.to_set.freeze
      end
    end

    module ClassMethods
      def initialize_generated_modules # :nodoc:
        @generated_attribute_methods = const_set(:GeneratedAttributeMethods, GeneratedAttributeMethods.new)
        private_constant :GeneratedAttributeMethods
        @attribute_methods_generated = false
        @attribute_methods_expired = false
        @alias_attributes_mass_generated = false
        include @generated_attribute_methods

        super
      end

      # Allows you to make aliases for attributes.
      #
      # ```
      # class Person < ActiveRecord::Base
      #   alias_attribute :nickname, :name
      # end
      #
      # person = Person.create(name: 'Bob')
      # person.name     # => "Bob"
      # person.nickname # => "Bob"
      # ```
      #
      # The alias can also be used for querying:
      #
      # ```
      # Person.where(nickname: "Bob")
      # # SELECT "people".* FROM "people" WHERE "people"."name" = "Bob"
      # ```
      #: (Symbol | String, Symbol | String) -> void
      def alias_attribute(new_name, old_name)
        super

        include AliasResolution unless include?(AliasResolution)

        if abstract_class?
          # Models that already generated their aliases need this one too.
          descendants.each do |klass|
            if klass.alias_attributes_mass_generated? && klass.abstract_ancestors.include?(self)
              klass.generate_inherited_alias_attribute(new_name, old_name)
            end
          end
        elsif @alias_attributes_mass_generated
          generate_alias_attribute(new_name, old_name)
        end
      end

      def eagerly_generate_alias_attribute_methods(_new_name, _old_name) # :nodoc:
        # alias attributes in Active Record are lazily generated
      end

      def generate_alias_attribute_methods(code_generator, new_name, old_name) # :nodoc:
        attribute_method_patterns.each do |pattern|
          alias_attribute_method_definition(code_generator, pattern, new_name, old_name)
        end
      end

      def alias_attribute_method_definition(code_generator, pattern, new_name, old_name) # :nodoc:
        old_name = old_name.to_s

        if !abstract_class? && !has_attribute?(old_name)
          raise ArgumentError, "#{self.name} model aliases `#{old_name}`, but `#{old_name}` is not an attribute. " \
            "Use `alias_method :#{new_name}, :#{old_name}` or define the method manually."
        else
          define_attribute_method_pattern(pattern, old_name, owner: code_generator, as: new_name, override: true)
        end
      end

      def attribute_methods_generated? # :nodoc:
        @attribute_methods_generated
      end

      # Generates all the attribute related methods for columns in the database
      # accessors, mutators and query methods.
      def define_attribute_methods # :nodoc:
        return false if @attribute_methods_generated
        # Other Ractors can't take the lock or set the state below, so they have the main one define the methods.
        return ActiveSupport::Ractors.on_main(self) { define_attribute_methods } unless ActiveSupport::Ractors.main?

        # Use a mutex; we don't want two threads simultaneously trying to define
        # attribute methods.
        GeneratedAttributeMethods::LOCK.synchronize do
          return false if @attribute_methods_generated

          superclass.define_attribute_methods unless base_class?

          unless abstract_class?
            load_schema

            # Existing records retain their layout. Once layouts differ,
            # keep generating attribute methods by name even if the layout
            # changes back.
            unless @attribute_method_layout == false
              indexes = attributes_builder.indexes
              if @attribute_method_layout && @attribute_method_layout != indexes
                # Expired methods are still called, so they can't keep reading by slot.
                switch_to_attribute_methods_by_name
              else
                @attribute_method_layout = indexes
              end
            end
            switch_incompatible_ancestors_to_attribute_methods_by_name
            # Also when this model generates by name, since its ancestors'
            # methods generated by slot read it. After they switched, so
            # they don't read the new names at their old slots meanwhile.
            @attribute_names_by_slot = attributes_builder.names
          end

          replace_expired_attribute_methods do
            unless abstract_class?
              super(attribute_names - attribute_names_with_inherited_methods)
              define_id_value if _has_attribute?("id") && !_has_attribute?("id_value")
            end

            generate_alias_attributes
          end

          @attribute_methods_generated = true
        end

        true
      end

      # Generated readers read by slot, and an abstract class has no slots,
      # so the aliases declared on abstract classes are generated in each
      # model that inherits them instead.
      #: () -> void
      def generate_alias_attributes # :nodoc:
        superclass.generate_alias_attributes unless superclass == Base

        return if @alias_attributes_mass_generated || abstract_class?

        ActiveSupport::CodeGenerator.batch(generated_attribute_methods, __FILE__, __LINE__) do |code_generator|
          abstract_ancestors.reverse_each do |klass|
            klass.aliases_by_attribute_name.each do |old_name, new_names|
              # Abstract classes are shared between models, so not every
              # model has every attribute an abstract class aliases.
              next unless has_attribute?(old_name)

              new_names.each do |new_name|
                generate_alias_attribute_methods(code_generator, new_name, old_name)
              end
            end
          end

          aliases_by_attribute_name.each do |old_name, new_names|
            new_names.each do |new_name|
              generate_alias_attribute_methods(code_generator, new_name, old_name)
            end
          end
        end

        @alias_attributes_mass_generated = true
      end

      #: () -> bool?
      def alias_attributes_mass_generated? # :nodoc:
        @alias_attributes_mass_generated
      end

      # The abstract classes between this class and its closest ancestor that
      # isn't abstract, closest first. Their aliases are generated here.
      #: () -> Array[singleton(ActiveRecord::Base)]
      def abstract_ancestors # :nodoc:
        ancestors = []
        klass = superclass
        while klass != Base && klass.abstract_class?
          ancestors << klass
          klass = klass.superclass
        end
        ancestors
      end

      #: (Symbol | String, Symbol | String) -> void
      def generate_inherited_alias_attribute(new_name, old_name) # :nodoc:
        generate_alias_attribute(new_name, old_name) if has_attribute?(old_name)
      end

      def undefine_attribute_methods # :nodoc:
        GeneratedAttributeMethods::LOCK.synchronize do
          if @attribute_methods_generated || @attribute_methods_expired
            # Removed rather than undefined, so the methods an STI subclass
            # doesn't generate again fall through to its parent's.
            @generated_attribute_methods.module_eval do
              remove_method(*instance_methods(false))
            end
            @names_with_slot_methods = nil
          end
          @attribute_methods_generated = false
          @attribute_methods_expired = false
          @alias_attributes_mass_generated = false

          subclasses.each do |subclass|
            subclass.undefine_attribute_methods unless subclass.base_class?
          end
        end
      end

      # Has the attribute methods generated again when they're next needed,
      # and keeps them until then for the records that are already loaded.
      #: () -> void
      def expire_attribute_methods # :nodoc:
        GeneratedAttributeMethods::LOCK.synchronize do
          @attribute_methods_expired ||= @attribute_methods_generated
          @attribute_methods_generated = false
          @alias_attributes_mass_generated = false

          subclasses.each(&:expire_attribute_methods)
        end
      end

      # For changes that the records already loaded must see too. Without a
      # table, the methods stay expired until it exists.
      #: () -> void
      def regenerate_attribute_methods # :nodoc:
        expire_attribute_methods
        [self, *descendants].each do |model|
          next unless model.attribute_methods_expired?

          model.define_attribute_methods if model.abstract_class? || model.table_exists?
        end
      end

      def attribute_methods_expired? # :nodoc:
        @attribute_methods_expired
      end

      #: () -> (Hash[String, Integer] | false | nil)
      def attribute_method_layout # :nodoc:
        @attribute_method_layout
      end

      # Attribute methods generated by slot look the attribute's name up here.
      #: () -> Array[String?]?
      def attribute_names_by_slot # :nodoc:
        @attribute_names_by_slot
      end

      #: (Hash[String, Integer]) -> bool
      def attribute_methods_compatible_with?(indexes) # :nodoc:
        layout = @attribute_method_layout
        layout == false || (layout.is_a?(Hash) && layout.all? { |name, slot| indexes[name] == slot })
      end

      def switch_to_attribute_methods_by_name # :nodoc:
        GeneratedAttributeMethods::LOCK.synchronize do
          layout, @attribute_method_layout = @attribute_method_layout, false
          redefine_slot_methods_by_name(layout) if layout && @names_with_slot_methods
          @names_with_slot_methods = nil
        end
      end

      def register_accessor_types(types) # :nodoc:
        # These accessors aren't generated for an attribute, so check here that they don't replace a method like #save.
        types.keys.product(["", "=", "?"]) do |key, suffix|
          raise_dangerous_attribute_error("#{key}#{suffix}") if dangerous_attribute_method?("#{key}#{suffix}")
        end
        super
      end

      def apply_pending_attribute_modifications(attributes) # :nodoc:
        # Checked before `super`, where `attributes` still holds the table's columns alone: a
        # declaration a key shadows is written next to it, while a column it shadows is not.
        registered_accessor_types.each_key do |name|
          if attributes.key?(name) && normalized_attributes.include?(name.to_sym)
            raise ConfigurationError, "`normalizes :#{name}` in #{self} applies to the accessor of that name, not the #{name} column it shadows. Rename one of them."
          end
        end
        super
      end

      # Raises an ActiveRecord::DangerousAttributeError exception when an
      # \Active \Record method is defined in the model, otherwise `false`.
      #
      # ```
      # class Person < ActiveRecord::Base
      #   def save
      #     'already defined by Active Record'
      #   end
      # end
      #
      # Person.instance_method_already_implemented?(:save)
      # # => ActiveRecord::DangerousAttributeError: save is defined by Active Record. Check to make sure that you don't have an attribute or method with the same name.
      #
      # Person.instance_method_already_implemented?(:name)
      # # => false
      # ```
      def instance_method_already_implemented?(method_name)
        raise_dangerous_attribute_error(method_name) if dangerous_attribute_method?(method_name)

        if superclass == Base
          super
        else
          # If ThisClass < ... < SomeSuperClass < ... < Base and SomeSuperClass
          # defines its own attribute method, then we don't want to override that.
          defined = method_defined_within?(method_name, superclass, Base) &&
            ! superclass.instance_method(method_name).owner.is_a?(GeneratedAttributeMethods)
          defined || super
        end
      end

      # A method name is 'dangerous' if it is already (re)defined by Active Record, but
      # not by any ancestors. (So 'puts' is not dangerous but 'save' is.)
      def dangerous_attribute_method?(name) # :nodoc:
        ::ActiveRecord::AttributeMethods.dangerous_attribute_methods.include?(name.to_s)
      end

      def method_defined_within?(name, klass, superklass = klass.superclass) # :nodoc:
        if klass.method_defined?(name) || klass.private_method_defined?(name)
          if superklass.method_defined?(name) || superklass.private_method_defined?(name)
            klass.instance_method(name).owner != superklass.instance_method(name).owner
          else
            true
          end
        else
          false
        end
      end

      # A class method is 'dangerous' if it is already (re)defined by Active Record, but
      # not by any ancestors. (So 'puts' is not dangerous but 'new' is.)
      #
      #: (Symbol | String) -> bool
      def dangerous_class_method?(method_name)
        return true if RESTRICTED_CLASS_METHODS.include?(method_name.to_s)

        if Base.respond_to?(method_name, true)
          if Object.respond_to?(method_name, true)
            Base.method(method_name).owner != Object.method(method_name).owner
          else
            true
          end
        else
          false
        end
      end

      # Returns `true` if `attribute` is an attribute method and table exists,
      # `false` otherwise.
      #
      # ```
      # class Person < ActiveRecord::Base
      # end
      #
      # Person.attribute_method?('name')   # => true
      # Person.attribute_method?(:age=)    # => true
      # Person.attribute_method?(:nothing) # => false
      # ```
      def attribute_method?(attribute)
        super || (table_exists? && column_names.include?(attribute.to_s.delete_suffix("=")))
      end

      # Returns an array of column names as strings if it's not an abstract class and
      # table exists. Otherwise it returns an empty array.
      #
      # ```
      # class Person < ActiveRecord::Base
      # end
      #
      # Person.attribute_names
      # # => ["id", "created_at", "updated_at", "name", "age"]
      # ```
      #: () -> Array[String]
      def attribute_names
        @attribute_names ||= if !abstract_class? && table_exists?
          attribute_types.keys
        else
          []
        end.freeze
      end

      # Returns `true` if the given attribute exists, otherwise `false`.
      #
      # ```
      # class Person < ActiveRecord::Base
      #   alias_attribute :new_name, :name
      # end
      #
      # Person.has_attribute?('name')     # => true
      # Person.has_attribute?('new_name') # => true
      # Person.has_attribute?(:age)       # => true
      # Person.has_attribute?(:nothing)   # => false
      # ```
      #
      #: (Symbol | String) -> bool
      def has_attribute?(attr_name)
        attr_name = attr_name.to_s
        attr_name = attribute_aliases[attr_name] || attr_name
        attribute_types.key?(attr_name)
      end

      def _has_attribute?(attr_name) # :nodoc:
        attribute_types.key?(attr_name)
      end

      private
        # Generates the methods in a module of their own, then redefines the
        # expired ones with them, so other threads can keep calling them.
        #: () { () -> void } -> void
        def replace_expired_attribute_methods
          return yield unless @attribute_methods_expired

          expired_methods = @generated_attribute_methods
          begin
            new_methods = @generated_attribute_methods = GeneratedAttributeMethods.new
            yield
          ensure
            @generated_attribute_methods = expired_methods
          end

          names = new_methods.instance_methods(false)
          expired_methods.module_eval do
            names.each { |name| define_method(name, new_methods.instance_method(name)) }
            remove_method(*(instance_methods(false) - names))
          end
          @attribute_methods_expired = false
        end

        def raise_dangerous_attribute_error(method_name)
          raise DangerousAttributeError, "#{method_name} is defined by Active Record. Check to make sure that you don't have an attribute or method with the same name."
        end

        def inherited(child_class)
          super
          child_class.initialize_generated_modules
          child_class.class_eval do
            @alias_attributes_mass_generated = false
            @attribute_names = nil
          end
        end

        def define_attribute_method_proxy(pattern, attr_name, owner:, as:)
          slot = attribute_slot(attr_name)

          if slot && in_attribute_method_layout?(attr_name, slot) && compilable_by_slot?(pattern)
            define_attribute_method_by_slot(pattern, slot, owner: owner, as: as)
          else
            super
          end
        end

        #: (String) -> Integer?
        def attribute_slot(name)
          attributes_builder.indexes[name] if schema_loaded?
        end

        #: (String, Integer) -> bool
        def in_attribute_method_layout?(name, slot)
          # Methods generated one at a time before the rest are by name, as
          # the model has no layout to switch them from yet.
          @attribute_method_layout && @attribute_method_layout[name] == slot
        end

        def compilable_by_slot?(pattern)
          ActiveModel::AttributeMethods::NAME_COMPILABLE_REGEXP.match?(pattern.method_name("_slot_0")) &&
            ActiveModel::AttributeMethods::CALL_COMPILABLE_REGEXP.match?(pattern.proxy_target)
        end

        def define_attribute_method_by_slot(pattern, slot, owner:, as:)
          # Compiled once per slot and shared by every model, so the
          # attribute's name is looked up when it's called.
          method_name = pattern.method_name("_slot_#{slot}")
          target = pattern.proxy_target
          parameters = pattern.parameters
          args = "self.class.attribute_names_by_slot[#{slot}]"
          args += ", #{parameters}" if parameters

          owner.define_cached_method(method_name, namespace: [:active_record_slot, target, parameters].freeze, as: pattern.method_name(as)) do |batch|
            batch << "def #{method_name}(#{parameters || ""})" << "self.#{target}(#{args})" << "end"
          end
          remember_slot_methods_to_switch_by_name_later(as)
        end

        #: (String) -> void
        def remember_slot_methods_to_switch_by_name_later(name)
          # By name rather than by method, which takes far less memory.
          (@names_with_slot_methods ||= Set.new) << name
        end

        # Composite primary key models get a real alias. Other models get a
        # plain reader and writer, so they don't take the alias resolution
        # slow path, and an entry in +attribute_aliases+ so that queries such
        # as +where(id_value: ...)+ still resolve to the +id+ column.
        def define_id_value
          if composite_primary_key?
            alias_attribute :id_value, :id
          else
            target = attribute_alias("id_value")
            return unless target.nil? || target == "id"

            ActiveSupport::CodeGenerator.batch(generated_attribute_methods, __FILE__, __LINE__) do |owner|
              define_method_attribute("id", owner: owner, as: "id_value")
              send(:"define_method_attribute=", "id", owner: owner, as: "id_value")
            end
            self.attribute_aliases = attribute_aliases.merge("id_value" => "id").freeze unless target
          end
        end

        def switch_incompatible_ancestors_to_attribute_methods_by_name
          # An override in an ancestor that calls super reaches the
          # ancestor's attribute methods on this model's records.
          indexes = attributes_builder.indexes
          concrete_ancestors.each do |ancestor|
            ancestor.switch_to_attribute_methods_by_name unless ancestor.attribute_methods_compatible_with?(indexes)
          end
        end

        #: () -> Array[singleton(ActiveRecord::Base)]
        def concrete_ancestors
          ancestors = []
          klass = superclass
          while klass < Base
            ancestors << klass unless klass.abstract_class?
            klass = klass.superclass
          end
          ancestors
        end

        def redefine_slot_methods_by_name(layout)
          # Redefined rather than removed, so subclasses and other threads
          # keep calling them meanwhile. The layout is false by now, so
          # define_attribute_method_proxy defines them by name.
          names = layout.invert
          ActiveSupport::CodeGenerator.batch(generated_attribute_methods, __FILE__, __LINE__) do |owner|
            @names_with_slot_methods.each do |method_name|
              attribute_method_patterns.each do |pattern|
                if pattern.equal?(ActiveModel::AttributeMethods::ClassMethods::AttributeMethodPattern::BASE)
                  if name = names[slot_read_by(method_name)]
                    define_attribute_reader_by_name(name, owner: owner, as: method_name)
                  end
                elsif name = names[slot_called_by(pattern, method_name)]
                  define_attribute_method_pattern(pattern, name, owner: owner, as: method_name, override: true)
                end
              end
            end
          end
        end

        #: (String) -> Integer?
        def slot_read_by(method_name)
          slot_of(method_name) { |original_name| original_name.delete_prefix("_read_attribute_") }
        end

        #: (untyped, String) -> Integer?
        def slot_called_by(pattern, name)
          slot_of(pattern.method_name(name)) do |original_name|
            pattern.matched_attribute_name(original_name)&.delete_prefix("_slot_")
          end
        end

        #: (String) { (String) -> String? } -> Integer?
        def slot_of(method_name)
          return unless generated_attribute_methods.method_defined?(method_name, false)

          slot = yield generated_attribute_methods.instance_method(method_name).original_name.to_s
          Integer(slot, exception: false)
        end

        #: (Symbol | String, Symbol | String) -> void
        def generate_alias_attribute(new_name, old_name)
          # Under the lock, so it isn't generated by slot while the model
          # switches to attribute methods by name.
          GeneratedAttributeMethods::LOCK.synchronize do
            ActiveSupport::CodeGenerator.batch(generated_attribute_methods, __FILE__, __LINE__) do |code_generator|
              generate_alias_attribute_methods(code_generator, new_name, old_name)
            end
          end
        end

        #: () -> Array[String]
        def attribute_names_with_inherited_methods
          return [] if base_class?

          parent = superclass
          return [] if parent.abstract_class? || !parent.attribute_methods_generated?
          return [] unless parent.attribute_method_patterns.equal?(attribute_method_patterns)

          attribute_names.select { |name| same_attribute_methods_as?(parent, name) }
        end

        #: (singleton(ActiveRecord::Base), String) -> bool
        def same_attribute_methods_as?(parent, name)
          layout = @attribute_method_layout
          parent_layout = parent.attribute_method_layout

          if layout && parent_layout
            slot = layout[name]
            !slot.nil? && parent_layout[name] == slot
          else
            layout == false && parent_layout == false && parent._has_attribute?(name)
          end
        end
    end

    # A Person object with a name attribute can ask `person.respond_to?(:name)`,
    # `person.respond_to?(:name=)`, and `person.respond_to?(:name?)`
    # which will all return `true`. It also defines the attribute methods if they have
    # not been generated.
    #
    # ```
    # class Person < ActiveRecord::Base
    # end
    #
    # person = Person.new
    # person.respond_to?(:name)    # => true
    # person.respond_to?(:name=)   # => true
    # person.respond_to?(:name?)   # => true
    # person.respond_to?('age')    # => true
    # person.respond_to?('age=')   # => true
    # person.respond_to?('age?')   # => true
    # person.respond_to?(:nothing) # => false
    # ```
    def respond_to?(name, include_private = false)
      return false unless super

      # If the result is true then check for the select case.
      # For queries selecting a subset of columns, return false for unselected columns.
      if @attributes
        name = name.name if name.is_a?(Symbol)
        return _has_attribute?(name) if self.class.columns_hash.key?(name)
      end

      true
    end

    # Returns `true` if the given attribute is in the attributes hash, otherwise `false`.
    #
    # ```
    # class Person < ActiveRecord::Base
    #   alias_attribute :new_name, :name
    # end
    #
    # person = Person.new
    # person.has_attribute?(:name)     # => true
    # person.has_attribute?(:new_name) # => true
    # person.has_attribute?('age')     # => true
    # person.has_attribute?(:nothing)  # => false
    # ```
    #
    #: (Symbol | String) -> bool
    def has_attribute?(attr_name)
      attr_name = resolve_alias(attr_name.to_s)
      @attributes.key?(attr_name)
    end

    def _has_attribute?(attr_name) # :nodoc:
      @attributes.key?(attr_name)
    end

    # Returns an array of names for the attributes available on this object.
    #
    # ```
    # class Person < ActiveRecord::Base
    # end
    #
    # person = Person.new
    # person.attribute_names
    # # => ["id", "created_at", "updated_at", "name", "age"]
    # ```
    #
    #: () -> Array[String]
    def attribute_names
      @attributes.keys
    end

    # Returns a hash of all the attributes with their names as keys and the values of the attributes as values.
    #
    # ```
    # class Person < ActiveRecord::Base
    # end
    #
    # person = Person.create(name: 'Francesco', age: 22)
    # person.attributes
    # # => {"id"=>3, "created_at"=>Sun, 21 Oct 2012 04:53:04, "updated_at"=>Sun, 21 Oct 2012 04:53:04, "name"=>"Francesco", "age"=>22}
    # ```
    #
    #: () -> Hash[String, top]
    def attributes
      @attributes.to_hash
    end

    # Returns an `#inspect`-like string for the value of the
    # attribute `attr_name`. String attributes are truncated up to 50
    # characters. Other attributes return the value of `#inspect`
    # without modification.
    #
    # ```
    # person = Person.create!(name: 'David Heinemeier Hansson ' * 3)
    #
    # person.attribute_for_inspect(:name)
    # # => "\"David Heinemeier Hansson David Heinemeier Hansson ...\""
    #
    # person.attribute_for_inspect(:created_at)
    # # => "\"2012-10-22 00:15:07.000000000 +0000\""
    #
    # person.attribute_for_inspect(:tag_ids)
    # # => "[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11]"
    # ```
    #
    #: (String | Symbol) -> String
    def attribute_for_inspect(attr_name)
      attr_name = attr_name.to_s
      attr_name = self.class.attribute_aliases[attr_name] || attr_name
      value = _read_attribute(attr_name)
      format_for_inspect(attr_name, value)
    end

    # Returns `true` if the specified `attribute` has been set by the user or by a
    # database load and is neither `nil` nor `empty?` (the latter only applies
    # to objects that respond to `empty?`, most notably Strings). Otherwise, `false`.
    # Note that it always returns `true` with boolean attributes.
    #
    # ```
    # class Task < ActiveRecord::Base
    # end
    #
    # task = Task.new(title: '', is_done: false)
    # task.attribute_present?(:title)   # => false
    # task.attribute_present?(:is_done) # => true
    # task.title = 'Buy milk'
    # task.is_done = true
    # task.attribute_present?(:title)   # => true
    # task.attribute_present?(:is_done) # => true
    # ```
    #
    #: (Symbol | String) -> bool
    def attribute_present?(attr_name)
      value = read_attribute(attr_name)
      !value.nil? && !(value.respond_to?(:empty?) && value.empty?)
    end

    # Returns the value of the attribute identified by `attr_name` after it has
    # been type cast. (For information about specific type casting behavior, see
    # the types under ActiveModel::Type.)
    #
    # ```
    # class Person < ActiveRecord::Base
    #   belongs_to :organization
    # end
    #
    # person = Person.new(name: "Francesco", date_of_birth: "2004-12-12")
    # person[:name]            # => "Francesco"
    # person[:date_of_birth]   # => Date.new(2004, 12, 12)
    # person[:organization_id] # => nil
    # ```
    #
    # Raises ActiveModel::MissingAttributeError if the attribute is missing.
    # Note, however, that the `id` attribute will never be considered missing.
    #
    # ```
    # person = Person.select(:name).first
    # person[:name]            # => "Francesco"
    # person[:date_of_birth]   # => ActiveModel::MissingAttributeError: missing attribute 'date_of_birth' for Person
    # person[:organization_id] # => ActiveModel::MissingAttributeError: missing attribute 'organization_id' for Person
    # person[:id]              # => nil
    # ```
    #
    #: (String | Symbol) -> top
    def [](attr_name)
      read_attribute(attr_name) { |n| missing_attribute(n, caller) }
    end

    # Updates the attribute identified by `attr_name` using the specified
    # `value`. The attribute value will be type cast upon being read.
    #
    # ```
    # class Person < ActiveRecord::Base
    # end
    #
    # person = Person.new
    # person[:date_of_birth] = "2004-12-12"
    # person[:date_of_birth] # => Date.new(2004, 12, 12)
    # ```
    def []=(attr_name, value)
      write_attribute(attr_name, value)
    end

    # Returns the name of all database fields which have been read from this
    # model. This can be useful in development mode to determine which fields
    # need to be selected. For performance critical pages, selecting only the
    # required fields can be an easy performance win (assuming you aren't using
    # all of the fields on the model).
    #
    # For example:
    #
    # ```
    # class PostsController < ActionController::Base
    #   after_action :print_accessed_fields, only: :index
    #
    #   def index
    #     @posts = Post.all
    #   end
    #
    #   private
    #     def print_accessed_fields
    #       p @posts.first.accessed_fields
    #     end
    # end
    # ```
    #
    # Which allows you to quickly change your code to:
    #
    # ```
    # class PostsController < ActionController::Base
    #   def index
    #     @posts = Post.select(:id, :title, :author_id, :updated_at)
    #   end
    # end
    # ```
    #
    #: () -> Array[String]
    def accessed_fields
      @attributes.accessed
    end

    private
      def attribute_method?(attr_name)
        @attributes&.key?(attr_name)
      end

      def attributes_with_values(attribute_names)
        attribute_names.index_with { |name| @attributes[name] }
      end

      # Filters the primary keys, readonly attributes and virtual columns from the attribute names.
      def attributes_for_update(attribute_names)
        attribute_names &= self.class.column_names
        attribute_names.delete_if do |name|
          self.class.readonly_attribute?(name) ||
            self.class.counter_cache_column?(name) ||
            column_for_attribute(name).virtual?
        end
      end

      # Filters out the virtual columns and also primary keys, from the attribute names, when the primary
      # key is to be generated (e.g. the id attribute has no value).
      def attributes_for_create(attribute_names)
        attribute_names &= self.class.column_names
        attribute_names.delete_if do |name|
          (pk_attribute?(name) && id.nil?) ||
            column_for_attribute(name).virtual?
        end
      end

      def format_for_inspect(name, value)
        if value.nil?
          value.inspect
        else
          inspected_value = if value.is_a?(String) && value.length > 50
            "#{value[0, 50]}...".inspect
          elsif value.is_a?(Date) || value.is_a?(Time)
            %("#{value.to_fs(:inspect)}")
          else
            value.inspect
          end

          inspection_filter.filter_param(name, inspected_value)
        end
      end

      def pk_attribute?(name)
        name == @primary_key
      end
  end
end
