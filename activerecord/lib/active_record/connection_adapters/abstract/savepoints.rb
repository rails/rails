# frozen_string_literal: true

module ActiveRecord
  module ConnectionAdapters
    # Active Record Connection Adapters \Savepoints
    # =============================================
    module Savepoints
      # Tells the savepoint of a nested transaction from one the application makes.
      class TransactionSavepointName < String # :nodoc:
      end

      def current_savepoint_name
        current_transaction.savepoint_name
      end

      def create_savepoint(name = current_savepoint_name)
        # A savepoint the application makes is state a reconnect cannot restore, so
        # it dirties the transaction: while it may hold one, the transaction is
        # neither restored nor restarted in place of nesting a savepoint.
        #
        # A transaction's own SAVEPOINT is transaction control: it must not dirty the
        # transaction, or reconnect! could not restore it again if the SAVEPOINT is lost.
        query_command("SAVEPOINT #{name}", "TRANSACTION", materialize_transactions: !name.is_a?(TransactionSavepointName))
      end

      def exec_rollback_to_savepoint(name = current_savepoint_name)
        query_command("ROLLBACK TO SAVEPOINT #{name}", "TRANSACTION")
      end

      def release_savepoint(name = current_savepoint_name)
        query_command("RELEASE SAVEPOINT #{name}", "TRANSACTION")
      end
    end
  end
end
