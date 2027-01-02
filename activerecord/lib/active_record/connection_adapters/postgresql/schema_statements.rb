# frozen_string_literal: true

require "active_record/connection_adapters/postgresql/compatibility_behavior"

module ActiveRecord
  module ConnectionAdapters
    module PostgreSQL
      module SchemaStatements
        # Drops the database specified on the `name` attribute
        # and creates it again using the provided `options`.
        def recreate_database(name, options = {}) # :nodoc:
          drop_database(name)
          create_database(name, options)
        end

        # Create a new PostgreSQL database. Options include `:owner`, `:template`,
        # `:encoding` (defaults to utf8), `:locale_provider`, `:locale`,
        # `:collation`, `:ctype`, `:tablespace`, and
        # `:connection_limit` (note that MySQL uses `:charset` while PostgreSQL
        # uses `:encoding`).
        #
        # Example:
        #
        # ```
        # create_database config[:database], config
        # create_database 'foo_development', encoding: 'unicode'
        # ```
        def create_database(name, options = {})
          options = { encoding: "utf8" }.merge!(options.symbolize_keys)

          option_string = options.each_with_object(+"") do |(key, value), memo|
            memo << case key
                    when :owner
                      " OWNER = \"#{value}\""
                    when :template
                      " TEMPLATE = \"#{value}\""
                    when :encoding
                      " ENCODING = '#{value}'"
                    when :locale_provider
                      " LOCALE_PROVIDER = '#{value}'"
                    when :locale
                      " LOCALE = '#{value}'"
                    when :collation
                      " LC_COLLATE = '#{value}'"
                    when :ctype
                      " LC_CTYPE = '#{value}'"
                    when :tablespace
                      " TABLESPACE = \"#{value}\""
                    when :connection_limit
                      " CONNECTION LIMIT = #{value}"
                    else
                      ""
            end
          end

          execute "CREATE DATABASE #{quote_table_name(name)}#{option_string}"
        end

        # Drops a PostgreSQL database.
        #
        # Example:
        #
        # ```
        # drop_database 'matt_development'
        # ```
        #
        # Note, for PostgreSQL versions >= 13 the SQL statement will include `WITH (FORCE)` to
        # disconnect clients before dropping the database. This allows you to drop/reset the
        # database without stopping the \Rails server etc. See:
        # https://www.postgresql.org/docs/current/sql-dropdatabase.html
        def drop_database(name)
          statement = "DROP DATABASE IF EXISTS #{quote_table_name(name)}"
          statement += " WITH (FORCE)" if supports_force_drop_database?
          execute statement
        end

        def drop_table(*table_names, **options) # :nodoc:
          table_names.each { |table_name| schema_cache.clear_data_source_cache!(table_name.to_s) }
          execute drop_table_sql(*table_names, **options)
        end

        # Returns `true` if schema exists.
        #
        #: (String) -> bool
        def schema_exists?(name)
          query_value("SELECT COUNT(*) FROM pg_namespace WHERE nspname = #{quote(name)}").to_i > 0
        end

        # Verifies existence of an index with a given name.
        #
        #: (Symbol | String, String) -> bool
        def index_name_exists?(table_name, index_name)
          table = quoted_scope(table_name)
          index = quoted_scope(index_name)

          query_value(<<~SQL).to_i > 0
            SELECT COUNT(*)
            FROM pg_class t
            INNER JOIN pg_index d ON t.oid = d.indrelid
            INNER JOIN pg_class i ON d.indexrelid = i.oid
            LEFT JOIN pg_namespace n ON n.oid = t.relnamespace
            WHERE i.relkind IN ('i', 'I')
              AND i.relname = #{index[:name]}
              AND t.relname = #{table[:name]}
              AND n.nspname = #{table[:schema]}
          SQL
        end

        # Returns an array of indexes for the given table.
        def indexes(table_name) # :nodoc:
          result = fetch_indexes(Array(table_name).map(&:to_s))
          table_name.is_a?(Array) ? result : result[table_name.to_s]
        end

        # Returns a comment stored in database for given table
        def table_comment(table_name) # :nodoc:
          scope = quoted_scope(table_name, type: "BASE TABLE")
          if scope[:name]
            query_value(<<~SQL)
              SELECT pg_catalog.obj_description(c.oid, 'pg_class')
              FROM pg_catalog.pg_class c
                LEFT JOIN pg_namespace n ON n.oid = c.relnamespace
              WHERE c.relname = #{scope[:name]}
                AND c.relkind IN (#{scope[:type]})
                AND n.nspname = #{scope[:schema]}
            SQL
          end
        end

        # Returns the current database name.
        #
        #: () -> String
        def current_database
          query_value("SELECT current_database()")
        end

        # Returns the current schema name.
        #
        #: () -> String?
        def current_schema
          query_value("SELECT current_schema")
        end

        # Returns an array of the names of all schemas presently in the effective search path,
        # in their priority order.
        def current_schemas # :nodoc:
          schemas = query_value("SELECT current_schemas(false)")
          decoder = PG::TextDecoder::Array.new
          decoder.decode(schemas)
        end

        # Returns the current database encoding format.
        #
        #: () -> String
        def encoding
          query_value("SELECT pg_encoding_to_char(encoding) FROM pg_database WHERE datname = current_database()")
        end

        # Returns the current database collation.
        #
        #: () -> String
        def collation
          query_value("SELECT datcollate FROM pg_database WHERE datname = current_database()")
        end

        # Returns the current database ctype.
        #
        #: () -> String
        def ctype
          query_value("SELECT datctype FROM pg_database WHERE datname = current_database()")
        end

        # Returns the names of the tables, enum types and schemas that are
        # member objects of extensions, as +[kind, name]+ pairs with kind
        # "table", "enum" or "schema". Table and enum names are
        # schema-qualified.
        def extension_member_objects # :nodoc:
          query_all(<<~SQL).cast_values
            SELECT 'schema', n.nspname::text
              FROM pg_depend d
              JOIN pg_namespace n ON d.classid = 'pg_namespace'::regclass AND d.objid = n.oid
             WHERE d.refclassid = 'pg_extension'::regclass
               AND d.deptype = 'e'
            UNION ALL
            SELECT 'table', n.nspname || '.' || c.relname
              FROM pg_depend d
              JOIN pg_class c ON d.classid = 'pg_class'::regclass AND d.objid = c.oid
              JOIN pg_namespace n ON c.relnamespace = n.oid
             WHERE d.refclassid = 'pg_extension'::regclass
               AND d.deptype = 'e'
               AND c.relkind IN ('r', 'p')
            UNION ALL
            SELECT 'enum', n.nspname || '.' || t.typname
              FROM pg_depend d
              JOIN pg_type t ON d.classid = 'pg_type'::regclass AND d.objid = t.oid
              JOIN pg_namespace n ON t.typnamespace = n.oid
             WHERE d.refclassid = 'pg_extension'::regclass
               AND d.deptype = 'e'
               AND t.typtype = 'e'
          SQL
        end

        # Returns an array of schema names.
        #
        #: () -> Array[String]
        def schema_names
          query_values(<<~SQL)
            SELECT nspname
              FROM pg_namespace
             WHERE nspname !~ '^pg_.*'
               AND nspname NOT IN ('information_schema')
             ORDER by nspname;
          SQL
        end

        # Creates a schema for the given schema name.
        def create_schema(schema_name, force: nil, if_not_exists: nil)
          if force && if_not_exists
            raise ArgumentError, "Options `:force` and `:if_not_exists` cannot be used simultaneously."
          end

          if force
            drop_schema(schema_name, if_exists: true)
          end

          execute("CREATE SCHEMA#{' IF NOT EXISTS' if if_not_exists} #{quote_schema_name(schema_name)}")
        end

        # Drops the schema for the given schema name.
        def drop_schema(schema_name, **options)
          execute "DROP SCHEMA#{' IF EXISTS' if options[:if_exists]} #{quote_schema_name(schema_name)} CASCADE"
        end

        # Renames the schema for the given schema name.
        def rename_schema(schema_name, new_name)
          execute "ALTER SCHEMA #{quote_schema_name(schema_name)} RENAME TO #{quote_schema_name(new_name)}"
        end

        # Sets the schema search path to a string of comma-separated schema names.
        # Names beginning with $ have to be quoted (e.g. $user => '$user').
        # See: https://www.postgresql.org/docs/current/static/ddl-schemas.html
        #
        # This should be not be called manually but set in database.yml.
        #
        #: (String?) -> void
        def schema_search_path=(schema_csv)
          return if schema_csv == @schema_search_path
          if schema_csv
            # Check parameter_status to skip redundant SET when the server
            # already has the desired search_path (e.g. on initial connection).
            current = with_raw_connection(materialize_transactions: false) { |conn| conn.parameter_status("search_path") }
            unless current == schema_csv
              query_command("SET search_path TO #{schema_csv}", "SCHEMA")
            end
            @schema_search_path = schema_csv
          end
        end

        # Returns the active schema search path.
        #
        #: () -> String
        def schema_search_path
          @schema_search_path ||=
            with_raw_connection { |conn| conn.parameter_status("search_path") } ||
            query_value("SHOW search_path")
        end

        # Returns the current client message level.
        #
        #: () -> String
        def client_min_messages
          query_value("SHOW client_min_messages")
        end

        # Set the client message level.
        #
        #: (String) -> void
        def client_min_messages=(level)
          query_command("SET client_min_messages TO '#{level}'", "SCHEMA")
        end

        # Returns the sequence name for a table's primary key or some other specified key.
        def default_sequence_name(table_name, pk = "id") # :nodoc:
          return nil if pk.is_a?(Array)

          result = serial_sequence(table_name, pk)
          return nil unless result
          Utils.extract_schema_qualified_name(result).to_s
        rescue ActiveRecord::StatementInvalid
          PostgreSQL::Name.new(nil, "#{table_name}_#{pk}_seq").to_s
        end

        def serial_sequence(table, column)
          query_value("SELECT pg_get_serial_sequence(#{quote(table)}, #{quote(column)})")
        end

        def next_sequence_value(sequence_name) # :nodoc:
          query_value("SELECT nextval(#{quote(sequence_name)})", "SQL")
        end

        # Sets the sequence of a table's primary key to the specified value.
        def set_pk_sequence!(table, value) # :nodoc:
          pk, sequence = pk_and_sequence_for(table)

          if pk
            if sequence
              quoted_sequence = quote_table_name(sequence)

              query_command("SELECT setval(#{quote(quoted_sequence)}, #{value})")
            else
              @logger.warn "#{table} has primary key #{pk} with no default sequence." if @logger
            end
          end
        end

        class SequenceReset # :nodoc:
          Data = Struct.new(:column, :sequence, :max_value, :min_value)

          def initialize(adapter, tables)
            @adapter = adapter
            @tables = tables.to_h { |table, data| [Utils.extract_schema_qualified_name(table.to_s).to_s, Data.new(*data)] }
          end

          def reset
            backfill

            reset_sqls = @tables.values.filter_map do |data|
              next unless data.sequence && (data.max_value || data.min_value)
              reset_sequence_sql(data.sequence, data.max_value, data.min_value)
            end

            @adapter.execute_batch(reset_sqls, "SCHEMA")
          end

          private
            def backfill
              backfill_sequences_with_primary_keys
              backfill_sequences_with_uuids
              backfill_max_values
              backfill_min_values
            end

            def backfill_sequences_with_primary_keys
              tables_without_sequences = @tables.select do |table, data|
                !data.column || !data.sequence
              end.keys

              return if tables_without_sequences.none?

              sql = primary_key_column_and_sequence_sql(tables_without_sequences)
              primary_key_column_and_sequences = @adapter.exec_query(sql, "SCHEMA")

              primary_key_column_and_sequences.rows.each do |table, column, namespace, sequence|
                @tables[table].column = column
                @tables[table].sequence = PostgreSQL::Name.new(namespace, sequence) if sequence
              end
            end

            def backfill_sequences_with_uuids
              tables_without_sequences = @tables.select do |table, data|
                !data.column || !data.sequence
              end.keys

              return if tables_without_sequences.none?

              sql = uuid_column_and_sequence_sql(tables_without_sequences)
              uuid_column_and_sequences = @adapter.exec_query(sql, "SCHEMA")

              uuid_column_and_sequences.rows.each do |table, column, namespace, sequence|
                @tables[table].column = column
                @tables[table].sequence = PostgreSQL::Name.new(namespace, sequence) if sequence
              end
            end

            def backfill_max_values
              tables_without_max_or_min_values = @tables.select { |table, data| !data.max_value || !data.min_value }.keys

              return unless tables_without_max_or_min_values.any?

              tables_max_value_sqls = tables_without_max_or_min_values.map do |table|
                sequence = @tables[table].sequence
                column = @tables[table].column
                sequence ? select_max_column_value_sql(table, column) : nil
              end
              max_values = tables_max_value_sqls.map { |sql| @adapter.query_value(sql, "SCHEMA") if sql }

              tables_without_max_or_min_values.zip(max_values).each do |table, max_value|
                @tables[table].max_value = max_value
              end
            end

            def backfill_min_values
              tables_without_max_or_min_values = @tables.select { |table, data| !data.max_value || !data.min_value }.keys

              return unless tables_without_max_or_min_values.any?

              tables_min_value_sqls = tables_without_max_or_min_values.map do |table|
                sequence = @tables[table].sequence
                sequence ? select_min_column_value_sql(sequence) : nil
              end
              min_values = tables_min_value_sqls.map { |sql| @adapter.query_value(sql, "SCHEMA") if sql }

              tables_without_max_or_min_values.zip(min_values).each do |table, (min_value)|
                @tables[table].min_value = min_value
              end
            end

            def primary_key_column_and_sequence_sql(tables)
              <<~SQL
              SELECT tables.name, attr.attname, nsp.nspname, seq.relname
              FROM (VALUES #{tables_values_sql(tables)}) AS tables (name, oid),
                  pg_class      seq,
                  pg_attribute  attr,
                  pg_depend     dep,
                  pg_constraint cons,
                  pg_namespace  nsp
              WHERE seq.oid           = dep.objid
                AND seq.relkind       = 'S'
                AND attr.attrelid     = dep.refobjid
                AND attr.attnum       = dep.refobjsubid
                AND attr.attrelid     = cons.conrelid
                AND attr.attnum       = cons.conkey[1]
                AND seq.relnamespace  = nsp.oid
                AND cons.contype      = 'p'
                AND dep.classid       = 'pg_class'::regclass
                AND dep.refobjid      = tables.oid
              SQL
            end

            def uuid_column_and_sequence_sql(tables)
              <<~SQL
              SELECT tables.name, attr.attname, nsp.nspname,
                CASE
                  WHEN pg_get_expr(def.adbin, def.adrelid) !~* 'nextval' THEN NULL
                  WHEN split_part(pg_get_expr(def.adbin, def.adrelid), '''', 2) ~ '.' THEN
                    substr(split_part(pg_get_expr(def.adbin, def.adrelid), '''', 2),
                           strpos(split_part(pg_get_expr(def.adbin, def.adrelid), '''', 2), '.')+1)
                  ELSE split_part(pg_get_expr(def.adbin, def.adrelid), '''', 2)
                END
              FROM (VALUES #{tables_values_sql(tables)}) AS tables (name, oid)
              JOIN pg_class       t    ON (t.oid = tables.oid)
              JOIN pg_attribute   attr ON (t.oid = attrelid)
              JOIN pg_attrdef     def  ON (adrelid = attrelid AND adnum = attnum)
              JOIN pg_constraint  cons ON (conrelid = adrelid AND adnum = conkey[1])
              JOIN pg_namespace   nsp  ON (t.relnamespace = nsp.oid)
              WHERE cons.contype = 'p'
                AND pg_get_expr(def.adbin, def.adrelid) ~* 'nextval|uuid_generate|gen_random_uuid'
              SQL
            end

            # Return the given name as the key; regclass::text omits the schema of a table on the search_path.
            def tables_values_sql(tables)
              tables.map do |table|
                "(#{@adapter.quote(table)}, #{@adapter.quote(@adapter.quote_table_name(table))}::regclass)"
              end.join(", ")
            end

            def select_max_column_value_sql(table, column)
              "SELECT MAX(#{@adapter.quote_column_name(column)}) FROM #{@adapter.quote_table_name(table)}"
            end

            def select_min_column_value_sql(sequence)
              quoted_sequence = @adapter.quote_table_name(sequence)
              "SELECT seqmin FROM pg_sequence WHERE seqrelid = #{@adapter.quote(quoted_sequence)}::regclass"
            end

            def reset_sequence_sql(sequence, max_value, min_value)
              quoted_sequence = @adapter.quote_table_name(sequence)
              "SELECT setval(#{@adapter.quote(quoted_sequence)}, #{max_value || min_value}, #{max_value ? true : false})"
            end
        end

        # Resets the sequence of a table's primary key to the maximum value.
        def reset_pk_sequence!(table, pk = nil, sequence = nil) # :nodoc:
          SequenceReset.new(self, table => [pk, sequence]).reset
        end

        # Batch resets column sequences. Passed in the shape of [[table, column, sequence, max_column_value, min_column_value]].
        # Reduces query round trips for sequence resets when there are a large amount of tables.
        def reset_column_sequences!(tables) # :nodoc:
          SequenceReset.new(self, tables).reset
        end

        # Returns a table's primary key and belonging sequence.
        def pk_and_sequence_for(table) # :nodoc:
          # First try looking for a sequence with a dependency on the
          # given table's primary key.
          result = query_rows(<<~SQL)[0]
            SELECT attr.attname, nsp.nspname, seq.relname
            FROM pg_class      seq,
                 pg_attribute  attr,
                 pg_depend     dep,
                 pg_constraint cons,
                 pg_namespace  nsp,
                 unnest(cons.conkey) AS key(attnum)
            WHERE seq.oid           = dep.objid
              AND seq.relkind       = 'S'
              AND attr.attrelid     = dep.refobjid
              AND attr.attnum       = dep.refobjsubid
              AND attr.attrelid     = cons.conrelid
              AND attr.attnum       = key.attnum
              AND seq.relnamespace  = nsp.oid
              AND cons.contype      = 'p'
              AND dep.classid       = 'pg_class'::regclass
              AND dep.refobjid      = #{quote(quote_table_name(table))}::regclass
            ORDER BY
              CASE attr.attname WHEN 'id' THEN 0 ELSE 1 END, -- Prefer 'id' column
              attr.attnum -- Then by attribute number for stable sort
          SQL

          if result.nil? || result.empty?
            result = query_rows(<<~SQL)[0]
              SELECT attr.attname, nsp.nspname,
                CASE
                  WHEN pg_get_expr(def.adbin, def.adrelid) !~* 'nextval' THEN NULL
                  WHEN split_part(pg_get_expr(def.adbin, def.adrelid), '''', 2) ~ '.' THEN
                    substr(split_part(pg_get_expr(def.adbin, def.adrelid), '''', 2),
                           strpos(split_part(pg_get_expr(def.adbin, def.adrelid), '''', 2), '.')+1)
                  ELSE split_part(pg_get_expr(def.adbin, def.adrelid), '''', 2)
                END
              FROM pg_class       t
              JOIN pg_attribute   attr ON (t.oid = attrelid)
              JOIN pg_attrdef     def  ON (adrelid = attrelid AND adnum = attnum)
              JOIN pg_constraint  cons ON (conrelid = adrelid AND adnum = conkey[1])
              JOIN pg_namespace   nsp  ON (t.relnamespace = nsp.oid)
              WHERE t.oid = #{quote(quote_table_name(table))}::regclass
                AND cons.contype = 'p'
                AND pg_get_expr(def.adbin, def.adrelid) ~* 'nextval|uuid_generate|gen_random_uuid'
            SQL
          end

          pk = result.shift
          if result.last
            [pk, PostgreSQL::Name.new(*result)]
          else
            [pk, nil]
          end
        rescue
          nil
        end

        def primary_keys(table_name) # :nodoc:
          result = fetch_primary_keys(Array(table_name).map(&:to_s))
          table_name.is_a?(Array) ? result : result[table_name.to_s]
        end

        # Renames a table.
        # Also renames a table's primary key index and sequence if their names exist and
        # match the defaults.
        #
        # Example:
        #
        # ```
        # rename_table('octopuses', 'octopi')
        # ```
        def rename_table(table_name, new_name, **options)
          validate_table_length!(new_name) unless options[:_uses_legacy_table_name]
          clear_cache!
          schema_cache.clear_data_source_cache!(table_name.to_s)
          schema_cache.clear_data_source_cache!(new_name.to_s)

          # PostgreSQL automatically creates an index for PRIMARY KEY with name consisting of
          # truncated table name and "_pkey" suffix fitting into max_identifier_length number of characters.
          max_pkey_prefix = max_identifier_length - "_pkey".size
          idx = "#{bare_table_name(table_name)[0, max_pkey_prefix]}_pkey"
          new_idx = "#{new_name[0, max_pkey_prefix]}_pkey"
          pkey_schema = query_value(<<~SQL) if idx != new_idx
            SELECT connamespace::regnamespace::text
            FROM pg_constraint
            WHERE conrelid = to_regclass(#{quote(quote_table_name(table_name))})
              AND contype = 'p'
              AND conname = #{quote(idx)}
          SQL

          # pk_and_sequence_for fails the current transaction when the table does not exist.
          pk, seq = pk_and_sequence_for(table_name) if query_value("SELECT to_regclass(#{quote(quote_table_name(table_name))})")
          if seq
            # PostgreSQL automatically creates a sequence for PRIMARY KEY with name consisting of
            # truncated table name and "#{primary_key}_seq" suffix fitting into max_identifier_length number of characters.
            max_seq_prefix = max_identifier_length - "_#{pk}_seq".size
            if seq.identifier == "#{table_name[0, max_seq_prefix]}_#{pk}_seq"
              new_seq = "#{new_name[0, max_seq_prefix]}_#{pk}_seq"
            end
          end

          execute "ALTER TABLE #{quote_table_name(table_name)} RENAME TO #{quote_table_name(new_name)}"
          execute "ALTER TABLE #{pkey_schema}.#{quote_table_name(new_name)} RENAME CONSTRAINT #{quote_column_name(idx)} TO #{quote_column_name(new_idx)}" if pkey_schema
          execute "ALTER TABLE #{seq.quoted} RENAME TO #{quote_table_name(new_seq)}" if new_seq && new_seq != seq.identifier
          rename_table_indexes(table_name, new_name, **options)
        end

        def add_column(table_name, column_name, type, **options) # :nodoc:
          clear_cache!
          super
        end

        def change_column(table_name, column_name, type, **options) # :nodoc:
          clear_cache!
          at = build_alter_table_definition(table_name)
          at.change_column(column_name, type, **options)
          execute_alter_table(at)
        end

        # Changes the default value of a table column.
        def change_column_default(table_name, column_name, default_or_changes) # :nodoc:
          at = build_alter_table_definition(table_name)
          at.change_column_default(column_name, default_or_changes)
          execute_alter_table(at)
        end

        def change_column_null(table_name, column_name, null, default = nil) # :nodoc:
          validate_change_column_null_argument!(null)

          clear_cache!
          unless null || default.nil?
            column = column_for(table_name, column_name)
            execute "UPDATE #{quote_table_name(table_name)} SET #{quote_column_name(column_name)}=#{quote_default_expression(default, column)} WHERE #{quote_column_name(column_name)} IS NULL" if column
          end
          execute "ALTER TABLE #{quote_table_name(table_name)} ALTER COLUMN #{quote_column_name(column_name)} #{null ? 'DROP' : 'SET'} NOT NULL"
        end

        # Adds comment for given table column or drops it if `comment` is a `nil`
        def change_column_comment(table_name, column_name, comment_or_changes) # :nodoc:
          clear_cache!
          execute change_column_comment_sql(table_name, column_name, comment_or_changes)
        end

        # Adds comment for given table or drops it if `comment` is a `nil`
        def change_table_comment(table_name, comment_or_changes) # :nodoc:
          clear_cache!
          execute change_table_comment_sql(table_name, comment_or_changes)
        end

        # Renames a column in a table.
        def rename_column(table_name, column_name, new_column_name) # :nodoc:
          clear_cache!
          at = build_alter_table_definition(table_name)
          at.rename_column(column_name, new_column_name)
          execute_alter_table(at)
          rename_column_indexes(table_name, column_name, new_column_name)
        end

        def add_index(table_name, column_name, **options) # :nodoc:
          create_index = build_create_index_definition(table_name, column_name, **options)
          result = execute schema_creation.accept(create_index)

          index = create_index.index
          execute change_index_comment_sql(index, table_name) if index.comment
          result
        end

        def build_create_index_definition(table_name, column_name, **options) # :nodoc:
          index, algorithm, if_not_exists = add_index_options(table_name, column_name, **options)
          CreateIndexDefinition.new(index, algorithm, if_not_exists)
        end

        def remove_index(table_name, column_name = nil, **options) # :nodoc:
          table = Utils.extract_schema_qualified_name(table_name.to_s)

          if options.key?(:name)
            provided_index = Utils.extract_schema_qualified_name(options[:name].to_s)

            options[:name] = provided_index.identifier
            table = PostgreSQL::Name.new(provided_index.schema, table.identifier) unless table.schema.present?

            if provided_index.schema.present? && table.schema != provided_index.schema
              raise ArgumentError.new("Index schema '#{provided_index.schema}' does not match table schema '#{table.schema}'")
            end
          end

          return if options[:if_exists] && !index_exists?(table_name, column_name, **options)

          index_to_remove = PostgreSQL::Name.new(table.schema, index_name_for_remove(table.to_s, column_name, options))

          execute "DROP INDEX #{index_algorithm(options[:algorithm])} #{quote_table_name(index_to_remove)}"
        end

        # Renames an index of a table. Raises error if length of new
        # index name is greater than allowed limit.
        def rename_index(table_name, old_name, new_name)
          validate_index_length!(table_name, new_name)

          schema, = extract_schema_qualified_name(table_name)
          execute "ALTER INDEX #{quote_table_name(schema) + '.' if schema}#{quote_column_name(old_name)} RENAME TO #{quote_table_name(new_name)}"
        end

        def index_name(table_name, options) # :nodoc:
          _schema, table_name = extract_schema_qualified_name(table_name.to_s)
          super
        end

        def add_foreign_key(from_table, to_table, **options)
          assert_valid_deferrable(options[:deferrable])

          if options.key?(:enforced) && !supports_enforced_foreign_keys?
            raise ArgumentError, "NOT ENFORCED foreign key constraints require PostgreSQL 18.4+ (got #{database_version})"
          end

          super
        end

        def check_constraint_options(table_name, expression, options) # :nodoc:
          if options.key?(:enforced) && !supports_enforced_check_constraints?
            raise ArgumentError, "NOT ENFORCED check constraints require PostgreSQL 18+ (got #{database_version})"
          end

          super
        end

        def foreign_keys(table_name)
          result = fetch_foreign_keys(Array(table_name).map(&:to_s))
          table_name.is_a?(Array) ? result : result[table_name.to_s]
        end

        def foreign_tables
          query_values(data_source_sql(type: "FOREIGN TABLE"))
        end

        def foreign_table_exists?(table_name)
          query_values(data_source_sql(table_name, type: "FOREIGN TABLE")).any? if table_name.present?
        end

        def check_constraints(table_name) # :nodoc:
          result = fetch_check_constraints(Array(table_name).map(&:to_s))
          table_name.is_a?(Array) ? result : result[table_name.to_s]
        end

        # Returns an array of exclusion constraints for the given table, or a Hash of
        # them keyed by table name when given an Array of tables.
        # The exclusion constraints are represented as ExclusionConstraintDefinition objects.
        def exclusion_constraints(table_name)
          result = fetch_exclusion_constraints(Array(table_name).map(&:to_s))
          table_name.is_a?(Array) ? result : result[table_name.to_s]
        end

        # Returns an array of unique constraints for the given table, or a Hash of them
        # keyed by table name when given an Array of tables.
        # The unique constraints are represented as UniqueConstraintDefinition objects.
        def unique_constraints(table_name)
          result = fetch_unique_constraints(Array(table_name).map(&:to_s))
          table_name.is_a?(Array) ? result : result[table_name.to_s]
        end

        # Adds a new exclusion constraint to the table. `expression` is a String
        # representation of a list of exclusion elements and operators.
        #
        # ```
        # add_exclusion_constraint :products, "price WITH =, availability_range WITH &&", using: :gist, name: "price_check"
        # ```
        #
        # generates:
        #
        # ```
        # ALTER TABLE "products" ADD CONSTRAINT price_check EXCLUDE USING gist (price WITH =, availability_range WITH &&)
        # ```
        #
        # The `options` hash can include the following keys:
        #
        # `:name`
        # :   The constraint name. Defaults to `excl_rails_<identifier>`.
        #
        # `:deferrable`
        # :   Specify whether or not the exclusion constraint should be deferrable. Valid values are `false` or `:immediate` or `:deferred` to specify the default behavior. Defaults to `false`.
        #
        # `:using`
        # :   Specify which index method to use when creating this exclusion constraint (e.g. `:btree`, `:gist` etc).
        #
        # `:where`
        # :   Specify an exclusion constraint on a subset of the table (internally PostgreSQL creates a partial index for this).
        def add_exclusion_constraint(table_name, expression, **options)
          options = exclusion_constraint_options(table_name, expression, options)
          at = build_alter_table_definition(table_name)
          at.add_exclusion_constraint(expression, **options)

          execute_alter_table(at)
        end

        def exclusion_constraint_options(table_name, expression, options) # :nodoc:
          assert_valid_deferrable(options[:deferrable])

          options = options.dup
          options[:name] ||= exclusion_constraint_name(table_name, expression: expression, **options)
          options
        end

        # Removes the given exclusion constraint from the table.
        #
        # ```
        # remove_exclusion_constraint :products, name: "price_check"
        # ```
        #
        # The `expression` parameter will be ignored if present. It can be helpful
        # to provide this in a migration's `change` method so it can be reverted.
        # In that case, `expression` will be used by #add_exclusion_constraint.
        def remove_exclusion_constraint(table_name, expression = nil, **options)
          at = build_alter_table_definition(table_name)
          at.remove_exclusion_constraint(expression, **options)

          execute_alter_table(at)
        end

        # Checks to see if an exclusion constraint exists on a table for a given exclusion constraint definition.
        #
        # ```
        # exclusion_constraint_exists?(:invoices, name: "invoices_date_overlap")
        # ```
        #
        #: (String | Symbol, **untyped) -> bool
        def exclusion_constraint_exists?(table_name, **options)
          if !options.key?(:name) && !options.key?(:expression)
            raise ArgumentError, "At least one of :name or :expression must be supplied"
          end
          exclusion_constraint_for(table_name, **options).present?
        end

        # Adds a new unique constraint to the table.
        #
        # ```
        # add_unique_constraint :sections, [:position], deferrable: :deferred, name: "unique_position", nulls_not_distinct: true
        # ```
        #
        # generates:
        #
        # ```
        # ALTER TABLE "sections" ADD CONSTRAINT unique_position UNIQUE (position) DEFERRABLE INITIALLY DEFERRED
        # ```
        #
        # If you want to change an existing unique index to deferrable, you can use :using_index to create deferrable unique constraints.
        #
        # ```
        # add_unique_constraint :sections, deferrable: :deferred, name: "unique_position", using_index: "index_sections_on_position"
        # ```
        #
        # The `options` hash can include the following keys:
        #
        # `:name`
        # :   The constraint name. Defaults to `uniq_rails_<identifier>`.
        #
        # `:deferrable`
        # :   Specify whether or not the unique constraint should be deferrable. Valid values are `false` or `:immediate` or `:deferred` to specify the default behavior. Defaults to `false`.
        #
        # `:using_index`
        # :   To specify an existing unique index name. Defaults to `nil`.
        #
        # `:nulls_not_distinct`
        # :   Create a unique constraint where NULLs are treated equally.
        # Note: only supported by PostgreSQL version 15.0.0 and greater.
        def add_unique_constraint(table_name, column_name = nil, **options)
          options = unique_constraint_options(table_name, column_name, options)
          at = build_alter_table_definition(table_name)
          at.add_unique_constraint(column_name, **options)

          execute_alter_table(at)
        end

        def unique_constraint_options(table_name, column_name, options) # :nodoc:
          assert_valid_deferrable(options[:deferrable])

          if column_name && options[:using_index]
            raise ArgumentError, "Cannot specify both column_name and :using_index options."
          end

          options = options.dup
          options[:name] ||= unique_constraint_name(table_name, column: column_name, **options)
          options
        end

        # Removes the given unique constraint from the table.
        #
        # ```
        # remove_unique_constraint :sections, name: "unique_position"
        # ```
        #
        # The `column_name` parameter will be ignored if present. It can be helpful
        # to provide this in a migration's `change` method so it can be reverted.
        # In that case, `column_name` will be used by #add_unique_constraint.
        def remove_unique_constraint(table_name, column_name = nil, **options)
          options[:name] ||= unique_constraint_name(table_name, column: column_name, **options)

          at = build_alter_table_definition(table_name)
          at.remove_unique_constraint(column_name, **options)

          execute_alter_table(at)
        end

        # Checks to see if a unique constraint exists on a table for a given unique constraint definition.
        #
        # ```
        # unique_constraint_exists?(:sections, name: "unique_position")
        # ```
        #
        #: (String | Symbol, **untyped) -> bool
        def unique_constraint_exists?(table_name, **options)
          if !options.key?(:name) && !options.key?(:column)
            raise ArgumentError, "At least one of :name or :column must be supplied"
          end
          unique_constraint_for(table_name, **options).present?
        end

        # Maps logical Rails types to PostgreSQL-specific data types.
        def type_to_sql(type, limit: nil, precision: nil, scale: nil, array: nil, enum_type: nil, **) # :nodoc:
          sql = \
            case type.to_s
            when "binary"
              # PostgreSQL doesn't support limits on binary (bytea) columns.
              # The hard limit is 1GB, because of a 32-bit size field, and TOAST.
              case limit
              when nil, 0..0x3fffffff; super(type)
              else raise ArgumentError, "No binary type has byte size #{limit}. The limit on binary can be at most 1GB - 1byte."
              end
            when "text"
              # PostgreSQL doesn't support limits on text columns.
              # The hard limit is 1GB, according to section 8.3 in the manual.
              case limit
              when nil, 0..0x3fffffff; super(type)
              else raise ArgumentError, "No text type has byte size #{limit}. The limit on text can be at most 1GB - 1byte."
              end
            when "integer"
              case limit
              when 1, 2; "smallint"
              when nil, 3, 4; "integer"
              when 5..8; "bigint"
              else raise ArgumentError, "No integer type has byte size #{limit}. Use a numeric with scale 0 instead."
              end
            when "enum"
              raise ArgumentError, "enum_type is required for enums" if enum_type.nil?

              enum_type
            else
              super
            end

          sql = "#{sql}[]" if array && type != :primary_key
          sql
        end

        # PostgreSQL requires the ORDER BY columns in the select list for distinct queries, and
        # requires that the ORDER BY include the distinct column.
        def columns_for_distinct(columns, orders) # :nodoc:
          order_columns = orders.compact_blank.map { |s|
            if s.is_a?(Arel::Nodes::Ordering)
              s = s.expr while s.is_a?(Arel::Nodes::Ordering)
              visitor.compile(s)
            else
              # Convert Arel node to string
              s = visitor.compile(s) unless s.is_a?(String)
              # Remove any ASC/DESC and NULLS FIRST/LAST modifiers, but not in a string literal
              s.gsub(/('[^']*')|\s+(?:ASC|DESC|NULLS\s+(?:FIRST|LAST))\b/i) { $1 }
            end
          }.compact_blank.map.with_index { |column, i| "#{column} AS alias_#{i}" }

          (order_columns << super).join(", ")
        end

        def update_table_definition(table_name, base) # :nodoc:
          PostgreSQL::Table.new(table_name, base)
        end

        def compatibility_behavior_for(migration_class) # :nodoc:
          PostgreSQL::CompatibilityBehavior.for(migration_class)
        end

        def create_schema_dumper(options) # :nodoc:
          PostgreSQL::SchemaDumper.create(self, options)
        end

        # Validates the given constraint.
        #
        # Validates the constraint named `constraint_name` on `accounts`.
        #
        # ```
        # validate_constraint :accounts, :constraint_name
        # ```
        def validate_constraint(table_name, constraint_name)
          at = build_alter_table_definition table_name
          at.validate_constraint constraint_name

          execute_alter_table(at)
        end

        # Validates the given foreign key.
        #
        # Validates the foreign key on `accounts.branch_id`.
        #
        # ```
        # validate_foreign_key :accounts, :branches
        # ```
        #
        # Validates the foreign key on `accounts.owner_id`.
        #
        # ```
        # validate_foreign_key :accounts, column: :owner_id
        # ```
        #
        # Validates the foreign key named `special_fk_name` on the `accounts` table.
        #
        # ```
        # validate_foreign_key :accounts, name: :special_fk_name
        # ```
        #
        # The `options` hash accepts the same keys as SchemaStatements#add_foreign_key.
        def validate_foreign_key(from_table, to_table = nil, **options)
          fk_name_to_validate = foreign_key_for!(from_table, to_table: to_table, **options).name

          validate_constraint from_table, fk_name_to_validate
        end

        # Changes an existing foreign key constraint on a table.
        #
        # The `enforced` option toggles whether PostgreSQL checks referential integrity
        # during DML. Requires PostgreSQL 18.4+.
        #
        # Like `validate_foreign_key`, this is a runtime helper rather than a migration
        # command: it is not registered as reversible, so use it from application code
        # or explicit `up`/`down` methods. Accepted options are `:enforced` plus
        # identifying keys (`:column`, `:name`, `:to_table`).
        #
        # Changes the foreign key on `accounts.branch_id` to NOT ENFORCED.
        #
        # ```
        # change_foreign_key :accounts, :branches, enforced: false
        # ```
        #
        # Changes the foreign key on `accounts.branch_id` back to ENFORCED.
        #
        # ```
        # change_foreign_key :accounts, :branches, enforced: true
        # ```
        #
        # Changes the foreign key on `accounts.owner_id`.
        #
        # ```
        # change_foreign_key :accounts, column: :owner_id, enforced: false
        # ```
        #
        # Changes the foreign key named `special_fk_name` on the `accounts` table.
        #
        # ```
        # change_foreign_key :accounts, name: :special_fk_name, enforced: false
        # ```
        #
        def change_foreign_key(from_table, to_table = nil, **options)
          unless supports_enforced_foreign_keys?
            raise ArgumentError, "change_foreign_key requires PostgreSQL 18.4+ (got #{database_version})"
          end

          unless options.key?(:enforced)
            raise ArgumentError, "change_foreign_key requires at least one option (e.g. enforced:)"
          end

          enforced = options[:enforced]
          fk_name = foreign_key_for!(from_table, to_table: to_table, **options.except(:enforced)).name

          execute "ALTER TABLE #{quote_table_name(from_table)} ALTER CONSTRAINT #{quote_column_name(fk_name)} #{enforced ? 'ENFORCED' : 'NOT ENFORCED'}"
        end

        # Changes an existing check constraint on a table.
        #
        # The `enforced` option toggles whether PostgreSQL checks the constraint when rows
        # are inserted or updated. Requires PostgreSQL 19+.
        #
        # Changing a constraint to `ENFORCED` checks all existing rows, and the constraint
        # becomes validated. Changing it to `NOT ENFORCED` makes it not validated.
        #
        # Like `validate_check_constraint`, this is a runtime helper rather than a migration
        # command: it is not registered as reversible, so use it from application code
        # or explicit `up`/`down` methods. Accepted options are `:enforced` plus
        # identifying keys (`:name`, `:expression`).
        #
        # Changes the check constraint named `price_check` on the `products` table to NOT ENFORCED.
        #
        # ```
        # change_check_constraint :products, name: "price_check", enforced: false
        # ```
        #
        # Changes it back to ENFORCED.
        #
        # ```
        # change_check_constraint :products, name: "price_check", enforced: true
        # ```
        #
        def change_check_constraint(table_name, **options)
          unless supports_altering_enforced_check_constraints?
            raise ArgumentError, "change_check_constraint requires PostgreSQL 19+ (got #{database_version})"
          end

          unless options.key?(:enforced)
            raise ArgumentError, "change_check_constraint requires at least one option (e.g. enforced:)"
          end

          enforced = options[:enforced]
          chk_name = check_constraint_for!(table_name, **options.slice(:name, :expression)).name

          execute "ALTER TABLE #{quote_table_name(table_name)} ALTER CONSTRAINT #{quote_column_name(chk_name)} #{enforced ? 'ENFORCED' : 'NOT ENFORCED'}"
        end

        # Validates the given check constraint.
        #
        # ```
        # validate_check_constraint :products, name: "price_check"
        # ```
        #
        # The `options` hash accepts the same keys as [add_check_constraint](rdoc-ref:ConnectionAdapters::SchemaStatements#add_check_constraint).
        def validate_check_constraint(table_name, **options)
          chk_name_to_validate = check_constraint_for!(table_name, **options).name

          validate_constraint table_name, chk_name_to_validate
        end

        def foreign_key_column_for(table_name, column_name) # :nodoc:
          _schema, table_name = extract_schema_qualified_name(table_name)
          super
        end

        def add_index_options(table_name, column_name, **options) # :nodoc:
          if (where = options[:where]) && table_exists?(table_name) && column_exists?(table_name, where)
            options[:where] = quote_column_name(where)
          end
          super
        end

        def create_index_definition(table_name, name, unique, columns, **options) # :nodoc:
          PostgreSQL::IndexDefinition.new(table_name, name, unique, columns, **options)
        end

        def schema_creation  # :nodoc:
          PostgreSQL::SchemaCreation.new(self)
        end

        private
          # An unqualified name resolves to the first schema on the search path that
          # has it, the way ::regclass would for a single table. The readers join
          # what they read against this, so a name is read from the one table it
          # names rather than from every schema on the path that also has it.
          def resolved_tables(schema, tables)
            <<~SQL.chomp
              WITH tables AS (
                SELECT DISTINCT ON (c.relname) c.oid, c.relname, c.relkind, c.relpersistence
                FROM pg_class c
                JOIN pg_namespace n ON n.oid = c.relnamespace
                WHERE n.nspname = #{schema}
                  AND c.relname IN (#{quoted_table_names(tables)})
                ORDER BY c.relname, array_position(current_schemas(false), n.nspname)
              )
            SQL
          end

          def fetch_indexes(tables)
            fetch_by_schema(tables) do |schema, group|
              key_count = supports_index_include? ? "d.indnkeyatts" : "d.indnatts"
              nulls_not_distinct = supports_nulls_not_distinct? ? "d.indnullsnotdistinct" : "false"

              # Each part of the index is read from the catalogs rather than parsed out
              # of pg_get_indexdef, whose expressions and predicate can contain anything.
              #
              # t.relname comes last so #build_indexes can keep reading columns by position.
              rows = query_rows(<<~SQL)
                #{resolved_tables(schema, group)}
                SELECT distinct i.relname, d.indisunique, d.indoption, pg_get_indexdef(d.indexrelid),
                                pg_catalog.obj_description(i.oid, 'pg_class') AS comment, d.indisvalid,
                                #{key_count}, #{nulls_not_distinct}, am.amname,
                                pg_get_expr(d.indpred, d.indrelid), i.reloptions IS NOT NULL,
                                c.columns, c.definitions, c.collated, t.relname
                FROM tables t
                INNER JOIN pg_index d ON t.oid = d.indrelid
                INNER JOIN pg_class i ON d.indexrelid = i.oid
                INNER JOIN pg_am am ON i.relam = am.oid
                CROSS JOIN LATERAL (
                  SELECT array_agg(a.attname ORDER BY k) AS columns,
                         array_agg(pg_get_indexdef(d.indexrelid, k, false) ORDER BY k) AS definitions,
                         array_agg(d.indcollation[k - 1] <> 0 AND d.indcollation[k - 1] IS DISTINCT FROM a.attcollation ORDER BY k) AS collated
                  FROM generate_series(1, d.indnatts) AS k
                  LEFT JOIN pg_attribute a ON a.attrelid = d.indrelid AND a.attnum = d.indkey[k - 1] AND d.indkey[k - 1] <> 0
                ) c
                WHERE i.relkind IN ('i', 'I')
                  AND d.indisprimary = 'f'
                ORDER BY i.relname
              SQL
              by_name = rows.group_by(&:last)

              group.index_with { |table| build_indexes(table, rows_for(by_name, table)) }
            end
          end

          def fetch_table_options(tables)
            fetch_by_schema(tables) do |schema, group|
              # A table comes back once per parent it inherits from, and once if it
              # inherits from nothing. A name that resolves to something other than
              # a table has no table options to read.
              by_name = query_all(<<~SQL).group_by { |row| row["table_name"] }
                #{resolved_tables(schema, group)}
                SELECT t.relname AS table_name,
                       pg_catalog.obj_description(t.oid, 'pg_class') AS comment,
                       pg_catalog.pg_get_partkeydef(t.oid) AS partition_key,
                       t.relpersistence = 'u' AS unlogged,
                       i.inhparent::regclass::text AS parent
                FROM tables t
                LEFT JOIN pg_inherits i ON i.inhrelid = t.oid
                WHERE t.relkind IN ('r', 'p')
                ORDER BY t.relname, i.inhseqno
              SQL

              group.index_with { |table| build_table_options(rows_for(by_name, table)) }
            end
          end

          def build_table_options(rows)
            options = {}
            first = rows.first
            return options unless first

            options[:comment] = first["comment"] if first["comment"]

            # PostgreSQL can't distinguish explicitly unlogged tables from those
            # created by the create_unlogged_tables setting.
            if first["unlogged"] && !PostgreSQLAdapter.create_unlogged_tables
              options[:unlogged] = true
            end

            parents = rows.filter_map { |row| row["parent"] }

            if parents.any?
              options[:options] = "INHERITS (#{parents.join(", ")})"
            elsif first["partition_key"]
              options[:options] = "PARTITION BY #{first["partition_key"]}"
            end

            options
          end

          def fetch_primary_keys(tables)
            fetch_by_schema(tables) do |schema, group|
              by_name = query_all(<<~SQL).group_by { |row| row["table_name"] }
                #{resolved_tables(schema, group)}
                SELECT t.relname AS table_name, a.attname AS column_name
                FROM pg_constraint c
                JOIN tables t ON c.conrelid = t.oid
                JOIN pg_attribute a
                  ON a.attrelid = c.conrelid
                  AND a.attnum = ANY(c.conkey)
                WHERE c.contype = 'p'
                ORDER BY t.relname, array_position(c.conkey, a.attnum)
              SQL

              group.index_with { |table| rows_for(by_name, table).map { |row| row["column_name"] } }
            end
          end

          def build_indexes(table_name, result)
            result.map do |row|
              index_name = row[0]
              unique = row[1]
              indoption = row[2].split(" ").map(&:to_i)
              inddef = row[3]
              comment = row[4]
              valid = row[5]
              key_count = row[6].to_i
              nulls_not_distinct = row[7]
              using = row[8]
              where = row[9]
              storage_parameters = index_storage_parameters(inddef, where) if row[10]
              key_columns = decode_string_array(row[11])
              include_columns = key_columns.slice!(key_count..)
              include_definitions = decode_string_array(row[12]).drop(key_count)
              collated = decode_string_array(row[13])
              key_definition = index_key_definition(inddef, using, where, storage_parameters, nulls_not_distinct, include_definitions)

              orders = {}
              opclasses = {}

              # An expression, or a collation the index options cannot express,
              # keeps the SQL of the key list.
              if key_columns.all? && collated.none?("t")
                columns = key_columns
                columns.each_with_index do |column, i|
                  desc = indoption[i] & 1 != 0
                  nulls_first = indoption[i] & 2 != 0

                  if desc
                    orders[column] = nulls_first ? :desc : "DESC NULLS LAST"
                  elsif nulls_first
                    orders[column] = "NULLS FIRST"
                  end
                end

                # add info on non-default opclasses
                key_definition.scan(/(?<column>\w+)"?\s?(?<opclass>(?:\w+\.)?\w+_ops(_\w+)?)?\s?(?<desc>DESC)?\s?(?<nulls>NULLS (?:FIRST|LAST))?/).each do |column, opclass|
                  opclasses[column] = opclass.split(".").last.to_sym if opclass
                end
              else
                columns = key_definition
              end

              PostgreSQL::IndexDefinition.new(
                table_name,
                index_name,
                unique,
                columns,
                orders: orders,
                opclasses: opclasses,
                where: where,
                using: using.to_sym,
                include: include_columns.presence,
                nulls_not_distinct: nulls_not_distinct,
                storage_parameters: storage_parameters,
                comment: comment.presence,
                valid: valid
              )
            end
          end

          # Cuts the storage parameters out of a pg_get_indexdef result, as
          # PostgreSQL prints them. Only a WHERE clause can follow the WITH clause,
          # so once it is removed, the last " WITH (" starts the storage parameters.
          def index_storage_parameters(inddef, where)
            inddef = inddef.delete_suffix(" WHERE #{where}") if where
            inddef[(inddef.rindex(" WITH (") + " WITH (".size)...-1]
          end

          # Cuts the key list out of a pg_get_indexdef result by removing the
          # clauses that follow it, which are known exactly from the catalogs:
          #
          #   CREATE INDEX ... USING am (<key list>) [INCLUDE (...)]
          #     [NULLS NOT DISTINCT] [WITH (...)] [WHERE ...]
          def index_key_definition(inddef, using, where, storage_parameters, nulls_not_distinct, include_definitions)
            inddef = inddef.delete_suffix(" WHERE #{where}") if where
            inddef = inddef.delete_suffix(" WITH (#{storage_parameters})") if storage_parameters
            inddef = inddef.delete_suffix(" NULLS NOT DISTINCT") if nulls_not_distinct
            inddef = inddef.delete_suffix(" INCLUDE (#{include_definitions.join(", ")})") if include_definitions.any?

            head = " USING #{using} ("
            inddef[(inddef.index(head) + head.size)...-1]
          end

          def foreign_key_for(from_table, to_table: nil, **options)
            return super unless to_table && use_foreign_keys?

            keys = fetch_foreign_keys([from_table.to_s], to_table: to_table)[from_table.to_s]
            find_matching_foreign_key(keys, to_table, options)
          end

          def fetch_foreign_keys(tables, to_table: nil)
            fetch_by_schema(tables) do |schema, group|
              conenforced_column = supports_enforced_foreign_keys? ? ", c.conenforced AS enforced" : ""
              to_table_condition = "AND c.confrelid = to_regclass(#{quote(quote_table_name(to_table))})" if to_table

              rows = query_all(<<~SQL)
                #{resolved_tables(schema, group)}
                SELECT t.relname AS from_table, c.confrelid::regclass::text AS to_table, c.conname AS name, c.confupdtype AS on_update, c.confdeltype AS on_delete, c.convalidated AS valid, c.condeferrable AS deferrable, c.condeferred AS deferred, c.conrelid, c.confrelid#{conenforced_column},
                  (
                    SELECT array_agg(a.attname ORDER BY idx)
                    FROM unnest(c.conkey) WITH ORDINALITY AS k(attnum, idx)
                    JOIN pg_attribute a ON a.attrelid = c.conrelid
                    AND a.attnum = k.attnum
                  ) AS conkey_names,
                  (
                    SELECT array_agg(a.attname ORDER BY idx)
                    FROM unnest(c.confkey) WITH ORDINALITY AS k(attnum, idx)
                    JOIN pg_attribute a ON a.attrelid = c.confrelid
                    AND a.attnum = k.attnum
                  ) AS confkey_names
                FROM pg_constraint c
                JOIN tables t ON c.conrelid = t.oid
                WHERE c.contype = 'f' #{to_table_condition}
                ORDER BY c.conname
              SQL
              by_name = rows.group_by { |row| row["from_table"] }

              group.index_with { |table| build_foreign_keys(table, rows_for(by_name, table)) }
            end
          end

          def build_foreign_keys(table_name, fk_info)
            fk_info.map do |row|
              to_table = Utils.extract_schema_qualified_name(row["to_table"]).to_s

              column = decode_string_array(row["conkey_names"])
              primary_key = decode_string_array(row["confkey_names"])

              options = {
                column: column.size == 1 ? column.first : column,
                name: row["name"],
                primary_key: primary_key.size == 1 ? primary_key.first : primary_key
              }

              options[:on_delete] = extract_foreign_key_action(row["on_delete"])
              options[:on_update] = extract_foreign_key_action(row["on_update"])
              options[:deferrable] = extract_constraint_deferrable(row["deferrable"], row["deferred"])

              options[:validate] = row["valid"]
              options[:enforced] = row["enforced"] if supports_enforced_foreign_keys?

              ForeignKeyDefinition.new(table_name, to_table, options)
            end
          end

          def fetch_check_constraints(tables)
            fetch_by_schema(tables) do |schema, group|
              conenforced_column = supports_enforced_check_constraints? ? ", c.conenforced AS enforced" : ""

              rows = query_all(<<~SQL)
                #{resolved_tables(schema, group)}
                SELECT t.relname AS table_name, conname, pg_get_constraintdef(c.oid, true) AS constraintdef, c.convalidated AS valid#{conenforced_column}
                FROM pg_constraint c
                JOIN tables t ON c.conrelid = t.oid
                WHERE c.contype = 'c'
              SQL
              by_name = rows.group_by { |row| row["table_name"] }

              group.index_with { |table| build_check_constraints(table, rows_for(by_name, table)) }
            end
          end

          def build_check_constraints(table_name, check_info)
            check_info.map do |row|
              options = {
                name: row["conname"],
                validate: row["valid"]
              }
              options[:enforced] = row["enforced"] if supports_enforced_check_constraints?
              expression = row["constraintdef"][/CHECK \((.+)\)/m, 1]

              CheckConstraintDefinition.new(table_name, expression, options)
            end
          end

          def fetch_exclusion_constraints(tables)
            fetch_by_schema(tables) do |schema, group|
              rows = query_all(<<~SQL)
                #{resolved_tables(schema, group)}
                SELECT t.relname AS table_name, conname, pg_get_constraintdef(c.oid) AS constraintdef, c.condeferrable, c.condeferred
                FROM pg_constraint c
                JOIN tables t ON c.conrelid = t.oid
                WHERE c.contype = 'x'
              SQL
              by_name = rows.group_by { |row| row["table_name"] }

              group.index_with { |table| build_exclusion_constraints(table, rows_for(by_name, table)) }
            end
          end

          def build_exclusion_constraints(table_name, exclusion_info)
            exclusion_info.map do |row|
              method_and_elements, predicate = row["constraintdef"].split(" WHERE ")
              method_and_elements_parts = method_and_elements.match(/EXCLUDE(?: USING (?<using>\S+))? \((?<expression>.+)\)/m)
              predicate.remove!(/ DEFERRABLE(?: INITIALLY (?:IMMEDIATE|DEFERRED))?/) if predicate
              predicate = predicate.from(2).to(-3) if predicate # strip 2 opening and closing parentheses

              deferrable = extract_constraint_deferrable(row["condeferrable"], row["condeferred"])

              options = {
                name: row["conname"],
                using: method_and_elements_parts["using"].to_sym,
                where: predicate,
                deferrable: deferrable
              }

              ExclusionConstraintDefinition.new(table_name, method_and_elements_parts["expression"], options)
            end
          end

          def fetch_unique_constraints(tables)
            fetch_by_schema(tables) do |schema, group|
              rows = query_all(<<~SQL)
                #{resolved_tables(schema, group)}
                SELECT t.relname AS table_name, c.conname, c.conrelid, c.condeferrable, c.condeferred, pg_get_constraintdef(c.oid) AS constraintdef,
                (
                  SELECT array_agg(a.attname ORDER BY idx)
                  FROM unnest(c.conkey) WITH ORDINALITY AS k(attnum, idx)
                  JOIN pg_attribute a ON a.attrelid = t.oid
                  AND a.attnum = k.attnum
                ) AS conkey_names
                FROM pg_constraint c
                JOIN tables t ON c.conrelid = t.oid
                WHERE c.contype = 'u'
              SQL
              by_name = rows.group_by { |row| row["table_name"] }

              group.index_with { |table| build_unique_constraints(table, rows_for(by_name, table)) }
            end
          end

          def build_unique_constraints(table_name, unique_info)
            unique_info.map do |row|
              columns = decode_string_array(row["conkey_names"])

              nulls_not_distinct = row["constraintdef"].start_with?("UNIQUE NULLS NOT DISTINCT")
              deferrable = extract_constraint_deferrable(row["condeferrable"], row["condeferred"])

              options = {
                name: row["conname"],
                nulls_not_distinct: nulls_not_distinct,
                deferrable: deferrable
              }

              UniqueConstraintDefinition.new(table_name, columns, options)
            end
          end

          def valid_primary_key_options
            super + [:identity]
          end

          def valid_table_definition_options
            super + [:unlogged]
          end

          def create_table_definition(name, **options)
            PostgreSQL::TableDefinition.new(self, name, **options)
          end

          def create_alter_table(name)
            PostgreSQL::AlterTable.new create_table_definition(name)
          end

          #: (String, Array[untyped], Array[Array[untyped]], Integer) -> ActiveRecord::ConnectionAdapters::PostgreSQL::Column
          def new_column_from_field(table_name, field, _definitions, slot)
            column_name, type, default, notnull, oid, fmod, collation, comment, identity, attgenerated = field
            type_metadata = fetch_type_metadata(column_name, type, oid.to_i, fmod.to_i)
            default_value = extract_value_from_default(default)

            if attgenerated.present?
              default_function = default
            else
              default_function = extract_default_function(default_value, default)
            end

            if match = default_function&.match(/\Anextval\('"?(?<sequence_name>.+_(?<suffix>seq\d*))"?'::regclass\)\z/)
              serial = sequence_name_from_parts(table_name, column_name, match[:suffix]) == match[:sequence_name]
            end

            PostgreSQL::Column.new(
              column_name,
              get_oid_type(oid.to_i, fmod.to_i, column_name, type),
              default_value,
              type_metadata,
              !notnull,
              default_function,
              collation: collation,
              comment: comment.presence,
              serial: serial,
              identity: identity.presence,
              generated: attgenerated,
              slot: slot
            )
          end

          def fetch_type_metadata(column_name, sql_type, oid, fmod)
            cast_type = get_oid_type(oid, fmod, column_name, sql_type)
            simple_type = SqlTypeMetadata.new(
              sql_type: sql_type,
              type: cast_type.type,
              limit: cast_type.limit,
              precision: cast_type.precision,
              scale: cast_type.scale,
            )
            PostgreSQL::TypeMetadata.new(simple_type, oid: oid, fmod: fmod)
          end

          def sequence_name_from_parts(table_name, column_name, suffix)
            over_length = [table_name, column_name, suffix].sum(&:length) + 2 - max_identifier_length

            if over_length > 0
              column_name_length = [(max_identifier_length - suffix.length - 2) / 2, column_name.length].min
              over_length -= column_name.length - column_name_length
              column_name = column_name[0, column_name_length - [over_length, 0].min]
            end

            if over_length > 0
              table_name = table_name[0, table_name.length - over_length]
            end

            "#{table_name}_#{column_name}_#{suffix}"
          end

          def extract_foreign_key_action(specifier)
            case specifier
            when "c"; :cascade
            when "n"; :nullify
            when "r"; :restrict
            end
          end

          def assert_valid_deferrable(deferrable)
            return if !deferrable || %i(immediate deferred).include?(deferrable)

            raise ArgumentError, "deferrable must be `:immediate` or `:deferred`, got: `#{deferrable.inspect}`"
          end

          def extract_constraint_deferrable(deferrable, deferred)
            deferrable && (deferred ? :deferred : :immediate)
          end

          def reference_name_for_table(table_name)
            _schema, table_name = extract_schema_qualified_name(table_name.to_s)
            table_name.singularize
          end

          def index_definition_options(options)
            super.merge!(
              opclasses: options[:opclass] || {},
              include: options[:include],
              nulls_not_distinct: options[:nulls_not_distinct],
            )
          end

          def add_index_opclass(quoted_columns, **options)
            opclasses = options_for_index_columns(options[:opclass])
            quoted_columns.each do |name, column|
              column << " #{opclasses[name]}" if opclasses[name].present?
            end
          end

          def add_options_for_index_columns(quoted_columns, **options)
            quoted_columns = add_index_opclass(quoted_columns, **options)
            super
          end

          def validate_table_length!(table_name)
            _schema, table_name = extract_schema_qualified_name(table_name)
            super
          end

          def exclusion_constraint_name(table_name, **options)
            options.fetch(:name) do
              expression = options.fetch(:expression)
              identifier = "#{table_name}_#{expression}_excl"
              hashed_identifier = Digest::SHA256.hexdigest(identifier).first(10)

              "excl_rails_#{hashed_identifier}"
            end
          end

          def exclusion_constraint_for(table_name, **options)
            excl_name = exclusion_constraint_name(table_name, **options)
            exclusion_constraints(table_name).detect { |excl| excl.defined_for?(name: excl_name, **options) }
          end

          def exclusion_constraint_for!(table_name, expression: nil, **options)
            exclusion_constraint_for(table_name, expression: expression, **options) ||
              raise(ArgumentError, "Table '#{table_name}' has no exclusion constraint for #{expression || options}")
          end

          def unique_constraint_name(table_name, **options)
            options.fetch(:name) do
              column_or_index = Array(options[:column] || options[:using_index]).map(&:to_s)
              identifier = "#{table_name}_#{column_or_index * '_and_'}_unique"
              hashed_identifier = Digest::SHA256.hexdigest(identifier).first(10)

              "uniq_rails_#{hashed_identifier}"
            end
          end

          def unique_constraint_for(table_name, **options)
            name = unique_constraint_name(table_name, **options) unless options.key?(:column)
            unique_constraints(table_name).detect { |unique_constraint| unique_constraint.defined_for?(name: name, **options) }
          end

          def unique_constraint_for!(table_name, column: nil, **options)
            unique_constraint_for(table_name, column: column, **options) ||
              raise(ArgumentError, "Table '#{table_name}' has no unique constraint for #{column || options}")
          end

          # Every table on the search path as [regclass::text, relname, nspname]. regclass::text
          # schema-qualifies a name unless it resolves unqualified on the search path.
          def search_path_tables
            query_rows(<<~SQL, "SCHEMA")
              SELECT c.oid::regclass::text, c.relname, n.nspname
              FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
              WHERE n.nspname = ANY (current_schemas(false)) AND c.relkind IN ('r','p')
            SQL
          end

          def data_source_sql(name = nil, type: nil)
            scope = quoted_scope(name, type: type)
            scope[:type] ||= "'r','v','m','p','f'" # (r)elation/table, (v)iew, (m)aterialized view, (p)artitioned table, (f)oreign table

            sql = +"SELECT c.relname FROM pg_class c LEFT JOIN pg_namespace n ON n.oid = c.relnamespace"
            sql << " WHERE n.nspname = #{scope[:schema]}"
            sql << " AND c.relname = #{scope[:name]}" if scope[:name]
            sql << " AND c.relkind IN (#{scope[:type]})"
            sql
          end

          def quoted_scope(name = nil, type: nil)
            schema, name = extract_schema_qualified_name(name)
            type = \
              case type
              when "BASE TABLE"
                "'r','p'"
              when "VIEW"
                "'v','m'"
              when "FOREIGN TABLE"
                "'f'"
              end
            scope = {}
            scope[:schema] = schema ? quote(schema) : "ANY (current_schemas(false))"
            scope[:name] = quote(name) if name
            scope[:type] = type if type
            scope
          end

          def bare_table_name(table)
            extract_schema_qualified_name(table).last
          end

          def extract_schema_qualified_name(string)
            name = Utils.extract_schema_qualified_name(string.to_s)
            [name.schema, name.identifier]
          end

          def decode_string_array(value)
            PG::TextDecoder::Array.new.decode(value)
          end

          def change_table_comment_sql(table_name, comment_or_changes)
            comment = extract_new_comment_value(comment_or_changes)
            "COMMENT ON TABLE #{quote_table_name(table_name)} IS #{quote(comment)}"
          end

          def change_column_comment_sql(table_name, column_name, comment_or_changes)
            comment = extract_new_comment_value(comment_or_changes)
            "COMMENT ON COLUMN #{quote_table_name(table_name)}.#{quote_column_name(column_name)} IS #{quote(comment)}"
          end

          def drop_table_sql(*table_names, if_exists: nil, force: nil, **)
            exists = " IF EXISTS" if if_exists
            quoted_table_names = table_names.map { |table_name| quote_table_name(table_name) }.join(", ")
            cascade = " CASCADE" if force == :cascade

            "DROP TABLE#{exists} #{quoted_table_names}#{cascade}"
          end

          def change_index_comment_sql(index, table_name)
            name = Utils.extract_schema_qualified_name(table_name.to_s)
            index_name = name.schema ? PostgreSQL::Name.new(name.schema, index.name).to_s : index.name

            "COMMENT ON INDEX #{quote_table_name(index_name)} IS #{quote(index.comment)}"
          end
      end
    end
  end
end
