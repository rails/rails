# frozen_string_literal: true

module ActiveRecord
  # Returns a record once for each time its key was looked up, as joining the
  # previous link would, and in the order of the lookup if that link is ordered.
  class DisableJoinsAssociationRelation < Relation # :nodoc:
    def initialize(klass, key, lookup_ids, ordered:)
      @key = key
      @lookup_ids = lookup_ids
      @repeated = lookup_ids.uniq.size < lookup_ids.size
      @ordered = ordered
      super(klass)
    end

    def first(limit = nil)
      return super unless ordered_by_ids?

      if limit
        records[0, limit] || []
      else
        records.first
      end
    end

    def reverse_order! # :nodoc:
      @lookup_ids = @lookup_ids.reverse if ordered_by_ids?
      super
    end

    def pluck(*column_names)
      return super if loaded? || !arranges_rows?

      if has_include?(column_names.first) || !group_values.empty? || !all_attributes?(column_names)
        load if limits_in_memory?
        return super
      end

      size = Array(@key).size
      rows_relation.pluck(*@key, *column_names).then do |rows|
        keys = rows.map { |row| @key.is_a?(Array) ? row.first(size) : row.first }
        values = arrange(rows, keys).map { |row| column_names.one? ? row.last : row.drop(size) }
        slice_rows(distinct_value ? values.uniq : values)
      end
    end

    def ids
      return super if loaded? || !(@ordered || @repeated) || !has_include?(primary_key) || !group_values.empty?
      except(:distinct).pluck(*primary_key).then(&:uniq)
    end

    def calculate(operation, column_name)
      return super unless @ordered || @repeated

      operation = operation.to_s.downcase
      counts_rows = operation == "count" && group_values.empty?
      multiplies = repeats_records? && %w[sum average].include?(operation)

      # An aggregate folds the rows before the limit applies, and counting with eager
      # loaded tables counts each record once. The limit of distinct rows counts
      # those, whichever they are.
      if counts_rows ? (distinct_value && column_name == :all) || has_include?(column_name) : !multiplies
        return clone.without_lookup!.calculate(operation, column_name)
      end

      return super if !repeats_records? || has_include?(column_name)
      return super if column_name && column_name != :all && !all_attributes?([column_name])

      case operation
      when "count"
        column_name = nil if column_name == :all
        except(:select, :includes).pluck(*(column_name || @key)).then do |values|
          column_name ? values.compact.size : values.size
        end
      when "sum"
        sums = except(:select, :order, :fallback_order, :limit, :offset).without_lookup!.group(*@key).calculate(:sum, column_name)
        sums.then { |sums| @lookup_ids.sum { |id| sums.fetch(id, 0) } }
      when "average"
        except(:select, :limit, :offset).pluck(column_name).then do |values|
          values = values.compact
          average = values.sum / values.size.to_d unless values.empty?
          values.first.is_a?(Float) ? average.to_f : average
        end
      end
    end

    def load_async
      limits_in_memory? || extracts_keys? || loads_once? ? load : super
    end

    # A query of its own, such as `update_all` or a subquery, can't apply the limit
    # in the order of the ids, so it is given the limited ids.
    def arel(aliases = nil, tables = nil) # :nodoc:
      return super if !limits_in_memory? || !primary_key
      # Counting rows or looking for one doesn't depend on which ones the limit keeps.
      return super if select_values == [FinderMethods::ONE_AS_ONE_LITERAL] && !(offset_value && repeats_records?)

      @arel ||= except(:limit, :offset).where!(primary_key => limited_ids).arel(aliases, tables)
    end

    # The other relation doesn't know the order of the ids either.
    def merge_into(relation) # :nodoc:
      return super if !limits_in_memory? || !primary_key

      if model.base_class == relation.model.base_class
        # Its conditions apply before the limit, as they would in a single query.
        ids = super(relation_with(relation.values)).limited_ids
        super
        relation.limit_value = relation.offset_value = nil
      else
        ids = limited_ids
        except(:limit, :offset).merge_into(relation)
      end

      relation.where_clause += except(:where).where!(primary_key => ids).where_clause
      relation
    end

    protected
      def limited_ids
        except(:select, :includes, :preload).pluck(*primary_key)
      end

      # The rows as the database returns them, one for each record.
      def without_lookup!
        @repeated = @ordered = false
        self
      end

    private
      def ordered_by_ids?
        @ordered && !reordering_value
      end

      # Eager loading returns a record once even where a join repeats it.
      def repeats_records?
        @repeated && !@none && !distinct_value && distinct_on_values.empty? && group_values.empty? && !eager_loading?
      end

      # Its limit counts the records, not the rows that are looked up.
      def loads_once?
        @repeated && !ordered_by_ids? && eager_loading?
      end

      def arranges_rows?
        !@none && (ordered_by_ids? || repeats_records?)
      end

      def limits_in_memory?
        arranges_rows? && has_limit_or_offset?
      end

      # The `select` may leave the key out of the records.
      def extracts_keys?
        arranges_rows? && !select_values.empty? && !eager_loading?
      end

      # The limit applies to the arranged records. There are no fewer of them than
      # rows, so in the order of the query that many rows are enough.
      def rows_relation
        relation = clone.without_lookup!
        relation.limit_value = (limit_value + offset_value.to_i if limit_value && !ordered_by_ids?)
        relation.offset_value = nil
        relation
      end

      # Its query picks the right records, but not in the order of the lookup.
      def compute_cache_version(*)
        load if limits_in_memory?
        super
      end

      def exec_queries(&block)
        return clone.without_lookup!.load(&block).records if loads_once?
        return super unless arranges_rows?

        if extracts_keys?
          names = Array(@key).each_index.map { |i| "__lookup_key_#{i}" }
          relation = rows_relation
          relation._select!(*Array(@key).zip(names).map { |column, name| table[column].as(name) })
          records = relation.extract_columns!(names).load(&block).records
          keys = cast_keys(relation.extracted_values || [])
        else
          records = has_limit_or_offset? ? rows_relation.load(&block).records : super
          keys = records.map { |record| @key.is_a?(Array) ? @key.map { |column| record[column] } : record[@key] }
        end

        slice_rows(arrange(records, keys))
      end

      def cast_keys(rows)
        types = Array(@key).map { |column| model.type_for_attribute(column) }
        rows.map do |row|
          values = types.zip(row).map { |type, value| type.deserialize(value) }
          @key.is_a?(Array) ? values : values.first
        end
      end

      def arrange(rows, keys)
        if ordered_by_ids?
          lookup_ids = repeats_records? ? @lookup_ids : @lookup_ids.uniq
          rows_by_key = rows.zip(keys).group_by(&:last)
          lookup_ids.flat_map { |id| rows_by_key.fetch(id, []) }.map(&:first)
        else
          times = @lookup_ids.tally
          rows.zip(keys).flat_map { |row, key| Array.new(times.fetch(key, 1), row) }
        end
      end

      def slice_rows(rows)
        rows = rows.drop(offset_value) if offset_value
        limit_value ? rows.take(limit_value) : rows
      end
  end
end
