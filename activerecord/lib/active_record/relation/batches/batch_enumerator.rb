# frozen_string_literal: true

module ActiveRecord
  module Batches
    class BatchEnumerator
      include Enumerable

      def initialize(of: 1000, start: nil, finish: nil, relation:, cursor:, order: :asc, use_ranges: nil) # :nodoc:
        @of       = of
        @relation = relation
        @start = start
        @finish = finish
        @cursor = cursor
        @order = order
        @use_ranges = use_ranges
      end

      # The cursor column value from which the BatchEnumerator starts, inclusive of the value.
      attr_reader :start #: top

      # The cursor column value at which the BatchEnumerator ends, inclusive of the value.
      attr_reader :finish #: top

      # The relation from which the BatchEnumerator yields batches.
      attr_reader :relation #: ActiveRecord::Relation

      # The column to use for batching.
      attr_reader :cursor #: String | Symbol | Array[String | Symbol]

      # The cursor column order.
      attr_reader :order #: :asc | :desc | Array[:asc | :desc]

      # Specifies whether to use range iteration (id >= x AND id <= y).
      attr_reader :use_ranges

      # The size of the batches yielded by the BatchEnumerator.
      #
      #: () -> Integer
      def batch_size
        @of
      end

      # Looping through a collection of records from the database (using the
      # `all` method, for example) is very inefficient since it will try to
      # instantiate all the objects at once.
      #
      # In that case, batch processing methods allow you to work with the
      # records in batches, thereby greatly reducing memory consumption.
      #
      # ```
      # Person.in_batches.each_record do |person|
      #   person.do_awesome_stuff
      # end
      #
      # Person.where("age > 21").in_batches(of: 10).each_record do |person|
      #   person.party_all_night!
      # end
      # ```
      #
      # If you do not provide a block to #each_record, it will return an Enumerator
      # for chaining with other methods:
      #
      # ```
      # Person.in_batches.each_record.with_index do |person, index|
      #   person.award_trophy(index + 1)
      # end
      # ```
      def each_record(&block)
        return to_enum(:each_record) unless block_given?

        @relation.to_enum(:in_batches, of: @of, start: @start, finish: @finish, load: true, cursor: @cursor, order: @order).each do |relation|
          relation.records.each(&block)
        end
      end

      # Deletes records in batches. Returns the total number of rows affected.
      #
      # ```
      # Person.in_batches.delete_all
      # ```
      #
      # See Relation#delete_all for details of how each batch is deleted.
      #
      #: () -> Integer
      def delete_all
        sum(&:delete_all)
      end

      # Updates records in batches. Returns the total number of rows affected.
      #
      # ```
      # Person.in_batches.update_all("age = age + 1")
      # ```
      #
      # See Relation#update_all for details of how each batch is updated.
      #
      #: (String | Array[top] | Hash[String | Symbol, top]) -> Integer
      def update_all(updates)
        sum do |relation|
          relation.update_all(updates)
        end
      end

      # Touches records in batches. Returns the total number of rows affected.
      #
      # ```
      # Person.in_batches.touch_all
      # ```
      #
      # See Relation#touch_all for details of how each batch is touched.
      def touch_all(...)
        sum do |relation|
          relation.touch_all(...)
        end
      end

      # Destroys records in batches. Returns the total number of rows affected.
      #
      # ```
      # Person.where(age: ...10).in_batches.destroy_all
      # ```
      #
      # See Relation#destroy_all for details of how each batch is destroyed.
      #
      #: () -> Integer
      def destroy_all
        sum do |relation|
          relation.destroy_all.count(&:destroyed?)
        end
      end

      # Yields an ActiveRecord::Relation object for each batch of records.
      #
      # ```
      # Person.in_batches.each do |relation|
      #   relation.update_all(awesome: true)
      # end
      # ```
      def each(&block)
        enum = @relation.to_enum(:in_batches, of: @of, start: @start, finish: @finish, load: false, cursor: @cursor, order: @order, use_ranges: @use_ranges)
        return enum.each(&block) if block_given?
        enum
      end
    end
  end
end
