# frozen_string_literal: true

module ActiveRecord
  module ConnectionAdapters
    class RactorConnectionHandler # :nodoc:
      class AbstractProxyAdapter < AbstractAdapter # :nodoc:
        class QueryRequest
          attr_reader :sql, :name, :prepare, :batch, :allow_retry, :materialize_transactions, :single_statement

          def initialize(sql:, name:, binds:, prepare:, batch:, allow_retry:, materialize_transactions:, single_statement: false)
            @prepare = !!prepare
            @batch = !!batch
            @allow_retry = !!allow_retry
            @materialize_transactions = !!materialize_transactions
            @single_statement = !!single_statement
            @sql = sql
            @name = name
            @binds_payload = Proxy.dump_binds(binds)
            ActiveSupport::Ractors.make_shareable(self)
          end

          def binds
            @binds_payload ? Marshal.load(@binds_payload) : []
          end

          def perform(connection)
            intent = QueryIntent.new(
              adapter: connection,
              processed_sql: sql,
              name: name,
              binds: binds,
              prepare: prepare,
              allow_retry: allow_retry,
              materialize_transactions: materialize_transactions,
              batch: batch,
              single_statement: single_statement,
            )
            intent.notification_payload = {}

            result, warnings, last_inserted_id = connection.execute_raw_intent(intent)

            QueryResponse.new(
              result,
              intent.notification_payload[:affected_rows] || result.affected_rows,
              intent.notification_payload[:row_count] || result.length,
              last_inserted_id,
              warnings,
            )
          end
        end
      end
    end
  end
end
