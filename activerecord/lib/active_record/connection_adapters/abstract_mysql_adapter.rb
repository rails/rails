# frozen_string_literal: true

require "active_record/connection_adapters/abstract_adapter"
require "active_record/connection_adapters/statement_pool"
require "active_record/connection_adapters/mysql/column"
require "active_record/connection_adapters/mysql/database_statements"
require "active_record/connection_adapters/mysql/explain_pretty_printer"
require "active_record/connection_adapters/mysql/quoting"
require "active_record/connection_adapters/mysql/schema_creation"
require "active_record/connection_adapters/mysql/schema_definitions"
require "active_record/connection_adapters/mysql/schema_dumper"
require "active_record/connection_adapters/mysql/schema_statements"
require "active_record/connection_adapters/mysql/type_metadata"

module ActiveRecord
  module ConnectionAdapters
    class AbstractMysqlAdapter < AbstractAdapter
      include MySQL::DatabaseStatements
      include MySQL::Quoting
      include MySQL::SchemaStatements

      ##
      # :singleton-method:
      # By default, the Mysql2Adapter will consider all columns of type `tinyint(1)`
      # as boolean. If you wish to disable this emulation you can add the following line
      # to your application.rb file:
      #
      # ```
      # ActiveRecord::ConnectionAdapters::Mysql2Adapter.emulate_booleans = false
      # ```
      class_attribute :emulate_booleans, default: true

      class_attribute :cli_arg_map, instance_accessor: false, default: {
        host: "--host",
        port: "--port",
        socket: "--socket",
        username: "--user",
        password: "--password",
        encoding: "--default-character-set",
        sslca: "--ssl-ca",
        sslcert: "--ssl-cert",
        sslcapath: "--ssl-capath",
        sslcipher: "--ssl-cipher",
        sslkey: "--ssl-key",
        ssl_mode: "--ssl-mode"
      }.freeze

      NATIVE_DATABASE_TYPES = { # rubocop:disable Style/MutableConstant
        primary_key: "bigint auto_increment PRIMARY KEY",
        string:      { name: "varchar", limit: 255 },
        text:        { name: "text" },
        integer:     { name: "int", limit: 4 },
        bigint:      { name: "bigint" },
        float:       { name: "float", limit: 24 },
        decimal:     { name: "decimal" },
        datetime:    { name: "datetime" },
        timestamp:   { name: "timestamp" },
        time:        { name: "time" },
        date:        { name: "date" },
        binary:      { name: "blob" },
        blob:        { name: "blob" },
        boolean:     { name: "boolean" },
        json:        { name: "json" },
      }

      # Escape sequences MariaDB writes into the column defaults it reports.
      MARIADB_DEFAULT_ESCAPES = {
        "0" => "\0", "b" => "\b", "n" => "\n", "r" => "\r", "t" => "\t",
        "Z" => "\x1A", "'" => "'", '"' => '"', "\\" => "\\"
      }.freeze

      class StatementPool < ConnectionAdapters::StatementPool # :nodoc:
        private
          def dealloc(stmt)
            stmt.close
          end
      end

      OPTIMIZER_HINT = /\s*(\w+\s*\((?:[^()'"`]|'(?:[^'\\]|\\.)*'|"(?:[^"\\]|\\.)*"|`[^`]*`)*\))/ # :nodoc:
      OPTIMIZER_HINTS = /\A(?:#{OPTIMIZER_HINT})+\s*\z/ # :nodoc:
      GLOBAL_OPTIMIZER_HINT = /\A(?:\s*\/\*\+)?\s*(?:MAX_EXECUTION_TIME|RESOURCE_GROUP|SET_VAR)\b/i # :nodoc:
      private_constant :OPTIMIZER_HINT, :OPTIMIZER_HINTS, :GLOBAL_OPTIMIZER_HINT

      class << self
        def ractor_connection_proxy_class # :nodoc:
          RactorConnectionHandler::MysqlProxyAdapter
        end

        # See https://dev.mysql.com/doc/refman/en/optimizer-hints.html#optimizer-hints-overview
        def partition_optimizer_hints(hints) # :nodoc:
          hints.flat_map { |hint| split_optimizer_hint(hint) }.partition do |hint|
            GLOBAL_OPTIMIZER_HINT.match?(hint)
          end
        end

        def split_optimizer_hint(hint) # :nodoc:
          body = hint.sub(%r{\A\s*/\*\+}, "").sub(%r{\*/\s*\z}, "")
          return [hint] unless OPTIMIZER_HINTS.match?(body)

          hints = body.scan(OPTIMIZER_HINT).flatten
          hints.map! { |h| Arel.sql(h) } if Arel::Nodes::SqlLiteral === hint
          hints
        end

        def build_order_for_value_position(arel_column, values, filter: true) # :nodoc:
          # `FIELD` doesn't always compare values like `=` does, so only use it for
          # values cast to integers. Values of an SQL expression are not cast.
          if values.all? { |value| value.is_a?(Arel::Nodes::Quoted) && value.value.is_a?(Integer) }
            # `FIELD` returns the first match, which in the reversed list is the
            # last position of a repeated value.
            Arel::Nodes::NamedFunction.new("FIELD", [arel_column, *values.uniq.reverse]).desc
          else
            super
          end
        end

        def cli_args(config) # :nodoc:
          cli_arg_map.filter_map { |opt, arg| "#{arg}=#{config[opt]}" if config[opt] }
        end

        def cli_args_for(command, config) # :nodoc:
          return cli_args(config) unless config[:ssl_mode] && mariadb_cli?(command)

          cli_args(config.except(:ssl_mode)) + mariadb_ssl_mode_args(config[:ssl_mode])
        end

        def dbconsole(config, options = {})
          mysql_config = config.configuration_hash

          find_cmd_and_exec(ActiveRecord.database_cli[:mysql]) do |command|
            args = cli_args_for(command, mysql_config.except(:password))

            if mysql_config[:password] && options[:include_password]
              args << "--password=#{mysql_config[:password]}"
            elsif mysql_config[:password] && !mysql_config[:password].to_s.empty?
              args << "-p"
            end

            args << config.database
          end
        end

        def native_database_types # :nodoc:
          NATIVE_DATABASE_TYPES
        end

        private
          def mariadb_cli?(command)
            %w[mariadb mariadb-dump].include?(File.basename(command.to_s).downcase.delete_suffix(".exe"))
          end

          # MariaDB's client has no --ssl-mode. With --ssl and no certificate verification
          # it connects in plaintext to a server that offers no TLS, so REQUIRED and
          # VERIFY_CA get the options of VERIFY_IDENTITY. An option file can turn
          # verification on, which keeps TLS on in MariaDB 10.6 and 10.11, so DISABLED
          # turns both off.
          def mariadb_ssl_mode_args(ssl_mode)
            case ssl_mode.to_s.upcase.delete_prefix("SSL_MODE_")
            when "DISABLED"
              ["--skip-ssl", "--skip-ssl-verify-server-cert"]
            when "PREFERRED"
              ["--ssl", "--skip-ssl-verify-server-cert"]
            when "REQUIRED", "VERIFY_CA", "VERIFY_IDENTITY"
              ["--ssl", "--ssl-verify-server-cert"]
            else
              # Let the client reject an unknown value.
              ["--ssl-mode=#{ssl_mode}"]
            end
          end
      end

      def get_database_version # :nodoc:
        full_version_string = get_full_version
        version_string = version_string(full_version_string)
        Version.new(version_string, full_version_string)
      end

      def mariadb? # :nodoc:
        /mariadb/i.match?(full_version)
      end

      #: () -> bool
      def supports_bulk_alter?
        true
      end

      #: () -> bool
      def supports_index_sort_order?
        mariadb? ? database_version >= "10.8.1" : database_version >= "8.0.1"
      end

      #: () -> bool
      def supports_expression_index?
        !mariadb? && database_version >= "8.0.13"
      end

      #: () -> bool
      def supports_transaction_isolation?
        true
      end

      #: () -> bool
      def supports_restart_db_transaction?
        true
      end

      #: () -> bool
      def supports_explain?
        true
      end

      #: () -> bool
      def supports_indexes_in_create?
        true
      end

      #: () -> bool
      def supports_foreign_keys?
        true
      end

      #: () -> bool
      def supports_check_constraints?
        if mariadb?
          database_version >= "10.3.10" || (database_version < "10.3" && database_version >= "10.2.22")
        else
          database_version >= "8.0.16"
        end
      end

      #: () -> bool
      def supports_enforced_check_constraints?
        !mariadb? && database_version >= "8.0.16"
      end

      #: () -> bool
      def supports_views?
        true
      end

      #: () -> bool
      def supports_virtual_columns?
        true
      end

      # See https://dev.mysql.com/doc/refman/en/optimizer-hints.html for more details.
      #
      #: () -> bool
      def supports_optimizer_hints?
        !mariadb?
      end

      #: () -> bool
      def supports_window_functions?
        if mariadb?
          database_version >= "10.2.0"
        else
          database_version >= "8.0.0"
        end
      end

      #: () -> bool
      def supports_common_table_expressions?
        if mariadb?
          database_version >= "10.2.1"
        else
          database_version >= "8.0.1"
        end
      end

      #: () -> bool
      def supports_lateral_joins?
        !mariadb? && database_version >= "8.0.14"
      end

      #: () -> bool
      def supports_values_table?
        true
      end

      #: () -> bool
      def supports_advisory_locks?
        true
      end

      #: () -> bool
      def supports_insert_on_duplicate_skip?
        true
      end

      #: () -> bool
      def supports_insert_on_duplicate_update?
        true
      end

      #: () -> bool
      def supports_insert_returning?
        mariadb? && database_version >= "10.5.0"
      end

      def return_value_after_insert?(column) # :nodoc:
        supports_insert_returning? ? column.auto_populated_on_insert? : column.auto_increment?
      end

      # See https://dev.mysql.com/doc/refman/8.0/en/invisible-indexes.html for more details on MySQL feature.
      # See https://mariadb.com/kb/en/ignored-indexes/ for more details on the MariaDB feature.
      #
      #: () -> bool
      def supports_disabling_indexes?
        if mariadb?
          database_version >= "10.6.0"
        else
          database_version >= "8.0.0"
        end
      end

      def create_or_find_by_lock # :nodoc:
        # A shared lock provides a current read under REPEATABLE READ without
        # upgrading the shared record lock acquired by a duplicate INSERT.
        if mariadb? || database_version < "8.0.1"
          "LOCK IN SHARE MODE"
        else
          "FOR SHARE"
        end
      end

      #: () -> bool
      def supports_json?
        !mariadb?
      end

      #: () -> bool
      def supports_comments?
        true
      end

      #: () -> bool
      def supports_comments_in_create?
        true
      end

      #: () -> bool
      def supports_savepoints?
        true
      end

      #: () -> bool
      def savepoint_errors_invalidate_transactions?
        true
      end

      #: () -> bool
      def supports_lazy_transactions?
        true
      end

      def get_advisory_lock(lock_name, timeout = 0) # :nodoc:
        query_value("SELECT GET_LOCK(#{quote(lock_name.to_s)}, #{timeout})", nil, materialize_transactions: true) == 1
      end

      def release_advisory_lock(lock_name) # :nodoc:
        query_value("SELECT RELEASE_LOCK(#{quote(lock_name.to_s)})", nil, materialize_transactions: true) == 1
      end

      def index_algorithms
        {
          default: "ALGORITHM = DEFAULT",
          copy:    "ALGORITHM = COPY",
          inplace: "ALGORITHM = INPLACE",
          instant: "ALGORITHM = INSTANT",
        }
      end

      # Returns the available lock options for MySQL DDL operations.
      #
      # MySQL supports the following lock modes:
      #
      # * `:default` - Let MySQL decide the lock level.
      # * `:none` - Allow concurrent reads and writes (online DDL).
      # * `:shared` - Allow concurrent reads but block writes.
      # * `:exclusive` - Block all concurrent reads and writes.
      #
      #: () -> { default: String, none: String, shared: String, exclusive: String }
      def lock_options
        {
          default:   "LOCK = DEFAULT",
          none:      "LOCK = NONE",
          shared:    "LOCK = SHARED",
          exclusive: "LOCK = EXCLUSIVE",
        }
      end

      def lock_clause(lock) # :nodoc:
        return unless lock
        lock_options.fetch(lock) do
          raise ArgumentError, "Lock must be one of the following: #{lock_options.keys.map(&:inspect).join(', ')}"
        end
      end

      #: () -> bool
      def connected?
        !(@raw_connection.nil? || @raw_connection.closed?)
      end

      alias :reset! :reconnect!

      def disconnect!
        @lock.synchronize do
          super
          @raw_connection&.close
          @raw_connection = nil
        end
      end

      # REFERENTIAL INTEGRITY ====================================

      def disable_referential_integrity # :nodoc:
        old = query_value("SELECT @@FOREIGN_KEY_CHECKS")

        begin
          update("SET FOREIGN_KEY_CHECKS = 0")
          yield
        ensure
          update("SET FOREIGN_KEY_CHECKS = #{old}") if active?
        end
      end

      #--
      # DATABASE STATEMENTS ======================================
      #++

      def begin_db_transaction # :nodoc:
        query_command("BEGIN", "TRANSACTION", allow_retry: true, materialize_transactions: false)
      end

      def begin_isolated_db_transaction(isolation) # :nodoc:
        # From MySQL manual: The [SET TRANSACTION] statement applies only to the next single transaction performed within the session.
        # So we don't need to implement #reset_isolation_level
        if multi_statements_enabled?
          execute_batch(
            ["SET TRANSACTION ISOLATION LEVEL #{transaction_isolation_levels.fetch(isolation)}", "BEGIN"],
            "TRANSACTION",
            allow_retry: true,
            materialize_transactions: false,
          )
        else
          with_raw_connection(allow_retry: true, materialize_transactions: false) do
            query_command(
              "SET TRANSACTION ISOLATION LEVEL #{transaction_isolation_levels.fetch(isolation)}",
              "TRANSACTION",
              allow_retry: false,
              materialize_transactions: false,
            )
            query_command("BEGIN", "TRANSACTION", allow_retry: false, materialize_transactions: false)
          end
        end
      end

      def commit_db_transaction # :nodoc:
        query_command("COMMIT", "TRANSACTION", allow_retry: false, materialize_transactions: true)
      end

      def exec_rollback_db_transaction # :nodoc:
        query_command("ROLLBACK", "TRANSACTION", allow_retry: false, materialize_transactions: true)
      end

      def exec_restart_db_transaction # :nodoc:
        query_command("ROLLBACK AND CHAIN", "TRANSACTION", allow_retry: false, materialize_transactions: true)
      end

      def empty_insert_statement_value(primary_key = nil) # :nodoc:
        "VALUES ()"
      end

      # SCHEMA STATEMENTS ========================================

      # Drops the database specified on the `name` attribute
      # and creates it again using the provided `options`.
      def recreate_database(name, options = {})
        drop_database(name)
        sql = create_database(name, options)
        reconnect!
        sql
      end

      # Create a new MySQL database with optional `:charset` and `:collation`.
      # Charset defaults to utf8mb4.
      #
      # Example:
      #
      # ```
      # create_database 'charset_test', charset: 'latin1', collation: 'latin1_bin'
      # create_database 'matt_development'
      # create_database 'matt_development', charset: :big5
      # ```
      def create_database(name, options = {})
        if options[:collation]
          execute "CREATE DATABASE #{quote_table_name(name)} DEFAULT COLLATE #{quote_table_name(options[:collation])}"
        elsif options[:charset]
          execute "CREATE DATABASE #{quote_table_name(name)} DEFAULT CHARACTER SET #{quote_table_name(options[:charset])}"
        else
          execute "CREATE DATABASE #{quote_table_name(name)} DEFAULT CHARACTER SET `utf8mb4`"
        end
      end

      # Drops a MySQL database.
      #
      # Example:
      #
      # ```
      # drop_database('sebastian_development')
      # ```
      def drop_database(name) # :nodoc:
        execute "DROP DATABASE IF EXISTS #{quote_table_name(name)}"
      end

      def current_database
        query_value("SELECT database()")
      end

      # Returns the database character set.
      #
      #: () -> String
      def charset
        show_variable "character_set_database"
      end

      # Returns the database collation strategy.
      #
      #: () -> String
      def collation
        show_variable "collation_database"
      end

      def table_collation(table_name) # :nodoc:
        result = fetch_table_collations(Array(table_name).map(&:to_s))
        table_name.is_a?(Array) ? result : result[table_name.to_s]
      end

      def table_comment(table_name) # :nodoc:
        scope = quoted_scope(table_name)

        query_value(<<~SQL).presence
          SELECT table_comment
          FROM information_schema.tables
          WHERE table_schema = #{scope[:schema]}
            AND table_name = #{scope[:name]}
        SQL
      end

      def change_table_comment(table_name, comment_or_changes) # :nodoc:
        comment = extract_new_comment_value(comment_or_changes)
        comment = "" if comment.nil?
        execute("ALTER TABLE #{quote_table_name(table_name)} COMMENT #{quote(comment)}")
      end

      # Renames a table.
      #
      # Example:
      #
      # ```
      # rename_table('octopuses', 'octopi')
      # ```
      def rename_table(table_name, new_name, **options)
        validate_table_length!(new_name) unless options[:_uses_legacy_table_name]
        schema_cache.clear_data_source_cache!(table_name.to_s)
        schema_cache.clear_data_source_cache!(new_name.to_s)
        execute "RENAME TABLE #{quote_table_name(table_name)} TO #{quote_table_name(new_name)}"
        rename_table_indexes(table_name, new_name, **options)
      end

      # Drops a table or tables from the database.
      #
      # `:force`
      # :   Set to `:cascade` to drop dependent objects as well.
      # Defaults to false.
      #
      # `:if_exists`
      # :   Set to `true` to only drop the table if it exists.
      # Defaults to false.
      #
      # `:temporary`
      # :   Set to `true` to drop temporary table.
      # Defaults to false.
      #
      # Although this command ignores most `options` and the block if one is given,
      # it can be helpful to provide these in a migration's `change` method so it can be reverted.
      # In that case, `options` and the block will be used by #create_table except if you provide more than one table which is not supported.
      def drop_table(*table_names, **options)
        table_names.each { |table_name| schema_cache.clear_data_source_cache!(table_name.to_s) }
        execute drop_table_sql(*table_names, **options)
      end

      def rename_index(table_name, old_name, new_name)
        if supports_rename_index?
          validate_index_length!(table_name, new_name)

          execute "ALTER TABLE #{quote_table_name(table_name)} RENAME INDEX #{quote_table_name(old_name)} TO #{quote_table_name(new_name)}"
        else
          super
        end
      end

      def change_column_default(table_name, column_name, default_or_changes) # :nodoc:
        at = build_alter_table_definition(table_name)
        at.change_column_default(column_name, default_or_changes)
        execute_alter_table(at)
      end

      def change_column_null(table_name, column_name, null, default = nil) # :nodoc:
        validate_change_column_null_argument!(null)

        unless null || default.nil?
          execute("UPDATE #{quote_table_name(table_name)} SET #{quote_column_name(column_name)}=#{quote(default)} WHERE #{quote_column_name(column_name)} IS NULL")
        end

        change_column table_name, column_name, nil, null: null
      end

      def change_column_comment(table_name, column_name, comment_or_changes) # :nodoc:
        comment = extract_new_comment_value(comment_or_changes)
        change_column table_name, column_name, nil, comment: comment
      end

      def change_column(table_name, column_name, type, **options) # :nodoc:
        at = build_alter_table_definition(table_name)
        at.change_column(column_name, type, **options)
        execute_alter_table(at)
      end

      def rename_column(table_name, column_name, new_column_name, **options) # :nodoc:
        at = build_alter_table_definition(table_name)
        at.rename_column(column_name, new_column_name, **options)
        execute_alter_table(at)
        rename_column_indexes(table_name, column_name, new_column_name)
      end

      def add_index(table_name, column_name, **options) # :nodoc:
        create_index = build_create_index_definition(table_name, column_name, **options)
        return unless create_index

        execute schema_creation.accept(create_index)
      end

      def build_create_index_definition(table_name, column_name, **options) # :nodoc:
        lock = lock_clause(options.delete(:lock))
        index, algorithm, if_not_exists = add_index_options(table_name, column_name, **options)

        return if if_not_exists && index_exists?(table_name, column_name, name: index.name)

        CreateIndexDefinition.new(index, algorithm, if_not_exists, lock)
      end

      def remove_index(table_name, column_name = nil, **options) # :nodoc:
        algorithm = index_algorithm(options.delete(:algorithm))
        lock = lock_clause(options.delete(:lock))

        return if options[:if_exists] && !index_exists?(table_name, column_name, **options)

        index_name = index_name_for_remove(table_name, column_name, options)

        if mariadb? && (algorithm || lock)
          # MariaDB doesn't support ALGORITHM/LOCK on DROP INDEX,
          # but does support them on ALTER TABLE ... DROP INDEX.
          sql = +"ALTER TABLE #{quote_table_name(table_name)} DROP INDEX #{quote_column_name(index_name)}"
          sql << ", #{algorithm}" if algorithm
          sql << ", #{lock}" if lock
        else
          sql = +"DROP INDEX #{quote_column_name(index_name)} ON #{quote_table_name(table_name)}"
          sql << " #{algorithm}" if algorithm
          sql << " #{lock}" if lock
        end

        execute(sql)
      end

      def enable_index(table_name, index_name) # :nodoc:
        raise NotImplementedError unless supports_disabling_indexes?

        query = <<~SQL
          ALTER TABLE #{quote_table_name(table_name)} ALTER INDEX #{quote_column_name(index_name)} #{mariadb? ? "NOT IGNORED" : "VISIBLE"}
        SQL
        execute(query)
      end

      def disable_index(table_name, index_name) # :nodoc:
        raise NotImplementedError unless supports_disabling_indexes?

        query = <<~SQL
          ALTER TABLE #{quote_table_name(table_name)} ALTER INDEX #{quote_column_name(index_name)} #{mariadb? ? "IGNORED" : "INVISIBLE"}
        SQL
        execute(query)
      end

      def add_sql_comment!(sql, comment) # :nodoc:
        sql << " COMMENT #{quote(comment)}" if comment.present?
        sql
      end

      def foreign_keys(table_name)
        result = fetch_foreign_keys(Array(table_name).map(&:to_s))
        table_name.is_a?(Array) ? result : result[table_name.to_s]
      end

      def check_constraints(table_name)
        result = fetch_check_constraints(Array(table_name).map(&:to_s))
        table_name.is_a?(Array) ? result : result[table_name.to_s]
      end

      # SHOW VARIABLES LIKE 'name'
      def show_variable(name)
        query_value("SELECT @@#{name}")
      rescue ActiveRecord::StatementInvalid
        nil
      end

      def primary_keys(table_name) # :nodoc:
        result = fetch_primary_keys(Array(table_name).map(&:to_s))
        table_name.is_a?(Array) ? result : result[table_name.to_s]
      end

      def case_sensitive_comparison(attribute, value) # :nodoc:
        column = column_for_attribute(attribute)

        if column.collation && !column.case_sensitive?
          attribute.eq(Arel::Nodes::Bin.new(value))
        else
          super
        end
      end

      def can_perform_case_insensitive_comparison_for?(column)
        column.case_sensitive?
      end
      private :can_perform_case_insensitive_comparison_for?

      # In MySQL 5.7.5 and up, ONLY_FULL_GROUP_BY affects handling of queries that use
      # DISTINCT and ORDER BY. It requires the ORDER BY columns in the select list for
      # distinct queries, and requires that the ORDER BY include the distinct column.
      # See https://dev.mysql.com/doc/refman/en/group-by-handling.html
      def columns_for_distinct(columns, orders) # :nodoc:
        order_columns = orders.compact_blank.map { |s|
          # Convert Arel node to string
          s = visitor.compile(s) unless s.is_a?(String)
          # Remove any ASC/DESC modifiers
          s.gsub(/\s+(?:ASC|DESC)\b/i, "")
        }.compact_blank.map.with_index { |column, i| "#{column} AS alias_#{i}" }

        (order_columns << super).join(", ")
      end

      def strict_mode?
        if @config.key?(:strict) && !@strict_mode_deprecation_warned
          @strict_mode_deprecation_warned = true
          ActiveRecord.deprecator.warn(<<~MSG.squish)
            The `strict` option in database configurations is deprecated and
            will be removed in Rails 8.3. Use `variables: { sql_mode: "..." }`
            to configure sql_mode directly instead.
          MSG
        end

        self.class.type_cast_config_to_boolean(@config.fetch(:strict, true))
      end

      def default_index_type?(index) # :nodoc:
        index.using == :btree || super
      end

      def text_type?(type) # :nodoc:
        cast_type = self.class::TYPE_MAP.lookup(type)
        cast_type.is_a?(Type::String) || cast_type.is_a?(Type::Text)
      end

      def empty_all_tables # :nodoc:
        table_names = tables - [pool.schema_migration.table_name, pool.internal_metadata.table_name]
        return if table_names.empty?

        statements = build_delete_from_statements(table_names)

        # Deleting is generally much faster than truncating in MySQL
        disable_referential_integrity do
          execute_batch(statements, "Delete Tables")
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

      def check_version # :nodoc:
        if database_version < "5.7.9"
          raise DatabaseVersionError, "Your version of MySQL (#{database_version}) is too old. Active Record supports MySQL >= 5.7.9."
        end
      end

      #--
      # QUOTING ==================================================
      #++

      # Quotes strings for use in SQL input.
      def quote_string(string)
        with_raw_connection(allow_retry: true, materialize_transactions: false) do |connection|
          connection.escape(string)
        end
      end

      class << self
        def extended_type_map(default_timezone: nil, emulate_booleans:) # :nodoc:
          super(default_timezone: default_timezone).tap do |m|
            if emulate_booleans
              m.register_type %r(^tinyint\(1\))i, Type::Boolean.new
            end
          end
        end

        private
          def initialize_type_map(m)
            super

            m.register_type %r(tinytext)i,   Type::Text.new(limit: 2**8 - 1)
            m.register_type %r(tinyblob)i,   Type::Binary.new(limit: 2**8 - 1)
            m.register_type %r(text)i,       Type::Text.new(limit: 2**16 - 1)
            m.register_type %r(blob)i,       Type::Binary.new(limit: 2**16 - 1)
            m.register_type %r(mediumtext)i, Type::Text.new(limit: 2**24 - 1)
            m.register_type %r(mediumblob)i, Type::Binary.new(limit: 2**24 - 1)
            m.register_type %r(longtext)i,   Type::Text.new(limit: 2**32 - 1)
            m.register_type %r(longblob)i,   Type::Binary.new(limit: 2**32 - 1)
            m.register_type %r(^float)i,     Type::Float.new(limit: 24)
            m.register_type %r(^double)i,    Type::Float.new(limit: 53)

            register_integer_type m, %r(^bigint)i,    limit: 8
            register_integer_type m, %r(^int)i,       limit: 4
            register_integer_type m, %r(^mediumint)i, limit: 3
            register_integer_type m, %r(^smallint)i,  limit: 2
            register_integer_type m, %r(^tinyint)i,   limit: 1

            m.alias_type %r(year)i, "integer"
            m.alias_type %r(bit)i,  "binary"

            # AbstractAdapter's generic type map matches POINT and MULTIPOINT against
            # %r(int)i and misreports them as integers, so override them here.
            m.register_type %r(^(?:point|multipoint))i, Type::Value.new
          end

          def register_integer_type(mapping, key, limit:)
            mapping.register_type(key) do |sql_type|
              if /\bunsigned\b/.match?(sql_type)
                Type::UnsignedInteger.new(limit: limit)
              else
                Type::Integer.new(limit: limit)
              end
            end
          end

          def extract_precision(sql_type)
            if /\A(?:date)?time(?:stamp)?\b/.match?(sql_type)
              super || 0
            else
              super
            end
          end
      end

      EXTENDED_TYPE_MAPS = Concurrent::Map.new
      EMULATE_BOOLEANS_TRUE = { emulate_booleans: true }.freeze

      private
        def full_version
          database_version.full_version_string
        end

        def default_prepared_statements
          false
        end

        # `SHOW CREATE TABLE` is the only place MySQL reports a table's options, and
        # it reads one table at a time.
        def fetch_table_options(tables)
          tables.index_with { |table| build_table_options(table, create_table_info(table)) }
        end

        def build_table_options(table_name, create_table_info)
          # strip create_definitions and partition_options
          # Be aware that `create_table_info` might not include any table options due to `NO_TABLE_OPTIONS` sql mode.
          raw_table_options = create_table_info.sub(/\A.*\n\) ?/m, "").sub(/\n\/\*!.*\*\/\n\z/m, "").strip

          return if raw_table_options.empty?

          table_options = {}

          if / DEFAULT CHARSET=(?<charset>\w+)(?: COLLATE=(?<collation>\w+))?/ =~ raw_table_options
            raw_table_options = $` + $' # before part + after part
            table_options[:charset] = charset
            table_options[:collation] = collation if collation
          end

          # strip AUTO_INCREMENT
          raw_table_options.sub!(/(ENGINE=\w+)(?: AUTO_INCREMENT=\d+)/, '\1')

          # strip COMMENT
          if raw_table_options.sub!(/ COMMENT='.+'/, "")
            table_options[:comment] = table_comment(table_name)
          end

          table_options[:options] = raw_table_options unless raw_table_options == "ENGINE=InnoDB"
          table_options
        end

        def fetch_table_collations(tables)
          fetch_by_schema(tables) do |schema, group|
            by_name = query_all(<<~SQL).to_h { |row| [row["table"], row["collation"]] }
              SELECT table_name AS 'table', table_collation AS 'collation'
              FROM information_schema.tables
              WHERE table_schema = #{schema}
                AND table_name #{table_name_predicate(group)}
            SQL

            group.index_with { |table| by_name[bare_table_name(table)] }
          end
        end

        def fetch_foreign_keys(tables)
          fetch_by_schema(tables) do |schema, group|
            # MySQL returns 1 row for each column of composite foreign keys.
            by_name = query_all(<<~SQL).group_by { |row| row["from_table"] }
              SELECT fk.table_name AS 'from_table',
                     fk.referenced_table_name AS 'to_table',
                     fk.referenced_column_name AS 'primary_key',
                     fk.column_name AS 'column',
                     fk.constraint_name AS 'name',
                     fk.ordinal_position AS 'position',
                     rc.update_rule AS 'on_update',
                     rc.delete_rule AS 'on_delete'
              FROM information_schema.referential_constraints rc
              JOIN information_schema.key_column_usage fk
              USING (constraint_schema, constraint_name)
              WHERE fk.referenced_column_name IS NOT NULL
                AND fk.table_schema = #{schema}
                AND rc.constraint_schema = #{schema}
                AND fk.table_name #{table_name_predicate(group)} AND rc.table_name #{table_name_predicate(group)}
                AND fk.table_name = rc.table_name
            SQL

            group.index_with { |table| build_foreign_keys(table, rows_for(by_name, table)) }
          end
        end

        def fetch_check_constraints(tables)
          raise NotImplementedError unless supports_check_constraints?

          fetch_by_schema(tables) do |schema, group|
            sql = +<<~SQL
              SELECT tc.table_name AS 'table',
                     cc.constraint_name AS 'name',
                     cc.check_clause AS 'expression'#{", tc.enforced AS 'enforced'" if supports_enforced_check_constraints?}
              FROM information_schema.check_constraints cc
              JOIN information_schema.table_constraints tc
              USING (constraint_schema, constraint_name)
              WHERE tc.table_schema = #{schema}
                AND tc.table_name #{table_name_predicate(group)}
                AND tc.constraint_type = 'CHECK'
                AND cc.constraint_schema = #{schema}
            SQL
            sql << " AND cc.table_name #{table_name_predicate(group)} AND cc.table_name = tc.table_name" if mariadb?

            by_name = query_all(sql).group_by { |row| row["table"] }

            group.index_with { |table| build_check_constraints(table, rows_for(by_name, table)) }
          end
        end

        def fetch_primary_keys(tables)
          fetch_by_schema(tables) do |schema, group|
            by_name = query_all(<<~SQL).group_by { |row| row["table"] }
              SELECT table_name AS 'table', column_name AS 'column'
              FROM information_schema.statistics
              WHERE index_name = 'PRIMARY'
                AND table_schema = #{schema}
                AND table_name #{table_name_predicate(group)}
              ORDER BY table_name, seq_in_index
            SQL

            group.index_with { |table| rows_for(by_name, table).map { |row| row["column"] } }
          end
        end

        def build_foreign_keys(table_name, fk_info)
          grouped_fk = fk_info.group_by { |row| row["name"] }.values.each { |group| group.sort_by! { |row| row["position"] } }
          grouped_fk.map do |group|
            row = group.first
            options = {
              name: row["name"],
              on_update: extract_foreign_key_action(row["on_update"]),
              on_delete: extract_foreign_key_action(row["on_delete"])
            }

            if group.one?
              options[:column] = unquote_identifier(row["column"])
              options[:primary_key] = row["primary_key"]
            else
              options[:column] = group.map { |row| unquote_identifier(row["column"]) }
              options[:primary_key] = group.map { |row| row["primary_key"] }
            end

            ForeignKeyDefinition.new(table_name, unquote_identifier(row["to_table"]), options)
          end
        end

        def build_check_constraints(table_name, chk_info)
          chk_info.map do |row|
            options = { name: row["name"] }
            options[:enforced] = row["enforced"] == "YES" if supports_enforced_check_constraints?
            expression = row["expression"]
            expression = expression[1..-2] if expression.start_with?("(") && expression.end_with?(")")
            expression = strip_whitespace_characters(expression)

            unless mariadb?
              # MySQL returns check constraints expression in an already escaped form.
              # This leads to duplicate escaping later (e.g. when the expression is used in the SchemaDumper).
              expression = expression.gsub("\\'", "'")
            end

            CheckConstraintDefinition.new(table_name, expression, options)
          end
        end

        def strip_whitespace_characters(expression)
          expression.gsub('\\\n', "").gsub("x0A", "").squish
        end

        def extended_type_map_key
          if @default_timezone
            { default_timezone: @default_timezone, emulate_booleans: emulate_booleans }
          elsif emulate_booleans
            EMULATE_BOOLEANS_TRUE
          end
        end

        def collect_warnings(_initial_result)
          return super if ActiveRecord.db_warnings_action.nil? || @raw_connection.warning_count == 0

          warning_count = @raw_connection.warning_count
          result = @raw_connection.query("SHOW WARNINGS")
          result = [
            ["Warning", nil, "Query had warning_count=#{warning_count} but `SHOW WARNINGS` did not return the warnings. Check MySQL logs or database configuration."],
          ] if result.count == 0

          result.map do |level, code, message|
            SQLWarning.new(message, code, level, nil, @pool)
          end
        end

        def warning_ignored?(warning)
          warning.level == "Note" || super
        end

        # Must return the MySQL error number from the exception, if the exception has an
        # error number.
        def error_number(exception)
          raise NotImplementedError
        end

        # See https://dev.mysql.com/doc/mysql-errors/en/server-error-reference.html
        ER_DB_CREATE_EXISTS     = 1007
        ER_FILSORT_ABORT        = 1028
        ER_NO_DB_ERROR          = 1046
        ER_DUP_ENTRY            = 1062
        ER_SERVER_SHUTDOWN      = 1053
        ER_NOT_NULL_VIOLATION   = 1048
        ER_NO_REFERENCED_ROW    = 1216
        ER_ROW_IS_REFERENCED    = 1217
        ER_DO_NOT_HAVE_DEFAULT  = 1364
        ER_ROW_IS_REFERENCED_2  = 1451
        ER_NO_REFERENCED_ROW_2  = 1452
        ER_DATA_TOO_LONG        = 1406
        ER_OUT_OF_RANGE         = 1264
        ER_LOCK_DEADLOCK        = 1213
        ER_CANNOT_ADD_FOREIGN   = 1215
        ER_CANNOT_CREATE_TABLE  = 1005
        ER_LOCK_WAIT_TIMEOUT    = 1205
        ER_QUERY_INTERRUPTED    = 1317
        ER_CONNECTION_KILLED    = 1927
        CR_SERVER_GONE_ERROR    = 2006
        CR_SERVER_LOST          = 2013
        ER_QUERY_TIMEOUT        = 3024
        ER_FK_INCOMPATIBLE_COLUMNS = 3780
        ER_CHECK_CONSTRAINT_VIOLATED = 3819
        ER_CONSTRAINT_FAILED = 4025
        ER_CLIENT_INTERACTION_TIMEOUT = 4031

        def translate_exception(exception, message:, sql:, binds:)
          case error_number(exception)
          when nil
            if exception.message.match?(/MySQL client is not connected/i)
              ConnectionNotEstablished.new(exception, connection_pool: @pool)
            else
              super
            end
          when ER_CONNECTION_KILLED, ER_SERVER_SHUTDOWN, CR_SERVER_GONE_ERROR, CR_SERVER_LOST, ER_CLIENT_INTERACTION_TIMEOUT, ER_NO_DB_ERROR
            ConnectionFailed.new(message, sql: sql, binds: binds, connection_pool: @pool)
          when ER_DB_CREATE_EXISTS
            DatabaseAlreadyExists.new(message, sql: sql, binds: binds, connection_pool: @pool)
          when ER_DUP_ENTRY
            RecordNotUnique.new(message, sql: sql, binds: binds, connection_pool: @pool)
          when ER_NO_REFERENCED_ROW, ER_ROW_IS_REFERENCED, ER_ROW_IS_REFERENCED_2, ER_NO_REFERENCED_ROW_2
            InvalidForeignKey.new(message, sql: sql, binds: binds, connection_pool: @pool)
          when ER_CANNOT_ADD_FOREIGN, ER_FK_INCOMPATIBLE_COLUMNS
            mismatched_foreign_key(message, sql: sql, binds: binds, connection_pool: @pool)
          when ER_CANNOT_CREATE_TABLE
            if message.include?("errno: 150")
              mismatched_foreign_key(message, sql: sql, binds: binds, connection_pool: @pool)
            else
              super
            end
          when ER_DATA_TOO_LONG
            ValueTooLong.new(message, sql: sql, binds: binds, connection_pool: @pool)
          when ER_OUT_OF_RANGE
            RangeError.new(message, sql: sql, binds: binds, connection_pool: @pool)
          when ER_NOT_NULL_VIOLATION, ER_DO_NOT_HAVE_DEFAULT
            NotNullViolation.new(message, sql: sql, binds: binds, connection_pool: @pool)
          when ER_CHECK_CONSTRAINT_VIOLATED, ER_CONSTRAINT_FAILED
            CheckViolation.new(message, sql: sql, binds: binds, connection_pool: @pool)
          when ER_LOCK_DEADLOCK
            Deadlocked.new(message, sql: sql, binds: binds, connection_pool: @pool)
          when ER_LOCK_WAIT_TIMEOUT
            LockWaitTimeout.new(message, sql: sql, binds: binds, connection_pool: @pool)
          when ER_QUERY_TIMEOUT, ER_FILSORT_ABORT
            StatementTimeout.new(message, sql: sql, binds: binds, connection_pool: @pool)
          when ER_QUERY_INTERRUPTED
            QueryCanceled.new(message, sql: sql, binds: binds, connection_pool: @pool)
          else
            super
          end
        end

        def supports_insert_raw_alias_syntax?
          !mariadb? && database_version >= "8.0.19"
        end

        def supports_rename_index?
          !mariadb? || database_version >= "10.5.2"
        end

        def supports_rename_column?
          if mariadb?
            database_version >= "10.5.2"
          else
            database_version >= "8.0.3"
          end
        end

        def configure_connection
          super
          variables = @config.fetch(:variables, {}).stringify_keys

          # Increase timeout so the server doesn't disconnect us.
          # Set to false in config to skip.
          unless @config[:wait_timeout] == false
            wait_timeout = self.class.type_cast_config_to_integer(@config[:wait_timeout])
            wait_timeout = 2147483 unless wait_timeout.is_a?(Integer)
            variables["wait_timeout"] = wait_timeout
          end

          defaults = [":default", :default].to_set

          # Make MySQL reject illegal values rather than truncating or blanking them, see
          # https://dev.mysql.com/doc/refman/en/sql-mode.html#sqlmode_traditional
          # If the user has provided another value for sql_mode, don't replace it.
          # Set sql_mode to false or :default in variables to skip.
          if variables.key?("sql_mode")
            sql_mode_value = variables.delete("sql_mode")
            unless sql_mode_value == false || defaults.include?(sql_mode_value)
              sql_mode = quote(sql_mode_value)
            end
          elsif !defaults.include?(strict_mode?)
            if strict_mode?
              sql_mode = "CONCAT(@@sql_mode, ',TRADITIONAL')"
            else
              sql_mode = "REPLACE(@@sql_mode, 'STRICT_TRANS_TABLES', '')"
              sql_mode = "REPLACE(#{sql_mode}, 'STRICT_ALL_TABLES', '')"
              sql_mode = "REPLACE(#{sql_mode}, 'TRADITIONAL', '')"
            end
            sql_mode = "CONCAT(#{sql_mode}, ',NO_AUTO_VALUE_ON_ZERO')"
          end
          sql_mode_assignment = "@@SESSION.sql_mode = #{sql_mode}, " if sql_mode

          # NAMES does not have an equals sign, see
          # https://dev.mysql.com/doc/refman/en/set-names.html
          # (trailing comma because variable_assignments will always have content)
          if @config[:encoding]
            encoding = +"NAMES #{@config[:encoding]}"
            encoding << " COLLATE #{@config[:collation]}" if @config[:collation]
            encoding << ", "
          end

          # Gather up all of the SET variables...
          variable_assignments = variables.filter_map do |k, v|
            if defaults.include?(v)
              "@@SESSION.#{k} = DEFAULT" # Sets the value to the global or compile default
            elsif !v.nil?
              "@@SESSION.#{k} = #{quote(v)}"
            end
          end.join(", ")

          # ...and send them all in one query
          intent = QueryIntent.new(
            adapter: self,
            processed_sql: "SET #{encoding} #{sql_mode_assignment} #{variable_assignments}",
            name: "SCHEMA"
          )
          intent.execute!
          intent.finish
        end

        def column_definitions(table_name) # :nodoc:
          fields = query_all("SHOW FULL FIELDS FROM #{quote_table_name(table_name)}")

          update_fields_for_mariadb(table_name, fields) if mariadb?

          fields
        end

        def fetch_column_definitions(tables)
          fetch_by_schema(tables) do |schema, group|
            by_name = query_all(<<~SQL).group_by { |row| row["Table"] }
              SELECT table_name AS 'Table', column_name AS 'Field', column_type AS 'Type',
                     column_default AS 'Default', is_nullable AS 'Null', extra AS 'Extra',
                     collation_name AS 'Collation', column_comment AS 'Comment'
              FROM information_schema.columns
              WHERE table_schema = #{schema}
                AND table_name #{table_name_predicate(group)}
              ORDER BY table_name, ordinal_position
            SQL

            group.index_with do |table|
              fields = rows_for(by_name, table)

              next column_definitions(table) if fields.empty?

              fields.each { |field| unquote_mariadb_default(field) } if mariadb?

              fields
            end
          end
        end

        # MariaDB reports a default as the SQL literal that produced it, where
        # `SHOW FULL FIELDS` reports the value: a literal comes back quoted, and a
        # newline inside one is written `\n`. Put them back into the form #new_column_from_field
        # reads.
        def unquote_mariadb_default(field)
          default = field["Default"]
          return if default.nil?

          if default == "NULL"
            # A column declared DEFAULT NULL, which has no default at all.
            field["Default"] = nil
          elsif !default.start_with?("'")
            # An expression rather than a value. A bare `(1 + 1)` is left alone,
            # which is what reading the table directly reports too.
            if /[a-zA-Z_]\w*\(/.match?(default) && !/\ACURRENT_TIMESTAMP/i.match?(default)
              field["Extra"] = "DEFAULT_GENERATED"
            end
          elsif !/\A(?:tiny|medium|long)?(?:text|blob)\b/.match?(field["Type"])
            # Text and blob defaults stay quoted; #new_column_from_field unquotes those.
            field["Default"] = default[1...-1].gsub("''", "'")
              .gsub(/\\(.)/) { MARIADB_DEFAULT_ESCAPES.fetch($1, "\\#{$1}") }
          end
        end

        def update_fields_for_mariadb(table_name, fields)
          has_function_default_candidate = fields.any? do |field|
            default = field["Default"]
            default&.match?(/[a-zA-Z_]\w*\(/) && !/\ACURRENT_TIMESTAMP/i.match?(default)
          end

          if has_function_default_candidate
            table_info = create_table_info(table_name)
            fields.each do |field|
              default = field["Default"]
              next unless default&.match?(/[a-zA-Z_]\w*\(/)
              next if /\ACURRENT_TIMESTAMP/i.match?(default)

              field_name = field["Field"]
              match = table_info&.match(/`#{field_name}` .+ DEFAULT ('|\d+|[A-z]+)/)
              if match && match[1].match?(/\A[A-z]/)
                field["Extra"] = "DEFAULT_GENERATED"
              end
            end
          end
        end

        def create_table_info(table_name) # :nodoc:
          query_one("SHOW CREATE TABLE #{quote_table_name(table_name)}")["Create Table"]
        end

        def arel_visitor
          Arel::Visitors::MySQL.new(self)
        end

        def build_statement_pool
          StatementPool.new(self.class.type_cast_config_to_integer(@config[:statement_limit]))
        end

        def mismatched_foreign_key_details(message:, sql:)
          foreign_key_pat =
            /Referencing column '(\w+)' and referenced/i =~ message ? $1 : '\w+'

          match = %r/
            (?:CREATE|ALTER)\s+TABLE\s*(?:`?\w+`?\.)?`?(?<table>\w+)`?.+?
            FOREIGN\s+KEY\s*\(`?(?<foreign_key>#{foreign_key_pat})`?\)\s*
            REFERENCES\s*(`?(?<target_table>\w+)`?)\s*\(`?(?<primary_key>\w+)`?\)
          /xmi.match(sql)

          options = {}

          if match
            options[:table] = match[:table]
            options[:foreign_key] = match[:foreign_key]
            options[:target_table] = match[:target_table]
            options[:primary_key] = match[:primary_key]
            options[:primary_key_column] = column_for(match[:target_table], match[:primary_key])
          end

          options
        end

        def mismatched_foreign_key(message, sql:, binds:, connection_pool:)
          options = {
            message: message,
            sql: sql,
            binds: binds,
            connection_pool: connection_pool
          }

          if sql
            options.update mismatched_foreign_key_details(message: message, sql: sql)
          else
            options[:query_parser] = ->(sql) { mismatched_foreign_key_details(message: message, sql: sql) }
          end

          MismatchedForeignKey.new(**options)
        end

        def version_string(full_version_string)
          if full_version_string && matches = full_version_string.match(/^(?:5\.5\.5-)?(\d+\.\d+\.\d+)/)
            matches[1]
          else
            raise DatabaseVersionError, "Unable to parse MySQL version from #{full_version_string.inspect}"
          end
        end

        def drop_table_sql(*table_names, if_exists: nil, force: nil, temporary: nil, **)
          temporary = " TEMPORARY" if temporary
          exists = " IF EXISTS" if if_exists
          quoted_table_names = table_names.map { |table_name| quote_table_name(table_name) }.join(", ")
          cascade = " CASCADE" if force == :cascade

          "DROP#{temporary} TABLE#{exists} #{quoted_table_names}#{cascade}"
        end
    end
  end
end
