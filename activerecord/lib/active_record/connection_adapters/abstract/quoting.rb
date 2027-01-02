# frozen_string_literal: true

require "active_support/core_ext/big_decimal/conversions"

module ActiveRecord
  module ConnectionAdapters # :nodoc:
    # Active Record Connection Adapters \Quoting
    # ==========================================
    module Quoting
      extend ActiveSupport::Concern

      module ClassMethods # :nodoc:
        # Regexp for column names (with or without a table name prefix).
        # Matches the following:
        #
        # ```
        # "#{table_name}.#{column_name}"
        # "#{column_name}"
        # ```
        def column_name_matcher
          /
            \A
            (
              (?:
                # table_name.column_name | function(one or no argument)
                ((?:\w+\.)?\w+ | \w+\((?:|\g<2>)\))
              )
              (?:(?:\s+AS)?\s+\w+)?
            )
            (?:\s*,\s*\g<1>)*
            \z
          /ix
        end

        # Regexp for column names with order (with or without a table name prefix,
        # with or without various order modifiers). Matches the following:
        #
        # ```
        # "#{table_name}.#{column_name}"
        # "#{table_name}.#{column_name} #{direction}"
        # "#{table_name}.#{column_name} #{direction} NULLS FIRST"
        # "#{table_name}.#{column_name} NULLS LAST"
        # "#{column_name}"
        # "#{column_name} #{direction}"
        # "#{column_name} #{direction} NULLS FIRST"
        # "#{column_name} NULLS LAST"
        # ```
        def column_name_with_order_matcher
          /
            \A
            (
              (?:
                # table_name.column_name | function(one or no argument)
                ((?:\w+\.)?\w+ | \w+\((?:|\g<2>)\))
              )
              (?:\s+ASC|\s+DESC)?
              (?:\s+NULLS\s+(?:FIRST|LAST))?
            )
            (?:\s*,\s*\g<1>)*
            \z
          /ix
        end

        # Quotes the column name. Must be implemented by subclasses
        def quote_column_name(column_name)
          raise NotImplementedError
        end

        # Quotes the table name. Defaults to column name quoting.
        def quote_table_name(table_name)
          quote_column_name(table_name)
        end

        private
          QUOTED_NAMES_CACHE_LIMIT = 1_000
          private_constant :QUOTED_NAMES_CACHE_LIMIT
          QUOTED_NAMES_CACHE_BYTESIZE_LIMIT = 1_024
          private_constant :QUOTED_NAMES_CACHE_BYTESIZE_LIMIT

          # Quoted names are cached, but names can also come from user input,
          # for example <tt>order(params[:sort] => :asc)</tt>. Stop caching
          # new names once the cache is full or a name or its quoted form is too
          # large, so the cache can't grow without limit.
          #
          # The caches of the adapter classes can't be shared between Ractors, so
          # there is no cache on a non-main Ractor.
          def cache_quoted_name(cache, name)
            return yield.freeze unless cache

            cache[name] || begin
              quoted = yield.freeze
              if cache.size < QUOTED_NAMES_CACHE_LIMIT &&
                  name.to_s.bytesize <= QUOTED_NAMES_CACHE_BYTESIZE_LIMIT &&
                  quoted.bytesize <= QUOTED_NAMES_CACHE_BYTESIZE_LIMIT
                cache[name] = quoted
              end
              quoted
            end
          end
      end

      # Quotes the column value to help prevent
      # [SQL injection attacks](https://en.wikipedia.org/wiki/SQL_injection).
      #
      # Raises `TypeError` if the adapter does not support the type of `value`.
      #
      #: (top) -> String
      def quote(value)
        case value
        when String, Symbol
          "'#{quote_string(value.to_s)}'"
        when true       then quoted_true
        when false      then quoted_false
        when nil        then "NULL"
        # BigDecimals need to be put in a non-normalized form and quoted.
        when BigDecimal then value.to_s("F")
        when Numeric then value.to_s
        when Type::Binary::Data then quoted_binary(value)
        when Type::Time::Value then "'#{quoted_time(value)}'"
        when Date, Time then "'#{quoted_date(value)}'"
        when Class      then "'#{value}'"
        else
          raise TypeError, "can't quote #{value.class.name}"
        end
      end

      # Cast a `value` to a type that the database understands. For example,
      # SQLite does not understand dates, so this method will convert a Date
      # to a String.
      #
      # Raises `TypeError` if the adapter does not support the type of `value`.
      #
      #: (top) -> top
      def type_cast(value)
        case value
        when Symbol, Type::Binary::Data
          value.to_s
        when true       then unquoted_true
        when false      then unquoted_false
        # BigDecimals need to be put in a non-normalized form and quoted.
        when BigDecimal then value.to_s("F")
        when nil, Numeric, String then value
        when Type::Time::Value then quoted_time(value)
        when Date, Time then quoted_date(value)
        else
          raise TypeError, "can't cast #{value.class.name}"
        end
      end

      # Cast a value to be used as a bound parameter of unknown type. For example,
      # MySQL might perform dangerous castings when comparing a string to a number,
      # so this method will cast numbers to string.
      def cast_bound_value(value) # :nodoc:
        value
      end

      # Quotes a string, escaping any ' (single quote) and \ (backslash)
      # characters.
      #
      #: (String) -> String
      def quote_string(s)
        s.gsub("\\", '\&\&').gsub("'", "''") # ' (for ruby-mode)
      end

      # Quotes the column name.
      #
      #: (String | Symbol) -> String
      def quote_column_name(column_name)
        self.class.quote_column_name(column_name)
      end

      # Quotes the table name.
      #
      #: (String | Symbol) -> String
      def quote_table_name(table_name)
        self.class.quote_table_name(table_name)
      end

      # Override to return the quoted table name for assignment. Defaults to
      # table quoting.
      #
      # This works for MySQL where table.column can be used to
      # resolve ambiguity.
      #
      # We override this in the sqlite3 and postgresql adapters to use only
      # the column name (as per syntax requirements).
      def quote_table_name_for_assignment(table, attr)
        quote_table_name("#{table}.#{attr}")
      end

      def quote_default_expression(value, column) # :nodoc:
        if value.is_a?(Proc)
          value.call
        else
          value = column.cast_type.serialize(value)
          quote(value)
        end
      end

      def quoted_true
        "TRUE"
      end

      def unquoted_true
        true
      end

      def quoted_false
        "FALSE"
      end

      def unquoted_false
        false
      end

      # Quote date/time values for use in SQL input. Includes microseconds
      # if the value is a Time responding to usec.
      def quoted_date(value)
        if value.acts_like?(:time)
          if default_timezone == :utc
            value = value.getutc if !value.utc?
          else
            value = value.getlocal
          end
        end

        result = value.to_fs(:db)
        if value.respond_to?(:usec) && value.usec > 0
          result << "." << sprintf("%06d", value.usec)
        else
          result
        end
      end

      def quoted_time(value) # :nodoc:
        value = value.change(year: 2000, month: 1, day: 1)
        quoted_date(value).sub(/\A\d\d\d\d-\d\d-\d\d /, "")
      end

      def quoted_binary(value) # :nodoc:
        "'#{quote_string(value.to_s)}'"
      end

      def sanitize_as_sql_comment(value) # :nodoc:
        # Sanitize a string to appear within an SQL comment
        # For compatibility, this also surrounding "/*+", "/*", and "*/"
        # characters, possibly with single surrounding space.
        # Then follows that by replacing any internal "*/" or "/*" with
        # "* /" or "/ *"
        comment = value.to_s.dup
        comment.gsub!(%r{\A\s*/\*\+?\s?|\s?\*/\s*\Z}, "")
        comment.gsub!("*/", "* /")
        comment.gsub!("/*", "/ *")
        comment
      end

      def type_casted_binds(binds) # :nodoc:
        return binds if binds.nil? || binds.empty?

        binds.map do |value|
          if ActiveModel::Attribute === value
            type_cast(value.value_for_database)
          else
            type_cast(value)
          end
        end
      end

      def lookup_cast_type(sql_type) # :nodoc:
        type_map.lookup(sql_type)
      end

      # The type the first row of an `Arel::Nodes::ValuesTable` casts to, or
      # `nil` where the database reads the types off the values themselves.
      def values_table_cast_type(sql_type) # :nodoc:
        nil
      end
    end
  end
end
