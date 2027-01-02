# frozen_string_literal: true

gem "pg", "~> 1.3"
require "pg"

require "active_support/core_ext/object/try"
require "active_record/connection_adapters/abstract_adapter"
require "active_record/connection_adapters/statement_pool"
require "active_record/connection_adapters/postgresql/column"
require "active_record/connection_adapters/postgresql/database_statements"
require "active_record/connection_adapters/postgresql/explain"
require "active_record/connection_adapters/postgresql/oid"
require "active_record/connection_adapters/postgresql/quoting"
require "active_record/connection_adapters/postgresql/referential_integrity"
require "active_record/connection_adapters/postgresql/schema_creation"
require "active_record/connection_adapters/postgresql/schema_definitions"
require "active_record/connection_adapters/postgresql/schema_dumper"
require "active_record/connection_adapters/postgresql/schema_statements"
require "active_record/connection_adapters/postgresql/type_metadata"
require "active_record/connection_adapters/postgresql/utils"

module ActiveRecord
  module ConnectionAdapters
    # Active Record PostgreSQL Adapter
    # ================================
    #
    # The PostgreSQL adapter works with the native C (https://github.com/ged/ruby-pg) driver.
    #
    # #### Options
    #
    # * `:host` - Defaults to a Unix-domain socket in /tmp. On machines without Unix-domain sockets,
    #   the default is to connect to localhost.
    # * `:port` - Defaults to 5432.
    # * `:username` - Defaults to be the same as the operating system name of the user running the application.
    # * `:password` - Password to be used if the server demands password authentication.
    # * `:database` - Defaults to be the same as the username.
    # * `:maintenance_database` - The database to connect to when creating or dropping
    #   the database, such as `bin/rails db:create`. Defaults to `postgres`.
    # * `:schema_search_path` - An optional schema search path for the connection given
    #   as a string of comma-separated schema names.
    # * `:encoding` - An optional client encoding that is used in a <tt>SET client_encoding TO
    #   <encoding></tt> call on the connection.
    # * `:error_verbosity` - An optional verbosity level (one of the `PG::PQERRORS_*`
    #   constants) passed to libpq's `PQsetErrorVerbosity`, controlling whether the
    #   `DETAIL`, `HINT`, and `CONTEXT` fields are included in raised error
    #   messages.
    # * `:min_messages` - An optional client min messages that is used in a
    #   `SET client_min_messages TO <min_messages>` call on the connection.
    # * `:variables` - An optional hash of additional parameters that
    #   will be used in `SET SESSION key = val` calls on the connection.
    #   Set `statement_timeout` here to bound a query that a `Timeout.timeout`
    #   or `Thread#raise` interrupted: the connection reconnects without waiting
    #   for it, and the server keeps running it until it finishes or times out.
    #
    # Any further options are used as connection parameters to libpq. See
    # https://www.postgresql.org/docs/current/static/libpq-connect.html for the
    # list of parameters.
    #
    # In addition, default connection parameters of libpq can be set per environment variables.
    # See https://www.postgresql.org/docs/current/static/libpq-envars.html .
    class PostgreSQLAdapter < AbstractAdapter
      ADAPTER_NAME = "PostgreSQL"

      class << self
        def new_client(conn_params)
          PG.connect(**conn_params)
        rescue ::PG::Error => error
          if conn_params && conn_params[:dbname] == "postgres"
            raise ActiveRecord::ConnectionNotEstablished, error.message
          elsif conn_params && conn_params[:dbname] && error.message.include?(conn_params[:dbname])
            raise ActiveRecord::NoDatabaseError.db_error(conn_params[:dbname])
          elsif conn_params && conn_params[:user] && error.message.include?(conn_params[:user])
            raise ActiveRecord::DatabaseConnectionError.username_error(conn_params[:user])
          elsif conn_params && conn_params[:host] && error.message.include?(conn_params[:host])
            raise ActiveRecord::DatabaseConnectionError.hostname_error(conn_params[:host])
          else
            raise ActiveRecord::ConnectionNotEstablished, error.message
          end
        end

        def ractor_connection_proxy_class # :nodoc:
          RactorConnectionHandler::PostgreSQLProxyAdapter
        end

        def dbconsole(config, options = {})
          pg_config = config.configuration_hash.deep_dup

          ENV["PGUSER"]         = pg_config[:username] if pg_config[:username]
          ENV["PGHOST"]         = pg_config[:host] if pg_config[:host]
          ENV["PGPORT"]         = pg_config[:port].to_s if pg_config[:port]
          ENV["PGPASSWORD"]     = pg_config[:password].to_s if pg_config[:password] && options[:include_password]
          ENV["PGSSLMODE"]      = pg_config[:sslmode].to_s if pg_config[:sslmode]
          ENV["PGSSLCERT"]      = pg_config[:sslcert].to_s if pg_config[:sslcert]
          ENV["PGSSLKEY"]       = pg_config[:sslkey].to_s if pg_config[:sslkey]
          ENV["PGSSLROOTCERT"]  = pg_config[:sslrootcert].to_s if pg_config[:sslrootcert]

          if pg_config[:schema_search_path]
            pg_config[:variables] ||= {}
            pg_config[:variables][:search_path] ||= pg_config[:schema_search_path]
          end
          if pg_config[:variables]
            ENV["PGOPTIONS"] = pg_config[:variables].filter_map do |name, value|
              "-c #{name}=#{value.to_s.gsub(/[ \\]/, '\\\\\0')}" unless value.nil? || value == ":default" || value == :default
            end.join(" ")
          end
          find_cmd_and_exec(ActiveRecord.database_cli[:postgresql], config.database)
        end
      end

      ##
      # :singleton-method:
      # PostgreSQL allows the creation of "unlogged" tables, which do not record
      # data in the PostgreSQL Write-Ahead Log. This can make the tables faster,
      # but significantly increases the risk of data loss if the database
      # crashes. As a result, this should not be used in production
      # environments.
      #
      # This setting is deprecated. To create unlogged tables, pass
      # `unlogged: true` to `create_table` instead.
      #
      # If you enabled it only to make tests faster, you can set
      # `synchronous_commit` to `off` through `variables` in the `test`
      # environment of `config/database.yml`. Use it only for the test database:
      # if the database server crashes, transactions that were reported as
      # committed can be lost.
      class_attribute :create_unlogged_tables, default: false

      module DeprecatedCreateUnloggedTables # :nodoc:
        def create_unlogged_tables=(value)
          ActiveRecord.deprecator.warn(<<~MSG.squish)
            `ActiveRecord::ConnectionAdapters::PostgreSQLAdapter.create_unlogged_tables`
            is deprecated and will be removed in Rails 8.3. To create unlogged
            tables, pass `unlogged: true` to `create_table` instead. If you
            enabled it only to make tests faster, you can set
            `synchronous_commit: "off"` under `variables` in the `test`
            environment of `config/database.yml`. Set it only on PostgreSQL
            databases. Use it only for the test database: if the database server
            crashes, transactions that were reported as committed can be lost.
          MSG
          super
        end
      end
      singleton_class.prepend DeprecatedCreateUnloggedTables

      ##
      # :singleton-method:
      # PostgreSQL supports multiple types for DateTimes. By default, if you use `datetime`
      # in migrations, \Rails will translate this to a PostgreSQL "timestamp without time zone".
      # Change this in an initializer to use another NATIVE_DATABASE_TYPES. For example, to
      # store DateTimes as "timestamp with time zone":
      #
      # ```
      # ActiveRecord::ConnectionAdapters::PostgreSQLAdapter.datetime_type = :timestamptz
      # ```
      #
      # Or if you are adding a custom type:
      #
      # ```
      # ActiveRecord::ConnectionAdapters::PostgreSQLAdapter::NATIVE_DATABASE_TYPES[:my_custom_type] = { name: "my_custom_type_name" }
      # ActiveRecord::ConnectionAdapters::PostgreSQLAdapter.datetime_type = :my_custom_type
      # ```
      #
      # If you're using `:ruby` as your `config.active_record.schema_format` and you change this
      # setting, you should immediately run `bin/rails db:migrate` to update the types in your schema.rb.
      class_attribute :datetime_type, default: :timestamp

      ##
      # :singleton-method:
      # Toggles automatic decoding of date columns.
      #
      # ```
      # ActiveRecord::ConnectionAdapters::PostgreSQLAdapter.select_value("select '2024-01-01'::date").class #=> String
      # ActiveRecord::ConnectionAdapters::PostgreSQLAdapter.decode_dates = true
      # ActiveRecord::ConnectionAdapters::PostgreSQLAdapter.select_value("select '2024-01-01'::date").class #=> Date
      # ```
      class_attribute :decode_dates, default: false

      ##
      # :singleton-method:
      # Toggles automatic decoding of money columns.
      #
      # ```
      # ActiveRecord::ConnectionAdapters::PostgreSQLAdapter.select_value("select '12.34'::money").class #=> String
      # ActiveRecord::ConnectionAdapters::PostgreSQLAdapter.decode_money = true
      # ActiveRecord::ConnectionAdapters::PostgreSQLAdapter.select_value("select '12.34'::money").class #=> BigDecimal
      # ```
      class_attribute :decode_money, default: false

      ##
      # :singleton-method:
      # Toggles whether #extensions returns extension names only.
      #
      # ```
      # ActiveRecord::Base.lease_connection.extensions #=> ["heroku_ext.pgcrypto", "plpgsql"]
      # ActiveRecord::ConnectionAdapters::PostgreSQLAdapter.unqualified_extension_names = true
      # ActiveRecord::Base.lease_connection.extensions #=> ["pgcrypto", "plpgsql"]
      # ```
      class_attribute :unqualified_extension_names, default: false

      ##
      # :singleton-method:
      # Toggles automatic decoding of bytea columns.
      #
      # ```
      # ActiveRecord::ConnectionAdapters::PostgreSQLAdapter.select_value("select '\\x48656c6c6f'::bytea").class #=> String
      # ActiveRecord::ConnectionAdapters::PostgreSQLAdapter.decode_bytea = true
      # ActiveRecord::ConnectionAdapters::PostgreSQLAdapter.select_value("select '\\x48656c6c6f'::bytea").encoding #=> Encoding::BINARY
      # ```
      class_attribute :decode_bytea, default: false

      NATIVE_DATABASE_TYPES = { # rubocop:disable Style/MutableConstant
        primary_key: "bigint GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY",
        string:      { name: "character varying" },
        text:        { name: "text" },
        integer:     { name: "integer", limit: 4 },
        bigint:      { name: "bigint" },
        float:       { name: "float" },
        decimal:     { name: "decimal" },
        datetime:    {}, # set dynamically based on datetime_type
        timestamp:   { name: "timestamp" },
        timestamptz: { name: "timestamptz" },
        time:        { name: "time" },
        date:        { name: "date" },
        daterange:   { name: "daterange" },
        numrange:    { name: "numrange" },
        tsrange:     { name: "tsrange" },
        tstzrange:   { name: "tstzrange" },
        int4range:   { name: "int4range" },
        int8range:   { name: "int8range" },
        binary:      { name: "bytea" },
        boolean:     { name: "boolean" },
        xml:         { name: "xml" },
        tsvector:    { name: "tsvector" },
        hstore:      { name: "hstore" },
        inet:        { name: "inet" },
        cidr:        { name: "cidr" },
        macaddr:     { name: "macaddr" },
        uuid:        { name: "uuid" },
        json:        { name: "json" },
        jsonb:       { name: "jsonb" },
        ltree:       { name: "ltree" },
        citext:      { name: "citext" },
        point:       { name: "point" },
        line:        { name: "line" },
        lseg:        { name: "lseg" },
        box:         { name: "box" },
        path:        { name: "path" },
        polygon:     { name: "polygon" },
        circle:      { name: "circle" },
        bit:         { name: "bit" },
        bit_varying: { name: "bit varying" },
        money:       { name: "money" },
        interval:    { name: "interval" },
        oid:         { name: "oid" },
        enum:        {} # special type https://www.postgresql.org/docs/current/datatype-enum.html
      }

      OID = PostgreSQL::OID # :nodoc:

      include PostgreSQL::Explain
      include PostgreSQL::Quoting
      include PostgreSQL::ReferentialIntegrity
      include PostgreSQL::SchemaStatements
      include PostgreSQL::DatabaseStatements

      def ractor_connection_capabilities # :nodoc:
        super.merge(
          supports_close_prepared?: supports_close_prepared?,
          supports_force_drop_database?: supports_force_drop_database?,
          supports_insert_on_conflict?: supports_insert_on_conflict?,
        )
      end

      #: () -> bool
      def supports_bulk_alter?
        true
      end

      #: () -> bool
      def supports_index_sort_order?
        true
      end

      #: () -> bool
      def supports_partitioned_indexes?
        database_version >= 11_00_00 # >= 11.0
      end

      #: () -> bool
      def supports_partial_index?
        true
      end

      #: () -> bool
      def supports_index_include?
        database_version >= 11_00_00 # >= 11.0
      end

      #: () -> bool
      def supports_expression_index?
        true
      end

      #: () -> bool
      def supports_transaction_isolation?
        true
      end

      #: () -> bool
      def supports_foreign_keys?
        true
      end

      #: () -> bool
      def supports_check_constraints?
        true
      end

      #: () -> bool
      def supports_exclusion_constraints?
        true
      end

      #: () -> bool
      def supports_unique_constraints?
        true
      end

      #: () -> bool
      def supports_validate_constraints?
        true
      end

      #: () -> bool
      def supports_deferrable_constraints?
        true
      end

      #: () -> bool
      def supports_enforced_foreign_keys?
        # `NOT ENFORCED` foreign keys exist from PostgreSQL 18.0, but `DEFERRABLE` was lost on
        # them until 18.4 ("Fix loss of deferrability of foreign-key triggers",
        # https://www.postgresql.org/docs/release/18.4/).
        database_version >= 18_00_04
      end

      #: () -> bool
      def supports_enforced_check_constraints?
        database_version >= 18_00_00
      end

      #: () -> bool
      def supports_altering_enforced_check_constraints?
        database_version >= 19_00_00
      end

      #: () -> bool
      def supports_views?
        true
      end

      #: () -> bool
      def supports_json?
        true
      end

      #: () -> bool
      def supports_comments?
        true
      end

      #: () -> bool
      def supports_savepoints?
        true
      end

      #: () -> bool
      def supports_restart_db_transaction?
        database_version >= 12_00_00 # >= 12.0
      end

      #: () -> bool
      def supports_insert_returning?
        true
      end
      alias supports_update_returning? supports_insert_returning?

      #: () -> bool
      def supports_insert_on_conflict?
        true
      end
      alias supports_insert_on_duplicate_skip? supports_insert_on_conflict?
      alias supports_insert_on_duplicate_update? supports_insert_on_conflict?
      alias supports_insert_conflict_target? supports_insert_on_conflict?

      #: () -> bool
      def supports_virtual_columns?
        database_version >= 12_00_00 # >= 12.0
      end

      #: () -> bool
      def supports_nulls_not_distinct?
        database_version >= 15_00_00 # >= 15.0
      end

      def supports_row_value_comparison? # :nodoc:
        true
      end

      # Before 18, PostgreSQL scans from the first value of an IN list on the first
      # column unless its bound is repeated. From 18, repeating it makes ranges read too far.
      def row_value_comparison_needs_leading_bound? # :nodoc:
        database_version < 18_00_00 # < 18.0
      end

      if PG::Connection.method_defined?(:close_prepared) # pg 1.6.0 & libpq 17
        def supports_close_prepared? # :nodoc:
          database_version >= 17_00_00
        end
      else
        def supports_close_prepared? # :nodoc:
          false
        end
      end

      def index_algorithms
        { concurrently: "CONCURRENTLY" }
      end

      class ErrorResultSnapshot # :nodoc:
        def initialize(result)
          @fields = PG.constants.
            grep(/\APG_DIAG_/).
            map { PG.const_get(_1) }.
            index_with { result.error_field(_1) }

          @error_message = result.error_message
        end

        def error_field(field)
          @fields[field]
        end
        alias :result_error_field :error_field

        attr_reader :error_message
        alias :result_error_message :error_message
      end

      class StatementPool < ConnectionAdapters::StatementPool # :nodoc:
        def initialize(connection, max)
          super(max)
          @connection = connection
          @counter = 0
        end

        def next_key
          "a#{@counter += 1}"
        end

        private
          def dealloc(key)
            # This is ugly, but safe: the statement pool is only
            # accessed while holding the connection's lock. (And we
            # don't need the complication of with_raw_connection because
            # a reconnect would invalidate the entire statement pool.)
            if (conn = @connection.instance_variable_get(:@raw_connection)) && conn.status == PG::CONNECTION_OK
              if @connection.supports_close_prepared?
                conn.close_prepared key
              else
                conn.query "DEALLOCATE #{key}"
              end
            end
          rescue PG::Error
          end
      end

      # Initializes and connects a PostgreSQL adapter.
      def initialize(...)
        super

        conn_params = @config.compact

        # Map ActiveRecords param names to PGs.
        conn_params[:user] = conn_params.delete(:username) if conn_params[:username]
        conn_params[:dbname] = conn_params.delete(:database) if conn_params[:database]

        # Forward only valid config params to PG::Connection.connect.
        valid_conn_param_keys = PG::Connection.conndefaults_hash.keys + [:requiressl]
        conn_params.slice!(*valid_conn_param_keys)

        @connection_parameters = conn_params

        @max_identifier_length = nil
        @type_map = nil
        @type_map_queried = false
        @raw_connection = nil
        @notice_receiver_sql_warnings = []
        @notice_receiver_fatal_error = nil

        @use_insert_returning = if @config.key?(:insert_returning)
          ActiveRecord.deprecator.warn(<<~MSG.squish)
            The `insert_returning` option in database configurations is deprecated
            and will be removed in Rails 8.3. The option only affects single-row
            INSERT statements; other paths such as `insert_all`, `upsert_all`, and
            RETURNING for `update` already use RETURNING when the database supports
            it, so the option cannot fully disable RETURNING.
          MSG
          self.class.type_cast_config_to_boolean(@config[:insert_returning])
        else
          true
        end
      end

      #: () -> bool
      def connected?
        !(@raw_connection.nil? || @raw_connection.finished? || @raw_connection.status != PG::CONNECTION_OK)
      end

      # Is this connection alive and ready for queries?
      #
      #: () -> bool
      def active?
        @lock.synchronize do
          return false unless connected?

          # A query abandoned by an interrupt is still running: query(";")
          # would wait for it to finish, so report the connection inactive.
          return false if query_in_progress?

          @raw_connection.query ";"
          verified!
        end
        true
      rescue PG::Error
        false
      end

      def reload_type_map # :nodoc:
        @lock.synchronize do
          if @type_map
            type_map.clear
          else
            @type_map = Type::HashLookupTypeMap.new
          end
          @type_map_queried = false

          initialize_type_map
        end
      end

      def reset!
        @lock.synchronize do
          unless @raw_connection
            # A connection abandoned past its deadline keeps its invalidated
            # transactions so their next query raises. A reset discards them.
            reset_transaction
            return connect!
          end

          unless @raw_connection.transaction_status == ::PG::PQTRANS_IDLE
            @raw_connection.query "ROLLBACK"
          end
          @raw_connection.query "DISCARD ALL"

          super
        end
      end

      def clear_cache!(new_connection: false)
        super
        @schema_search_path = nil if new_connection
      end

      def query_in_progress? # :nodoc:
        @raw_connection&.transaction_status == ::PG::PQTRANS_ACTIVE
      rescue PG::Error
        false
      end

      # Disconnects from the database if already connected. Otherwise, this
      # method does nothing.
      #
      #: () -> void
      def disconnect!
        @lock.synchronize do
          super
          @raw_connection&.close rescue nil
          @raw_connection = nil
          @notice_receiver_fatal_error = nil
        end
      end

      def discard! # :nodoc:
        super
        @raw_connection&.socket_io&.reopen(IO::NULL) rescue nil
        @raw_connection = nil
      end

      def self.native_database_types # :nodoc:
        @native_database_types ||= begin
          types = NATIVE_DATABASE_TYPES.dup
          types[:datetime] = types[datetime_type]
          types
        end
      end

      def set_standard_conforming_strings
        internal_set_config("standard_conforming_strings", "on")
      end
      deprecate :set_standard_conforming_strings, deprecator: ActiveRecord.deprecator

      #: () -> bool
      def supports_ddl_transactions?
        true
      end

      #: () -> bool
      def supports_advisory_locks?
        true
      end

      #: () -> bool
      def supports_explain?
        true
      end

      #: () -> bool
      def supports_extensions?
        true
      end

      #: () -> bool
      def supports_materialized_views?
        true
      end

      #: () -> bool
      def supports_foreign_tables?
        true
      end

      def supports_pgcrypto_uuid?
        true
      end
      deprecate :supports_pgcrypto_uuid?, deprecator: ActiveRecord.deprecator

      def supports_optimizer_hints?
        unless defined?(@has_pg_hint_plan)
          @has_pg_hint_plan = extension_available?("pg_hint_plan")
        end
        @has_pg_hint_plan
      end

      #: () -> bool
      def supports_common_table_expressions?
        true
      end

      #: () -> bool
      def supports_window_functions?
        true
      end

      #: () -> bool
      def supports_lateral_joins?
        true
      end

      #: () -> bool
      def supports_values_table? # :nodoc:
        true
      end

      #: () -> bool
      def supports_lazy_transactions?
        true
      end

      def supports_force_drop_database? # :nodoc:
        database_version >= 13_00_00 # >= 13.0
      end

      def get_advisory_lock(lock_id) # :nodoc:
        unless lock_id.is_a?(Integer) && lock_id.bit_length <= 63
          raise(ArgumentError, "PostgreSQL requires advisory lock ids to be a signed 64 bit integer")
        end
        query_value("SELECT pg_try_advisory_lock(#{lock_id})", nil, materialize_transactions: true)
      end

      def release_advisory_lock(lock_id) # :nodoc:
        unless lock_id.is_a?(Integer) && lock_id.bit_length <= 63
          raise(ArgumentError, "PostgreSQL requires advisory lock ids to be a signed 64 bit integer")
        end
        query_value("SELECT pg_advisory_unlock(#{lock_id})", nil, materialize_transactions: true)
      end

      # Enables an extension in the database.
      #
      # ```ruby
      # enable_extension "hstore"
      # ```
      #
      # `:schema`
      # :   The schema in which to install the extension's member objects, not a
      #     schema the extension belongs to. The schema must already exist.
      #     Defaults to the current default object creation schema, unless the
      #     extension's control file specifies a schema.
      #
      # ```ruby
      # enable_extension "postgis", schema: "postgis"
      # ```
      def enable_extension(name, schema: nil, **)
        name, schema_sql = extension_name_and_schema_sql(:enable_extension, name, schema)
        sql = +"CREATE EXTENSION IF NOT EXISTS \"#{name}\""
        sql << " SCHEMA #{schema_sql}" if schema_sql

        query_command(sql)
        reload_type_map
      end

      # Removes an extension from the database.
      #
      # `:force`
      # :   Set to `:cascade` to drop dependent objects as well.
      # Defaults to false.
      #
      # `:schema`
      # :   The schema the extension's member objects were installed in, not a
      #     schema the extension belongs to. It does not affect what is dropped
      #     and is not checked against the database. When the migration is
      #     reverted, the extension is enabled again with its member objects in
      #     that schema.
      #
      # ```ruby
      # disable_extension "hstore", schema: "extensions"
      # ```
      def disable_extension(name, force: false, schema: nil)
        name, _schema_sql = extension_name_and_schema_sql(:disable_extension, name, schema)
        query_command("DROP EXTENSION IF EXISTS \"#{name}\"#{' CASCADE' if force == :cascade}")
        reload_type_map
      end

      def extension_available?(name)
        query_value("SELECT true FROM pg_available_extensions WHERE name = #{quote(name)}")
      end

      def extension_enabled?(name)
        query_value("SELECT installed_version IS NOT NULL FROM pg_available_extensions WHERE name = #{quote(name)}")
      end

      def extensions
        if unqualified_extension_names
          query_values("SELECT extname FROM pg_extension")
        else
          extensions_with_schemas.map { |name, schema| [schema, name].compact.join(".") }
        end
      end

      def extensions_with_schemas # :nodoc:
        query = <<~SQL
          SELECT
            pg_extension.extname,
            n.nspname AS schema,
            v.schema AS control_schema
          FROM pg_extension
          JOIN pg_namespace n ON pg_extension.extnamespace = n.oid
          LEFT JOIN pg_available_extensions a ON a.name = pg_extension.extname
          LEFT JOIN pg_available_extension_versions v
            ON v.name = a.name AND v.version = a.default_version
        SQL
        current = current_schema

        query_all(query).cast_values.map do |name, schema, control_schema|
          schema = nil if control_schema || schema == current
          [name, schema]
        end
      end

      # Returns a list of defined enum types, and their values.
      #
      #: () -> Array[[String, Array[String]]]
      def enum_types
        query = <<~SQL
          SELECT
            type.typname AS name,
            type.OID AS oid,
            n.nspname AS schema,
            array_agg(enum.enumlabel ORDER BY enum.enumsortorder) AS value
          FROM pg_enum AS enum
          JOIN pg_type AS type ON (type.oid = enum.enumtypid)
          JOIN pg_namespace n ON type.typnamespace = n.oid
          WHERE n.nspname = ANY (current_schemas(false))
          GROUP BY type.OID, n.nspname, type.typname;
        SQL

        query_all(query).cast_values.each_with_object({}) do |row, memo|
          name, schema = row[0], row[2]
          schema = nil if schema == current_schema
          full_name = [schema, name].compact.join(".")
          memo[full_name] = row.last
        end.to_a
      end

      # Given a name and an array of values, creates an enum type.
      def create_enum(name, values, **options)
        sql_values = values.map { |s| quote(s) }.join(", ")
        scope = quoted_scope(name)
        query = <<~SQL
          DO $$
          BEGIN
              IF NOT EXISTS (
                SELECT 1
                FROM pg_type t
                JOIN pg_namespace n ON t.typnamespace = n.oid
                WHERE t.typname = #{scope[:name]}
                  AND n.nspname = #{scope[:schema]}
              ) THEN
                  CREATE TYPE #{quote_table_name(name)} AS ENUM (#{sql_values});
              END IF;
          END
          $$;
        SQL
        query_command(query)
        reload_type_map
      end

      # Drops an enum type.
      #
      # If the `if_exists: true` option is provided, the enum is dropped
      # only if it exists. Otherwise, if the enum doesn't exist, an error is
      # raised.
      #
      # The `values` parameter will be ignored if present. It can be helpful
      # to provide this in a migration's `change` method so it can be reverted.
      # In that case, `values` will be used by #create_enum.
      def drop_enum(name, values = nil, **options)
        query = <<~SQL
          DROP TYPE#{' IF EXISTS' if options[:if_exists]} #{quote_table_name(name)};
        SQL
        query_command(query)
        reload_type_map
      end

      # Rename an existing enum type to something else.
      def rename_enum(name, new_name = nil, **options)
        new_name ||= options.fetch(:to) do
          raise ArgumentError, "rename_enum requires two from/to name positional arguments."
        end

        exec_query("ALTER TYPE #{quote_table_name(name)} RENAME TO #{quote_table_name(new_name)}").tap { reload_type_map }
      end

      # Add enum value to an existing enum type.
      def add_enum_value(type_name, value, **options)
        before, after = options.values_at(:before, :after)
        sql = +"ALTER TYPE #{quote_table_name(type_name)} ADD VALUE"
        sql << " IF NOT EXISTS" if options[:if_not_exists]
        sql << " #{quote(value)}"

        if before && after
          raise ArgumentError, "Cannot have both :before and :after at the same time"
        elsif before
          sql << " BEFORE #{quote(before)}"
        elsif after
          sql << " AFTER #{quote(after)}"
        end

        execute(sql).tap { reload_type_map }
      end

      # Rename enum value on an existing enum type.
      def rename_enum_value(type_name, **options)
        from = options.fetch(:from) { raise ArgumentError, ":from is required" }
        to = options.fetch(:to) { raise ArgumentError, ":to is required" }

        execute("ALTER TYPE #{quote_table_name(type_name)} RENAME VALUE #{quote(from)} TO #{quote(to)}").tap {
          reload_type_map
        }
      end

      # Returns the configured maximum supported identifier length supported by PostgreSQL
      #
      #: () -> Integer
      def max_identifier_length
        @max_identifier_length ||= query_value("SHOW max_identifier_length").to_i
      end

      # Set the authorized user for this session
      #
      #: (String) -> void
      def session_auth=(user)
        clear_cache!
        user = user.to_s
        authorization = user.casecmp?("default") ? "DEFAULT" : PG::Connection.quote_ident(user)
        query_command("SET SESSION AUTHORIZATION #{authorization}", nil, materialize_transactions: true)
      end

      def use_insert_returning?
        @use_insert_returning
      end
      deprecate :use_insert_returning?, deprecator: ActiveRecord.deprecator

      # Returns the version of the connected PostgreSQL server.
      def get_database_version # :nodoc:
        with_raw_connection do |conn|
          version = conn.server_version
          if version == 0
            raise ActiveRecord::ConnectionNotEstablished, "Could not determine PostgreSQL version"
          end
          version
        end
      end
      alias :postgresql_version :database_version

      def default_index_type?(index) # :nodoc:
        index.using == :btree || super
      end

      def check_version # :nodoc:
        if database_version < 10_00_00 # < 10.0
          raise "Your version of PostgreSQL (#{database_version}) is too old. Active Record supports PostgreSQL >= 10.0."
        end
      end

      class << self
        def initialize_type_map(m) # :nodoc:
          m.register_type "int2", Type::Integer.new(limit: 2)
          m.register_type "int4", Type::Integer.new(limit: 4)
          m.register_type "int8", Type::Integer.new(limit: 8)
          m.register_type "oid", OID::Oid.new
          m.register_type "float4", Type::Float.new(limit: 24)
          m.register_type "float8", Type::Float.new
          m.register_type "text", Type::Text.new
          register_class_with_limit m, "varchar", Type::String
          m.alias_type "char", "varchar"
          m.alias_type "name", "varchar"
          m.alias_type "bpchar", "varchar"
          m.register_type "bool", Type::Boolean.new
          register_class_with_limit m, "bit", OID::Bit
          register_class_with_limit m, "varbit", OID::BitVarying
          m.register_type "date", OID::Date.new

          m.register_type "money", OID::Money.new
          m.register_type "bytea", OID::Bytea.new
          m.register_type "point", OID::Point.new
          m.register_type "hstore", OID::Hstore.new
          m.register_type "json", Type::Json.new
          m.register_type "jsonb", OID::Jsonb.new
          m.register_type "cidr", OID::Cidr.new
          m.register_type "inet", OID::Inet.new
          m.register_type "uuid", OID::Uuid.new
          m.register_type "xml", OID::Xml.new
          m.register_type "tsvector", OID::SpecializedString.new(:tsvector)
          m.register_type "macaddr", OID::Macaddr.new
          m.register_type "citext", OID::SpecializedString.new(:citext)
          m.register_type "ltree", OID::SpecializedString.new(:ltree)
          m.register_type "line", OID::SpecializedString.new(:line)
          m.register_type "lseg", OID::SpecializedString.new(:lseg)
          m.register_type "box", OID::SpecializedString.new(:box)
          m.register_type "path", OID::SpecializedString.new(:path)
          m.register_type "polygon", OID::SpecializedString.new(:polygon)
          m.register_type "circle", OID::SpecializedString.new(:circle)

          m.register_type "numeric" do |_, fmod, sql_type|
            precision = extract_precision(sql_type)
            scale = extract_scale(sql_type)

            # The type for the numeric depends on the width of the field,
            # so we'll do something special here.
            #
            # When dealing with decimal columns:
            #
            # places after decimal  = fmod - 4 & 0xffff
            # places before decimal = (fmod - 4) >> 16 & 0xffff
            if fmod && (fmod - 4 & 0xffff).zero?
              # FIXME: Remove this class, and the second argument to
              # lookups on PG
              Type::DecimalWithoutScale.new(precision: precision)
            else
              OID::Decimal.new(precision: precision, scale: scale)
            end
          end

          m.register_type "interval" do |*args, sql_type|
            precision = extract_precision(sql_type)
            OID::Interval.new(precision: precision)
          end
        end

        def register_class_with_precision(mapping, key, klass, **kwargs) # :nodoc:
          mapping.register_type(key) do |_, fmod, _sql_type|
            precision = fmod == -1 ? 6 : fmod

            klass.new(precision: precision, **kwargs).freeze
          end
        end

        # Registers a callback to extend the type map during initialization.
        # Useful for third-party gems that need to register custom SQL types.
        #
        # ```
        # ActiveRecord::ConnectionAdapters::PostgreSQLAdapter.register_type_mapping do |type_map|
        #   type_map.register_type("geometry") do |oid, fmod, sql_type|
        #     MyGeometryType.new(sql_type)
        #   end
        # end
        # ```
        #
        def register_type_mapping(&block)
          raise ArgumentError, "block required" unless block_given?
          @@type_mapping_callbacks = [] unless defined?(@@type_mapping_callbacks)
          @@type_mapping_callbacks << block
        end

        def clear_type_mapping_callbacks! # :nodoc:
          @@type_mapping_callbacks = [] if defined?(@@type_mapping_callbacks)
        end
      end

      private
        attr_reader :type_map

        def extension_name_and_schema_sql(method, name, schema)
          name = name.to_s
          schema_sql = quote_schema_name(schema) if schema
          return [name, schema_sql] unless name.include?(".")

          qualified_schema, name = name.split(".").values_at(-2, -1)
          schema ||= if qualified_schema.start_with?('"')
            PostgreSQL::Utils.unquote_identifier(qualified_schema).gsub('""', '"')
          else
            qualified_schema.downcase(:ascii)
          end

          ActiveRecord.deprecator.warn(<<~MSG.squish)
            Passing a schema-qualified extension name to `#{method}` is deprecated
            and will be removed in Rails #{ActiveRecord.deprecator.deprecation_horizon}.
            An extension is a database-level object, not a schema object; the schema
            only names where its member objects go. Pass the schema with the
            `:schema` option instead:
            `#{name.inspect}, schema: #{schema.inspect}`.
          MSG

          [name, schema_sql || qualified_schema]
        end

        def connection_terminating_severity?(result)
          severity = result&.error_field(PG::PG_DIAG_SEVERITY_NONLOCALIZED)
          severity == "FATAL" || severity == "PANIC"
        end

        def capture_fatal_notice(result)
          return false unless connection_terminating_severity?(result)

          begin
            result.check
          rescue PG::Error => error
            # result will be cleared when the notice handler returns, so
            # we need to replace it on the exception with a snapshot.
            snapshot = ErrorResultSnapshot.new(result)
            error.define_singleton_method(:result) { snapshot }

            @notice_receiver_fatal_error = error
          end

          @last_activity = nil
          @verified = false
          @needs_reconnect = true

          true
        end

        def consume_notice_receiver_fatal_error
          consumed, @notice_receiver_fatal_error = @notice_receiver_fatal_error, nil
          consumed
        end

        def initialize_type_map(m = type_map)
          self.class.initialize_type_map(m)

          self.class.register_class_with_precision m, "time", Type::Time, timezone: @default_timezone
          self.class.register_class_with_precision m, "timetz", Type::Time, timezone: @default_timezone
          self.class.register_class_with_precision m, "timestamp", OID::Timestamp, timezone: @default_timezone
          self.class.register_class_with_precision m, "timestamptz", OID::TimestampWithTimeZone

          OID::WellKnown.register_types(m, server_version: database_version)

          @@type_mapping_callbacks = [] unless defined?(@@type_mapping_callbacks)
          @@type_mapping_callbacks.each { |block| block.call(m) }
        end

        # Extracts the value from a PostgreSQL column default definition.
        def extract_value_from_default(default)
          case default
            # Quoted types
          when /\A[(B]?'(.*)'.*::"?([\w. ]+)"?(?:\[\])?\z/m
            # The default 'now'::date is CURRENT_DATE
            if $1 == "now" && $2 == "date"
              nil
            else
              $1.gsub("''", "'")
            end
            # Boolean types
          when "true", "false"
            default
            # Numeric types
          when /\A\(?(-?\d+(\.\d*)?)\)?(::bigint)?\z/
            $1
            # Object identifier types
          when /\A-?\d+\z/
            $1
          else
            # Anything else is blank, some user type, or some function
            # and we can't know the value of that, so return nil.
            nil
          end
        end

        def extract_default_function(default_value, default)
          default if has_default_function?(default_value, default)
        end

        def has_default_function?(default_value, default)
          !default_value && %r{\w+\(.*\)|\(.*\)::\w+|CURRENT_DATE|CURRENT_TIMESTAMP}.match?(default)
        end

        # See https://www.postgresql.org/docs/current/static/errcodes-appendix.html
        VALUE_LIMIT_VIOLATION = "22001"
        NUMERIC_VALUE_OUT_OF_RANGE = "22003"
        NOT_NULL_VIOLATION    = "23502"
        FOREIGN_KEY_VIOLATION = "23503"
        UNIQUE_VIOLATION      = "23505"
        CHECK_VIOLATION       = "23514"
        EXCLUSION_VIOLATION   = "23P01"
        SERIALIZATION_FAILURE = "40001"
        DEADLOCK_DETECTED     = "40P01"
        SYNTAX_ERROR          = "42601"
        DUPLICATE_DATABASE    = "42P04"
        LOCK_NOT_AVAILABLE    = "55P03"
        QUERY_CANCELED        = "57014"

        def translate_exception(exception, message:, sql:, binds:)
          if exception.is_a?(ArgumentError) && exception.message.include?("string contains null byte")
            return NullByteError.new(message, sql: sql, binds: binds, connection_pool: @pool)
          end

          return exception unless exception.respond_to?(:result)

          case exception.result.try(:error_field, PG::PG_DIAG_SQLSTATE)
          when nil
            if exception.message.match?(/connection is closed/i) || exception.message.match?(/no connection to the server/i)
              ConnectionNotEstablished.new(exception, connection_pool: @pool)
            elsif exception.is_a?(PG::ConnectionBad) ||
                  (exception.is_a?(PG::Error) && exception.connection&.status == PG::CONNECTION_BAD)
              # libpq message style always ends with a newline; the pg gem's internal
              # errors do not. We separate these cases because a pg-internal
              # ConnectionBad means it failed before it managed to send the query,
              # whereas a libpq failure could have occurred at any time (meaning the
              # server may have already executed part or all of the query).
              if exception.message.end_with?("\n")
                ConnectionFailed.new(exception, connection_pool: @pool)
              else
                ConnectionNotEstablished.new(exception, connection_pool: @pool)
              end
            else
              super
            end
          when UNIQUE_VIOLATION
            RecordNotUnique.new(message, sql: sql, binds: binds, connection_pool: @pool)
          when FOREIGN_KEY_VIOLATION
            InvalidForeignKey.new(message, sql: sql, binds: binds, connection_pool: @pool)
          when CHECK_VIOLATION
            CheckViolation.new(message, sql: sql, binds: binds, connection_pool: @pool)
          when EXCLUSION_VIOLATION
            ExclusionViolation.new(message, sql: sql, binds: binds, connection_pool: @pool)
          when VALUE_LIMIT_VIOLATION
            ValueTooLong.new(message, sql: sql, binds: binds, connection_pool: @pool)
          when NUMERIC_VALUE_OUT_OF_RANGE
            RangeError.new(message, sql: sql, binds: binds, connection_pool: @pool)
          when NOT_NULL_VIOLATION
            NotNullViolation.new(message, sql: sql, binds: binds, connection_pool: @pool)
          when SERIALIZATION_FAILURE
            SerializationFailure.new(message, sql: sql, binds: binds, connection_pool: @pool)
          when DEADLOCK_DETECTED
            Deadlocked.new(message, sql: sql, binds: binds, connection_pool: @pool)
          when DUPLICATE_DATABASE
            DatabaseAlreadyExists.new(message, sql: sql, binds: binds, connection_pool: @pool)
          when LOCK_NOT_AVAILABLE
            LockWaitTimeout.new(message, sql: sql, binds: binds, connection_pool: @pool)
          when QUERY_CANCELED
            QueryCanceled.new(message, sql: sql, binds: binds, connection_pool: @pool)
          when SYNTAX_ERROR
            if (hint = bind_parameter_syntax_hint(exception, sql))
              message = "#{message.chomp}\n#{hint}\n"
            end
            super(exception, message: message, sql: sql, binds: binds)
          else
            if connection_terminating_severity?(exception.result)
              ConnectionFailed.new(exception, connection_pool: @pool)
            else
              super
            end
          end
        end

        BIND_PARAMETER_KEYWORD = /(?<![\w.$":])(DATE|TIME(?:STAMP)?(?:\s+WITH(?:OUT)?\s+TIME\s+ZONE)?|TIME(?:STAMP)?TZ|INTERVAL|JSONB?|UUID|IS(?:\s+NOT)?)\s+\z/i
        private_constant :BIND_PARAMETER_KEYWORD

        def bind_parameter_syntax_hint(exception, sql)
          primary_message = exception.result.error_field(PG::PG_DIAG_MESSAGE_PRIMARY)
          param = primary_message&.[](/\Asyntax error at or near "(\$\d+)"\z/, 1)
          position = exception.result.error_field(PG::PG_DIAG_STATEMENT_POSITION).to_i
          return unless param && position > 0 && sql.is_a?(String) && sql[position - 1, param.size] == param

          before = sql[0, position - 1]
          return unless (match = BIND_PARAMETER_KEYWORD.match(before))

          line_start = (before.rindex("\n", match.begin(1)) || -1) + 1
          return if before[line_start...match.begin(1)].include?("--")

          keyword = match[1].downcase.gsub(/\s+/, " ")
          case keyword
          when "is"
            "Hint: IS takes only NULL, TRUE, FALSE or UNKNOWN, not #{param}. Write the literal, " \
              "compare with IS NOT DISTINCT FROM #{param}, or interpolate the value with sanitize_sql_array."
          when "is not"
            "Hint: IS NOT takes only NULL, TRUE, FALSE or UNKNOWN, not #{param}. Write the literal, " \
              "compare with IS DISTINCT FROM #{param}, or interpolate the value with sanitize_sql_array."
          else
            "Hint: #{param} cannot follow #{keyword} as a typed literal. Cast it instead, as in " \
              "CAST(#{param} AS #{keyword}) or #{param}::#{keyword}, or interpolate the value with sanitize_sql_array."
          end
        end

        def retryable_query_error?(exception)
          # We cannot retry anything if we're inside a broken transaction; we need to at
          # least raise until the innermost savepoint is rolled back
          in_transaction = begin
            @raw_connection&.transaction_status == ::PG::PQTRANS_INERROR
          rescue PG::ConnectionBad
            false
          end
          !in_transaction && super
        end

        def get_oid_type(oid, fmod, column_name, sql_type = "")
          load_additional_types([oid]) unless type_map.key?(oid)

          if sql_type.empty?
            type_map.fetch_result_type(oid, fmod) { register_unknown_oid_type(oid, column_name) }
          else
            type_map.fetch(oid, fmod, sql_type) { register_unknown_oid_type(oid, column_name) }
          end
        end

        def load_additional_types(oids)
          initializer = OID::TypeMapInitializer.new(type_map)

          queried_oids = Set.new
          pending_oids = oids.map(&:to_i).uniq.reject { |oid| type_map.key?(oid) }

          until pending_oids.empty?
            queried_oids.merge(pending_oids)

            load_types_queries(pending_oids, !@type_map_queried) do |query|
              intent = internal_build_intent(query, "SCHEMA", [], allow_retry: true, materialize_transactions: false)
              intent.execute!
              initializer.run(intent.raw_result.to_a)
            end

            @type_map_queried = true

            pending_oids = initializer.pending_oids.reject { |oid| queried_oids.include?(oid) }
          end
        end

        def load_types_queries(oids, initial_bulk_load)
          query = <<~SQL.squish
            SELECT t.oid, t.typname, t.typelem, t.typdelim, t.typinput, r.rngsubtype, t.typtype, t.typbasetype
            FROM pg_type AS t
            LEFT JOIN pg_range AS r ON oid = rngtypid
          SQL

          queries = []
          queries << "#{query}\nWHERE t.oid IN (#{oids.join(", ")})" unless oids.empty?
          if initial_bulk_load
            bulk_filter = "t.typtype IN ('r', 'e', 'd')"

            if database_version < OID::WellKnown::FIRST_UNKNOWN_PG_VERSION
              bulk_filter += " AND t.typnamespace != 'pg_catalog'::regnamespace"
            end

            queries << "#{query}\nWHERE #{bulk_filter}"
          end
          yield queries.join("\nUNION\n")
        end

        def register_unknown_oid_type(oid, column_name)
          warn "unknown OID #{oid}: failed to recognize type of '#{column_name}'. It will be treated as String."
          Type.default_value.tap do |cast_type|
            type_map.register_type(oid, cast_type)
          end
        end

        FEATURE_NOT_SUPPORTED = "0A000" # :nodoc:

        # Annoyingly, the code for prepared statements whose return value may
        # have changed is FEATURE_NOT_SUPPORTED.
        #
        # This covers various different error types so we need to do additional
        # work to classify the exception definitively as a
        # ActiveRecord::PreparedStatementCacheExpired
        #
        # Check here for more details:
        # https://git.postgresql.org/gitweb/?p=postgresql.git;a=blob;f=src/backend/utils/cache/plancache.c#l573
        def is_cached_plan_failure?(pgerror)
          result = pgerror.result
          return false unless result

          result.result_error_field(PG::PG_DIAG_SQLSTATE) == FEATURE_NOT_SUPPORTED &&
            result.result_error_field(PG::PG_DIAG_SOURCE_FUNCTION) == "RevalidateCachedQuery"
        end

        def in_transaction?
          open_transactions > 0
        end

        # Returns the statement identifier for the client side cache
        # of statements
        def sql_key(sql)
          "#{schema_search_path}-#{sql}"
        end

        # Prepare the statement if it hasn't been prepared, return
        # the statement key.
        def prepare_statement(sql, binds, conn)
          sql_key = sql_key(sql)
          if (stmt = @statements[sql_key])
            return stmt
          end

          nextkey = @statements.next_key
          begin
            conn.send_prepare(nextkey, sql)
            result = get_result(conn)
            result&.check
          rescue => e
            raise translate_exception_class(e, sql, binds)
          end
          @statements[sql_key] = nextkey
        end

        # Connects to a PostgreSQL server and sets up the adapter depending on the
        # connected server's characteristics.
        def connect
          check_deadline!
          @raw_connection = self.class.new_client(@connection_parameters)
        rescue ConnectionNotEstablished => ex
          raise ex.set_pool(@pool)
        end

        def reconnect
          begin
            @raw_connection&.reset
          rescue PG::ConnectionBad
            @raw_connection = nil
          end

          connect unless @raw_connection
        end

        def skip_verification?(allow_retry:, reconnectable:)
          # A retryable query would wait in discard_results for an abandoned
          # query, so verify and reconnect instead.
          return false if reconnectable && query_in_progress?

          super
        end

        # Canonical spellings for PostgreSQL GUC names that use non-lowercase
        # casing. parameter_status is case-sensitive, so we need the exact
        # name the server reports.
        CANONICAL_GUC_NAMES = {
          "datestyle" => "DateStyle",
          "intervalstyle" => "IntervalStyle",
          "timezone" => "TimeZone",
        }.freeze
        private_constant :CANONICAL_GUC_NAMES

        # Configures the encoding, verbosity, schema search path, and time zone of the connection.
        # This is called by #connect and should not be called manually.
        def configure_connection
          # The raw connection has none of the decoders yet, so don't let the
          # SETs below swap the timestamp decoder in before add_pg_decoders.
          @mapped_default_timezone = nil
          @timestamp_decoder = nil

          super

          if @config[:encoding]
            @raw_connection.set_client_encoding(@config[:encoding])
          end

          if @config[:error_verbosity]
            @raw_connection.set_error_verbosity(@config[:error_verbosity])
          end

          @notice_receiver_fatal_error = nil
          @raw_connection.set_notice_receiver do |result|
            next if capture_fatal_notice(result)

            if ActiveRecord.db_warnings_action
              message = result.error_field(PG::Result::PG_DIAG_MESSAGE_PRIMARY)
              code = result.error_field(PG::Result::PG_DIAG_SQLSTATE)
              level = result.error_field(PG::Result::PG_DIAG_SEVERITY)
              @notice_receiver_sql_warnings << SQLWarning.new(message, code, level, nil, @pool)
            end
          end

          # Build a single hash of all settings we want to configure, then
          # set them all through internal_set_config which can skip redundant
          # SETs by checking parameter_status.
          settings = {}

          # We normalize to lowercase to dedup against built-ins, but retain
          # the user's spelling just in case.
          original_variable_names = CANONICAL_GUC_NAMES.dup

          # Use standard-conforming strings so we don't have to do the E'...' dance.
          settings["standard_conforming_strings"] = "on" unless @config[:standard_conforming_strings] == false

          # Set interval output format to ISO 8601 for ease of parsing by ActiveSupport::Duration.parse
          settings["intervalstyle"] = "iso_8601" unless @config[:intervalstyle] == false

          unless @config[:min_messages] == false
            settings["client_min_messages"] = @config[:min_messages] || "warning"
          end

          # https://www.postgresql.org/docs/current/static/sql-set.html
          @config.fetch(:variables, {}).stringify_keys.each do |k, v|
            lower = k.dup
            original_variable_names[lower] ||= k if lower.downcase!

            case v
            when :default, ":default"
              # Server default; remove any Rails-default we've set above
              settings.delete(lower)
            when nil
              # Rails default
            else
              settings[lower] = v
            end
          end

          server_default_tz = @raw_connection.parameter_status("TimeZone")
          @static_timezone = settings.key?("timezone") ||
            %w[UTC Etc/UTC].include?(server_default_tz)

          settings["timezone"] = "UTC" if default_timezone == :utc && !@static_timezone

          settings.each do |lower, value|
            internal_set_config(original_variable_names[lower] || lower, value)
          end

          # search_path uses unquoted, comma-separated identifiers so it
          # goes through the existing setter rather than internal_set_config.
          unless @config[:schema_search_path] == false
            if @config[:schema_order]
              ActiveRecord.deprecator.warn(<<~MSG.squish)
                The `schema_order` option in PostgreSQL database configurations is
                deprecated and will be removed in Rails 8.3. Use `schema_search_path` instead.
              MSG
            end
            self.schema_search_path = @config[:schema_search_path] || @config[:schema_order]
          end

          add_pg_encoders
          add_pg_decoders

          schema_search_path # populate cache

          reload_type_map
        end

        # Sets a PostgreSQL session configuration variable. Uses parameter_status
        # to skip redundant SET commands when the server already has the desired
        # value. Pass nil as value to SET TO DEFAULT.
        def internal_set_config(setting, value)
          unless value.nil?
            with_raw_connection(allow_retry: false, materialize_transactions: false) do |conn|
              return if (conn.parameter_status(setting) || conn.parameter_status(setting.downcase)) == value.to_s
            end
          end

          quoted_value = value.nil? ? "DEFAULT" : quote(value)
          query_command("SET SESSION #{setting} TO #{quoted_value}", "SCHEMA")
        end

        # Returns the list of a table's column names, data types, and default values.
        #
        # The underlying query is roughly:
        #
        # ```
        # SELECT column.name, column.type, default.value, column.comment
        #   FROM column LEFT JOIN default
        #     ON column.table_id = default.table_id
        #    AND column.num = default.column_num
        #  WHERE column.table_id = get_table_id('table_name')
        #    AND column.num > 0
        #    AND NOT column.is_dropped
        #  ORDER BY column.num
        # ```
        #
        # If the table name is not prefixed with a schema, the database will
        # take the first match from the schema search path.
        #
        # Query implementation notes:
        #
        # ```
        # - format_type includes the column size constraint, e.g. varchar(50)
        # - ::regclass is a function that gives the id for a table name
        # ```
        def column_definitions(table_name)
          query_rows(<<~SQL)
              SELECT a.attname, format_type(a.atttypid, a.atttypmod),
                     pg_get_expr(d.adbin, d.adrelid), a.attnotnull, a.atttypid, a.atttypmod,
                     c.collname, col_description(a.attrelid, a.attnum) AS comment,
                     a.attidentity AS identity,
                     #{supports_virtual_columns? ? 'attgenerated' : quote('')} as attgenerated
                FROM pg_attribute a
                LEFT JOIN pg_attrdef d ON a.attrelid = d.adrelid AND a.attnum = d.adnum
                LEFT JOIN pg_type t ON a.atttypid = t.oid
                LEFT JOIN pg_collation c ON a.attcollation = c.oid AND a.attcollation <> t.typcollation
               WHERE a.attrelid = #{quote(quote_table_name(table_name))}::regclass
                 AND a.attnum > 0 AND NOT a.attisdropped
               ORDER BY a.attnum
          SQL
        end

        def fetch_column_definitions(tables)
          fetch_by_schema(tables) do |schema, group|
            rows = query_rows(<<~SQL)
              SELECT a.attname, format_type(a.atttypid, a.atttypmod),
                     pg_get_expr(d.adbin, d.adrelid), a.attnotnull, a.atttypid, a.atttypmod,
                     c.collname, col_description(a.attrelid, a.attnum) AS comment,
                     a.attidentity AS identity,
                     #{supports_virtual_columns? ? 'attgenerated' : quote('')} as attgenerated,
                     r.relname
              FROM (
                SELECT DISTINCT ON (cls.relname) cls.oid, cls.relname
                FROM pg_class cls
                JOIN pg_namespace n ON n.oid = cls.relnamespace
                WHERE n.nspname = #{schema}
                  AND cls.relname IN (#{quoted_table_names(group)})
                ORDER BY cls.relname, array_position(current_schemas(false), n.nspname)
              ) r
              JOIN pg_attribute a ON a.attrelid = r.oid
              LEFT JOIN pg_attrdef d ON a.attrelid = d.adrelid AND a.attnum = d.adnum
              LEFT JOIN pg_type t ON a.atttypid = t.oid
              LEFT JOIN pg_collation c ON a.attcollation = c.oid AND a.attcollation <> t.typcollation
              WHERE a.attnum > 0 AND NOT a.attisdropped
              ORDER BY r.relname, a.attnum
            SQL
            by_name = rows.group_by(&:last)

            group.index_with do |table|
              fields = rows_for(by_name, table)

              fields.empty? ? column_definitions(table) : fields
            end
          end
        end

        def arel_visitor
          Arel::Visitors::PostgreSQL.new(self)
        end

        def build_statement_pool
          StatementPool.new(self, self.class.type_cast_config_to_integer(@config[:statement_limit]))
        end

        def can_perform_case_insensitive_comparison_for?(column)
          # NOTE: citext is an exception. It is possible to perform a
          #       case-insensitive comparison using `LOWER()`, but it is
          #       unnecessary, as `citext` is case-insensitive by definition.
          @case_insensitive_cache ||= { "citext" => false }
          @case_insensitive_cache.fetch(column.sql_type) do
            @case_insensitive_cache[column.sql_type] = begin
              sql = <<~SQL
                SELECT exists(
                  SELECT * FROM pg_proc
                  WHERE proname = 'lower'
                    AND proargtypes = ARRAY[#{quote column.sql_type}::regtype]::oidvector
                ) OR exists(
                  SELECT * FROM pg_proc
                  INNER JOIN pg_cast
                    ON ARRAY[casttarget]::oidvector = proargtypes
                  WHERE proname = 'lower'
                    AND castsource = #{quote column.sql_type}::regtype
                )
              SQL
              query_value(sql)
            end
          end
        end

        def add_pg_encoders
          map = PG::TypeMapByClass.new
          map[Integer] = PG::TextEncoder::Integer.new
          map[TrueClass] = PG::TextEncoder::Boolean.new
          map[FalseClass] = PG::TextEncoder::Boolean.new
          @raw_connection.type_map_for_queries = map
        end

        def update_typemap_for_default_timezone
          return unless @raw_connection && @timestamp_decoder && @mapped_default_timezone != default_timezone

          initial_setup = @mapped_default_timezone.nil?
          @mapped_default_timezone = default_timezone

          decoder_class = default_timezone == :utc ?
            PG::TextDecoder::TimestampUtc :
            PG::TextDecoder::TimestampWithoutTimeZone

          @timestamp_decoder = decoder_class.new(**@timestamp_decoder.to_h)
          @raw_connection.type_map_for_results.add_coder(@timestamp_decoder)

          unless initial_setup || @static_timezone
            internal_set_config("timezone", default_timezone == :utc ? "UTC" : nil)
          end
        end

        def add_pg_decoders
          oids_by_name = OID::WellKnown.type_oids_for(server_version: database_version)
          coders_by_name = {
            "int2" => PG::TextDecoder::Integer,
            "int4" => PG::TextDecoder::Integer,
            "int8" => PG::TextDecoder::Integer,
            "oid" => PG::TextDecoder::Integer,
            "float4" => PG::TextDecoder::Float,
            "float8" => PG::TextDecoder::Float,
            "numeric" => PG::TextDecoder::Numeric,
            "bool" => PG::TextDecoder::Boolean,
            "timestamp" => PG::TextDecoder::TimestampUtc,
            "timestamptz" => PG::TextDecoder::TimestampWithTimeZone,
          }
          coders_by_name["date"] = PG::TextDecoder::Date if decode_dates
          coders_by_name["money"] = MoneyDecoder if decode_money
          coders_by_name["bytea"] = decode_bytea ? ByteaDecoder : ByteaMarker

          coders = coders_by_name.filter_map do |type_name, coder_class|
            next unless coder_class
            next unless oid = oids_by_name[type_name]

            coder_class.new(oid: oid, name: type_name)
          end

          map = PG::TypeMapByOid.new
          coders.each { |coder| map.add_coder(coder) }
          @raw_connection.type_map_for_results = map

          @type_map_for_results = PG::TypeMapByOid.new
          @type_map_for_results.default_type_map = map
          @type_map_for_results.add_coder(PG::TextDecoder::Bytea.new(oid: 17, name: "bytea"))
          @type_map_for_results.add_coder(MoneyDecoder.new(oid: 790, name: "money"))

          # extract timestamp decoder for use in update_typemap_for_default_timezone
          @timestamp_decoder = coders.find { |coder| coder.name == "timestamp" }
          update_typemap_for_default_timezone
        end

        class MoneyDecoder < PG::SimpleDecoder # :nodoc:
          TYPE = OID::Money.new

          def decode(value, tuple = nil, field = nil)
            TYPE.deserialize(value)
          end
        end

        class ByteaMarker < PG::SimpleDecoder # :nodoc:
          def decode(value, tuple = nil, field = nil)
            return if value.nil?
            value.instance_variable_set(:@ar_pg_bytea_decoded, false) if value.encoding == Encoding::BINARY
            value
          end
        end

        class ByteaDecoder < PG::SimpleDecoder # :nodoc:
          def decode(value, tuple = nil, field = nil)
            return if value.nil?
            decoded = PG::Connection.unescape_bytea(value)
            decoded.instance_variable_set(:@ar_pg_bytea_decoded, true)
            decoded
          end
        end

        ActiveRecord::Type.add_modifier({ array: true }, OID::Array, adapter: :postgresql)
        ActiveRecord::Type.add_modifier({ range: true }, OID::Range, adapter: :postgresql)
        ActiveRecord::Type.register(:bit, OID::Bit, adapter: :postgresql)
        ActiveRecord::Type.register(:bit_varying, OID::BitVarying, adapter: :postgresql)
        ActiveRecord::Type.register(:binary, OID::Bytea, adapter: :postgresql)
        ActiveRecord::Type.register(:cidr, OID::Cidr, adapter: :postgresql)
        ActiveRecord::Type.register(:date, OID::Date, adapter: :postgresql)
        ActiveRecord::Type.register(:datetime, OID::DateTime, adapter: :postgresql)
        ActiveRecord::Type.register(:decimal, OID::Decimal, adapter: :postgresql)
        ActiveRecord::Type.register(:enum, OID::Enum, adapter: :postgresql)
        ActiveRecord::Type.register(:hstore, OID::Hstore, adapter: :postgresql)
        ActiveRecord::Type.register(:inet, OID::Inet, adapter: :postgresql)
        ActiveRecord::Type.register(:interval, OID::Interval, adapter: :postgresql)
        ActiveRecord::Type.register(:jsonb, OID::Jsonb, adapter: :postgresql)
        ActiveRecord::Type.register(:money, OID::Money, adapter: :postgresql)
        ActiveRecord::Type.register(:point, OID::Point, adapter: :postgresql)
        ActiveRecord::Type.register(:legacy_point, OID::LegacyPoint, adapter: :postgresql)
        ActiveRecord::Type.register(:uuid, OID::Uuid, adapter: :postgresql)
        ActiveRecord::Type.register(:vector, OID::Vector, adapter: :postgresql)
        ActiveRecord::Type.register(:xml, OID::Xml, adapter: :postgresql)

        module ByteaDecodeDetection # :nodoc:
          def unescape_bytea(string)
            if string.instance_variable_get(:@ar_pg_bytea_decoded) == true
              ActiveRecord.deprecator.warn(<<~MSG.squish)
                unescape_bytea called on a query result value that has already been
                automatically unescaped due to `config.active_record.postgresql_adapter_decode_bytea`.
                In a future Rails release, this will double-unescape the value as
                instructed, which could cause data corruption.
              MSG

              result = string.dup
              result.remove_instance_variable(:@ar_pg_bytea_decoded)
              return result
            end

            super
          end
        end

        ::PG::Connection.singleton_class.prepend(ByteaDecodeDetection)
        ::PG::Connection.prepend(ByteaDecodeDetection)
    end

    ActiveSupport.run_load_hooks(:active_record_postgresqladapter, PostgreSQLAdapter)
  end
end
