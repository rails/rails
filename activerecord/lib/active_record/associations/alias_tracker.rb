# frozen_string_literal: true

require "active_support/core_ext/string/conversions"

module ActiveRecord
  module Associations
    # Keeps track of table aliases for ActiveRecord::Associations::JoinDependency
    class AliasTracker # :nodoc:
      # What a name has in place of a count once it is reserved for a join with
      # an explicit alias: the alias the name is made from, which is the name
      # itself unless it is for a table a through association goes through,
      # and the association that is joined. It is kept in the aliases
      # themselves, since they are all that is shared with the tracker of the
      # joins in an association scope.
      Reservation = Data.define(:name, :alias_name, :association_name) do
        def derived?
          name != alias_name
        end

        def to_s
          derived? ? "'#{name}' made from the alias '#{alias_name}'" : "'#{name}'"
        end
      end
      private_constant :Reservation

      def self.create(pool, initial_table, joins, aliases = nil, limits_per_record: true)
        pool.with_connection do |connection|
          if joins.empty?
            aliases ||= Hash.new(0)
          elsif aliases
            default_proc = aliases.default_proc || proc { 0 }
            aliases.default_proc = proc { |h, k|
              h[k] = initial_count_for(connection, k, joins) + default_proc.call(h, k)
            }
          else
            aliases = Hash.new { |h, k|
              h[k] = initial_count_for(connection, k, joins)
            }
          end
          aliases[initial_table] = 1 unless aliases.fetch(initial_table, nil).is_a?(Reservation)
          new(connection.table_alias_length, aliases, connection.supports_lateral_joins?,
              connection.supports_window_functions?, limits_per_record)
        end
      end

      def self.initial_count_for(connection, name, table_joins)
        quoted_name_escaped = nil
        name_escaped = nil

        counts = table_joins.map do |join|
          if join.is_a?(Arel::Nodes::StringJoin)
            # quoted_name_escaped should be case ignored as some database adapters (Oracle) return quoted name in uppercase
            quoted_name_escaped ||= Regexp.escape(connection.quote_table_name(name))
            name_escaped ||= Regexp.escape(name)

            # Table names + table aliases
            join.string.scan(
              /JOIN(?:\s+\w+)?\s+(?:\S+\s+)?(?:#{quoted_name_escaped}|#{name_escaped})\sON/i
            ).size
          elsif join.is_a?(Arel::Nodes::Join)
            join.left.name == name ? 1 : 0
          else
            raise ArgumentError, "joins list should be initialized by list of Arel::Nodes::Join"
          end
        end

        counts.sum
      end

      # table_joins is an array of arel joins which might conflict with the aliases we assign here
      def initialize(table_alias_length, aliases, supports_lateral_joins = false,
                     supports_window_functions = false, limits_per_record = true)
        @aliases = aliases
        @table_alias_length = table_alias_length
        @supports_lateral_joins = supports_lateral_joins
        @supports_window_functions = supports_window_functions
        @limits_per_record = limits_per_record
        @orders = []
      end

      # Note the reflections a chain only passes through, which share a join.
      # Read off the connection up front, like +table_alias_length+, so that
      # building a join can ask without leasing one of its own.
      def supports_lateral_joins?
        @supports_lateral_joins
      end

      def supports_window_functions?
        @supports_window_functions
      end

      # A query that joins the association only to pick which owners it loads
      # says no: it is not the one those owners come back from.
      def limits_per_record?
        @limits_per_record
      end

      def aliased_table_for(arel_table, table_name = nil)
        requested = table_name
        table_name ||= arel_table.name
        count = aliases[table_name]

        if count == 0
          # If it's zero, we can have our table_name
          aliases[table_name] = 1
          arel_table = arel_table.alias(table_name) if arel_table.name != table_name
        else
          # A requested name that is reserved is taken, like any other name in
          # use. The name of the table itself is the one the join is written
          # with, so there is no other name to fall back to.
          raise_reserved(count) if !requested && count.is_a?(Reservation)

          # Otherwise, we need to use an alias
          aliased_name = table_alias_for(yield)

          # Update the count
          count = aliases[aliased_name]
          raise_reserved(count) if count.is_a?(Reservation)
          count = aliases[aliased_name] = count + 1

          if count > 1
            aliased_name = "#{truncate(aliased_name)}_#{count}"
            reservation = aliases.fetch(aliased_name, nil)
            raise_reserved(reservation) if reservation.is_a?(Reservation)
          end

          arel_table = arel_table.alias(aliased_name)
        end

        arel_table
      end

      # Reserves `name` for the join of the association `association_name`
      # that is given the explicit alias `alias_name`. The name is the alias,
      # or a name made from it for a table a through association goes through.
      # It is used as it is, so it must be free: it is never suffixed or
      # truncated.
      def reserve(name, alias_name, association_name)
        reservation = Reservation.new(name, alias_name, association_name)

        if name.length > @table_alias_length
          raise ArgumentError,
            "The table alias #{reservation} is longer than the #{@table_alias_length} characters the database allows."
        end

        # Reading the count also counts the string joins and the Arel joins
        # that use the name.
        count = aliases[name]

        if count.is_a?(Reservation)
          raise_given_more_than_once(reservation, count)
        elsif count != 0
          raise ArgumentError, "The table alias #{reservation} is already the name of a table in the query."
        end

        aliases[name] = reservation
      end

      attr_reader :aliases

      # The orders a join of this query asks the query around it for: a join
      # does not keep the order of a subquery it reads.
      attr_reader :orders

      private
        def raise_reserved(reservation)
          raise ArgumentError,
            "The table alias #{reservation} given with `_as` is also the name of another joined table. " \
            "Give one of the two joins a different alias."
        end

        def raise_given_more_than_once(*reservations)
          message = "The table alias '#{reservations.first.name}' is given to more than one join."

          # The name was not given as it is for a table a through association
          # goes through, so say where it comes from.
          if (derived = reservations.find(&:derived?))
            message = "#{message.chomp(".")}: it is also the name made from the alias '#{derived.alias_name}' " \
              "for a table that the association '#{derived.association_name}' goes through. " \
              "Give one of the two joins a different alias."
          end

          raise ArgumentError, message
        end

        def table_alias_for(table_name)
          table_name[0...@table_alias_length].tr(".", "_")
        end

        def truncate(name)
          name.slice(0, @table_alias_length - 2)
        end
    end
  end
end
