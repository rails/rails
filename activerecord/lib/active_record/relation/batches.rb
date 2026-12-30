# frozen_string_literal: true

# :markup: rdoc

require "active_record/relation/batches/batch_enumerator"

module ActiveRecord
  # = Active Record \Batches
  module Batches
    ORDER_IGNORE_MESSAGE = "Scoped order is ignored, use :cursor with :order to configure custom order."
    DEFAULT_ORDER = :asc

    # Looping through a collection of records from the database
    # (using the Scoping::Named::ClassMethods.all method, for example)
    # is very inefficient since it will try to instantiate all the objects at once.
    #
    # In that case, batch processing methods allow you to work
    # with the records in batches, thereby greatly reducing memory consumption.
    #
    # The #find_each method uses #find_in_batches with a batch size of 1000 (or as
    # specified by the +:batch_size+ option).
    #
    #   Person.find_each do |person|
    #     person.do_awesome_stuff
    #   end
    #
    #   Person.where("age > 21").find_each do |person|
    #     person.party_all_night!
    #   end
    #
    # If you do not provide a block to #find_each, it will return an Enumerator
    # for chaining with other methods:
    #
    #   Person.find_each.with_index do |person, index|
    #     person.award_trophy(index + 1)
    #   end
    #
    # ==== Options
    # * <tt>:batch_size</tt> - Specifies the size of the batch. Defaults to 1000.
    # * <tt>:start</tt> - Specifies the cursor column value to start from, inclusive of the value.
    # * <tt>:finish</tt> - Specifies the cursor column value to end at, inclusive of the value.
    # * <tt>:error_on_ignore</tt> - Overrides the application config to specify if an error should be raised when
    #   an order is present in the relation.
    # * <tt>:cursor</tt> - Specifies the column to use for batching (can be a column name or an array
    #   of column names). Defaults to primary key.
    # * <tt>:order</tt> - Specifies the cursor column order (can be +:asc+ or +:desc+ or an array consisting
    #   of :asc or :desc). Defaults to +:asc+.
    #
    #     class Order < ActiveRecord::Base
    #       self.primary_key = [:id_1, :id_2]
    #     end
    #
    #     Order.find_each(order: [:asc, :desc])
    #
    #   In the above code, +id_1+ is sorted in ascending order and +id_2+ in descending order.
    #
    # Limits are honored, and if present there is no requirement for the batch
    # size: it can be less than, equal to, or greater than the limit.
    #
    # The options +start+ and +finish+ are especially useful if you want
    # multiple workers dealing with the same processing queue. You can make
    # worker 1 handle all the records between id 1 and 9999 and worker 2
    # handle from 10000 and beyond by setting the +:start+ and +:finish+
    # option on each worker.
    #
    #   # In worker 1, let's process until 9999 records.
    #   Person.find_each(finish: 9_999) do |person|
    #     person.party_all_night!
    #   end
    #
    #   # In worker 2, let's process from record 10_000 and onwards.
    #   Person.find_each(start: 10_000) do |person|
    #     person.party_all_night!
    #   end
    #
    # NOTE: Order can be ascending (:asc) or descending (:desc). It is automatically set to
    # ascending on the primary key ("id ASC").
    # This also means that this method only works when the cursor column is
    # orderable (e.g. an integer or string).
    #
    # NOTE: When using custom columns for batching, they should include at least one unique column
    # (e.g. primary key) as a tiebreaker. Also, to reduce the likelihood of race conditions,
    # all columns should be static (unchangeable after it was set).
    #
    # NOTE: By its nature, batch processing is subject to race conditions if
    # other processes are modifying the database.
    def find_each(start: nil, finish: nil, batch_size: 1000, error_on_ignore: nil, cursor: primary_key, order: DEFAULT_ORDER, &block)
      if block_given?
        find_in_batches(start: start, finish: finish, batch_size: batch_size, error_on_ignore: error_on_ignore, cursor: cursor, order: order) do |records|
          records.each(&block)
        end
      else
        enum_for(:find_each, start: start, finish: finish, batch_size: batch_size, error_on_ignore: error_on_ignore, cursor: cursor, order: order) do
          relation = distinct_on_values.any? ? distinct_on_rows : self
          cursor = Array(cursor)
          batch_directions = build_batch_directions(cursor, order)
          apply_limits(relation, start, finish, batch_directions, build_batch_predicate(cursor, batch_directions)).size
        end
      end
    end

    # Yields each batch of records that was found by the find options as
    # an array.
    #
    #   Person.where("age > 21").find_in_batches do |group|
    #     sleep(50) # Make sure it doesn't get too crowded in there!
    #     group.each { |person| person.party_all_night! }
    #   end
    #
    # If you do not provide a block to #find_in_batches, it will return an Enumerator
    # for chaining with other methods:
    #
    #   Person.find_in_batches.with_index do |group, batch|
    #     puts "Processing group ##{batch}"
    #     group.each(&:recover_from_last_night!)
    #   end
    #
    # To be yielded each record one by one, use #find_each instead.
    #
    # ==== Options
    # * <tt>:batch_size</tt> - Specifies the size of the batch. Defaults to 1000.
    # * <tt>:start</tt> - Specifies the cursor column value to start from, inclusive of the value.
    # * <tt>:finish</tt> - Specifies the cursor column value to end at, inclusive of the value.
    # * <tt>:error_on_ignore</tt> - Overrides the application config to specify if an error should be raised when
    #   an order is present in the relation.
    # * <tt>:cursor</tt> - Specifies the column to use for batching (can be a column name or an array
    #   of column names). Defaults to primary key.
    # * <tt>:order</tt> - Specifies the cursor column order (can be +:asc+ or +:desc+ or an array consisting
    #   of :asc or :desc). Defaults to +:asc+.
    #
    #     class Order < ActiveRecord::Base
    #       self.primary_key = [:id_1, :id_2]
    #     end
    #
    #     Order.find_in_batches(order: [:asc, :desc])
    #
    #   In the above code, +id_1+ is sorted in ascending order and +id_2+ in descending order.
    #
    # Limits are honored, and if present there is no requirement for the batch
    # size: it can be less than, equal to, or greater than the limit.
    #
    # The options +start+ and +finish+ are especially useful if you want
    # multiple workers dealing with the same processing queue. You can make
    # worker 1 handle all the records between id 1 and 9999 and worker 2
    # handle from 10000 and beyond by setting the +:start+ and +:finish+
    # option on each worker.
    #
    #   # Let's process from record 10_000 on.
    #   Person.find_in_batches(start: 10_000) do |group|
    #     group.each { |person| person.party_all_night! }
    #   end
    #
    # NOTE: Order can be ascending (:asc) or descending (:desc). It is automatically set to
    # ascending on the primary key ("id ASC").
    # This also means that this method only works when the cursor column is
    # orderable (e.g. an integer or string).
    #
    # NOTE: When using custom columns for batching, they should include at least one unique column
    # (e.g. primary key) as a tiebreaker. Also, to reduce the likelihood of race conditions,
    # all columns should be static (unchangeable after it was set).
    #
    # NOTE: By its nature, batch processing is subject to race conditions if
    # other processes are modifying the database.
    def find_in_batches(start: nil, finish: nil, batch_size: 1000, error_on_ignore: nil, cursor: primary_key, order: DEFAULT_ORDER)
      relation = self
      unless block_given?
        return to_enum(:find_in_batches, start: start, finish: finish, batch_size: batch_size, error_on_ignore: error_on_ignore, cursor: cursor, order: order) do
          relation = distinct_on_rows if distinct_on_values.any?
          cursor = Array(cursor)
          batch_directions = build_batch_directions(cursor, order)
          total = apply_limits(relation, start, finish, batch_directions, build_batch_predicate(cursor, batch_directions)).size
          (total - 1).div(batch_size) + 1
        end
      end

      in_batches(of: batch_size, start: start, finish: finish, load: true, error_on_ignore: error_on_ignore, cursor: cursor, order: order) do |batch|
        yield batch.to_a
      end
    end

    # Yields ActiveRecord::Relation objects to work with a batch of records.
    #
    #   Person.where("age > 21").in_batches do |relation|
    #     relation.delete_all
    #     sleep(10) # Throttle the delete queries
    #   end
    #
    # If you do not provide a block to #in_batches, it will return a
    # BatchEnumerator which is enumerable.
    #
    #   Person.in_batches.each_with_index do |relation, batch_index|
    #     puts "Processing relation ##{batch_index}"
    #     relation.delete_all
    #   end
    #
    # Examples of calling methods on the returned BatchEnumerator object:
    #
    #   Person.in_batches.delete_all
    #   Person.in_batches.update_all(awesome: true)
    #   Person.in_batches.each_record(&:party_all_night!)
    #
    # ==== Options
    # * <tt>:of</tt> - Specifies the size of the batch. Defaults to 1000.
    # * <tt>:load</tt> - Specifies if the relation should be loaded. Defaults to false.
    # * <tt>:start</tt> - Specifies the cursor column value to start from, inclusive of the value.
    # * <tt>:finish</tt> - Specifies the cursor column value to end at, inclusive of the value.
    # * <tt>:error_on_ignore</tt> - Overrides the application config to specify if an error should be raised when
    #   an order is present in the relation.
    # * <tt>:cursor</tt> - Specifies the column to use for batching (can be a column name or an array
    #   of column names). Defaults to primary key.
    # * <tt>:order</tt> - Specifies the cursor column order (can be +:asc+ or +:desc+ or an array consisting
    #   of :asc or :desc). Defaults to +:asc+.
    #
    #     class Order < ActiveRecord::Base
    #       self.primary_key = [:id_1, :id_2]
    #     end
    #
    #     Order.in_batches(order: [:asc, :desc])
    #
    #   In the above code, +id_1+ is sorted in ascending order and +id_2+ in descending order.
    #
    # * <tt>:use_ranges</tt> - Specifies whether to use range iteration (id >= x AND id <= y).
    #   It can make iterating over the whole or almost whole tables several times faster.
    #   Only whole table iterations use this style of iteration by default. You can disable this behavior by passing +false+.
    #   If you iterate over the table and the only condition is, e.g., <tt>archived_at: nil</tt> (and only a tiny fraction
    #   of the records are archived), it makes sense to opt in to this approach.
    #
    # Limits are honored, and if present there is no requirement for the batch
    # size, it can be less than, equal, or greater than the limit.
    #
    # The options +start+ and +finish+ are especially useful if you want
    # multiple workers dealing with the same processing queue. You can make
    # worker 1 handle all the records between id 1 and 9999 and worker 2
    # handle from 10000 and beyond by setting the +:start+ and +:finish+
    # option on each worker.
    #
    #   # Let's process from record 10_000 on.
    #   Person.in_batches(start: 10_000).update_all(awesome: true)
    #
    # An example of calling where query method on the relation:
    #
    #   Person.in_batches.each do |relation|
    #     relation.update_all('age = age + 1')
    #     relation.where('age > 21').update_all(should_party: true)
    #     relation.where('age <= 21').delete_all
    #   end
    #
    # NOTE: If you are going to iterate through each record, you should call
    # #each_record on the yielded BatchEnumerator:
    #
    #   Person.in_batches.each_record(&:party_all_night!)
    #
    # NOTE: Order can be ascending (:asc) or descending (:desc). It is automatically set to
    # ascending on the primary key ("id ASC").
    # This also means that this method only works when the cursor column is
    # orderable (e.g. an integer or string).
    #
    # NOTE: When using custom columns for batching, they should include at least one unique column
    # (e.g. primary key) as a tiebreaker. Also, to reduce the likelihood of race conditions,
    # all columns should be static (unchangeable after it was set).
    #
    # NOTE: By its nature, batch processing is subject to race conditions if
    # other processes are modifying the database.
    def in_batches(of: 1000, start: nil, finish: nil, load: false, error_on_ignore: nil, cursor: primary_key, order: DEFAULT_ORDER, use_ranges: nil, &block)
      ensure_valid_options_for_batching!(cursor, start, finish, order)

      unless effective_order_values.empty? || distinct_on_values.any?
        act_on_ignored_order(error_on_ignore)
      end

      unless block
        return BatchEnumerator.new(of: of, start: start, finish: finish, relation: self, cursor: cursor, order: order, use_ranges: use_ranges)
      end

      cursor = Array(cursor).map(&:to_s)
      batch_limit = of

      if limit_value
        return if limit_value == 0

        remaining   = limit_value
        batch_limit = remaining if remaining < batch_limit
      end

      if self.loaded?
        batch_on_loaded_relation(
          relation: self,
          start: start,
          finish: finish,
          cursor: cursor,
          order: order,
          batch_limit: batch_limit,
          &block
        )
      elsif distinct_on_values.any?
        batch_on_distinct_on_relation(start: start, finish: finish, load: load, cursor: cursor, order: order, batch_limit: batch_limit, &block)
      else
        batch_on_unloaded_relation(
          relation: self,
          start: start,
          finish: finish,
          load: load,
          cursor: cursor,
          order: order,
          use_ranges: use_ranges,
          remaining: remaining,
          batch_limit: batch_limit,
          &block
        )
      end
    end

    protected
      # Unlike `pluck`, returns each record once, so that the limit counts records.
      def pluck_cursor(cursor) # :nodoc:
        return pluck(*cursor) if group_values.any? || !has_include?(cursor.first)

        apply_join_dependency(eager_loading: false) do |relation, join_dependency|
          own = relation.without_removable_joins
          relation.distinct! if !own && limit_needs_distinct_records?(join_dependency)
          (own || relation).pluck(*cursor)
        end
      end

    private
      def ensure_valid_options_for_batching!(cursor, start, finish, order)
        cursor = Array(cursor).map(&:to_s)

        if start && Array(start).size != cursor.size
          raise ArgumentError, ":start must contain one value per cursor column"
        end

        if finish && Array(finish).size != cursor.size
          raise ArgumentError, ":finish must contain one value per cursor column"
        end

        if (Array(primary_key) - cursor).any?
          indexes = model.schema_cache.indexes(table_name)
          unique_index = indexes.find { |index| index.unique && index.where.nil? && (Array(index.columns) - cursor).empty? }

          unless unique_index
            raise ArgumentError, ":cursor must include a primary key or other unique column(s)"
          end
        end

        if (Array(order) - [:asc, :desc]).any?
          raise ArgumentError, ":order must be :asc or :desc or an array consisting of :asc or :desc, got #{order.inspect}"
        end
      end

      def apply_limits(relation, start, finish, batch_directions, batch_predicate)
        relation = apply_start_limit(relation, start, batch_directions, batch_predicate) if start
        relation = apply_finish_limit(relation, finish, batch_directions, batch_predicate) if finish
        relation
      end

      def apply_start_limit(relation, start, batch_directions, batch_predicate)
        operators = batch_directions.map do |order|
          order == :desc ? :lteq : :gteq
        end
        relation.where(batch_predicate.call(start, operators))
      end

      def apply_finish_limit(relation, finish, batch_directions, batch_predicate)
        operators = batch_directions.map do |order|
          order == :desc ? :gteq : :lteq
        end
        relation.where(batch_predicate.call(finish, operators))
      end

      # Only for speed: (a, b) > (x, y) selects the same rows as a > x OR (a = x AND b > y),
      # but PostgreSQL and SQLite read an index on (a, b) from (x, y) instead of from its start.
      def build_batch_predicate(cursor, batch_directions)
        row_values = cursor.size > 1 && batch_directions.uniq.size == 1 &&
          model.with_connection(&:supports_row_value_comparison?)
        return ->(values, operators) { column_batch_condition(cursor, values, operators) } unless row_values

        leading_bound = model.with_connection(&:row_value_comparison_needs_leading_bound?)
        attributes = cursor.map { |column_name| predicate_builder.predicate_attribute(table[column_name]) }
        ->(values, operators) { row_value_condition(attributes, values, operators.last, leading_bound) }
      end

      def column_batch_condition(cursor, values, operators)
        cursor_positions = cursor.zip(Array(values), operators)

        first_clause_column, first_clause_value, operator = cursor_positions.pop
        where_clause = predicate_builder[first_clause_column, first_clause_value, operator]

        cursor_positions.reverse_each do |column_name, value, operator|
          where_clause = predicate_builder[column_name, value, operator == :lteq ? :lt : :gt].or(
            predicate_builder[column_name, value, :eq].and(where_clause)
          )
        end

        where_clause
      end

      def row_value_condition(attributes, values, operator, leading_bound)
        binds = attributes.zip(Array(values)).map do |attribute, value|
          predicate_builder.build_bind_attribute(attribute, value)
        end
        condition = Arel::Nodes::Grouping.new(attributes).public_send(operator, Arel::Nodes::Grouping.new(binds))

        if leading_bound
          leading_operator = operator.in?([:gt, :gteq]) ? :gteq : :lteq
          leading_bind = predicate_builder.build_bind_attribute(attributes.first, Array(values).first)
          condition = attributes.first.public_send(leading_operator, leading_bind).and(condition)
        end

        condition
      end

      def build_batch_directions(cursor, order)
        orders = Array(order)
        cursor.each_index.map do |index|
          orders[index] || DEFAULT_ORDER
        end
      end

      # Build operators for the next batch: the last column uses a strict
      # comparison to exclude the current cursor, while earlier columns use
      # inclusive comparisons so later columns can advance when they are equal.
      def build_batch_continuation_operators(directions)
        operators = directions.map { |direction| direction == :desc ? :lteq : :gteq }
        operators.pop
        operators << (directions.last == :desc ? :lt : :gt)
      end

      def act_on_ignored_order(error_on_ignore)
        raise_error = (error_on_ignore.nil? ? ActiveRecord.error_on_ignored_order : error_on_ignore)

        if raise_error
          raise ArgumentError.new(ORDER_IGNORE_MESSAGE)
        elsif model.logger
          message = ORDER_IGNORE_MESSAGE
          source_location = LogSubscriber.backtrace_cleaner.first_clean_frame
          message += " (#{source_location})" if source_location
          model.logger.warn(message)
        end
      end

      def batch_on_loaded_relation(relation:, start:, finish:, cursor:, order:, batch_limit:)
        records = relation.to_a
        order = build_batch_directions(cursor, order)

        if start || finish
          records = records.filter do |record|
            values = record_cursor_values(record, cursor)

            (start.nil? || compare_values_for_order(values, Array(start), order) >= 0) &&
              (finish.nil? || compare_values_for_order(values, Array(finish), order) <= 0)
          end
        end

        records.sort! do |record1, record2|
          values1 = record_cursor_values(record1, cursor)
          values2 = record_cursor_values(record2, cursor)
          compare_values_for_order(values1, values2, order)
        end

        base_relation = relation.except(:limit, :offset, :order, :fallback_order, :distinct_on)

        records.each_slice(batch_limit) do |subrecords|
          values = subrecords.pluck(*cursor)
          subrelation = base_relation.rewhere(cursor => values)
          subrelation.load_records(subrecords)

          yield subrelation
        end

        nil
      end

      def batch_on_distinct_on_relation(start:, finish:, load:, cursor:, order:, batch_limit:)
        # DISTINCT ON picks its rows again in every query, so writes in one
        # batch would change the rows it keeps in the next. Pick them once.
        batch_directions = build_batch_directions(cursor, order)
        kept = distinct_on_rows.except(:includes).reorder(cursor.zip(batch_directions).to_h)
        kept = apply_limits(kept, start, finish, batch_directions, build_batch_predicate(cursor, batch_directions))

        kept.pluck(*cursor).each_slice(batch_limit) do |values|
          batch = except(:limit, :offset).where(cursor => values).distinct_on_rows.order(kept.order_values)
          yield load ? batch.load : batch
        end

        nil
      end

      def record_cursor_values(record, cursor)
        cursor.map { |column| record.read_attr(column) }
      end

      # This is a custom implementation of `<=>` operator,
      # which also takes into account how the collection will be ordered.
      def compare_values_for_order(values1, values2, order)
        values1.each_with_index do |element1, index|
          element2 = values2[index]
          direction = order[index]
          comparison = element1 <=> element2
          comparison = -comparison if direction == :desc
          return comparison if comparison != 0
        end

        0
      end

      def build_range_batch_relation(batch_relation, values_last, batch_directions, batch_predicate)
        yielded_relation = apply_finish_limit(batch_relation, values_last, batch_directions, batch_predicate)
        yielded_relation = yielded_relation.except(:limit, :order, :fallback_order)
        yielded_relation.skip_query_cache!(false)
      end

      def batch_on_unloaded_relation(relation:, start:, finish:, load:, cursor:, order:, use_ranges:, remaining:, batch_limit:)
        batch_directions = build_batch_directions(cursor, order)
        batch_predicate = build_batch_predicate(cursor, batch_directions)
        yielded_scope = relation.except(:limit, :offset)
        relation = relation.reorder(cursor.zip(batch_directions).to_h).limit(batch_limit)
        relation = apply_limits(relation, start, finish, batch_directions, batch_predicate)

        relation.skip_query_cache! # Retaining the results in the query cache would undermine the point of batching
        batch_relation = relation

        if offset_value
          # The offset applies only once, so only the first query has it.
          relation = relation.except(:offset)

          unless load
            # Plucking only the cursor would drop a custom select, and with it
            # the DISTINCT that decides which rows the offset counts.
            select = select_values.first
            select = select.sql_with_placeholders if select.is_a?(Arel::Nodes::BoundSqlLiteral)
            distinct = !eager_loading? && /\A\s*DISTINCT\b(?!\s+ON\b)/i === select

            if distinct
              columns = batch_relation.arel_columns(select_values)
              start = batch_relation.except(:includes).pick(*columns, *cursor)&.last(cursor.size)
            else
              start = batch_relation.pick(*cursor)
            end

            return if start.nil?
            batch_relation = relation = apply_start_limit(relation, start, batch_directions, batch_predicate)
          end
        end

        empty_scope = to_sql == model.unscoped.all.to_sql
        operators = build_batch_continuation_operators(batch_directions)
        use_ranges = !load && ((empty_scope && use_ranges != false) || use_ranges)

        loop do
          if use_ranges
            # Efficiently peek at the last value for the next batch using offset and limit.
            values_size = remaining ? [batch_limit, remaining].min : batch_limit
            values_last = batch_relation.offset(values_size - 1).limit(1).pluck_cursor(cursor).first

            # If the last value is not found using offset, there is at most one more batch of size < batch_limit.
            # Retry by getting the whole list of remaining values so that we have the exact size and last value.
            unless values_last
              values = batch_relation.pluck_cursor(cursor)
              values_size = values.size
              values_last = values.last
            end

            # Finally, build the yielded relation if at least one value found.
            yielded_relation = build_range_batch_relation(batch_relation, values_last, batch_directions, batch_predicate) if values_last
          else
            records = batch_relation.records if load
            values = load ? records.pluck(*cursor) : batch_relation.pluck_cursor(cursor)
            values_size = values.size
            values_last = values.last
            yielded_relation = yielded_scope.rewhere(cursor => values)
            yielded_relation.load_records(records) if load
          end

          break if values_size == 0

          if [values_last].flatten.any?(nil)
            raise ArgumentError, "Not all of the batch cursor columns were included in the custom select clause "\
                                  "or some columns contain nil."
          end

          yield yielded_relation

          # The limit counts joined rows, not records, when eager loading.
          rows_count = (batch_relation.eager_loaded_rows_count if load) || values_size
          break if rows_count < batch_relation.limit_value

          if limit_value
            remaining -= values_size

            if remaining == 0
              # Saves a useless iteration when the limit is a multiple of the
              # batch size.
              break
            elsif remaining < batch_limit
              relation = relation.limit(remaining)
            end
          end

          cursor_value = values_last
          batch_relation = relation.where(batch_predicate.call(cursor_value, operators))
        end

        nil
      end
  end
end
