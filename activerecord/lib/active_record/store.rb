# frozen_string_literal: true

require "active_support/core_ext/hash/indifferent_access"

module ActiveRecord
  # Active Record \Store
  # ====================
  #
  # Store gives you a thin wrapper around serialize for the purpose of storing hashes in a single column.
  # It's like a simple key/value store baked into your record when you don't care about being able to
  # query that store outside the context of a single record.
  #
  # You can then declare accessors to this store that are then accessible just like any other attribute
  # of the model. This is very helpful for easily exposing store keys to a form or elsewhere that's
  # already built around just accessing attributes on the model.
  #
  # Every accessor comes with the same attribute methods any other attribute has: a
  # query predicate (`key?`), dirty tracking (`key_changed?`, `key_was`, `key_change`,
  # `restore_key!`), the changes made during the last save (`saved_change_to_key?`,
  # `saved_change_to_key`, `key_before_last_save`), and the changes about to be saved,
  # for use in a `before_save` callback (`will_save_change_to_key?`,
  # `key_change_to_be_saved`, `key_in_database`).
  #
  # NOTE: A key has no column of its own, so `key_will_change!` and `clear_key_change`
  # cannot affect what is saved. Use `store_will_change!` and `clear_store_change`.
  #
  # Make sure that you declare the database column used for the serialized store as a text, so there's
  # plenty of room.
  #
  # You can set custom coder to encode/decode your serialized attributes to/from different formats.
  # JSON, YAML, Marshal are supported out of the box. Generally it can be any wrapper that provides `load` and `dump`.
  #
  # NOTE: If you are using structured database data types (e.g. PostgreSQL `hstore`/`json`, MySQL 5.7+
  # `json`, or SQLite 3.38+ `json`) there is no need for the serialization provided by [.store](rdoc-ref:rdoc-ref:ClassMethods#store).
  # Simply use [.store_accessor](rdoc-ref:ClassMethods#store_accessor) instead to generate
  # the accessor methods. Be aware that these columns use a string keyed hash and do not allow access
  # using a symbol.
  #
  # NOTE: The default validations with the exception of `uniqueness` will work.
  # For example, if you want to check for `uniqueness` with `hstore` you will
  # need to use a custom validation to handle it.
  #
  # Examples:
  #
  # ```
  # class User < ActiveRecord::Base
  #   store :settings, accessors: [ :color, :homepage ], coder: JSON
  #   store :parent, accessors: [ :name ], coder: JSON, prefix: true
  #   store :spouse, accessors: [ :name ], coder: JSON, prefix: :partner
  #   store :settings, accessors: [ :two_factor_auth ], suffix: true
  #   store :settings, accessors: [ :login_retry ], suffix: :config
  # end
  #
  # u = User.create!(color: 'black', homepage: '37signals.com', parent_name: 'Mary', partner_name: 'Lily')
  # u.color                          # Accessor stored attribute
  # u.parent_name                    # Accessor stored attribute with prefix
  # u.partner_name                   # Accessor stored attribute with custom prefix
  # u.two_factor_auth_settings       # Accessor stored attribute with suffix
  # u.login_retry_config             # Accessor stored attribute with custom suffix
  # u.settings[:country] = 'Denmark' # Any attribute, even if not specified with an accessor
  #
  # # There is no difference between strings and symbols for accessing custom attributes
  # u.settings[:country]  # => 'Denmark'
  # u.settings['country'] # => 'Denmark'
  #
  # # Dirty tracking
  # u.color = 'green'
  # u.color_changed? # => true
  # u.color_was # => 'black'
  # u.color_change # => ['black', 'green']
  #
  # # Add additional accessors to an existing store through store_accessor
  # class SuperUser < User
  #   store_accessor :settings, :privileges, :servants
  #   store_accessor :parent, :birthday, prefix: true
  #   store_accessor :settings, :secret_question, suffix: :config
  # end
  # ```
  #
  # The stored attribute names can be retrieved using [.stored_attributes](rdoc-ref:rdoc-ref:ClassMethods#stored_attributes).
  #
  # ```
  # User.stored_attributes[:settings] # => [:color, :homepage, :two_factor_auth, :login_retry]
  # ```
  #
  # Overwriting default accessors
  # -----------------------------
  #
  # All stored values are automatically available through accessors on the Active Record
  # object, but sometimes you want to specialize this behavior. This can be done by overwriting
  # the default accessors (using the same name as the attribute) and calling `super`
  # to actually change things.
  #
  # ```
  # class Song < ActiveRecord::Base
  #   # Uses a stored integer to hold the volume adjustment of the song
  #   store :settings, accessors: [:volume_adjustment]
  #
  #   def volume_adjustment=(decibels)
  #     super(decibels.to_i)
  #   end
  #
  #   def volume_adjustment
  #     super.to_i
  #   end
  # end
  # ```
  #
  # Transforming store keys
  # -----------------------
  #
  # To use a different key in the stored hash than in the accessor name, pass
  # `key_transform` anything answering `call`. Every accessor the declaration
  # names has its key passed through it. For example, an accessor named
  # `volume_adjustment` can read and write a JSON key named `volumeAdjustment`:
  #
  # ```ruby
  # class Song < ActiveRecord::Base
  #   store :settings, accessors: [:volume_adjustment], coder: JSON,
  #     key_transform: ->(key) { key.camelize(:lower) }
  # end
  #
  # song = Song.new(settings: { "volumeAdjustment" => 10 })
  # song.volume_adjustment # => 10
  # song.volume_adjustment = 5
  # song.settings # => { "volumeAdjustment" => 5 }
  # ```
  #
  # `store_accessor` takes it too, which is how a store on a structured column
  # gets one, and how a subclass gives one to accessors of its own:
  #
  # ```ruby
  # store_accessor :json_options, :enable_friend_requests,
  #   key_transform: ->(key) { key.camelize(:lower) }
  # ```
  #
  # A transform applies to the keys the declaration names and no others, and is
  # passed the key rather than the accessor name: an accessor renamed by
  # `prefix` or `suffix` still has its key transformed.
  #
  # The attribute methods keep the accessor's own name, dirty tracking
  # included: `volume_adjustment_changed?`, not `volumeAdjustment_changed?`.
  module Store
    extend ActiveSupport::Concern

    included do
      class << self
        attr_accessor :local_stored_attributes
      end

      @local_store_attribute_definitions = {}
    end

    module ClassMethods
      def inherited(subclass) # :nodoc:
        super
        subclass.instance_variable_set(:@local_stored_attributes, nil)
        subclass.instance_variable_set(:@local_store_attribute_definitions, {})
      end

      def store(store_attribute, options = {})
        coder = build_column_serializer(store_attribute, options[:coder], Object, options[:yaml])
        serialize store_attribute, coder: IndifferentCoder.new(store_attribute, coder)
        store_accessor(store_attribute, options[:accessors], **options.slice(:prefix, :suffix, :key_transform)) if options.has_key? :accessors
      end

      def store_accessor(store_name, *keys, prefix: nil, suffix: nil, key_transform: nil)
        keys = keys.flatten

        accessor_prefix =
          case prefix
          when String, Symbol
            "#{prefix}_"
          when TrueClass
            "#{store_name}_"
          else
            ""
          end
        accessor_suffix =
          case suffix
          when String, Symbol
            "_#{suffix}"
          when TrueClass
            "_#{store_name}"
          else
            ""
          end

        keys.each do |key|
          accessor_name = resolve_attribute_name("#{accessor_prefix}#{key}#{accessor_suffix}")
          key = key_transform.call(key.to_s) if key_transform
          add_store_attribute_definition(accessor_name, Definition.new(resolve_attribute_name(store_name), key.to_s))
        end

        reset_default_attributes

        # assign new store attribute and create new hash to ensure that each class in the hierarchy
        # has its own hash of stored attributes.
        self.local_stored_attributes ||= {}
        self.local_stored_attributes[store_name] ||= []
        self.local_stored_attributes[store_name] |= keys
      end

      def stored_attributes
        parent = superclass.respond_to?(:stored_attributes) ? superclass.stored_attributes : {}
        if local_stored_attributes
          parent.merge!(local_stored_attributes) { |k, a, b| a | b }
        end
        parent
      end

      # A store accessor is an attribute of its own, even though its value
      # lives in the store column rather than in a column of its own. Without
      # this, a caller that asks for its type is told the model has no such
      # attribute, and falls back to treating the value as a string read
      # straight from the database.
      def type_for_attribute(attribute_name, &block) # :nodoc:
        if store_attribute_definitions.key?(resolve_attribute_name(attribute_name))
          ActiveModel::Type.default_value
        else
          super
        end
      end

      # The store accessors this class and its ancestors declare, keyed by
      # accessor name.
      def store_attribute_definitions # :nodoc:
        @store_attribute_definitions ||=
          ActiveSupport::Ractors.make_shareable(apply_store_attribute_definitions)
      end

      # A store accessor has no column of its own, so it gets no slot in the
      # attribute set and is synthesized on lookup instead. The set holds this
      # and consults it before its own slots.
      #
      # A model that declares no store accessor gets no resolver at all, so
      # the lookup the set would make costs it nothing.
      def virtual_attribute_resolver # :nodoc:
        return if store_attribute_definitions.empty?

        @virtual_attribute_resolver ||= Resolver.new(store_attribute_definitions)
      end

      def apply_store_attribute_definitions(collected = {}) # :nodoc:
        if superclass.respond_to?(:apply_store_attribute_definitions, true)
          superclass.send(:apply_store_attribute_definitions, collected)
        end

        collected.merge!(@local_store_attribute_definitions)
      end

      def make_store_attribute_definitions_shareable # :nodoc:
        if superclass.respond_to?(:make_store_attribute_definitions_shareable, true)
          superclass.send(:make_store_attribute_definitions_shareable)
        end

        @local_store_attribute_definitions = ActiveSupport::Ractors.try_make_shareable(@local_store_attribute_definitions)
        virtual_attribute_resolver
      end

      private
        def add_store_attribute_definition(name, definition)
          @local_store_attribute_definitions = { **@local_store_attribute_definitions, name => definition }
        end

        def reset_default_attributes!
          super
          @store_attribute_definitions = nil
          @virtual_attribute_resolver = nil
        end
    end

    # Builds the attribute for a store accessor on lookup. An +AttributeSet+
    # holds one of these and calls it for a name it has no slot for.
    Resolver = Data.define(:definitions) do # :nodoc:
      def call(name, attribute_set)
        definitions[name]&.build_attribute(name, attribute_set)
      end
    end

    # Describes how a store accessor maps into the store column backing it.
    Definition = Data.define(:backed_by, :key) do # :nodoc:
      def build_attribute(name, attribute_set)
        Attribute.new(name, self, attribute_set)
      end

      def read(accessor, store)
        accessor.get(store, key) unless store.nil?
      end

      # Writes into the hash the store column holds, rather than into a copy
      # of it. A store write is a change made in place, which is what a
      # serialized column's dirty tracking is built to notice.
      def write(accessor, store, value)
        accessor.set(store, key, value)
      end

      # Puts the key back the way the store column was loaded with it. A key
      # the column was loaded without is removed rather than written as nil,
      # so a restored record doesn't go on reporting the column as changed.
      def restore(accessor, store, original)
        if original.respond_to?(:key?) && original.key?(key)
          accessor.set(store, key, original[key])
        else
          store.delete(key)
        end
      end

      def accessor_for(parent)
        return parent.type.accessor if parent.type.respond_to?(:accessor)
        raise ConfigurationError, "the column '#{backed_by}' has not been configured as a store. Please make sure the column is declared serializable via 'ActiveRecord.store' or, if your database supports it, use a structured column type like hstore or json."
      end
    end

    # Virtual attribute synthesized on lookup from a `Definition`; delegates
    # reads and writes to the store column backing it.
    class Attribute < ActiveModel::Attribute # :nodoc:
      def initialize(name, definition, attribute_set)
        @definition = definition
        @attribute_set = attribute_set
        super(name, nil, ActiveModel::Type.default_value)
      end

      # Reads through to the store column every time, so there is nothing to
      # memoize. A column that was not selected has nothing to read from, and
      # raises for that column rather than for the accessor.
      def value(&block)
        store = parent
        accessor = definition.accessor_for(store)
        return definition.read(accessor, store.value) if store.initialized?
        block ? yield(definition.backed_by) : store.value!
      end

      def value!
        store = parent
        definition.read(definition.accessor_for(store), store.value!)
      end

      def value_before_type_cast
        definition.read(definition.accessor_for(parent), parent_value)
      end

      def original_value
        definition.read(definition.accessor_for(parent), parent_original_value)
      end

      def value_for_database
        type.serialize(value)
      end

      def changed?
        return false unless parent.changed?
        accessor = definition.accessor_for(parent)
        definition.read(accessor, parent_original_value) != definition.read(accessor, parent_value)
      end

      def changed_in_place?
        false
      end

      def initialized?
        true
      end

      def has_been_read?
        true
      end

      def came_from_user?
        parent.came_from_user?
      end

      def type_cast(value)
        type.cast(value)
      end

      def with_value_from_user(value)
        store = parent
        definition.write(definition.accessor_for(store), store_for_write(store), value)
        self
      end

      def with_value_from_database(_value)
        self
      end

      def with_cast_value(_value)
        self
      end

      def with_type(_type)
        self
      end

      def forgetting_assignment
        self
      end

      def restore
        store = parent
        return unless store.initialized?

        value = store.value
        return if value.nil?

        definition.restore(definition.accessor_for(store), value, parent_original_value)
      end

      def ==(other)
        other.is_a?(Store::Attribute) && name == other.name && definition == other.definition
      end
      alias eql? ==

      def hash
        [self.class, name, definition].hash
      end

      protected
        attr_reader :definition, :attribute_set

      private
        def parent
          attribute_set[definition.backed_by]
        end

        def parent_value
          parent.value
        end

        def parent_original_value
          parent.original_value
        end

        # The hash a write mutates. Replacing the attribute backing this one
        # instead would re-cast the column on the next read, round tripping the
        # whole hash through the coder on every write, and would detach a hash
        # the application is holding from the record.
        def store_for_write(store)
          unless store.initialized?
            raise ActiveModel::MissingAttributeError, "missing attribute '#{definition.backed_by}'"
          end
          store.value || begin
            # The column is NULL: give it a hash to hold before writing to it.
            attribute_set.write_from_user(definition.backed_by, {})
            parent.value
          end
        end
    end

    private
      # A store accessor has no slot of its own to put back, and writing the
      # old value would leave behind a key the store column never had.
      def restore_attribute!(attr_name)
        attr_name = attr_name.to_s
        attribute = @attributes[attr_name]
        return super unless attribute.is_a?(Attribute)

        attribute.restore if attribute_changed?(attr_name)
      end

      def read_store_attribute(store_attribute, key)
        accessor = store_accessor_for(store_attribute)
        accessor.read(self, store_attribute, key)
      end

      def write_store_attribute(store_attribute, key, value)
        accessor = store_accessor_for(store_attribute)
        accessor.write(self, store_attribute, key, value)
      end

      def store_accessor_for(store_attribute)
        type_for_attribute(store_attribute).tap do |type|
          unless type.respond_to?(:accessor)
            raise ConfigurationError, "the column '#{store_attribute}' has not been configured as a store. Please make sure the column is declared serializable via 'ActiveRecord.store' or, if your database supports it, use a structured column type like hstore or json."
          end
        end.accessor
      end

      class HashAccessor # :nodoc:
        def self.get(store_object, key)
          if store_object
            store_object[key]
          end
        end

        # The counterpart of `get`, for a caller that already holds the store
        # hash and writes into it rather than through the record.
        def self.set(store_object, key, value)
          store_object[key] = value if value != store_object[key]
        end

        def self.read(object, attribute, key)
          get(object.public_send(attribute), key)
        end

        def self.write(object, attribute, key, value)
          store_object = prepare(object, attribute)
          store_object[key] = value if value != store_object[key]
        end

        def self.prepare(object, attribute)
          store_object = object.public_send(attribute)

          if store_object.nil?
            store_object = {}
            object.public_send(:"#{attribute}=", store_object)
          end

          store_object
        end
      end

      class StringKeyedHashAccessor < HashAccessor # :nodoc:
        def self.get(store_object, key)
          super store_object, key.to_s
        end

        def self.set(store_object, key, value)
          super store_object, key.to_s, value
        end

        def self.read(object, attribute, key)
          super object, attribute, key.to_s
        end

        def self.write(object, attribute, key, value)
          super object, attribute, key.to_s, value
        end
      end

      class IndifferentHashAccessor < ActiveRecord::Store::HashAccessor # :nodoc:
        def self.get(store_object, key)
          if store_object
            IndifferentCoder.as_indifferent_hash(store_object)[key]
          end
        end

        # A store the coder did not build indifferently can hold the key
        # spelled either way. Reads find it either way, so a write goes to the
        # spelling already there rather than adding the other one beside it.
        def self.set(store_object, key, value)
          unless store_object.is_a?(ActiveSupport::HashWithIndifferentAccess)
            key = key.to_sym if store_object.key?(key.to_sym)
          end
          super
        end

        def self.prepare(object, attribute)
          store_object = object.public_send(attribute)

          unless store_object.is_a?(ActiveSupport::HashWithIndifferentAccess)
            store_object = IndifferentCoder.as_indifferent_hash(store_object)
            object.public_send :"#{attribute}=", store_object
          end

          store_object
        end
      end

      class IndifferentCoder # :nodoc:
        def initialize(attr_name, coder_or_class_name)
          @coder =
            if coder_or_class_name.respond_to?(:load) && coder_or_class_name.respond_to?(:dump)
              coder_or_class_name
            else
              ActiveRecord::Coders::YAMLColumn.new(attr_name, coder_or_class_name || Object)
            end
        end

        def dump(obj)
          @coder.dump as_regular_hash(obj)
        end

        def load(yaml)
          self.class.as_indifferent_hash(@coder.load(yaml || ""))
        end

        def self.as_indifferent_hash(obj)
          case obj
          when ActiveSupport::HashWithIndifferentAccess
            obj
          when Hash
            obj.with_indifferent_access
          else
            ActiveSupport::HashWithIndifferentAccess.new
          end
        end

        private
          def as_regular_hash(obj)
            obj.respond_to?(:to_hash) ? obj.to_hash : {}
          end
      end
  end
end
