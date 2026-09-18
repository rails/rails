# frozen_string_literal: true

module ActiveRecord
  module ConnectionAdapters
    module PostgreSQL
      module Quoting
        extend ActiveSupport::Concern

        QUOTED_COLUMN_NAMES = Concurrent::Map.new # :nodoc:
        QUOTED_TABLE_NAMES = Concurrent::Map.new # :nodoc:

        module ClassMethods # :nodoc:
          def column_name_matcher
            /
              \A
              (
                (?:
                  # "schema_name"."table_name"."column_name"::type_name | function(one or no argument)::type_name
                  ((?:\w+\.|"\w+"\.){,2}(?:\w+|"\w+")(?:::\w+)? | \w+\((?:|\g<2>)\)(?:::\w+)?)
                )
                (?:(?:\s+AS)?\s+(?:\w+|"\w+"))?
              )
              (?:\s*,\s*\g<1>)*
              \z
            /ix
          end

          def column_name_with_order_matcher
            /
              \A
              (
                (?:
                  # "schema_name"."table_name"."column_name"::type_name | function(one or no argument)::type_name
                  ((?:\w+\.|"\w+"\.){,2}(?:\w+|"\w+")(?:::\w+)? | \w+\((?:|\g<2>)\)(?:::\w+)?)
                )
                (?:\s+COLLATE\s+"\w+")?
                (?:\s+ASC|\s+DESC)?
                (?:\s+NULLS\s+(?:FIRST|LAST))?
              )
              (?:\s*,\s*\g<1>)*
              \z
            /ix
          end

          # Quotes column names for use in SQL queries.
          def quote_column_name(name) # :nodoc:
            cache_quoted_name(QUOTED_COLUMN_NAMES, name) { PG::Connection.quote_ident(name.to_s) }
          end

          # Checks the following cases:
          #
          # - table_name
          # - "table.name"
          # - schema_name.table_name
          # - schema_name."table.name"
          # - "schema.name".table_name
          # - "schema.name"."table.name"
          def quote_table_name(name) # :nodoc:
            cache_quoted_name(QUOTED_TABLE_NAMES, name) { Utils.extract_schema_qualified_name(name.to_s).quoted }
          end
        end

        class IntegerOutOf64BitRange < StandardError
          def initialize(msg)
            super(msg)
          end
        end

        # Escapes binary strings for bytea input to the database.
        def escape_bytea(value)
          valid_raw_connection.escape_bytea(value) if value
        end

        # Unescapes bytea output from a database to the binary string it represents.
        # NOTE: This is NOT an inverse of escape_bytea! This is only to be used
        # on escaped binary output from database drive.
        def unescape_bytea(value)
          valid_raw_connection.unescape_bytea(value) if value
        end

        def check_int_in_range(value)
          if value.to_int > 9223372036854775807 || value.to_int < -9223372036854775808
            exception = <<~ERROR
              Provided value outside of the range of a signed 64bit integer.

              PostgreSQL will treat the column type in question as a numeric.
              This may result in a slow sequential scan due to a comparison
              being performed between an integer or bigint value and a numeric value.

              To allow for this potentially unwanted behavior, set
              ActiveRecord.raise_int_wider_than_64bit to false.
            ERROR
            raise IntegerOutOf64BitRange.new exception
          end
        end

        def quote(value) # :nodoc:
          if ActiveRecord.raise_int_wider_than_64bit && value.is_a?(Integer)
            check_int_in_range(value)
          end

          case value
          when OID::Xml::Data
            "xml '#{quote_string(value.to_s)}'"
          when OID::Bit::Data
            if value.binary?
              "B'#{value}'"
            elsif value.hex?
              "X'#{value}'"
            end
          when Numeric
            if value.finite?
              super
            else
              "'#{value}'"
            end
          when OID::Array::Data
            quote(encode_array(value))
          when Range
            quote(encode_range(value))
          else
            super
          end
        end

        # Quotes strings for use in SQL input.
        def quote_string(s) # :nodoc:
          with_raw_connection(allow_retry: true, materialize_transactions: false) do |connection|
            connection.escape(s)
          end
        end

        def quote_table_name_for_assignment(table, attr)
          quote_column_name(attr)
        end

        # Quotes schema names for use in SQL queries.
        def quote_schema_name(schema_name)
          quote_column_name(schema_name)
        end

        # Quote date/time values for use in SQL input.
        def quoted_date(value) # :nodoc:
          if value.year <= 0
            bce_year = format("%04d", -value.year + 1)
            super.sub(/^-?\d+/, bce_year) + " BC"
          else
            super
          end
        end

        def quoted_binary(value) # :nodoc:
          "'#{escape_bytea(value.to_s)}'"
        end

        # `column` may be either an instance of Column or ColumnDefinition.
        def quote_default_expression(value, column) # :nodoc:
          if value.is_a?(Proc)
            value.call
          elsif column.type == :uuid && value.is_a?(String) && value.include?("()")
            value # Does not quote function default values for UUID columns
          elsif column.respond_to?(:array?)
            quote(column.cast_type.serialize(value))
          else
            super
          end
        end

        def type_cast(value) # :nodoc:
          case value
          when Type::Binary::Data
            # Return a bind param hash with format as binary.
            # See https://deveiate.org/code/pg/PG/Connection.html#method-i-exec_prepared-doc
            # for more information
            { value: value.to_s, format: 1 }
          when OID::Xml::Data, OID::Bit::Data
            value.to_s
          when OID::Array::Data
            encode_array(value)
          when Range
            encode_range(value)
          when Rational
            value.to_f
          else
            super
          end
        end

        def lookup_cast_type(sql_type) # :nodoc:
          oid = query_value("SELECT #{quote(sql_type)}::regtype::oid").to_i
          load_additional_types([oid]) unless type_map.key?(oid)
          super(oid)
        end

        # A bare placeholder leaves the database nothing to read a column's
        # type from, so the first row of a table of values casts.
        #
        # The cast names the type the keys are sent as, which is the one the
        # column's own values are compared as. A key the column has no room
        # for matches none of its rows, which is an answer, where casting it
        # to that room overflows or cuts it short, and a key a domain would
        # not take matches none of them either, where casting it to the
        # domain raises instead.
        def values_table_cast_type(sql_type) # :nodoc:
          # `character` and `bit` stand for one character and one bit on their
          # own, so what follows them belongs to the type rather than to the
          # room in it.
          return sql_type if /\A(?:character|bit)\(/.match?(sql_type)

          base_sql_type(sql_type)
        end

        # The type a value of this one is compared as: the type a domain is
        # built on, however many domains deep, and the type without the room
        # in it. A cast to it names the type without taking the limits a
        # column's own type puts on its values with it.
        #
        # `character` and `bit` are one character and one bit on their own,
        # so the room in those is the type's own and is kept, from whichever
        # of the domains gave it.
        def base_sql_type(sql_type) # :nodoc:
          @base_sql_types ||= {}
          @base_sql_types[sql_type] ||= query_value(<<~SQL) || sql_type
            WITH RECURSIVE chain AS (
              SELECT t.oid, t.typtype, t.typbasetype, NULLIF(t.typtypmod, -1) AS typmod, 0 AS depth
              FROM pg_type t WHERE t.oid = #{quote(sql_type)}::regtype
              UNION ALL
              SELECT b.oid, b.typtype, b.typbasetype, COALESCE(c.typmod, NULLIF(b.typtypmod, -1)), c.depth + 1
              FROM chain c JOIN pg_type b ON b.oid = c.typbasetype WHERE c.typtype = 'd'
            )
            SELECT format_type(oid, CASE WHEN oid IN ('character'::regtype, 'bit'::regtype) THEN typmod END)
            FROM chain WHERE typtype <> 'd' ORDER BY depth DESC LIMIT 1
          SQL
        end

        def type_casted_binds(binds) # :nodoc:
          update_typemap_for_default_timezone
          super
        end

        private
          def encode_array(array_data)
            encoder = array_data.encoder
            values = type_cast_array(array_data.values)

            result = encoder.encode(values)
            if encoding = determine_encoding_of_strings_in_array(values)
              result.force_encoding(encoding)
            end
            result
          end

          def encode_range(range)
            lower_bound, upper_bound = if date_or_time_range?(range)
              type_cast_time_range_values(range)
            else
              [
                type_cast_range_value(range.begin),
                type_cast_range_value(range.end)
              ]
            end

            "[#{lower_bound},#{upper_bound}#{range.exclude_end? ? ')' : ']'}"
          end

          def determine_encoding_of_strings_in_array(value)
            case value
            when ::Array then determine_encoding_of_strings_in_array(value.first)
            when ::String then value.encoding
            end
          end

          def type_cast_array(values)
            case values
            when ::Array then values.map { |item| type_cast_array(item) }
            # An array is always sent as text, so its binary elements are too.
            when Type::Binary::Data then "\\x#{values.hex}"
            else type_cast(values)
            end
          end

          def type_cast_range_value(value)
            infinity?(value) ? "" : type_cast(value)
          end

          def type_cast_time_range_values(range)
            [
              range.begin.nil? ? "-infinity" : type_cast(range.begin),
              range.end.nil? ? "infinity" : type_cast(range.end)
            ]
          end

          def infinity?(value)
            value.respond_to?(:infinite?) && value.infinite?
          end

          def date_or_time_range?(range)
            [range.begin.class, range.end.class].intersect?([Date, DateTime, Time])
          end
      end
    end
  end
end
