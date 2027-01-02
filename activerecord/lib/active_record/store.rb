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
  # Every accessor comes with the dirty tracking methods an attribute has: `key_changed?`, `key_change`, `key_was`
  # and `restore_key!`, the changes about to be saved (`will_save_change_to_key?`, `key_change_to_be_saved` and
  # `key_in_database`), and the changes made during the last save (`saved_change_to_key?`, `saved_change_to_key`
  # and `key_before_last_save`, or `key_previously_changed?`, `key_previous_change` and `key_previously_was`).
  #
  # NOTE: There is no `key_will_change!` method for accessors, use `store_will_change!` instead.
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
  # Normalizations declared with {.normalizes}[rdoc-ref:ActiveModel::Attributes::Normalization::ClassMethods#normalizes]
  # apply to the store attribute, not its accessors. To normalize values within a store,
  # declare the normalization for the store itself.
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
  # The generated methods keep the accessor's own name, dirty tracking included:
  # `volume_adjustment_changed?`, not `volumeAdjustment_changed?`.
  #
  # Normalizing store keys
  # ----------------------
  #
  # A key takes `normalizes`, applied when the accessor is written:
  #
  # ```ruby
  # class User < ActiveRecord::Base
  #   store :settings, accessors: [:email]
  #
  #   normalizes :email, with: ->(email) { email.strip.downcase }
  # end
  #
  # user = User.new(email: " CRUISE-CONTROL@EXAMPLE.COM\n")
  # user.email # => "cruise-control@example.com"
  # ```
  module Store
    extend ActiveSupport::Concern

    OPTION_NOT_GIVEN = Object.new.freeze # :nodoc:

    included do
      class << self
        attr_accessor :local_stored_attributes
      end
    end

    module ClassMethods
      def inherited(subclass) # :nodoc:
        super
        subclass.instance_variable_set(:@local_stored_attributes, nil)
      end

      def store(store_attribute, options = {})
        coder = build_column_serializer(store_attribute, options[:coder], Object, options[:yaml])
        serialize store_attribute, coder: IndifferentCoder.new(store_attribute, coder)
        store_accessor(store_attribute, options[:accessors], **options.slice(:prefix, :suffix, :key_transform)) if options.has_key? :accessors
      end

      def store_accessor(store_attribute, *keys, prefix: nil, suffix: nil, key_transform: nil)
        keys = keys.flatten

        accessor_prefix =
          case prefix
          when String, Symbol
            "#{prefix}_"
          when TrueClass
            "#{store_attribute}_"
          else
            ""
          end
        accessor_suffix =
          case suffix
          when String, Symbol
            "_#{suffix}"
          when TrueClass
            "_#{store_attribute}"
          else
            ""
          end

        mod = if const_defined?(:GeneratedStoreMethods, false)
          const_get(:GeneratedStoreMethods, false)
        else
          mod = const_set(:GeneratedStoreMethods, Module.new)
          include mod
          mod
        end

        names = []

        mod.module_eval do
          keys.each do |key|
            accessor_key = "#{accessor_prefix}#{key}#{accessor_suffix}"
            key = key_transform.call(key.to_s) if key_transform
            names << accessor_key

            define_method("#{accessor_key}=") do |value|
              write_store_attribute(store_attribute, key, self.class.type_for_accessor(accessor_key).cast(value))
            end

            define_method(accessor_key) do
              read_store_attribute(store_attribute, key)
            end

            define_method("#{accessor_key}_change") do
              change_to_store_key(store_attribute, attribute_change(store_attribute), key)
            end

            define_method("#{accessor_key}_changed?") do |**options|
              store_change_matches?(accessor_key, change_to_store_key(store_attribute, attribute_change(store_attribute), key), **options)
            end

            define_method("#{accessor_key}_was") do
              return read_store_attribute(store_attribute, key) unless attribute_changed?(store_attribute)
              store_accessor_for(store_attribute).get(attribute_was(store_attribute), key)
            end

            define_method("restore_#{accessor_key}!") do
              restore_store_attribute(store_attribute, key)
            end

            define_method("saved_change_to_#{accessor_key}") do
              change_to_store_key(store_attribute, saved_change_to_attribute(store_attribute), key)
            end

            define_method("saved_change_to_#{accessor_key}?") do |**options|
              store_change_matches?(accessor_key, change_to_store_key(store_attribute, saved_change_to_attribute(store_attribute), key), **options)
            end

            define_method("#{accessor_key}_before_last_save") do
              return unless saved_change_to_attribute?(store_attribute)
              store_accessor_for(store_attribute).get(attribute_before_last_save(store_attribute), key)
            end

            define_method("#{accessor_key}_previously_was") do
              store_accessor_for(store_attribute).get(attribute_previously_was(store_attribute), key)
            end

            define_method("#{accessor_key}_in_database") do
              # Active Record finds the row to save with `id_in_database`, and `increment!` reads the column with
              # this, so a key with the same name must not replace them, nor a column with the name of this method.
              if accessor_key == "id"
                super()
              elsif self.class.has_attribute?("#{accessor_key}_in_database")
                read_attribute("#{accessor_key}_in_database")
              elsif self.class.has_attribute?(accessor_key)
                attribute_in_database(resolve_alias(accessor_key))
              else
                public_send("#{accessor_key}_was")
              end
            end

            alias_method "will_save_change_to_#{accessor_key}?", "#{accessor_key}_changed?"
            alias_method "#{accessor_key}_change_to_be_saved", "#{accessor_key}_change"
            alias_method "#{accessor_key}_previously_changed?", "saved_change_to_#{accessor_key}?"
            alias_method "#{accessor_key}_previous_change", "saved_change_to_#{accessor_key}"
          end
        end

        unless singleton_class?
          # A key has no attribute of its own, so a `normalizes` for it rides on this.
          register_accessor_types(names.index_with { ActiveModel::Type.default_value })
        end

        # assign new store attribute and create new hash to ensure that each class in the hierarchy
        # has its own hash of stored attributes.
        self.local_stored_attributes ||= {}
        self.local_stored_attributes[store_attribute] ||= []
        self.local_stored_attributes[store_attribute] |= keys
      end

      def stored_attributes
        parent = superclass.respond_to?(:stored_attributes) ? superclass.stored_attributes : {}
        if local_stored_attributes
          parent.merge!(local_stored_attributes) { |k, a, b| a | b }
        end
        parent
      end
    end

    private
      def read_store_attribute(store_attribute, key)
        accessor = store_accessor_for(store_attribute)
        accessor.read(self, store_attribute, key)
      end

      def write_store_attribute(store_attribute, key, value)
        accessor = store_accessor_for(store_attribute)
        accessor.write(self, store_attribute, key, value)
      end

      def restore_store_attribute(store_attribute, key)
        return unless change_to_store_key(store_attribute, attribute_change(store_attribute), key)
        store_accessor_for(store_attribute).restore(self, store_attribute, key, attribute_was(store_attribute))
      end

      def change_to_store_key(store_attribute, store_change, key)
        return unless store_change
        accessor = store_accessor_for(store_attribute)
        change = store_change.map { |store| accessor.get(store, key) }
        change unless change.first == change.last
      end

      def store_change_matches?(accessor_key, change, from: OPTION_NOT_GIVEN, to: OPTION_NOT_GIVEN)
        return false unless change
        type = self.class.type_for_accessor(accessor_key)
        (OPTION_NOT_GIVEN == from || change.first == type.cast(from)) &&
          (OPTION_NOT_GIVEN == to || change.last == type.cast(to))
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

        def self.read(object, attribute, key)
          get(object.public_send(attribute), key)
        end

        def self.write(object, attribute, key, value)
          store_object = prepare(object, attribute)
          store_object[key] = value if value != store_object[key]
        end

        # Removes a key the original store didn't have, rather than writing nil.
        def self.restore(object, attribute, key, original_store)
          if original_store&.key?(key)
            write(object, attribute, key, original_store[key])
          else
            store_object = prepare(object, attribute)
            store_object.delete(key)
            object.public_send(:"#{attribute}=", nil) if original_store.nil? && store_object.empty?
          end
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

        def self.read(object, attribute, key)
          super object, attribute, key.to_s
        end

        def self.write(object, attribute, key, value)
          super object, attribute, key.to_s, value
        end

        def self.restore(object, attribute, key, original_store)
          super object, attribute, key.to_s, original_store
        end
      end

      class IndifferentHashAccessor < ActiveRecord::Store::HashAccessor # :nodoc:
        def self.get(store_object, key)
          if store_object
            IndifferentCoder.as_indifferent_hash(store_object)[key]
          end
        end

        def self.restore(object, attribute, key, original_store)
          original_store = IndifferentCoder.as_indifferent_hash(original_store) unless original_store.nil?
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

      # Reads and writes under the key form the Hash already uses, and assigns a
      # changed copy of it so the value goes through the column's coder.
      class SerializedHashAccessor < ActiveRecord::Store::HashAccessor # :nodoc:
        def self.get(store_object, key)
          if store_object.is_a?(Hash)
            store_object[key_for(store_object, key)]
          end
        end

        def self.write(object, attribute, key, value)
          store_object = prepare(object, attribute)
          key = key_for(store_object, key)

          if value != store_object[key]
            object.public_send(:"#{attribute}=", store_object.merge(key => value))
          end
        end

        def self.restore(object, attribute, key, original_store)
          store_object = prepare(object, attribute)
          original_hash = original_store.is_a?(Hash) ? original_store : {}
          current_key = key_for(store_object, key)
          original_key = key_for(original_hash, key)

          if original_hash.key?(original_key)
            store_object = store_object.except(current_key) unless current_key == original_key
            store_object = store_object.merge(original_key => original_hash[original_key])
          else
            store_object = store_object.except(current_key)
            store_object = nil if original_store.nil? && store_object.empty?
          end

          object.public_send(:"#{attribute}=", store_object)
        end

        # The column can hold a value that is not a Hash, which has no key to
        # read or write. A write replaces it, the way `store` does.
        def self.prepare(object, attribute)
          store_object = object.public_send(attribute)
          store_object.is_a?(Hash) ? store_object : {}
        end

        # Falls back to a String key, the form `store` and the structured types
        # use, when the Hash holds neither form yet.
        def self.key_for(store_object, key)
          string_key = key.to_s
          return string_key if store_object.key?(string_key)

          symbol_key = string_key.to_sym
          return symbol_key if store_object.key?(symbol_key)

          store_object.keys.first.is_a?(Symbol) ? symbol_key : string_key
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
