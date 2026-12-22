# frozen_string_literal: true

module ActiveRecord
  module ConnectionAdapters
    module PostgreSQL
      module ReferentialIntegrity # :nodoc:
        def disable_referential_integrity(&block) # :nodoc:
          if supports_enforced_foreign_keys?
            toggle_foreign_key_enforcement(current_schemas_only: true, &block)
          else
            # The triggers are disabled for every connection, and this is meant for migrations and fixtures:
            # a deadline here could only leave them disabled.
            ActiveSupport.with_deadline(ActiveSupport::Deadline::Null) do
              original_exception = nil

              begin
                transaction(requires_new: true) do
                  execute(search_path_tables.collect { |name, _table| "ALTER TABLE #{quote_table_name(name)} DISABLE TRIGGER ALL" }.join(";"))
                end
              rescue ActiveRecord::ActiveRecordError => e
                original_exception = e
              end

              begin
                yield
              rescue ActiveRecord::InvalidForeignKey => e
                warn <<~WARNING
                  WARNING: Rails was not able to disable referential integrity.

                  This is most likely caused due to missing permissions.
                  The user must be superuser to execute DISABLE TRIGGER ALL.

                      cause: #{original_exception&.message}

                WARNING
                raise e
              ensure
                begin
                  transaction(requires_new: true) do
                    execute(search_path_tables.collect { |name, _table| "ALTER TABLE #{quote_table_name(name)} ENABLE TRIGGER ALL" }.join(";"))
                  end
                rescue ActiveRecord::ActiveRecordError
                end
              end
            end
          end
        end

        def check_all_foreign_keys_valid! # :nodoc:
          if supports_enforced_foreign_keys?
            toggle_foreign_key_enforcement
          else
            sql = <<~SQL
              do $$
                declare r record;
              BEGIN
              FOR r IN (
                SELECT c.oid, tc.table_schema, tc.table_name, tc.constraint_name
                FROM information_schema.table_constraints tc
                JOIN pg_catalog.pg_namespace n ON n.nspname = tc.table_schema
                JOIN pg_catalog.pg_class t ON t.relnamespace = n.oid AND t.relname = tc.table_name
                JOIN pg_catalog.pg_constraint c ON c.conrelid = t.oid AND c.conname = tc.constraint_name AND c.contype = 'f'
                WHERE tc.constraint_type = 'FOREIGN KEY'
                #{"AND #{not_referenced_partition_sql}" if database_version >= 11_00_00}
                #{"AND c.conenforced" if database_version >= 18_00_00}
              )
                LOOP
                  UPDATE pg_catalog.pg_constraint SET convalidated=false WHERE oid = r.oid;
                  EXECUTE FORMAT('ALTER TABLE %I.%I VALIDATE CONSTRAINT %I', r.table_schema, r.table_name, r.constraint_name);
                END LOOP;
              END;
              $$;
            SQL

            transaction(requires_new: true) do
              execute(sql)
            end
          end
        end

        private
          # A foreign key to a partitioned table has a child constraint on the same table for each
          # referenced partition. Validating a child alone rejects rows that reference another partition.
          def not_referenced_partition_sql
            "NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint parent WHERE parent.oid = c.conparentid AND parent.conrelid = c.conrelid)"
          end

          # conparentid = 0: a partition's child copy can't be ALTERed; the parent's ALTER cascades
          def enforced_foreign_keys(current_schemas_only: false)
            query_all(<<~SQL)
              SELECT n.nspname AS schema_name, t.relname AS table_name, c.conname AS constraint_name
              FROM pg_constraint c
              JOIN pg_class t ON c.conrelid = t.oid
              JOIN pg_namespace n ON c.connamespace = n.oid
              WHERE c.contype = 'f'
                AND c.conenforced = true
                AND c.conparentid = 0
                AND pg_catalog.pg_has_role(t.relowner, 'USAGE')
                #{"AND n.nspname = ANY (current_schemas(false))" if current_schemas_only}
            SQL
          end

          def toggle_foreign_key_enforcement(current_schemas_only: false)
            fks = enforced_foreign_keys(current_schemas_only: current_schemas_only)

            transaction(requires_new: true) do
              fks.each { |fk| set_foreign_key_enforcement(fk, enforced: false) }

              yield if block_given?

              fks.each { |fk| set_foreign_key_enforcement(fk, enforced: true) }
            end
          end

          def set_foreign_key_enforcement(fk, enforced:)
            table = "#{quote_column_name(fk["schema_name"])}.#{quote_column_name(fk["table_name"])}"
            execute("ALTER TABLE #{table} ALTER CONSTRAINT #{quote_column_name(fk["constraint_name"])} " \
                    "#{enforced ? "ENFORCED" : "NOT ENFORCED"}")
          end
      end
    end
  end
end
