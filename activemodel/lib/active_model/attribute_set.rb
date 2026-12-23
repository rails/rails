# frozen_string_literal: true

require "active_support/core_ext/enumerable"
require "active_support/core_ext/object/deep_dup"
require "active_model/attribute_set/builder"
require "active_model/attribute_set/yaml_encoder"

module ActiveModel
  # +attributes+ is an IndexedRow of Attribute objects.
  class ReadOnlyAttributeSet # :nodoc:
    delegate :each_value, :fetch, :except, :indexes, to: :attributes

    def initialize(attributes)
      @attributes = attributes
      raise ArgumentError, "all attributes should be initialized" unless all_initialized?
      freeze
    end

    def [](name)
      @attributes[name] || default_attribute(name)
    end

    def cast_types
      attributes.transform_values(&:type)
    end

    def keys
      attributes.keys
    end

    def key?(name)
      attributes.key?(name)
    end
    alias :include? :key?

    def values
      attributes.values
    end

    #: () -> ActiveModel::AttributeSet
    def writable
      AttributeSet.new(attributes.transform_row(&:dup))
    end

    def to_hash
      keys.index_with { |name| self[name].value }
    end

    alias :to_h :to_hash

    #: () { (ActiveModel::Attribute) -> ActiveModel::Attribute } -> instance
    def map(&block)
      new_attributes = attributes.transform_row(&block)
      self.class.new(new_attributes)
    end

    #: () -> instance
    def deep_dup
      self.class.new(attributes.transform_row(&:deep_dup))
    end

    def ==(other)
      other.class == self.class && attributes == other.attributes
    end

    def read_only?
      true
    end

    def unchanged_since_load? # :nodoc:
      false
    end

    attr_reader :attributes

    private
      def all_initialized?
        attributes.values.all? { |v| v.initialized? }
      end

      def default_attribute(name)
        Attribute.null(name)
      end
  end

  # +attributes+ is an IndexedRow::Mutable of Attribute objects.
  class AttributeSet # :nodoc:
    delegate :each_value, :fetch, :except, to: :attributes

    def initialize(attributes)
      @attributes = attributes
    end

    #: () -> (Hash[String, Integer] | ActiveModel::IndexedRow::ExtendedIndexes)
    def indexes
      attributes.indexes
    end

    def read_only
      attributes.values.each(&:freeze)
      attributes.freeze
      ReadOnlyAttributeSet.new(attributes)
    end

    #: (String) -> ActiveModel::Attribute
    def [](name)
      lookup(name) || default_attribute(name)
    end

    #: (String, ActiveModel::Attribute) -> ActiveModel::Attribute
    def []=(name, value)
      store(name, value)
    end

    def cast_types
      attributes.transform_values(&:type)
    end

    def values_before_type_cast
      attributes.transform_values(&:value_before_type_cast)
    end

    def values_for_database
      attributes.transform_values(&:value_for_database)
    end

    def to_hash
      hash = {}
      attributes.each_pair { |name, attribute| hash[name] = attribute.value if attribute.initialized? }
      hash
    end
    alias :to_h :to_hash

    def key?(name)
      attributes.key?(name) && self[name].initialized?
    end
    alias :include? :key?

    def keys
      keys = []
      attributes.each_pair { |name, attribute| keys << name if attribute.initialized? }
      keys
    end

    def fetch_value(name, &block)
      self[name].value(&block)
    end

    # Like #fetch_value, but raises MissingAttributeError if the attribute is
    # uninitialized.
    def fetch_value!(name)
      self[name].value!
    end

    # Like #fetch_value, but looks the attribute up by its +index+ in
    # #indexes rather than by name. Returns +nil+ for a missing attribute,
    # as Attribute::Null does.
    #
    # Raises LazyAttributeSet::NotLaidOut for a set loaded from a Rails 6.1
    # Marshal dump, whose attributes are a Hash by name (see
    # #raise_unless_laid_out).
    #: (Integer) ?{ (String) -> untyped } -> untyped
    def fetch_value_at(index, &block)
      attributes.at(index)&.value(&block)
    rescue NoMethodError
      raise_unless_laid_out
    end

    # Like #fetch_value!, but looks the attribute up by its +index+ (see
    # #fetch_value_at).
    #: (Integer) -> untyped
    def fetch_value_at!(index)
      attributes.at(index)&.value!
    rescue NoMethodError
      raise_unless_laid_out
    end

    # The name of the attribute at +index+. Searches #indexes, so it's for
    # error messages rather than the read path.
    #: (Integer) -> String?
    def name_at(index)
      indexes.key(index)
    end

    #: (String, untyped) -> ActiveModel::Attribute
    def write_from_database(name, value)
      store(name, self[name].with_value_from_database(value))
    end

    #: (String, untyped) -> untyped
    def write_from_user(name, value)
      raise FrozenError, "can't modify frozen attributes" if frozen?
      store(name, self[name].with_value_from_user(value))
      value
    end

    #: (String, untyped) -> ActiveModel::Attribute
    def write_cast_value(name, value)
      store(name, self[name].with_cast_value(value))
    end

    #: () -> self
    def freeze
      freeze_attributes
      super
    end

    #: () -> ActiveModel::AttributeSet
    def deep_dup
      AttributeSet.new(attributes.transform_row(&:dup_or_share))
    end

    def initialize_dup(_)
      @attributes = @attributes.dup
      super
    end

    def initialize_clone(...)
      @attributes = @attributes.clone
      super
    end

    def reset(key)
      if key?(key)
        write_from_database(key, nil)
      end
    end

    def accessed
      attributes.each_key.select { |name| self[name].accessed? }
    end

    #: () { (ActiveModel::Attribute) -> ActiveModel::Attribute } -> ActiveModel::AttributeSet
    def map(&block)
      new_attributes = attributes.transform_row(&block)
      AttributeSet.new(new_attributes)
    end

    def values
      attributes.values
    end

    def ==(other)
      other.class == self.class && attributes == other.attributes
    end

    def read_only?
      false
    end

    def unchanged_since_load? # :nodoc:
      false
    end

    protected
      attr_reader :attributes

    private
      #: (String) -> ActiveModel::Attribute?
      def lookup(name)
        @attributes[name]
      end

      #: (String, ActiveModel::Attribute) -> ActiveModel::Attribute
      def store(name, attribute)
        @attributes[name] = attribute
      end

      #: () -> void
      def freeze_attributes
        attributes.freeze
      end

      def default_attribute(name)
        Attribute.null(name)
      end

      # Records marshaled in the Rails 6.1 format have their instance
      # variables dumped directly. A new record's attribute set was an
      # AttributeSet then too, so it loads as one, but with its attributes
      # in a Hash by name, which can't be read by slot. Like
      # LazyAttributeSet, it raises NotLaidOut so the record lays it out
      # like the model's first (see
      # ActiveRecord::AttributeMethods::Read#_read_attribute_at!). Called
      # from a NoMethodError rescue, so laid-out sets pay nothing for it.
      #: () -> bot
      def raise_unless_laid_out
        raise LazyAttributeSet::NotLaidOut if @attributes.is_a?(Hash)
        raise
      end
  end

  # Attributes are cached in a plain Array, by the index of the attribute's
  # name in +indexes+, which cover every attribute of the model plus any
  # extra columns (such as aliases) the row was loaded with.
  # Methods that take a name look its index up once and work by index from
  # there.
  class LazyIndexedAttributeSet < AttributeSet # :nodoc:
    # Marks the slots in +@casted_values+ that haven't been cast yet, since
    # a value can be cast to +nil+.
    UNCAST = Object.new.freeze
    private_constant :UNCAST

    # The value of +@checked_slots+ once every attribute has been checked for
    # changes, which is larger than any index.
    EVERY_SLOT = 1 << 32
    private_constant :EVERY_SLOT

    attr_reader :indexes

    # +row+ is the raw data from the database, an Array laid out by
    # +indexes+ (see IndexedRow), which also type any names the model
    # doesn't have (like from `select count(*) as blah`). +ctx+ is a
    # Builder::Context, for looking up the model's attributes by index.
    #: (Array[untyped], Hash[String, Integer] | ActiveModel::IndexedRow::ExtendedIndexes, ActiveModel::AttributeSet::Builder::Context) -> void
    def initialize(row, indexes, ctx)
      # Start without an attribute cache: indexed reads can cast directly
      # from the row until an operation needs an Attribute object.
      super(nil)
      @row = row
      @ctx = ctx
      # Values cast from +row+, by the same index. Only values in the row
      # are cast, so this is never longer than the row. Slots with a built
      # attribute are UNCAST here, so reads check this first.
      @casted_values = Array.new(row.size, UNCAST)
      # How many slots, from the first one, have been checked for changes. The
      # first read of an attribute in one of them builds it (see #cast_value).
      @checked_slots = 0
      @materialized = false
      @indexes = indexes
    end

    #: (ActiveModel::LazyIndexedAttributeSet) -> void
    def initialize_copy(other)
      super
      @casted_values = @casted_values.dup
    end

    #: (String) -> ActiveModel::Attribute
    def [](name)
      if index = index_for_name(name)
        attribute_at(index)
      else
        Attribute.null(name)
      end
    end

    #: (String, ActiveModel::Attribute) -> ActiveModel::Attribute
    def []=(name, attribute)
      store(indexes.fetch(name), attribute)
    end

    # Like AttributeSet#name_at, but doesn't search for names the model has,
    # since attributes get their name from this.
    #: (Integer) -> String?
    def name_at(index)
      @ctx.name_at(index) || super
    end

    #: (String) -> bool
    def key?(name)
      index = index_for_name(name)
      return false unless index

      IndexedRow.key_at?(@row, index) ||
        ((@ctx.type_key_at?(index) || !lookup(index).nil?) && initialized_at?(index))
    end

    #: () -> Array[String]
    def keys
      keys = []
      indexes.each_pair { |name, index| keys << name if initialized_at?(index) }
      keys
    end

    # Whether no attribute has been read or written, and none falls back to a
    # default that has to be built to tell whether it's a change.
    #: () -> bool
    def unchanged_since_load? # :nodoc:
      # Check the cast values first, since building an attribute in another
      # thread moves its value from there to the attribute.
      return false unless @casted_values.all?(UNCAST) && (@attributes.nil? || @attributes.none?)
      return false unless @ctx.built_default_indexes.all? { |index| IndexedRow.key_at?(@row, index) }

      build_attributes_on_read
      true
    end

    # Yields the names of the attributes that can have changes: the ones that
    # have been read or written, and the defaults that can't be ruled out
    # without building them. The rest are still what the row has.
    #: () { (String) -> void } -> void
    def each_changeable_name # :nodoc:
      detach_row
      built_defaults = @ctx.built_default_indexes.any?

      indexes.each_pair do |name, index|
        # The caller can stop at a change, so only count the attributes it got
        # to. The ones after it haven't been checked. Out-of-order slots can't
        # be tracked by the counter, so build them as they're visited.
        if index == @checked_slots
          @checked_slots += 1
        elsif index > @checked_slots
          attribute_at(index)
        end

        # Check for a cast value first, like #unchanged_since_load?.
        if !UNCAST.equal?(@casted_values.fetch(index, UNCAST))
          yield name
        elsif attribute = lookup(index)
          yield name if attribute.initialized?
        elsif built_defaults && built_default_at?(index)
          yield name if attribute_at(index).initialized?
        end
      end

      build_attributes_on_read
    end

    # Same as `self[name].changed?`, but doesn't build the attribute for a
    # value that was read from the row and hasn't been changed in place.
    #: (String) -> bool
    def attribute_changed?(name) # :nodoc:
      index = index_for_name(name)
      return false unless index

      # Check for a cast value first, like #unchanged_since_load?.
      value = @casted_values.fetch(index, UNCAST)
      unless UNCAST.equal?(value) || lookup(index)
        detach_row
        return false unless type_for(index).changed_in_place?(@row[index], value)
      end

      # The attribute has the last word on cast values too, since it doesn't
      # count a `nil` it was built with as read (see Attribute#initialize).
      !!attribute_at(index).changed?
    end

    # Same as `map(&:forgetting_assignment)`, but attributes that weren't
    # written or changed in place are left for the new set to read from the row
    # again, instead of building them in both sets.
    #: () -> ActiveModel::LazyIndexedAttributeSet
    def forgetting_assignments # :nodoc:
      build_attributes_on_read
      build_changeable_attributes
      dup.forget_assignments!
    end

    # Same keys, in the same order, as #keys. Values the row has are read
    # like the generated readers do, without building an Attribute for each.
    #: () -> Hash[String, untyped]
    def to_hash
      hash = {}
      indexes.each_pair do |name, index|
        if !lookup(index) && IndexedRow.key_at?(@row, index)
          hash[name] = value_at(index)
        else
          attribute = attribute_at(index)
          hash[name] = attribute.value if attribute.initialized?
        end
      end
      hash
    end
    alias :to_h :to_hash

    #: () -> Hash[String, untyped]
    def values_before_type_cast
      attributes_to_hash { |attribute| attribute.value_before_type_cast }
    end

    #: () -> Hash[String, untyped]
    def values_for_database
      attributes_to_hash { |attribute| attribute.value_for_database }
    end

    #: (String) ?{ (String) -> untyped } -> untyped
    def fetch_value(name, &block)
      index = index_for_name(name)
      return unless index

      value_at(index, &block)
    end

    #: (String) -> untyped
    def fetch_value!(name)
      index = index_for_name(name)
      return unless index

      value_at!(index)
    end

    # Rows are laid out by slot, so the slots that generated reader
    # methods pass are indexes into this set.
    #: (Integer) ?{ (String) -> untyped } -> untyped
    def fetch_value_at(index, &block)
      # Same as #value_at, inlined since generated readers call this.
      value = @casted_values.fetch(index, UNCAST)
      return value unless UNCAST.equal?(value)

      if (attrs = @attributes) && (attr = attrs[index])
        attr.value(&block)
      else
        cast_value(index) { |attribute| attribute.value(&block) }
      end
    end

    #: (Integer) -> untyped
    def fetch_value_at!(index)
      value = @casted_values.fetch(index, UNCAST)
      return value unless UNCAST.equal?(value)

      if (attrs = @attributes) && (attr = attrs[index])
        cache_value_at(index, attr.value!)
      else
        cast_value(index, &:value!)
      end
    end

    #: (String, untyped) -> ActiveModel::Attribute
    def write_from_database(name, value)
      write(name) { |attribute| attribute.with_value_from_database(value) }
    end

    #: (String, untyped) -> untyped
    def write_from_user(name, value)
      raise FrozenError, "can't modify frozen attributes" if frozen?
      index = index_for_name(name)
      attribute = write(name) { |attr| attr.with_value_from_user(value) }
      # Cast now so the first read of the attribute stays on the fast path.
      # A mutable type's cast can copy the value (deserialize(serialize(v))
      # for a serialized column) or run a coder that rejects it, so those
      # wait for the first read, which caches them (see #cache_value_at):
      # changes made in place to the assigned object before then are saved.
      if index < @casted_values.size && !attribute.type.mutable?
        @casted_values[index] = attribute.value
      end
      value
    end

    #: (String, untyped) -> ActiveModel::Attribute
    def write_cast_value(name, value)
      write(name) { |attribute| attribute.with_cast_value(value) }
    end

    #: () -> ActiveModel::LazyIndexedAttributeSet
    def deep_dup
      map(&:deep_dup)
    end

    #: () { (ActiveModel::Attribute) -> ActiveModel::Attribute } -> ActiveModel::LazyIndexedAttributeSet
    def map(&block)
      materialize_attribute_slots
      dup.transform_attributes!(&block)
    end

    protected
      #: () -> Array[ActiveModel::Attribute?]?
      def materialize_attribute_slots
        unless @materialized
          indexes.each_value { |index| attribute_at(index) }
          @materialized = true
        end
        @attributes
      end

      # An IndexedRow of every attribute, for the methods that work on all
      # of them. Built on each call, so writes must go through #store.
      #: () -> ActiveModel::IndexedRow::Mutable
      def attributes
        slots = materialize_attribute_slots

        row = IndexedRow.unset_row(indexes.size)
        slots&.each_with_index { |attr, i| row[i] = attr if attr }
        IndexedRow::Mutable.new(indexes, row)
      end

      # Replaces each cached attribute with the block's result. Only for
      # fresh copies, since it modifies +@attributes+ in place. The new
      # attributes may hold new values, so their slots are uncast.
      #: () { (ActiveModel::Attribute) -> ActiveModel::Attribute } -> self
      def transform_attributes!
        return self unless @attributes

        size = @casted_values.size
        @attributes.each_with_index do |attr, i|
          next unless attr

          @attributes[i] = yield(attr)
          @casted_values[i] = UNCAST if i < size
        end
        self
      end

      # Forgets the assignments of a fresh copy (see #transform_attributes!).
      # The row gets the defaults the record was saved with, but
      # +@casted_values+ doesn't get slots for them, so attributes that
      # weren't loaded still aren't cast when they're written.
      #: () -> self
      def forget_assignments!
        transform_attributes!(&:forgetting_assignment)
        @casted_values.fill(UNCAST)
        @row = @ctx.saved_row(@row)
        self
      end

    private
      def initialize_clone(other, ...)
        unless @materialized
          # Freezing clones this set. Build on the source so existing trackers
          # share the same attributes as the frozen record.
          @attributes = other.materialize_attribute_slots
          @materialized = true
        end
        super
      end

      # Called before anything relies on the row to still have the values it
      # was loaded with. The result it came from can be modified, so this
      # takes a copy unless it's frozen.
      #: () -> void
      def detach_row
        @row = @row.dup.freeze unless @row.frozen?
      end

      # Called once every attribute has been checked for changes. From there on,
      # the first read of an attribute builds it, so that whatever reads or
      # checks the attribute later shares its value.
      #: () -> void
      def build_attributes_on_read
        return if @checked_slots == EVERY_SLOT

        detach_row
        attribute_slots
        @checked_slots = EVERY_SLOT
      end

      # The attributes that have been built, by index.
      #: () -> Array[ActiveModel::Attribute?]
      def attribute_slots
        @attributes || begin
          slots = Array.new(indexes.size)
          # Another thread might have stored an attribute in the meantime.
          @attributes ||= slots
        end
      end

      #: () { (ActiveModel::Attribute) -> untyped } -> Hash[String, untyped]
      def attributes_to_hash
        snapshot = materialize_attribute_slots&.dup
        hash = {}
        return hash unless snapshot

        indexes.each_pair do |name, index|
          if attribute = snapshot[index]
            hash[name] = yield(attribute)
          end
        end
        hash
      end

      # +indexes+ has every name the set can hold, so a name without an
      # index isn't an attribute.
      #: (String) -> Integer?
      def index_for_name(name)
        indexes[name]
      end

      #: (Integer) -> ActiveModel::Attribute?
      def lookup(index)
        @attributes&.[](index)
      end

      # Whether the attribute at `index` is initialized, without building it.
      #: (Integer) -> bool
      def initialized_at?(index)
        if attribute = lookup(index)
          attribute.initialized?
        elsif IndexedRow.key_at?(@row, index) || !@ctx.type_key_at?(index)
          true
        else
          !!@ctx.default_at(index)&.initialized?
        end
      end

      # Whether the attribute at `index` falls back to a default that has to be
      # built to tell whether it's a change.
      #: (Integer) -> bool
      def built_default_at?(index)
        @ctx.built_default_at?(index) && !IndexedRow.key_at?(@row, index)
      end

      # Builds the attributes that can't be read from the row again after a
      # save: cast values changed in place, and defaults the row can't hold.
      #: () -> void
      def build_changeable_attributes
        @casted_values.each_with_index do |value, index|
          next if UNCAST.equal?(value) || lookup(index)
          attribute_at(index) if type_for(index).changed_in_place?(@row[index], value)
        end

        @ctx.built_default_indexes.each do |index|
          attribute_at(index) unless IndexedRow.key_at?(@row, index)
        end
      end

      # The attribute now holds the value, so the cast value is dropped.
      #: (Integer, ActiveModel::Attribute) -> ActiveModel::Attribute
      def store(index, attribute)
        attribute_slots[index] = attribute
        @casted_values[index] = UNCAST if index < @casted_values.size
        attribute
      end

      # Stores an attribute that was built to read or check it, unless another
      # thread already did: it might have returned that one's value.
      #: (Integer, ActiveModel::Attribute) -> ActiveModel::Attribute
      def store_built(index, attribute)
        attribute = (attribute_slots[index] ||= attribute)
        @casted_values[index] = UNCAST if index < @casted_values.size
        attribute
      end

      # Like #store_built, for an attribute that was built from a value in the
      # row that hadn't been cast. If another thread has cast it by now (see
      # #cast_value), the attribute is built again with the value that thread
      # returned, since that can be changed in place.
      #: (Integer, ActiveModel::Attribute) -> ActiveModel::Attribute
      def store_uncast(index, attribute)
        slots = attribute_slots
        # Threads can't switch between this check and the assignment, since
        # neither calls a method. The VM inlines `==`, but not `equal?`.
        if index >= @casted_values.size || UNCAST == @casted_values[index]
          slots[index] ||= attribute
        else
          attribute_at(index)
        end
      end

      # These are on the path of every attribute read, so they check the
      # caches directly and only call out to cast a value the first time.
      #: (Integer) ?{ (String) -> untyped } -> untyped
      def value_at(index, &block)
        value = @casted_values.fetch(index, UNCAST)
        return value unless UNCAST.equal?(value)

        if (attrs = @attributes) && (attr = attrs[index])
          attr.value(&block)
        else
          cast_value(index) { |attribute| attribute.value(&block) }
        end
      end

      #: (Integer) -> untyped
      def value_at!(index)
        value = @casted_values.fetch(index, UNCAST)
        return value unless UNCAST.equal?(value)

        if (attrs = @attributes) && (attr = attrs[index])
          cache_value_at(index, attr.value!)
        else
          cast_value(index, &:value!)
        end
      end

      # Keeps the value of a built attribute (such as one the user wrote)
      # where the generated readers look first. It's the attribute's own
      # value, so changes made to it in place are still detected, and
      # #store drops it when the attribute is replaced.
      #: (Integer, untyped) -> untyped
      def cache_value_at(index, value)
        @casted_values[index] = value if index < @casted_values.size
        value
      end

      #: (Integer) -> ActiveModel::Attribute
      def attribute_at(index)
        lookup(index) || default_attribute(index)
      end

      # Stores the block's result for the attribute +name+. Unknown names
      # get Attribute::Null, which raises before anything is stored.
      #: (String) { (ActiveModel::Attribute) -> ActiveModel::Attribute } -> ActiveModel::Attribute
      def write(name)
        index = index_for_name(name)
        attribute = index ? attribute_at(index) : Attribute.null(name)
        store(index, yield(attribute))
      end

      #: (Integer) { (ActiveModel::Attribute) -> untyped } -> untyped
      def cast_value(index)
        if index < @checked_slots
          # Keep track of reads of nil and keep mutable values on the attribute
          # that the next dirty check will inspect.
          yield default_attribute(index)
        elsif IndexedRow.key_at?(@row, index)
          value = type_for(index).deserialize(@row[index])
          # Another thread might have cast the value or built the attribute in
          # the meantime. Return its value then, since that's the one checked for
          # changes made in place. Like in #store_uncast, threads can't switch
          # between the check and caching the value, or before dropping it again.
          casted = @casted_values[index]
          if UNCAST == casted
            @casted_values[index] = value
            if (attrs = @attributes) && (attr = attrs[index])
              @casted_values[index] = UNCAST
              yield attr
            else
              value
            end
          else
            casted
          end
        else
          yield default_attribute(index, false)
        end
      end

      #: (Integer) -> ActiveModel::Type::Value
      def type_for(index)
        @ctx.type_at(index, @indexes)
      end

      #: () -> void
      def freeze_attributes
        build_attributes_on_read
        materialize_attribute_slots
        @attributes.freeze
      end

      # Builds the attribute at `index`. It gets its name from the indexes
      # rather than from the caller, whose string could be modified later.
      #: (Integer, ?bool) -> ActiveModel::Attribute
      def default_attribute(index, value_present = IndexedRow.key_at?(@row, index))
        if value_present
          casted = @casted_values.fetch(index, UNCAST)
          if UNCAST.equal?(casted)
            store_uncast(index, Attribute.from_database(name_at(index), @row[index], type_for(index)))
          else
            attribute = Attribute.from_database(name_at(index), @row[index], type_for(index), casted)
            attribute.mark_as_accessed
            store_built(index, attribute)
          end
        elsif @ctx.type_key_at?(index)
          if attr = @ctx.default_at(index)
            store_built(index, attr.dup)
          else
            store_built(index, Attribute.uninitialized(name_at(index), type_for(index)))
          end
        else
          Attribute.null(name_at(index))
        end
      end
  end

  # Records marshaled in the Rails 6.1 format have their instance variables
  # dumped directly, so their attribute sets load as this class (the name
  # of the lazy attribute set at the time), with their attributes in Hashes
  # by name. The first use builds every attribute and then works by name,
  # like an AttributeSet. Its layout isn't the model's, so it can't be read
  # by slot: the record lays it out like the model's first (see
  # ActiveRecord::AttributeMethods::Read#_read_attribute_at!).
  class LazyAttributeSet < AttributeSet # :nodoc:
    # Raised when reading by slot, which needs the model's layout.
    class NotLaidOut < StandardError # :nodoc:
    end

    #: (Integer) -> bot
    def fetch_value_at(index)
      raise NotLaidOut
    end

    #: (Integer) -> bot
    def fetch_value_at!(index)
      raise NotLaidOut
    end

    protected
      #: () -> ActiveModel::IndexedRow
      def attributes
        build_attributes if @attributes.is_a?(Hash)
        @attributes
      end

    private
      #: (String) -> ActiveModel::Attribute?
      def lookup(name)
        attributes[name]
      end

      #: (String, ActiveModel::Attribute) -> ActiveModel::Attribute
      def store(name, attribute)
        attributes[name] = attribute
      end

      # +@values+ and +@casted_values+ are Hashes, or IndexedRows in dumps
      # from later versions, so they're only read through methods both have.
      #: () -> ActiveModel::IndexedRow::Mutable
      def build_attributes
        built = @attributes
        names = @values.keys | @types.keys | built.keys
        attributes = names.index_with { |name| built[name] || build_attribute(name) }
        @attributes = IndexedRow::Mutable[attributes]
      end

      #: (String) -> ActiveModel::Attribute
      def build_attribute(name)
        type = @additional_types.fetch(name) { @types[name] } || Type.default_value

        if @values.key?(name)
          Attribute.from_database(name, @values[name], type, @casted_values.fetch(name) { nil })
        else
          default_keys = @default_keys if defined?(@default_keys)
          if (default_keys.nil? || default_keys.include?(name)) && (attr = @default_attributes.fetch(name) { nil })
            attr.dup
          else
            Attribute.uninitialized(name, type)
          end
        end
      end
  end

  # This is an adapter specifically for people using `becomes`.
  class ReindexedAttributeSet # :nodoc:
    #: (ActiveModel::AttributeSet | ActiveModel::ReindexedAttributeSet, ActiveModel::AttributeSet | ActiveModel::ReindexedAttributeSet, ?Hash[String, ActiveModel::Type::Value]) -> void
    def initialize(shared, own, types = {})
      @shared = shared
      @own = own
      @types = types
      @retyped = types.empty? ? nil : {}
      @to_shared = to_shared_indexes
    end

    #: () -> (Hash[String, Integer] | ActiveModel::IndexedRow::ExtendedIndexes)
    def indexes
      @own.indexes
    end

    #: (String) -> ActiveModel::Attribute
    def [](name)
      attribute = set_for(name)[name]
      return attribute unless (type = @types[name]) && shared?(name)

      # Keep the retyped attribute while the shared one is unchanged, so
      # that in-place changes to its value are not lost.
      source, retyped = @retyped[name]
      return retyped if source.equal?(attribute)

      retyped = attribute.with_type(type)
      @retyped[name] = [attribute, retyped]
      retyped
    end

    #: (String, ActiveModel::Attribute) -> ActiveModel::Attribute
    def []=(name, attribute)
      attribute = attribute.with_type(@shared[name].type) if @types.key?(name) && shared?(name)
      set_for(name)[name] = attribute
    end

    #: (String) -> bool
    def key?(name)
      set_for(name).key?(name)
    end
    alias :include? :key?

    #: () -> Array[String]
    def keys
      @shared.keys | own_only(@own.keys)
    end

    #: (String) ?{ (String) -> untyped } -> untyped
    def fetch_value(name, &block)
      return self[name].value(&block) if @types.key?(name)
      set_for(name).fetch_value(name, &block)
    end

    #: (String) -> untyped
    def fetch_value!(name)
      return self[name].value! if @types.key?(name)
      set_for(name).fetch_value!(name)
    end

    #: (Integer) ?{ (String) -> untyped } -> untyped
    def fetch_value_at(index, &block)
      return self[name_at(index)].value(&block) unless @types.empty?

      if shared_index = @to_shared[index]
        @shared.fetch_value_at(shared_index, &block)
      else
        @own.fetch_value_at(index, &block)
      end
    end

    #: (Integer) -> untyped
    def fetch_value_at!(index)
      return self[name_at(index)].value! unless @types.empty?

      if shared_index = @to_shared[index]
        @shared.fetch_value_at!(shared_index)
      else
        @own.fetch_value_at!(index)
      end
    end

    #: (Integer) -> String?
    def name_at(index)
      @own.name_at(index)
    end

    #: (String, untyped) -> ActiveModel::Attribute
    def write_from_database(name, value)
      set_for(name).write_from_database(name, value)
    end

    #: (String, untyped) -> untyped
    def write_from_user(name, value)
      raise FrozenError, "can't modify frozen attributes" if frozen?
      set_for(name).write_from_user(name, value)
    end

    #: (String, untyped) -> ActiveModel::Attribute
    def write_cast_value(name, value)
      set_for(name).write_cast_value(name, value)
    end

    #: (String) -> ActiveModel::Attribute?
    def reset(name)
      set_for(name).reset(name)
    end

    #: () -> Hash[String, untyped]
    def to_hash
      keys.index_with { |name| self[name].value }
    end
    alias :to_h :to_hash

    #: () -> Hash[String, ActiveModel::Type::Value]
    def cast_types
      @shared.cast_types.merge(own_only(@own.cast_types))
    end

    #: () -> Hash[String, untyped]
    def values_before_type_cast
      @shared.values_before_type_cast.merge(own_only(@own.values_before_type_cast))
    end

    #: () -> Hash[String, untyped]
    def values_for_database
      keys.index_with { |name| self[name].value_for_database }
    end

    #: () -> Array[String]
    def accessed
      @shared.accessed | own_only(@own.accessed)
    end

    #: () { (ActiveModel::Attribute) -> void } -> self
    #: () -> Enumerator[ActiveModel::Attribute, self]
    def each_value(&block)
      return enum_for(:each_value) unless block

      @shared.each_value(&block)
      @own.each_value { |attribute| yield attribute unless shared?(attribute.name) }
      self
    end

    #: () -> Array[ActiveModel::Attribute]
    def values
      each_value.to_a
    end

    #: () { (ActiveModel::Attribute) -> ActiveModel::Attribute } -> ActiveModel::ReindexedAttributeSet
    def map(&block)
      shared = @shared.map do |attribute|
        next yield(attribute) unless @types.key?(attribute.name)
        yield(self[attribute.name]).with_type(attribute.type)
      end
      self.class.new(shared, @own.map(&block), @types)
    end

    #: () -> ActiveModel::ReindexedAttributeSet
    def deep_dup
      map(&:deep_dup)
    end

    #: (ActiveModel::ReindexedAttributeSet) -> void
    def initialize_dup(_)
      @shared = @shared.dup
      @own = @own.dup
      @retyped = @retyped.dup
      super
    end

    #: (ActiveModel::ReindexedAttributeSet) -> void
    def initialize_clone(_)
      @shared = @shared.clone
      @own = @own.clone
      @retyped = @retyped.dup
      super
    end

    #: () -> self
    def freeze
      @shared.freeze
      @own.freeze
      super
    end

    #: (untyped) -> bool
    def ==(other)
      other.class == self.class && shared == other.shared && own == other.own
    end

    #: () -> bool
    def read_only?
      false
    end

    def unchanged_since_load? # :nodoc:
      false
    end

    protected
      attr_reader :shared, :own

    private
      # The index in +shared+ for each index in +own+, or +nil+ where
      # +shared+ doesn't have the attribute.
      #: () -> Array[Integer?]
      def to_shared_indexes
        shared_indexes = @shared.indexes
        own_indexes = @own.indexes
        map = []
        own_indexes.each_key do |name|
          if entry = shared_indexes[name]
            map[own_indexes[name]] = entry
          end
        end
        map
      end

      #: (String) -> bool
      def shared?(name)
        @shared.indexes.key?(name)
      end

      #: (String) -> (ActiveModel::AttributeSet | ActiveModel::ReindexedAttributeSet)
      def set_for(name)
        shared?(name) ? @shared : @own
      end

      #: (Array[String] | Hash[String, untyped]) -> (Array[String] | Hash[String, untyped])
      def own_only(names)
        names.reject { |name, _| shared?(name) }
      end
  end
end
