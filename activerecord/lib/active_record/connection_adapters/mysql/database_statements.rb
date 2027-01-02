# frozen_string_literal: true

module ActiveRecord
  module ConnectionAdapters
    module MySQL
      module DatabaseStatements
        READ_QUERY = AbstractAdapter.build_read_query_regexp(
          :desc, :describe, :set, :show, :use, :kill
        ) # :nodoc:
        private_constant :READ_QUERY

        # https://dev.mysql.com/doc/refman/5.7/en/date-and-time-functions.html#function_current-timestamp
        # https://dev.mysql.com/doc/refman/5.7/en/date-and-time-type-syntax.html
        HIGH_PRECISION_CURRENT_TIMESTAMP = Arel.sql("CURRENT_TIMESTAMP(6)", retryable: true).freeze # :nodoc:
        private_constant :HIGH_PRECISION_CURRENT_TIMESTAMP

        def write_query?(sql) # :nodoc:
          !AbstractAdapter.read_query?(sql, READ_QUERY)
        rescue ArgumentError # Invalid encoding
          !AbstractAdapter.read_query?(sql.b, READ_QUERY)
        end

        def high_precision_current_timestamp
          HIGH_PRECISION_CURRENT_TIMESTAMP
        end

        def explain(arel_or_sql, binds = [], options = [])
          sql, binds = to_sql_and_binds(arel_or_sql, binds)
          sql = build_explain_clause(options) + " " + sql
          start   = Process.clock_gettime(Process::CLOCK_MONOTONIC)
          result  = select_all(sql, "EXPLAIN", binds)
          elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - start

          MySQL::ExplainPrettyPrinter.new.pp(result, elapsed)
        end

        def build_explain_clause(options = [])
          return "EXPLAIN" if options.empty?

          options = options.flat_map do |option|
            option.is_a?(Hash) ? option.to_a.map { |nested| nested.join("=") } : option
          end

          explain_clause = "EXPLAIN #{options.join(" ").upcase}"

          if analyze_without_explain? && explain_clause.include?("ANALYZE")
            explain_clause.sub("EXPLAIN ", "")
          else
            explain_clause
          end
        end

        def default_insert_value(column) # :nodoc:
          super unless column.auto_increment?
        end

        def execute_batch(statements, name = nil, **kwargs) # :nodoc:
          combine_multi_statements(statements).each do |statement|
            intent = QueryIntent.new(
              adapter: self,
              processed_sql: statement,
              name: name,
              batch: true,
              binds: kwargs[:binds] || [],
              prepare: kwargs[:prepare] || false,
              allow_async: kwargs[:async] || false,
              allow_retry: kwargs[:allow_retry] || false,
              materialize_transactions: kwargs[:materialize_transactions] != false
            )
            intent.execute!
            intent.finish
          end
        end

        def build_insert_sql(insert) # :nodoc:
          # Can use any column as it will be assigned to itself.
          no_op_column = quote_column_name(insert.keys.first) if insert.keys.first

          # MySQL 8.0.19 replaces `VALUES(<expression>)` clauses with row and column alias names, see https://dev.mysql.com/worklog/task/?id=6312 .
          # then MySQL 8.0.20 deprecates the `VALUES(<expression>)` see https://dev.mysql.com/worklog/task/?id=13325 .
          if supports_insert_raw_alias_syntax? && insert.update_duplicates? && insert.raw_update_sql?
            sql = +"INSERT #{insert.into} #{insert.values_list} ON DUPLICATE KEY UPDATE #{insert.raw_update_sql}"
          elsif supports_insert_raw_alias_syntax?
            quoted_table_name = insert.model.quoted_table_name
            values_alias = quote_table_name("#{insert.model.table_name.parameterize}_values")
            sql = +"INSERT #{insert.into} #{insert.values_list} AS #{values_alias}"

            if insert.skip_duplicates?
              if no_op_column
                sql << " ON DUPLICATE KEY UPDATE #{no_op_column}=#{quoted_table_name}.#{no_op_column}"
              end
            elsif insert.update_duplicates?
              sql << " ON DUPLICATE KEY UPDATE "
              sql << insert.touch_model_timestamps_unless { |column| "#{quoted_table_name}.#{column}<=>#{values_alias}.#{column}" }
              sql << insert.updatable_columns.map { |column| "#{column}=#{values_alias}.#{column}" }.join(",")
            end
          else
            sql = +"INSERT #{insert.into} #{insert.values_list}"

            if insert.skip_duplicates?
              if no_op_column
                sql << " ON DUPLICATE KEY UPDATE #{no_op_column}=#{no_op_column}"
              end
            elsif insert.update_duplicates?
              sql << " ON DUPLICATE KEY UPDATE "
              if insert.raw_update_sql?
                sql << insert.raw_update_sql
              else
                sql << insert.touch_model_timestamps_unless { |column| "#{column}<=>VALUES(#{column})" }
                sql << insert.updatable_columns.map { |column| "#{column}=VALUES(#{column})" }.join(",")
              end
            end
          end

          sql << " RETURNING #{insert.returning}" if insert.returning
          sql
        end

        private
          # https://mariadb.com/kb/en/analyze-statement/
          def analyze_without_explain?
            mariadb? && database_version >= "10.1.0"
          end

          def combine_multi_statements(total_sql)
            total_sql.each_with_object([]) do |sql, total_sql_chunks|
              previous_packet = total_sql_chunks.last
              if max_allowed_packet_reached?(sql, previous_packet)
                total_sql_chunks << +sql
              else
                previous_packet << ";\n"
                previous_packet << sql
              end
            end
          end

          def max_allowed_packet_reached?(current_packet, previous_packet)
            if current_packet.bytesize > max_allowed_packet
              raise ActiveRecordError,
                "Fixtures set is too large #{current_packet.bytesize}. Consider increasing the max_allowed_packet variable."
            elsif previous_packet.nil?
              true
            else
              (current_packet.bytesize + previous_packet.bytesize + 2) > max_allowed_packet
            end
          end

          def max_allowed_packet
            @max_allowed_packet ||= show_variable("max_allowed_packet")
          end
      end
    end
  end
end
