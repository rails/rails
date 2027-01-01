# frozen_string_literal: true

module ActiveRecord
  class DisableJoinsAssociationRelation < Relation # :nodoc:
    def initialize(klass, key, lookup_ids)
      @key = key
      @lookup_ids = lookup_ids.uniq
      @ordered = true
      super(klass)
    end

    def limit(value)
      return super unless ordered_by_ids?
      has_limit_or_offset? ? super.to_a : records.take(value)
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
      return super if loaded? || @none || !ordered_by_ids?

      if has_include?(column_names.first) || !group_values.empty? || !all_attributes?(column_names)
        load if limits_in_memory?
        return super
      end

      size = Array(@key).size
      rows_relation.pluck(*@key, *column_names).then do |rows|
        keys = rows.map { |row| @key.is_a?(Array) ? row.first(size) : row.first }
        values = arrange(rows, keys).map { |row| column_names.one? ? row.last : row.drop(size) }
        pick(distinct_value ? values.uniq : values)
      end
    end

    def ids
      return super if loaded? || !ordered_by_ids? || !has_include?(primary_key) || !group_values.empty?
      except(:distinct).pluck(*primary_key).then(&:uniq)
    end

    def load_async
      limits_in_memory? || extracts_keys? ? load : super
    end

    # A query of its own, such as `update_all` or a subquery, can't pick the records
    # in the order of the ids, so it is given the ones that are picked here.
    def arel(aliases = nil, tables = nil) # :nodoc:
      return super if !limits_in_memory? || !primary_key
      # Counting rows or looking for one doesn't depend on which are picked.
      return super if select_values == [FinderMethods::ONE_AS_ONE_LITERAL]

      @arel ||= begin
        picked = except(:select, :includes, :preload).pluck(*primary_key)
        rows_relation.where!(primary_key => picked).arel(aliases, tables)
      end
    end

    protected
      def in_query_order!
        @ordered = false
        self
      end

    private
      def ordered_by_ids?
        @ordered && !reordering_value
      end

      def limits_in_memory?
        ordered_by_ids? && has_limit_or_offset?
      end

      # The `select` may leave the key out of the records.
      def extracts_keys?
        ordered_by_ids? && !select_values.empty? && !eager_loading?
      end

      # The rows as the database returns them. The limit and offset pick from the
      # arranged ones.
      def rows_relation
        relation = clone.in_query_order!
        relation.limit_value = relation.offset_value = nil
        relation
      end

      def exec_queries(&block)
        return super if @none || !ordered_by_ids?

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

        pick(arrange(records, keys))
      end

      def cast_keys(rows)
        types = Array(@key).map { |column| model.type_for_attribute(column) }
        rows.map do |row|
          values = types.zip(row).map { |type, value| type.deserialize(value) }
          @key.is_a?(Array) ? values : values.first
        end
      end

      def arrange(rows, keys)
        rows_by_key = rows.zip(keys).group_by(&:last)
        @lookup_ids.flat_map { |id| rows_by_key.fetch(id, []) }.map(&:first)
      end

      def pick(rows)
        rows = rows.drop(offset_value) if offset_value
        limit_value ? rows.take(limit_value) : rows
      end
  end
end
