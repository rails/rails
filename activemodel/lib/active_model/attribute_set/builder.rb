# frozen_string_literal: true

require "active_model/attribute"

module ActiveModel
  class AttributeSet # :nodoc:
    class Builder # :nodoc:
      class TypeTable # :nodoc:
        attr_reader :types, :type_keys_lut

        #: (Array[String], Hash[String, Type::Value]) -> void
        def initialize(names, types)
          @types = names.map { |name| types[name] }.freeze
          @type_keys_lut = names.map { |name| types.key?(name) }.freeze
          freeze
        end
      end

      # What a LazyIndexedAttributeSet looks up about the model's attributes, by
      # their index in the builder's #indexes.
      class Context # :nodoc:
        # The indexes of the defaults that have to be built to be checked for
        # changes or saved. The others can be read from their raw value.
        attr_reader :built_default_indexes #: Array[Integer]

        # +names+ are the attribute names by index, +type_table+ their
        # TypeTable, and +defaults+ the default attributes by index that
        # attributes a row doesn't have fall back to.
        #: (Array[String], TypeTable, Array[Attribute?]) -> void
        def initialize(names, type_table, defaults)
          @names = names
          @types = type_table.types
          @type_keys_lut = type_table.type_keys_lut
          @defaults = defaults

          default_indexes = defaults.each_index.select { |index| defaults[index] && type_key_at?(index) }
          row_default_indexes, built_default_indexes = default_indexes.partition { |index| row_default_at?(index) }
          @row_default_indexes = row_default_indexes.freeze
          @built_default_indexes = built_default_indexes.freeze
          @built_defaults_lut = built_default_indexes.each_with_object(Array.new(defaults.size, false)) { |index, lut| lut[index] = true }.freeze
          @default_row = with_row_defaults(IndexedRow.unset_row(defaults.size))
          freeze
        end

        #: (Integer) -> bool?
        def type_key_at?(index)
          @type_keys_lut[index]
        end

        # The type of the attribute at +index+ in a row laid out with
        # +indexes+. Indexes after the model's are for names a row has that
        # the model doesn't, typed by the query that selected them (see
        # IndexedRow::ExtendedIndexes#type_at).
        #: (Integer, Hash[String, Integer] | IndexedRow::ExtendedIndexes) -> Type::Value
        def type_at(index, indexes)
          if index < @types.size
            @types[index]
          elsif indexes.is_a?(IndexedRow::ExtendedIndexes)
            indexes.type_at(index) || Type.default_value
          else
            Type.default_value
          end
        end

        # The name of the attribute at +index+.
        #: (Integer) -> String?
        def name_at(index)
          @names[index]
        end

        # The default attribute for the attribute at +index+, if any.
        #: (Integer) -> Attribute?
        def default_at(index)
          @defaults[index]
        end

        # Whether the default at +index+ is one of #built_default_indexes.
        #: (Integer) -> bool?
        def built_default_at?(index)
          @built_defaults_lut[index]
        end

        # Returns the row for a record that was loaded with +row+ once it's
        # saved: the attributes +row+ doesn't have get the raw value of their
        # default, unless that has to be built. Returns +row+ itself if it
        # has them all.
        #: (Array[untyped]) -> Array[untyped]
        def saved_row(row)
          return @default_row if row.empty?
          return row if @row_default_indexes.all? { |index| IndexedRow.key_at?(row, index) }

          with_row_defaults(row + IndexedRow.unset_row([@default_row.size - row.size, 0].max))
        end

        private
          # Whether the default at +index+ reads the same from its raw value.
          # Values in a row are cast with the type in the TypeTable, which
          # isn't the default's own if it's overridden (see
          # Builder#with_types).
          #: (Integer) -> bool
          def row_default_at?(index)
            default = @defaults[index]
            default.type.equal?(@types[index]) && default.unchanged_default?
          end

          #: (Array[untyped]) -> Array[untyped]
          def with_row_defaults(row)
            @row_default_indexes.each do |index|
              row[index] = @defaults[index].value_before_type_cast unless IndexedRow.key_at?(row, index)
            end
            row.freeze
          end
      end

      # For records loaded from the database, which only fall back to the
      # defaults in +default_keys+. Other attributes the row doesn't have
      # are missing.
      class FromDBContext < Context # :nodoc:
        #: (Array[String], TypeTable, Array[Attribute?], untyped) -> void
        def initialize(names, type_table, defaults, default_keys)
          defaults = names.each_with_index.map do |name, index|
            defaults[index] if default_keys.include?(name)
          end
          super(names, type_table, defaults.freeze)
        end
      end

      # For new records, which fall back to every default.
      class FromInitContext < Context # :nodoc:
      end

      attr_reader :types, :default_attributes, :default_keys, :indexes, :names

      # +default_keys+ limits which of +default_attributes+ records loaded from
      # the database fall back to (anything responding to <tt>include?</tt>).
      #: (Hash[String, Type::Value], AttributeSet, untyped) -> void
      def initialize(types, default_attributes, default_keys)
        @types = types
        @default_attributes = default_attributes
        @default_keys = default_keys
        # Rows loaded from the database are laid out with these, so a row has
        # an index for every attribute of the model: the columns first, then
        # the other attributes, then any typed names the defaults lack.
        @indexes = indexes_for(types, default_attributes.indexes)
        @names = names_for(@indexes)
        @defaults = @names.map { |name| default_attributes.fetch(name) { nil } }.freeze
        type_table = TypeTable.new(@names, types)
        @from_db_context = FromDBContext.new(@names, type_table, @defaults, default_keys)
        @from_init_context = FromInitContext.new(@names, type_table, @defaults)
        freeze
      end

      EMPTY_ROW = [].freeze

      # Only for backwards compatibility with gems that call this with
      # Hashes (like paquito). Don't use it; use #build_from_indexed_row.
      #: (?Hash[String, untyped], ?Hash[String, Type::Value]) -> LazyIndexedAttributeSet
      def build_from_database(values = {}, additional_types = {})
        row = row_from_hash(values)
        return build_from_indexed_row(row) if additional_types.empty?

        builder = with_types(additional_types)
        builder.build_from_row(row.row, builder.typed_indexes(row.indexes, additional_types))
      end

      # +values+ is an IndexedRow of raw values from the database. Use
      # #row_from_hash to build one from a Hash.
      #: (IndexedRow) -> LazyIndexedAttributeSet
      def build_from_indexed_row(values)
        build_from_row(values.row, values.indexes)
      end

      # Like #build_from_indexed_row, but takes the row Array and the indexes
      # it's laid out with, which can type the names after the ones in
      # #indexes, such as aliases (see #typed_indexes).
      #: (Array[untyped], Hash[String, Integer] | IndexedRow::ExtendedIndexes) -> LazyIndexedAttributeSet
      def build_from_row(row, indexes)
        LazyIndexedAttributeSet.new(row, indexes, @from_db_context)
      end

      #: () -> LazyIndexedAttributeSet
      def build_from_initialize
        LazyIndexedAttributeSet.new(EMPTY_ROW, @indexes, @from_init_context)
      end

      # Lays +hash+ out like a row loaded from the database: each name at
      # its index in #indexes, and names it doesn't have after the last one.
      #: (Hash[String, untyped]) -> IndexedRow::Mutable
      def row_from_hash(hash)
        row = IndexedRow::Mutable.new(@indexes)
        hash.each { |name, value| row[name] = value }
        row.freeze
      end

      # Returns +row+ if it's laid out with #indexes (possibly with extra
      # names, such as aliases, after them). Otherwise copies it into that
      # layout, as when a row laid out for an STI parent is loaded as a
      # subclass that declares attributes of its own.
      #: (IndexedRow) -> IndexedRow
      def relayout(row)
        layout = row.indexes
        layout = layout.indexes if layout.is_a?(IndexedRow::ExtendedIndexes)
        return row if layout.equal?(@indexes)

        new_row = IndexedRow::Mutable.new(@indexes)
        row.indexes.each_key { |name| new_row[name] = row.fetch(name) if row.key?(name) }
        new_row.freeze
      end

      # Copies the attributes of +attribute_set+, which may be laid out some
      # other way (as when decoded from YAML), into a set laid out with
      # #indexes, so it can be read by index.
      #: (AttributeSet) -> AttributeSet
      def relayout_attributes(attribute_set)
        attributes = IndexedRow::Mutable.new(@indexes)
        attribute_set.each_value { |attribute| attributes[attribute.name] = attribute }
        AttributeSet.new(attributes)
      end

      # A copy of this builder that uses +types+ (a Hash by name) for the
      # attributes it has, or this builder if +types+ has none of them.
      # The copy keeps the same #indexes, so rows laid out for this builder
      # work with it.
      #: (Hash[String, Type::Value]) -> Builder
      def with_types(types)
        overrides = types.select { |name, _| @indexes.key?(name) }
        return self if overrides.empty?

        copy = dup
        copy.types = @types.merge(overrides)
        copy.from_db_context = FromDBContext.new(@names, TypeTable.new(@names, copy.types), @defaults, @default_keys)
        copy.freeze
      end

      # Returns +indexes+ with the types in +column_types+ (a Hash of types
      # by name) for the names it has after the ones in #indexes, such as
      # aliases (see #build_from_row).
      #: (Hash[String, Integer] | IndexedRow::ExtendedIndexes, Hash[String, Type::Value]) -> (Hash[String, Integer] | IndexedRow::ExtendedIndexes)
      def typed_indexes(indexes, column_types)
        return indexes if column_types.empty? || !indexes.is_a?(IndexedRow::ExtendedIndexes)

        types = {}
        indexes.extra.each do |name, slot|
          types[slot] = column_types[name] if slot >= @names.size && column_types[name]
        end
        return indexes if types.empty?

        IndexedRow::ExtendedIndexes.new(indexes.indexes, indexes.extra, types.freeze)
      end

      protected
        attr_writer :types, :from_db_context

      private
        #: (Hash[String, Integer] | IndexedRow::ExtendedIndexes) -> Array[String]
        def names_for(indexes)
          names = []
          indexes.each_key { |name| names[indexes[name]] = name }
          names.freeze
        end

        #: (Hash[String, Type::Value], Hash[String, Integer] | IndexedRow::ExtendedIndexes) -> (Hash[String, Integer] | IndexedRow::ExtendedIndexes)
        def indexes_for(types, indexes)
          missing = types.each_key.reject { |name| indexes.key?(name) }
          return indexes if missing.empty?

          last_slot = IndexedRow.max_slot(indexes)
          IndexedRow::ExtendedIndexes.new(indexes, missing.index_with { last_slot += 1 }.freeze)
        end
    end
  end

  class LazyAttributeHash # :nodoc:
    delegate :transform_values, :each_value, :each_pair, :fetch, :except, to: :materialize

    def initialize(types, values, additional_types, default_attributes, delegate_hash = {})
      @types = types
      @values = values
      @additional_types = additional_types
      @materialized = false
      @delegate_hash = delegate_hash
      @default_attributes = default_attributes
    end

    def key?(key)
      delegate_hash.key?(key) || values.key?(key) || types.key?(key)
    end

    def [](key)
      delegate_hash[key] || assign_default_value(key)
    end

    def []=(key, value)
      delegate_hash[key] = value
    end

    def deep_dup
      dup.tap do |copy|
        copy.instance_variable_set(:@delegate_hash, delegate_hash.transform_values(&:dup))
      end
    end

    def initialize_dup(_)
      @delegate_hash = Hash[delegate_hash]
      super
    end

    def each_key(&block)
      keys = types.keys | values.keys | delegate_hash.keys
      keys.each(&block)
    end

    def ==(other)
      if other.is_a?(LazyAttributeHash)
        materialize == other.materialize
      else
        materialize == other
      end
    end

    def marshal_dump
      [@types, @values, @additional_types, @default_attributes, @delegate_hash]
    end

    def marshal_load(values)
      initialize(*values)
    end

    protected
      def materialize
        unless @materialized
          values.each_key { |key| self[key] }
          types.each_key { |key| self[key] }
          unless frozen?
            @materialized = true
          end
        end
        delegate_hash
      end

    private
      attr_reader :types, :values, :additional_types, :delegate_hash, :default_attributes

      def assign_default_value(name)
        type = additional_types.fetch(name, types[name])
        value_present = true
        value = values.fetch(name) { value_present = false }

        if value_present
          delegate_hash[name] = Attribute.from_database(name, value, type)
        elsif types.key?(name)
          attr = default_attributes[name]
          if attr
            delegate_hash[name] = attr.dup
          else
            delegate_hash[name] = Attribute.uninitialized(name, type)
          end
        end
      end
  end
end
