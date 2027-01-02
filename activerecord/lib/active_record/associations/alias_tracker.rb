# frozen_string_literal: true

require "active_support/core_ext/string/conversions"

module ActiveRecord
  module Associations
    # Keeps track of table aliases for ActiveRecord::Associations::JoinDependency
    class AliasTracker # :nodoc:
      def self.create(pool, initial_table, joins, aliases = nil, limits_per_record: true)
        joins = unnest_joins(joins)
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
          aliases[initial_table] = 1
          new(connection.table_alias_length, aliases, connection.supports_lateral_joins?,
              connection.supports_window_functions?, limits_per_record,
              connection.materializes_nested_joins?)
        end
      end

      # The names of the tables that the joins read, without the ones written as SQL.
      def self.joined_names(joins)
        unnest_joins(joins).map(&:left).grep_v(String).map(&:name)
      end

      # Takes the joins that `JoinAssociation` nests in another one out of it, so
      # that each of the joins returned reads one table.
      def self.unnest_joins(joins)
        joins.flat_map do |join|
          if Arel::Nodes::Grouping === join.left && Arel::Nodes::JoinSource === join.left.expr
            source = join.left.expr
            unnest_joins([join.class.new(source.left, join.right), *source.right])
          else
            [join]
          end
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
                     supports_window_functions = false, limits_per_record = true,
                     materializes_nested_joins = false)
        @aliases = aliases
        @table_alias_length = table_alias_length
        @supports_lateral_joins = supports_lateral_joins
        @supports_window_functions = supports_window_functions
        @limits_per_record = limits_per_record
        @materializes_nested_joins = materializes_nested_joins
        @orders = []
        @tables = {}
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

      def materializes_nested_joins?
        @materializes_nested_joins
      end

      # A query that joins the association only to pick which owners it loads
      # says no: it is not the one those owners come back from.
      def limits_per_record?
        @limits_per_record
      end

      def aliased_table_for(arel_table, table_name = nil)
        table_name ||= arel_table.name

        if aliases[table_name] == 0
          # If it's zero, we can have our table_name
          aliases[table_name] = 1
          arel_table = arel_table.alias(table_name) if arel_table.name != table_name
        else
          # Otherwise, we need to use an alias
          aliased_name = table_alias_for(yield)

          # Update the count
          count = aliases[aliased_name] += 1

          aliased_name = "#{truncate(aliased_name)}_#{count}" if count > 1

          arel_table = arel_table.alias(aliased_name)
        end

        add_table(table_name, arel_table)
        arel_table
      end

      # The first table joined under a name is the one that conditions read by
      # it, unless a later one goes by that very name.
      def add_table(name, table)
        tables[name] = table if table.name == name || !tables.key?(name)
      end

      attr_reader :aliases

      # The orders a join of this query asks the query around it for: a join
      # does not keep the order of a subquery it reads.
      attr_reader :orders

      # The tables joined, by the names that conditions read them under.
      attr_reader :tables

      private
        def table_alias_for(table_name)
          table_name[0...@table_alias_length].tr(".", "_")
        end

        def truncate(name)
          name.slice(0, @table_alias_length - 2)
        end
    end
  end
end
