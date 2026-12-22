# frozen_string_literal: true

module ActiveRecord
  module ConnectionAdapters
    module Trilogy
      module DatabaseStatements
        def _exec_insert(intent, sequence_name = nil, returning: nil) # :nodoc:
          apply_returning_to!(intent, returning)

          # AbstractAdapter calls cast_result (returning an AR::Result), but
          # our last_inserted_id needs the raw Trilogy result object
          intent.execute!
          intent.raw_result
        end

        private
          def multi_statements_enabled?
            @config[:multi_statement]
          end

          def clamp_timeout(deadline, timeout)
            # Trilogy uses 0 to mean no timeout.
            deadline.clamp(timeout == 0 ? nil : timeout, error: DeadlineExceededError) || timeout
          end

          def with_deadline(raw_connection, deadline: nil)
            deadline ||= ActiveSupport.deadline
            read_timeout_was = raw_connection.read_timeout
            write_timeout_was = raw_connection.write_timeout

            raw_connection.read_timeout = clamp_timeout(deadline, read_timeout_was)
            raw_connection.write_timeout = clamp_timeout(deadline, write_timeout_was)

            yield raw_connection
          rescue ::Trilogy::TimeoutError
            deadline.check!(error: DeadlineExceededError)
            raise
          ensure
            unless raw_connection.closed?
              raw_connection.read_timeout = read_timeout_was
              raw_connection.write_timeout = write_timeout_was
            end
          end

          def perform_query(raw_connection, intent)
            with_deadline(raw_connection, deadline: intent.deadline) do
              reset_multi_statement = if intent.batch && !@config[:multi_statement]
                raw_connection.set_server_option(::Trilogy::SET_SERVER_MULTI_STATEMENTS_ON)
                true
              end

              # Make sure we carry over any changes to ActiveRecord.default_timezone that have been
              # made since we established the connection
              if default_timezone == :local
                raw_connection.query_flags |= ::Trilogy::QUERY_FLAGS_LOCAL_TIMEZONE
              else
                raw_connection.query_flags &= ~::Trilogy::QUERY_FLAGS_LOCAL_TIMEZONE
              end

              result = raw_connection.query(intent.processed_sql)
              while raw_connection.more_results_exist?
                raw_connection.next_result
              end
              verified!

              intent.notification_payload[:affected_rows] = result.affected_rows
              intent.notification_payload[:row_count] = result.count
              result
            ensure
              if reset_multi_statement && active?
                raw_connection.set_server_option(::Trilogy::SET_SERVER_MULTI_STATEMENTS_OFF)
              end
            end
          end

          def collect_warnings(initial_result)
            # perform_query's cleanup discards the connection if it's past the deadline.
            return [] unless @raw_connection

            clamped = false
            with_deadline(@raw_connection) do
              clamped = true
              super
            end
          rescue DeadlineExceededError
            raise if clamped
            # The query itself succeeded, so we'd rather skip the warnings than report it as failed.
            []
          end

          def cast_result(result)
            if result.fields.empty?
              ActiveRecord::Result.empty(affected_rows: result.affected_rows)
            else
              ActiveRecord::Result.new(result.fields, result.rows, affected_rows: result.affected_rows)
            end
          end

          def affected_rows(result)
            result.affected_rows
          end

          def last_inserted_id(result)
            if supports_insert_returning?
              super
            else
              result.last_insert_id
            end
          end

          def raw_intent_last_inserted_id(raw_result, _result)
            last_inserted_id(raw_result)
          end
      end
    end
  end
end
