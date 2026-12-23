# frozen_string_literal: true

module ActiveRecord
  ###
  # Active Record \Result
  # =====================
  #
  # This class encapsulates a result returned from calling
  # [#exec_query](rdoc-ref:ConnectionAdapters::DatabaseStatements#exec_query)
  # on any database connection adapter. For example:
  #
  # ```
  # result = ActiveRecord::Base.lease_connection.exec_query('SELECT id, title, body FROM posts')
  # result # => #<ActiveRecord::Result:0xdeadbeef>
  #
  # # Get the column names of the result:
  # result.columns
  # # => ["id", "title", "body"]
  #
  # # Get the record values of the result:
  # result.rows
  # # => [[1, "title_1", "body_1"],
  #       [2, "title_2", "body_2"],
  #       ...
  #      ]
  #
  # # Get an array of hashes representing the result (column => value):
  # result.to_a
  # # => [{"id" => 1, "title" => "title_1", "body" => "body_1"},
  #       {"id" => 2, "title" => "title_2", "body" => "body_2"},
  #       ...
  #      ]
  #
  # # Get the number of rows affected by the query:
  # result = ActiveRecord::Base.lease_connection.exec_query('INSERT INTO posts (title, body) VALUES ("title_3", "body_3"), ("title_4", "body_4")')
  # result.affected_rows
  # # => 2
  #
  # # ActiveRecord::Result also includes Enumerable.
  # result.each do |row|
  #   puts row['title'] + " " + row['body']
  # end
  # ```
  class Result
    include Enumerable

    attr_reader :columns, :rows, :affected_rows

    def self.empty(async: false, affected_rows: nil) # :nodoc:
      if async
        FutureResult.wrap(new(EMPTY_ARRAY, EMPTY_ARRAY, EMPTY_HASH, affected_rows: affected_rows)).freeze
      else
        new(EMPTY_ARRAY, EMPTY_ARRAY, EMPTY_HASH, affected_rows: affected_rows).freeze
      end
    end

    def initialize(columns, rows, column_types = nil, affected_rows: nil)
      @columns      = columns.freeze
      @rows         = rows
      @hash_rows    = nil
      @column_types = column_types.freeze
      @types_hash   = nil
      @column_indexes = nil
      @affected_rows = affected_rows
    end

    # Returns `true` if this result set includes the column named `name`
    #
    #: (String) -> bool
    def includes_column?(name)
      @columns.include? name
    end

    # Returns the number of elements in the rows array.
    def length
      @rows.length
    end

    # Calls the given block once for each element in row collection, passing
    # row as parameter. Each row is a Hash-like, read only object.
    #
    # To get real hashes, use `.to_a.each`.
    #
    # Returns an `Enumerator` if no block is given.
    def each(&block)
      if block_given?
        hash_rows.each(&block)
      else
        hash_rows.to_enum { @rows.size }
      end
    end

    # Returns `true` if there are no records, otherwise `false`.
    #
    #: () -> bool
    def empty?
      rows.empty?
    end

    # Returns an array of hashes representing each row record.
    def to_ary
      hash_rows
    end

    alias :to_a :to_ary

    def [](idx)
      hash_rows[idx]
    end

    # Returns the last record from the rows collection.
    def last(n = nil)
      n ? hash_rows.last(n) : hash_rows.last
    end

    # Returns the `ActiveRecord::Type` type of all columns.
    # Note that not all database adapters return the result types,
    # so the hash may be empty.
    def column_types
      if @column_types
        @types_hash ||= if @columns.empty?
          EMPTY_HASH
        else
          types = {}
          @columns.each_with_index do |name, index|
            type = @column_types[index] || Type.default_value
            types[name] = types[index] = type
          end
          types.freeze
        end
      else
        EMPTY_HASH
      end
    end

    #: () { (String, ActiveModel::Type::Value) -> void } -> void
    def each_pair
      if @column_types
        @columns.each_with_index do |name, index|
          type = @column_types[index] || Type.default_value
          yield(name, type)
        end
      end
    end

    def result # :nodoc:
      self
    end

    def cancel # :nodoc:
      self
    end

    def cast_values(type_overrides = nil) # :nodoc:
      if columns.one?
        # Separated to avoid allocating an array per row

        type = if type_overrides.is_a?(Array)
          type_overrides.first
        else
          column_type(columns.first, 0, type_overrides)
        end

        rows.map do |(value)|
          type.deserialize(value)
        end
      else
        types = if type_overrides.is_a?(Array)
          type_overrides
        else
          columns.map.with_index { |name, i| column_type(name, i, type_overrides) }
        end

        rows.map do |values|
          Array.new(values.size) { |i| types[i].deserialize(values[i]) }
        end
      end
    end

    def initialize_copy(other)
      @rows = rows.dup
      @hash_rows = nil
      @indexed_rows = nil
    end

    def shuffle_rows(arel) # :nodoc:
      return self if rows.size < 2
      return self unless ConnectionAdapters::QueryIntent.shuffle_rows?(arel)

      dup.shuffle!
    end

    def shuffle! # :nodoc:
      @rows = @rows.shuffle
      self
    end

    def freeze # :nodoc:
      if @columns.empty? && @rows.empty? && @hash_rows.nil? && @indexed_rows.nil?
        # The result of a statement that returns nothing, as most writes:
        # share frozen empty collections instead of building them.
        @hash_rows = @indexed_rows = EMPTY_ARRAY
        @column_indexes ||= EMPTY_HASH
      else
        hash_rows.freeze
        indexed_rows
      end
      column_types
      super
    end

    def column_indexes # :nodoc:
      @column_indexes ||= ActiveModel::IndexedRow.build_indexes(columns)
    end

    # Yields each row laid out for +builder+, an attribute set builder, as an
    # Array, with the indexes it's laid out with (see RowLayout).
    #: [T] (ActiveModel::AttributeSet::Builder) { (Array[untyped], Hash[String, Integer] | ActiveModel::IndexedRow::ExtendedIndexes) -> T } -> Array[T]
    def map_rows(builder) # :nodoc:
      layout = RowLayout.new(@columns, builder, @column_types)
      indexes = layout.indexes
      @rows.map { |row| yield layout.build(row), indexes }
    end

    # Like #map_rows, but each row is laid out for the builder that +builders+
    # has for that row's value of +column_name+, and that value is yielded with
    # the row.
    #: [T] (String, Hash[untyped, ActiveModel::AttributeSet::Builder]) { (Array[untyped], Hash[String, Integer] | ActiveModel::IndexedRow::ExtendedIndexes, untyped) -> T } -> Array[T]
    def map_rows_by(column_name, builders) # :nodoc:
      index = @columns.index(column_name)
      layouts = Hash.new { |h, value| h[value] = RowLayout.new(@columns, builders[value], @column_types) }

      @rows.map do |row|
        value = row[index]
        layout = layouts[value]
        yield layout.build(row), layout.indexes, value
      end
    end

    def indexed_rows # :nodoc:
      @indexed_rows ||= begin
        columns = column_indexes
        @rows.map { |row| ActiveModel::IndexedRow.new(columns, row) }.freeze
      end
    end

    # The types of the columns that +known_types+ has no key for, by column name.
    def column_types_except(known_types) # :nodoc:
      return EMPTY_HASH unless @column_types

      types = nil
      @columns.each_with_index do |name, index|
        unless known_types.key?(name)
          types ||= {}
          types[name] = @column_types[index] || Type.default_value
        end
      end
      types || EMPTY_HASH
    end

    # Lays rows out the way the reader and writer methods of a model expect:
    # each value at the index that the model's attribute set builder has for
    # its column.
    #
    # Columns the builder doesn't know about, such as column aliases, are given
    # indexes after the last one of the builder. #indexes then wraps the
    # builder's with those extra indexes, and the types the database gave them.
    #
    # Rows are used as-is when their columns are in the builder's order, as when
    # a query selects all the columns of a table.
    class RowLayout # :nodoc:
      UNSET_TAIL = [ActiveModel::IndexedRow::UNSET].freeze
      private_constant :UNSET_TAIL

      attr_reader :indexes

      # +column_types+ are the types of +columns+, by position, if the
      # database gave them.
      #: (Array[String], ActiveModel::AttributeSet::Builder, ?(Array[ActiveModel::Type::Value?] | Hash[Integer, ActiveModel::Type::Value])?) -> void
      def initialize(columns, builder, column_types = nil)
        @indexes = builder.indexes
        @gather = nil

        names = builder.names
        return if names.first(columns.size) == columns

        # For each slot of a laid out row, the index of its value in the row,
        # or the index just past the row's values, where #build puts UNSET.
        gather = Array.new(names.size, columns.size)
        extra = {}
        extra_types = {}
        in_order = true

        columns.each_with_index do |name, i|
          unless slot = @indexes[name]
            slot = extra[name] ||= names.size + extra.size
            extra_types[slot] = column_types[i] if column_types
          end
          gather[slot] = i
          in_order &&= slot == i
        end

        @gather = gather.freeze unless in_order
        @indexes = ActiveModel::IndexedRow::ExtendedIndexes.new(@indexes, extra.freeze, extra_types.freeze) unless extra.empty?
      end

      # Returns +row+ laid out by #indexes, as an Array.
      #: (Array[untyped]) -> Array[untyped]
      def build(row)
        @gather ? (row + UNSET_TAIL).values_at(*@gather).freeze : row
      end
    end

    private
      def column_type(name, index, type_overrides)
        if type_overrides
          type_overrides.fetch(name) do
            column_type(name, index, nil)
          end
        elsif @column_types
          @column_types[index] || Type.default_value
        else
          Type.default_value
        end
      end

      def hash_rows
        # We use transform_values to rows.
        # This is faster because we avoid any reallocs and avoid hashing entirely.
        @hash_rows ||= @rows.map do |row|
          column_indexes.transform_values { |index| row[index] }
        end
      end

      EMPTY_ARRAY = [].freeze
      EMPTY_HASH = {}.freeze
      private_constant :EMPTY_ARRAY, :EMPTY_HASH
  end
end
