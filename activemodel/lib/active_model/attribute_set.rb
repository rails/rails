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
      indexes.each_key.find { |name| indexes[name] == index }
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
      attributes.each_key.select { |name| self[name].has_been_read? }
    end

    #: () { (ActiveModel::Attribute) -> ActiveModel::Attribute } -> ActiveModel::AttributeSet
    def map(&block)
      new_attributes = attributes.transform_row(&block)
      AttributeSet.new(new_attributes)
    end

    # A copy whose attributes forgot their assignments, as after a save.
    def forgetting_assignments
      map(&:forgetting_assignment)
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

    attr_reader :indexes

    # +row+ is the raw data from the database, an Array laid out by
    # +indexes+ (see IndexedRow), which also type any names the model
    # doesn't have (like from `select count(*) as blah`). +ctx+ is a
    # Builder::Context, for looking up the model's attributes by index.
    #: (Array[untyped], Hash[String, Integer] | ActiveModel::IndexedRow::ExtendedIndexes, ActiveModel::AttributeSet::Builder::Context) -> void
    def initialize(row, indexes, ctx)
      # Attributes are only built when something needs one (a write, a
      # default, or #materialize), so +@attributes+ starts out +nil+.
      super(nil)
      @row = row
      @ctx = ctx
      # Values cast from +row+, by the same index. Only values in the row
      # are cast, so this is never longer than the row. Slots with a built
      # attribute are UNCAST here, so reads check this first.
      @casted_values = Array.new(row.size, UNCAST)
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
        attribute_at(name, index)
      else
        Attribute.null(name)
      end
    end

    #: (String, ActiveModel::Attribute) -> ActiveModel::Attribute
    def []=(name, attribute)
      store(indexes.fetch(name), attribute)
    end

    # Same as AttributeSet#accessed, without building an Attribute for the
    # values that are still in the row: those were read if they were cast.
    #: () -> Array[String]
    def accessed
      indexes.each_key.select do |name|
        index = index_for_name(name)
        if !lookup(index) && IndexedRow.key_at?(@row, index)
          !UNCAST.equal?(@casted_values[index])
        else
          attribute_at(name, index).has_been_read?
        end
      end
    end

    #: (String) -> bool
    def key?(name)
      return false unless index = @indexes[name]

      # Same as IndexedRow.key_at?, inlined since serialization and
      # respond_to? check names one by one.
      (index < (row = @row).size && !IndexedRow::UNSET.equal?(row[index])) ||
        ((@ctx.type_key_at?(index) || !lookup(index).nil?) && attribute_at(name, index).initialized?)
    end

    #: () -> Array[String]
    def keys
      names, slots = @ctx.layout_for(@indexes)
      row, attributes = @row, @attributes
      keys = []
      position = 0
      while position < slots.size
        name = names[position]
        index = slots[position]
        attribute = attributes&.[](index)
        if !attribute && index < row.size && !IndexedRow::UNSET.equal?(row[index])
          keys << name
        elsif (attribute || attribute_at(name, index)).initialized?
          keys << name
        end
        position += 1
      end
      keys
    end

    # The names in #keys of the attributes that changed. This and the methods
    # below don't build an Attribute for each value to ask it.
    #: () -> Array[String]
    def changed_attribute_names
      names = []
      any_changed_name? { |name| names << name; false }
      names
    end

    #: () -> bool
    def any_changed?
      any_changed_name? { true }
    end

    #: (String) -> bool
    def attribute_changed?(name)
      index = index_for_name(name)
      index ? changed_at?(name, index) : false
    end

    # Same keys, in the same order, as #keys. Values the row has are read
    # like the generated readers do, without building an Attribute for each.
    #: () -> Hash[String, untyped]
    def to_hash
      names, slots = @ctx.layout_for(@indexes)
      hash = {}
      position = 0
      while position < slots.size
        name = names[position]
        index = slots[position]
        if !lookup(index) && IndexedRow.key_at?(@row, index)
          hash[name] = fetch_value_at(index)
        else
          attribute = attribute_at(name, index)
          hash[name] = attribute.value if attribute.initialized?
        end
        position += 1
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
      return unless index = @indexes[name]

      if index < (casted = @casted_values).size && !UNCAST.equal?(value = casted[index])
        value
      else
        fetch_value_at(index, &block)
      end
    end

    #: (String) -> untyped
    def fetch_value!(name)
      return unless index = @indexes[name]

      if index < (casted = @casted_values).size && !UNCAST.equal?(value = casted[index])
        value
      else
        fetch_value_at!(index)
      end
    end

    # Rows are laid out by slot, so the slots that generated reader
    # methods pass are indexes into this set. These are on the path of every
    # attribute read, so they check the cast values and the row directly.
    #: (Integer) ?{ (String) -> untyped } -> untyped
    def fetch_value_at(index, &block)
      if index < (casted = @casted_values).size && !UNCAST.equal?(value = casted[index])
        return value
      end

      if (attrs = @attributes) && (attr = attrs[index])
        attr.value(&block)
      elsif index >= (row = @row).size || IndexedRow::UNSET.equal?(raw = row[index])
        default_attribute(@ctx.name_at(index), index, false).value(&block)
      else
        casted[index] = @ctx.type_at(index, @indexes).deserialize(raw)
      end
    end

    #: (Integer) -> untyped
    def fetch_value_at!(index)
      if index < (casted = @casted_values).size && !UNCAST.equal?(value = casted[index])
        return value
      end

      if (attrs = @attributes) && (attr = attrs[index])
        cache_value_at(index, attr.value!)
      elsif index >= (row = @row).size || IndexedRow::UNSET.equal?(raw = row[index])
        default_attribute(@ctx.name_at(index), index, false).value!
      else
        casted[index] = @ctx.type_at(index, @indexes).deserialize(raw)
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
      materialize
      dup.transform_attributes!(&block)
    end

    # Values still in the row have no assignment to forget, so the copy keeps
    # them there, without their casts. One that was changed in place needs an
    # Attribute to hold its new value though. A caller that just asked for the
    # +changed_names+ can pass them, so that the values aren't compared again.
    #: (?Array[String]?) -> ActiveModel::LazyIndexedAttributeSet
    def forgetting_assignments(changed_names = nil)
      if changed_names
        snapshot_row
        changed_names.each { |name| self[name] }
      else
        any_changed_name?(assigned: false) { |name| self[name]; false }
      end
      dup.transform_attributes!(&:forgetting_assignment)
    end

    protected
      # Builds every attribute, and returns them by index.
      #: () -> Array[ActiveModel::Attribute?]?
      def materialize
        unless @materialized
          indexes.each_key { |key| self[key] }
          @materialized = true
        end
        @attributes
      end

      # An IndexedRow of every attribute, for the methods that work on all
      # of them. Built on each call, so writes must go through #store.
      #: () -> ActiveModel::IndexedRow::Mutable
      def attributes
        row = IndexedRow.unset_row(indexes.size)
        materialize&.each_with_index { |attr, i| row[i] = attr if attr }
        IndexedRow::Mutable.new(indexes, row)
      end

      # Replaces each built attribute with the block's result. Only for fresh
      # copies, since it modifies +@attributes+ in place. The new attributes
      # may hold new values, so the cast values are dropped.
      #: () { (ActiveModel::Attribute) -> ActiveModel::Attribute } -> self
      def transform_attributes!
        @casted_values.fill(UNCAST)
        @attributes&.map! { |attribute| yield(attribute) if attribute }
        self
      end

    private
      # Freezing clones the set. The attributes are built on the source, so
      # that the trackers it already has share them with the frozen record.
      def initialize_clone(other, ...)
        @attributes = other.materialize
        @materialized = true
        super
      end

      #: () { (ActiveModel::Attribute) -> untyped } -> Hash[String, untyped]
      def attributes_to_hash
        snapshot = materialize&.dup
        hash = {}
        return hash unless snapshot

        indexes.each_key do |name|
          if attribute = snapshot[index_for_name(name)]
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

      # The row can be shared with a cached result, which its reader can modify.
      # Values are kept as they were when the record was checked for changes.
      #: () -> void
      def snapshot_row
        @row = @row.dup.freeze unless @materialized || @row.frozen?
      end

      # Yields the names of the attributes that changed, in the order of #keys,
      # until the block returns true. Only yields those changed in place in the
      # row unless +assigned+. Slots the row has no value for get their attribute
      # built, as #keys does: a default (like one the user provided) can differ
      # from the database's.
      #: (?assigned: bool) { (String) -> bool } -> bool
      def any_changed_name?(assigned: true)
        snapshot_row
        names, slots = @ctx.layout_for(@indexes)
        row, casted, attributes, types = @row, @casted_values, @attributes, @ctx.types
        position = 0
        while position < slots.size
          index = slots[position]
          attribute = attributes&.[](index)
          if !attribute && index < row.size && !IndexedRow::UNSET.equal?(raw = row[index])
            # Same as #changed_at?, inlined since a save checks every
            # attribute several times.
            value = casted[index]
            changed = !UNCAST.equal?(value) && !value.nil? && (types[index] || type_for(index)).changed_in_place?(raw, value)
          else
            attribute ||= attribute_at(names[position], index)
            changed = assigned && attribute.initialized? && attribute.changed?
          end
          return true if changed && yield(names[position])
          position += 1
        end
        false
      end

      # A value in the row that has no Attribute yet can only have changed in
      # place after it was read, so it's checked without building one.
      #: (String, Integer) -> bool
      def changed_at?(name, index)
        if !lookup(index) && index < (row = @row).size && !IndexedRow::UNSET.equal?(raw = row[index])
          value = @casted_values[index]
          !UNCAST.equal?(value) && !value.nil? && type_for(index).changed_in_place?(raw, value)
        else
          attribute = attribute_at(name, index)
          attribute.initialized? && attribute.changed?
        end
      end

      # The attribute now holds the value, so the cast value is dropped.
      #: (Integer, ActiveModel::Attribute) -> ActiveModel::Attribute
      def store(index, attribute)
        (@attributes ||= Array.new(indexes.size))[index] = attribute
        @casted_values[index] = UNCAST if index < @casted_values.size
        attribute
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

      #: (String, Integer) -> ActiveModel::Attribute
      def attribute_at(name, index)
        lookup(index) || default_attribute(name, index)
      end

      # Stores the block's result for the attribute +name+. Unknown names
      # get Attribute::Null, which raises before anything is stored.
      #: (String) { (ActiveModel::Attribute) -> ActiveModel::Attribute } -> ActiveModel::Attribute
      def write(name)
        index = index_for_name(name)
        attribute = index ? attribute_at(name, index) : Attribute.null(name)
        store(index, yield(attribute))
      end

      #: (Integer) -> ActiveModel::Type::Value
      def type_for(index)
        @ctx.type_at(index, @indexes)
      end

      #: () -> void
      def freeze_attributes
        materialize
        @attributes ||= Array.new(indexes.size)
        @attributes.freeze
      end

      #: (String, Integer, ?bool, ?untyped) -> ActiveModel::Attribute
      def default_attribute(
        name,
        index,
        value_present = IndexedRow.key_at?(@row, index),
        value = (@row[index] if value_present)
      )
        if value_present
          casted = @casted_values.fetch(index, UNCAST)
          casted = nil if UNCAST.equal?(casted)
          store(index, Attribute.from_database(name, value, type_for(index), casted))
        elsif @ctx.type_key_at?(index)
          if attr = @ctx.default_at(index)
            store(index, attr.dup)
          else
            store(index, Attribute.uninitialized(name, type_for(index)))
          end
        else
          Attribute.null(name)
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
    def forgetting_assignments
      map(&:forgetting_assignment)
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
