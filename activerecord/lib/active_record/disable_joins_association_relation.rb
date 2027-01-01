# frozen_string_literal: true

module ActiveRecord
  class DisableJoinsAssociationRelation < Relation # :nodoc:
    attr_reader :ids, :key

    def initialize(klass, key, ids)
      @ids = ids.uniq
      @key = key
      super(klass)
    end

    def limit(value)
      has_limit_or_offset? ? super.to_a : records.take(value)
    end

    def first(limit = nil)
      if limit
        records[0, limit] || []
      else
        records.first
      end
    end

    def pluck(*)
      load if has_limit_or_offset?
      super
    end

    def load_async
      has_limit_or_offset? ? load : super
    end

    # A query of its own, such as `update_all` or a subquery, can't pick the records
    # in the order of the ids, so it is given the ones that are picked here.
    def arel(aliases = nil, tables = nil) # :nodoc:
      return super if !has_limit_or_offset? || !primary_key
      # Looking for a row doesn't depend on which are picked.
      return super if select_values == [FinderMethods::ONE_AS_ONE_LITERAL]

      @arel ||= begin
        picked = except(:select, :includes, :preload).pluck(*primary_key)
        unlimited.where!(primary_key => picked).arel(aliases, tables)
      end
    end

    private
      def unlimited
        relation = clone
        relation.limit_value = relation.offset_value = nil
        relation
      end

      # The limit and offset pick from the reordered records, not from the rows.
      def exec_queries(&block)
        return order_by_ids(super) unless has_limit_or_offset?

        records = unlimited.load(&block).records.drop(offset_value.to_i)
        limit_value ? records.take(limit_value) : records
      end

      def order_by_ids(records)
        records_by_id = records.group_by do |record|
          if key.is_a?(Array)
            key.map { |column| record[column] }
          else
            record[key]
          end
        end

        ids.flat_map { |id| records_by_id[id] }.compact
      end
  end
end
