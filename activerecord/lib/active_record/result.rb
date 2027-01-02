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
    #
    #: () -> Integer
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
    #
    #: () -> Array[Hash[String, top]]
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
    #
    #: () -> Hash[String | Integer, ActiveModel::Type::Value]
    def column_types
      if @column_types
        @types_hash ||= begin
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
      hash_rows.freeze
      indexed_rows
      column_types
      super
    end

    def column_indexes # :nodoc:
      @column_indexes ||= ActiveModel::IndexedRow.build_indexes(columns)
    end

    # Yields each row laid out for +column_map+, as an Array, with the
    # indexes it's laid out with (see RowLayout).
    #: [T] (Hash[String, Integer] | ActiveModel::IndexedRow::ExtendedIndexes) { (Array[untyped], Hash[String, Integer] | ActiveModel::IndexedRow::ExtendedIndexes) -> T } -> Array[T]
    def map_rows(column_map) # :nodoc:
      layout = RowLayout.new(@columns, column_map, @column_types)
      indexes = layout.indexes
      @rows.map { |row| yield layout.build(row), indexes }
    end

    # Skips building a RowLayout when the rows are already in the builder's slot order.
    #: [T] (ActiveModel::AttributeSet::Builder) { (Array[untyped], Hash[String, Integer] | ActiveModel::IndexedRow::ExtendedIndexes) -> T } -> Array[T]
    def map_rows_for_attributes(builder, &block) # :nodoc:
      indexes = builder.indexes
      names = builder.names
      # Ignored columns can leave holes in the builder's slots.
      if names.size == indexes.size && names.eql?(@columns)
        @rows.map { |row| yield row, indexes }
      else
        map_rows(indexes, &block)
      end
    end

    # Like #map_rows, but each row is laid out for the column map that
    # +column_map_for+ returns for that row's value of +column_name+, and
    # that value is yielded with the row. +column_map_for+ is called once
    # for each distinct value.
    #: [T] (String, ^(untyped) -> (Hash[String, Integer] | ActiveModel::IndexedRow::ExtendedIndexes)) { (Array[untyped], Hash[String, Integer] | ActiveModel::IndexedRow::ExtendedIndexes, untyped) -> T } -> Array[T]
    def map_rows_by(column_name, column_map_for) # :nodoc:
      index = @columns.index(column_name)
      layouts = {}

      @rows.map do |row|
        value = row[index]
        layout = layouts[value] ||= RowLayout.new(@columns, column_map_for.call(value), @column_types)
        yield layout.build(row), layout.indexes, value
      end
    end

    # Returns this result without the columns named, and those columns' values
    # by row. Both are in row order, so a caller can pair them up.
    #: (Array[String]) -> [Result, Array[Array[untyped]]]
    def extract_columns(names) # :nodoc:
      taken = names.map { |name| @columns.index(name) }
      kept = @columns.each_index.to_a - taken
      values = []

      # The columns are selected after the record's own, so each row splits.
      rows = if taken == (kept.size...@columns.size).to_a
        @rows.map { |row| values << row[kept.size..]; row[0, kept.size] }
      else
        @rows.map { |row| values << taken.map { |i| row[i] }; kept.map { |i| row[i] } }
      end

      rest = Result.new(@columns.values_at(*kept), rows, @column_types&.values_at(*kept),
                        affected_rows: @affected_rows)
      [rest, values]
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

    # Lays rows out the way a column map expects. Each column's slot is the
    # index generated in the reader/writer methods, so the values in a row
    # need to line up with those indexes.
    #
    # "Pending" columns are columns the schema didn't know about, so no
    # methods were generated for them, for example column aliases. They
    # are given indexes after the last one in the column map, and rows are
    # laid out with a proxy that wraps the column map with those extra
    # indexes (and the types the database gave them), so the column map
    # itself is never modified.
    #
    # The LUT is only built once a column is found out of place, so in the
    # common case (selected columns are in schema order) rows are used
    # as-is.
    class RowLayout # :nodoc:
      attr_reader :indexes

      # +column_types+ are the types of +columns+, by position, if the
      # database gave them.
      #: (Array[String], Hash[String, Integer] | ActiveModel::IndexedRow::ExtendedIndexes, ?(Array[ActiveModel::Type::Value?] | Hash[Integer, ActiveModel::Type::Value])?) -> void
      def initialize(columns, column_map, column_types = nil)
        shuffle_lut = nil
        pending = nil
        pending_types = nil
        last_slot = nil

        columns.each_with_index do |name, i|
          unless slot = column_map[name]
            pending ||= {}
            last_slot ||= ActiveModel::IndexedRow.max_slot(column_map)
            slot = pending[name] = (last_slot += 1)
            if type = column_types&.[](i)
              (pending_types ||= {})[slot] = type
            end
          end

          if shuffle_lut
            shuffle_lut << slot
          elsif slot != i
            shuffle_lut = (0...i).to_a << slot
          end
        end

        @indexes = if pending_types
          ActiveModel::IndexedRow::ExtendedIndexes.new(column_map, pending.freeze, pending_types.freeze)
        elsif pending
          ActiveModel::IndexedRow::ExtendedIndexes.new(column_map, pending.freeze)
        else
          column_map
        end
        @shuffle_lut = shuffle_lut
        @width = shuffle_lut.max + 1 if shuffle_lut
      end

      # Returns +row+ laid out by #indexes, as an Array.
      #: (Array[untyped]) -> Array[untyped]
      def build(row)
        return row unless @shuffle_lut

        shuffled = ActiveModel::IndexedRow.unset_row(@width)
        lut = @shuffle_lut
        i = 0
        while i < lut.size
          shuffled[lut[i]] = row[i]
          i += 1
        end
        shuffled.freeze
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
