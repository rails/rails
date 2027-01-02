# frozen_string_literal: true

require "monitor"
require "active_record/connection_adapters/sql_type_metadata"
require "active_record/connection_adapters/abstract/schema_dumper"
require "active_record/connection_adapters/abstract/schema_creation"
require "active_support/concurrency/null_lock"
require "active_support/concurrency/thread_monitor"
require "active_support/deadline"
require "arel/collectors/bind"
require "arel/collectors/composite"
require "arel/collectors/sql_string_with_binds"
require "arel/collectors/substitute_binds"

module ActiveRecord
  module ConnectionAdapters # :nodoc:
    # Active Record Abstract Adapter
    # ==============================
    #
    # Active Record supports multiple database systems. AbstractAdapter and
    # related classes form the abstraction layer which makes this possible.
    # An AbstractAdapter represents a connection to a database, and provides an
    # abstract interface for database-specific functionality such as establishing
    # a connection, escaping values, building the right SQL fragments for `:offset`
    # and `:limit` options, etc.
    #
    # All the concrete database adapters follow the interface laid down in this class.
    # [ActiveRecord::Base.lease_connection](rdoc-ref:ConnectionHandling#lease_connection) returns an AbstractAdapter object, which
    # you can use.
    #
    # Most of the methods in the adapter are useful during migrations. Most
    # notably, the instance methods provided by SchemaStatements are very useful.
    class AbstractAdapter
      ADAPTER_NAME = "Abstract"

      ##
      # :singleton-method: migration_strategy
      #
      # Allows configuration of migration strategy per adapter type.
      # When set on a specific adapter class (e.g., PostgreSQLAdapter),
      # all migrations using that adapter will use the specified strategy
      # instead of the global ActiveRecord.migration_strategy.
      #
      # ```
      # ActiveRecord::ConnectionAdapters::PostgreSQLAdapter.migration_strategy = CustomPostgresStrategy
      # ActiveRecord::ConnectionAdapters::Mysql2Adapter.migration_strategy = CustomMySQLStrategy
      # ```
      class_attribute :migration_strategy, instance_writer: false

      include ActiveSupport::Callbacks
      define_callbacks :checkout, :checkin

      include Quoting, DatabaseStatements, SchemaStatements
      include DatabaseLimits
      include QueryCache
      include Savepoints

      SIMPLE_INT = /\A\d+\z/
      COMMENT_REGEX = %r{(?:--.*\n)|/\*(?:[^*]|\*[^/])*\*/}

      attr_reader :pool
      attr_reader :visitor, :owner, :logger, :lock
      attr_reader :allow_preconnect # :nodoc:
      attr_accessor :pinned # :nodoc:
      alias :in_use? :owner

      def pool=(value)
        return if value.eql?(@pool)
        @schema_cache = nil
        @pool = value
      end

      def allow_preconnect=(value) # :nodoc:
        @lock.synchronize do
          @allow_preconnect = value
        end
      end

      def self.type_cast_config_to_integer(config)
        if config.is_a?(Integer)
          config
        elsif SIMPLE_INT.match?(config)
          config.to_i
        else
          config
        end
      end

      def self.type_cast_config_to_boolean(config)
        if config == "false"
          false
        else
          config
        end
      end

      def self.validate_default_timezone(config)
        case config
        when nil
        when "utc", "local"
          config.to_sym
        else
          raise ArgumentError, "default_timezone must be either 'utc' or 'local'"
        end
      end

      # The RactorConnectionHandler::AbstractProxyAdapter subclass standing in for this adapter's
      # connections on worker Ractors.
      def self.ractor_connection_proxy_class # :nodoc:
        raise ActiveRecordError, "#{name} does not support Ractor connections"
      end

      # Returns optimizer hints as [outer query hints, subquery hints].
      def self.partition_optimizer_hints(hints) # :nodoc:
        [hints, []]
      end

      def self.build_order_for_value_position(column, values, filter: true) # :nodoc:
        node = Arel::Nodes::Case.new
        values.each.with_index(1) do |value, order|
          if value.is_a?(Array)
            if value.include?(nil)
              node.when(column.in(value.compact).or(column.eq(nil))).then(order)
            else
              node.when(column.in(value)).then(order)
            end
          else
            node.when(column.eq(value)).then(order)
          end
        end

        node = node.else(values.length + 1) unless filter
        Arel::Nodes::Ascending.new(node)
      end

      def ractor_connection_profile # :nodoc:
        {
          proxy_class: self.class.ractor_connection_proxy_class,
          adapter_class: self.class,
          adapter_name: adapter_name,
          prepared_statements: @prepared_statements,
          table_definition_class: create_table_definition("__ractor_probe__").class,
          arel_visitor_class: @visitor.class,
          bind_params_length: bind_params_length,
          capabilities: ractor_connection_capabilities,
        }
      end

      def ractor_connection_capabilities # :nodoc:
        {
          supports_advisory_locks?: supports_advisory_locks?,
          supports_altering_enforced_check_constraints?: supports_altering_enforced_check_constraints?,
          supports_bulk_alter?: supports_bulk_alter?,
          supports_check_constraints?: supports_check_constraints?,
          supports_comments?: supports_comments?,
          supports_comments_in_create?: supports_comments_in_create?,
          supports_common_table_expressions?: supports_common_table_expressions?,
          supports_concurrent_connections?: supports_concurrent_connections?,
          supports_ddl_transactions?: supports_ddl_transactions?,
          supports_deferrable_constraints?: supports_deferrable_constraints?,
          supports_disabling_indexes?: supports_disabling_indexes?,
          supports_enforced_check_constraints?: supports_enforced_check_constraints?,
          supports_enforced_foreign_keys?: supports_enforced_foreign_keys?,
          supports_exclusion_constraints?: supports_exclusion_constraints?,
          supports_explain?: supports_explain?,
          supports_expression_index?: supports_expression_index?,
          supports_extensions?: supports_extensions?,
          supports_foreign_keys?: supports_foreign_keys?,
          supports_foreign_tables?: supports_foreign_tables?,
          supports_index_include?: supports_index_include?,
          supports_index_sort_order?: supports_index_sort_order?,
          supports_indexes_in_create?: supports_indexes_in_create?,
          supports_insert_conflict_target?: supports_insert_conflict_target?,
          supports_insert_on_duplicate_skip?: supports_insert_on_duplicate_skip?,
          supports_insert_on_duplicate_update?: supports_insert_on_duplicate_update?,
          supports_insert_returning?: supports_insert_returning?,
          supports_json?: supports_json?,
          supports_lazy_transactions?: supports_lazy_transactions?,
          supports_materialized_views?: supports_materialized_views?,
          supports_nulls_not_distinct?: supports_nulls_not_distinct?,
          supports_partial_index?: supports_partial_index?,
          supports_partitioned_indexes?: supports_partitioned_indexes?,
          supports_restart_db_transaction?: supports_restart_db_transaction?,
          supports_savepoints?: supports_savepoints?,
          supports_transaction_isolation?: supports_transaction_isolation?,
          supports_unique_constraints?: supports_unique_constraints?,
          supports_update_returning?: supports_update_returning?,
          supports_validate_constraints?: supports_validate_constraints?,
          supports_views?: supports_views?,
          supports_virtual_columns?: supports_virtual_columns?,
        }
      end

      DEFAULT_READ_QUERY = [:begin, :commit, :explain, :release, :rollback, :savepoint, :select, :with].freeze # :nodoc:
      private_constant :DEFAULT_READ_QUERY

      def self.build_read_query_regexp(*parts) # :nodoc:
        parts += DEFAULT_READ_QUERY
        parts = parts.map { |part| /#{part}/i }
        /\A(?:[(\s]|#{COMMENT_REGEX})*#{Regexp.union(*parts)}/
      end

      # Matches a data-modifying statement (`INSERT`, `UPDATE` or `DELETE`).
      # Used to spot writes hiding inside a common table expression, where the
      # outermost statement still looks like a read, e.g.
      # `WITH moved AS (DELETE FROM ...) SELECT ...`.
      DATA_MODIFYING_STATEMENT = /\b(?:insert|update|delete)\b/i # :nodoc:
      private_constant :DATA_MODIFYING_STATEMENT

      # Matches string literals, quoted identifiers and comments, so they can
      # be stripped before scanning SQL for keywords and statement separators.
      SQL_LITERAL_OR_COMMENT = %r{
        '(?:[^'\\]|\\.|'')*'   # single-quoted string
        | "(?:[^"]|"")*"       # double-quoted identifier
        | `(?:[^`]|``)*`       # backtick-quoted identifier
        | --[^\n]*             # line comment
        | /\*(?:[^*]|\*[^/])*\*/ # block comment
      }x # :nodoc:
      private_constant :SQL_LITERAL_OR_COMMENT

      # Matches a dollar-quoted string, e.g. `$$...$$` or `$tag$...$tag$`.
      DOLLAR_QUOTED_STRING = /\$\$.*?\$\$|\$(\w+)\$.*?\$\1\$/m # :nodoc:
      private_constant :DOLLAR_QUOTED_STRING

      # Returns true if +sql+ only reads data, i.e. it cannot modify data.
      #
      # Besides checking that the statement starts with a read keyword (see
      # +build_read_query_regexp+), this also rejects statements that hide a
      # write behind a read-looking first keyword: data-modifying common table
      # expressions (`WITH moved AS (DELETE FROM ...) SELECT ...`) and multiple
      # statements (`SELECT 1; DELETE FROM ...`).
      #
      # String literals, quoted identifiers and comments are stripped before
      # scanning, so keywords and semicolons inside them are not mistaken
      # for SQL.
      def self.read_query?(sql, read_query_regexp) # :nodoc:
        statements = split_statements(sql)

        statement = statements.first
        return false unless statement && read_query_regexp.match?(statement)

        # Hide literals and comments from the keyword scan below.
        cleaned_statement = statement.gsub(DOLLAR_QUOTED_STRING, " ").gsub(SQL_LITERAL_OR_COMMENT, " ")

        # A data-modifying CTE puts a write inside the statement while the
        # outermost keyword is still a read: `WITH moved AS (DELETE ...) SELECT ...`.
        return false if cleaned_statement.match?(DATA_MODIFYING_STATEMENT)

        # Anything after the first statement is executed too.
        statements.size == 1
      end

      # Splits +sql+ into the statements the database would execute, ignoring
      # semicolons inside string literals, quoted identifiers and comments.
      # Empty statements are dropped.
      def self.split_statements(sql) # :nodoc:
        placeholders = []
        masked_sql = sql.gsub(DOLLAR_QUOTED_STRING, "")

        # A printable placeholder: String#strip also removes NUL bytes, which
        # would corrupt the placeholder of a leading comment.
        masked_sql = masked_sql.gsub(SQL_LITERAL_OR_COMMENT) do |literal|
          placeholders << literal
          "\u0001#{placeholders.size - 1}\u0001"
        end

        masked_sql.split(";").filter_map do |statement|
          statement = statement.lstrip
          # Don't strip the end: a trailing newline ends a `--` comment, and
          # removing it would swallow the rest of the statement.
          next if statement.strip.empty?

          statement.gsub(/\u0001(\d+)\u0001/) { placeholders[$1.to_i] }
        end
      end

      def self.find_cmd(commands) # :nodoc:
        commands = Array(commands)

        # Keep trailing empty PATH entries, which refer to the current directory on Unix.
        dirs_on_path = ENV["PATH"].to_s.split(File::PATH_SEPARATOR, -1)
        unless (ext = RbConfig::CONFIG["EXEEXT"]).empty?
          commands = commands.map { |cmd| "#{cmd}#{ext}" }
        end

        commands.each do |cmd|
          dirs_on_path.each do |path|
            full_path_command = File.join(path.empty? ? "." : path, cmd)
            begin
              stat = File.stat(full_path_command)
            rescue SystemCallError
            else
              return full_path_command if stat.file? && stat.executable?
            end
          end
        end

        nil
      end

      # Replaces the current process with the first of `commands` that is found
      # on the `PATH`, run with `args`. When a block is given, it is called with
      # the path of the command that was found and returns the arguments instead.
      def self.find_cmd_and_exec(commands, *args) # :doc:
        if full_path_command = find_cmd(commands)
          args = yield(full_path_command) if block_given?
          exec full_path_command, *args
        else
          commands = Array(commands).map { |cmd| "#{cmd}#{RbConfig::CONFIG["EXEEXT"]}" }
          abort("Couldn't find database client: #{commands.join(', ')}. Check your $PATH and try again.")
        end
      end

      # Opens a database console session.
      def self.dbconsole(config, options = {})
        raise NotImplementedError.new("#{self} should define `dbconsole` that accepts a db config and options to implement connecting to the db console")
      end

      def initialize(config_or_deprecated_connection, deprecated_logger = nil, deprecated_connection_options = nil, deprecated_config = nil) # :nodoc:
        super()

        @raw_connection = nil
        @unconfigured_connection = nil
        @connected_since = nil
        @thrown_away = false

        if config_or_deprecated_connection.is_a?(Hash)
          @config = config_or_deprecated_connection.symbolize_keys
          @logger = ActiveRecord::Base.logger

          if deprecated_logger || deprecated_connection_options || deprecated_config
            raise ArgumentError, "when initializing an Active Record adapter with a config hash, that should be the only argument"
          end
        else
          # Soft-deprecated for now; we'll probably warn in future.

          @unconfigured_connection = config_or_deprecated_connection
          @connected_since = Process.clock_gettime(Process::CLOCK_MONOTONIC)
          @logger = deprecated_logger || ActiveRecord::Base.logger
          if deprecated_config
            @config = (deprecated_config || {}).symbolize_keys
            @connection_parameters = deprecated_connection_options
          else
            @config = (deprecated_connection_options || {}).symbolize_keys
            @connection_parameters = nil
          end
        end

        @owner = nil
        @pinned = false
        @pool = ActiveRecord::ConnectionAdapters::NullPool.new
        @idle_since = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        @allow_preconnect = false
        @visitor = arel_visitor
        @statements = build_statement_pool
        self.lock_thread = nil

        @prepared_statements = !ActiveRecord.disable_prepared_statements && self.class.type_cast_config_to_boolean(
          @config.fetch(:prepared_statements) { default_prepared_statements }
        )

        if @statements && @prepared_statements && @config[:statement_limit] && @config[:statement_limit].to_i < 1
          raise ArgumentError, "`statement_limit` must be greater than 0. To disable prepared statements, set `prepared_statements: false` in your database configuration."
        end

        @advisory_locks_enabled = self.class.type_cast_config_to_boolean(
          @config.fetch(:advisory_locks, true)
        )

        @sql_notifications = self.class.type_cast_config_to_boolean(
          @config.fetch(:sql_notifications, true)
        )
        @silencing_context = nil

        @default_timezone = self.class.validate_default_timezone(@config[:default_timezone])

        @raw_connection_dirty = false
        @last_activity = nil
        @verified = false
        @needs_reconnect = false
        @configuring_connection = false
        @proxied = false
        @unfinalized_intents = []

        @pool_jitter = rand * max_jitter
      end

      def inspect # :nodoc:
        name_field = " name=#{pool.db_config.name.inspect}" unless pool.db_config.name == "primary"
        shard_field = " shard=#{shard.inspect}" unless shard == :default

        "#<#{self.class.name}:#{'%#016x' % (object_id << 1)} env_name=#{pool.db_config.env_name.inspect}#{name_field} role=#{role.inspect}#{shard_field}>"
      end

      def lock_thread=(lock_thread) # :nodoc:
        @lock =
        case lock_thread
        when Thread
          ActiveSupport::Concurrency::ThreadMonitor.new
        when Fiber
          ::Monitor.new
        when false
          ActiveSupport::Concurrency::NullLock
        else
          ConcurrentUseCheck.new(self)
        end
      end

      # The lock of a connection that is not pinned with a lock. It does not
      # lock: a connection must only be used by the thread or fiber that has it
      # checked out. It raises when another one uses the connection while its
      # owner is using it, instead of letting their queries and transaction
      # state interleave.
      #
      # Only the owner is tracked: a thread that just checked the connection
      # in may still be inside while the next owner uses it.
      class ConcurrentUseCheck # :nodoc:
        EXCEPTION_NEVER = { Exception => :never }.freeze
        private_constant :EXCEPTION_NEVER

        def initialize(connection)
          @connection = connection
          @inside = nil
        end

        def synchronize
          context = ActiveSupport::IsolatedExecutionState.context
          owner = @connection.owner

          if owner.equal?(context)
            return yield if @inside.equal?(context)

            begin
              @inside = context
              yield
            ensure
              begin
                @inside = nil if @inside.equal?(context)
              rescue Exception
                Thread.handle_interrupt(EXCEPTION_NEVER) do
                  @inside = nil if @inside.equal?(context)
                end
                raise
              end
            end
          elsif owner && @inside.equal?(owner) && owner.alive?
            raise ActiveRecordError, "#{context.inspect} used #{@connection.inspect} while #{owner.inspect}, " \
              "which has it checked out, was using it. A connection must only be used by the thread or fiber " \
              "that checked it out: look for a reference to it kept after it was checked in."
          else
            yield
          end
        end
      end

      MAX_JITTER = 0.0..1.0 # :nodoc:
      def max_jitter
        (@config[:pool_jitter] || 0.2).to_f.clamp(MAX_JITTER)
      end

      def replica?
        @config[:replica] || false
      end

      def connection_retries
        (@config[:connection_retries] || 1).to_i
      end

      def verify_timeout
        (@config[:verify_timeout] || 2).to_i
      end

      def retry_deadline
        if @config[:retry_deadline]
          @config[:retry_deadline].to_f
        else
          nil
        end
      end

      def default_timezone
        @default_timezone || ActiveRecord.default_timezone
      end

      # Determines whether writes are currently being prevented.
      #
      # Returns `true` if the connection is a replica or returns
      # the value of `current_preventing_writes`.
      #
      #: () -> bool
      def preventing_writes?
        return true if read_only?
        return false if connection_descriptor.nil?

        connection_descriptor.current_preventing_writes
      end

      # Whether this connection is supposed to be read-only: a replica, or a
      # connection configuration marked `read_only`.
      #
      # A read-only connection never turns write prevention off, not even
      # inside `while_preventing_writes(false)`: it has no other connection to
      # fall back on.
      def read_only?
        replica? || @config[:read_only] == true
      end

      def prepared_statements?
        @prepared_statements && !prepared_statements_disabled_cache.include?(object_id)
      end
      alias :prepared_statements :prepared_statements?

      def prepared_statements_disabled_cache # :nodoc:
        ActiveSupport::IsolatedExecutionState[:active_record_prepared_statements_disabled_cache] ||= Set.new
      end

      def sql_notifications?
        @sql_notifications && !silencing_transaction?
      end

      # A query picks its instrumenter before taking the lock, so silence only this thread.
      def silencing_transaction? # :nodoc:
        !@silencing_context.nil? && @silencing_context.equal?(ActiveSupport::IsolatedExecutionState.context)
      end

      def without_sql_notifications # :nodoc:
        previous, @silencing_context = @silencing_context, ActiveSupport::IsolatedExecutionState.context
        yield
      ensure
        @silencing_context = previous
      end

      class Version
        include Comparable

        attr_reader :full_version_string

        #: (String, ?String?) -> void
        def initialize(version_string, full_version_string = nil)
          @version = version_string.split(".").map(&:to_i)
          @full_version_string = full_version_string
        end

        def <=>(version_string)
          @version <=> version_string.split(".").map(&:to_i)
        end

        def to_s
          @version.join(".")
        end
      end

      def valid_type?(type) # :nodoc:
        self.class.valid_type?(type)
      end

      def native_database_types # :nodoc:
        self.class.native_database_types
      end

      # this method must only be called while holding connection pool's mutex
      #
      #: () -> void
      def lease
        if in_use?
          msg = +"Cannot lease connection, "
          if @owner == ActiveSupport::IsolatedExecutionState.context
            msg << "it is already leased by the current thread."
          else
            msg << "it is already in use by a different thread: #{@owner}. " \
                   "Current thread: #{ActiveSupport::IsolatedExecutionState.context}."
          end
          raise ActiveRecordError, msg
        end

        @owner = ActiveSupport::IsolatedExecutionState.context
      end

      # Whether the current thread uses this connection while another thread
      # has it pinned, as server threads do in transactional system tests.
      def borrowed? # :nodoc:
        @pinned && @owner != ActiveSupport::IsolatedExecutionState.context
      end

      def connection_descriptor # :nodoc:
        @pool.connection_descriptor
      end

      # The role (e.g. `:writing`) for the current connection. In a
      # non-multi role application, `:writing` is returned.
      #
      #: () -> Symbol
      def role
        @pool.role
      end

      # The shard (e.g. `:default`) for the current connection. In
      # a non-sharded application, `:default` is returned.
      #
      #: () -> (Symbol | Integer)
      def shard
        @pool.shard
      end

      def schema_cache
        @pool.schema_cache || (@schema_cache ||= BoundSchemaReflection.for_lone_connection(@pool.schema_reflection, self))
      end

      def pool_jitter(duration)
        duration * (1.0 - @pool_jitter)
      end

      # this method must only be called while holding connection pool's mutex
      def expire(update_idle = true) # :nodoc:
        if in_use?
          if @owner != ActiveSupport::IsolatedExecutionState.context
            raise ActiveRecordError, "Cannot expire connection, " \
              "it is owned by a different thread: #{@owner}. " \
              "Current thread: #{ActiveSupport::IsolatedExecutionState.context}."
          end

          finalize_remaining_intents

          _run_checkin_callbacks do
            @idle_since = Process.clock_gettime(Process::CLOCK_MONOTONIC) if update_idle
            @owner = nil
            enable_lazy_transactions!
            unset_query_cache!
          end
        else
          raise ActiveRecordError, "Cannot expire connection, it is not currently leased."
        end
      end

      # this method must only be called while holding connection pool's mutex (and a desire for segfaults)
      def steal! # :nodoc:
        if in_use?
          if @owner != ActiveSupport::IsolatedExecutionState.context
            pool.send :remove_connection_from_thread_cache, self, @owner

            @owner = ActiveSupport::IsolatedExecutionState.context
          end
          @proxied = false
        else
          raise ActiveRecordError, "Cannot steal connection, it is not currently leased."
        end
      end

      # Seconds since this connection was returned to the pool
      def seconds_idle # :nodoc:
        return 0 if in_use?
        Process.clock_gettime(Process::CLOCK_MONOTONIC) - @idle_since
      end

      # Seconds since this connection last communicated with the server
      def seconds_since_last_activity # :nodoc:
        if @raw_connection && @last_activity
          Process.clock_gettime(Process::CLOCK_MONOTONIC) - @last_activity
        end
      end

      # When true, this connection is the backend of a ractor proxy connection
      attr_writer :proxied # :nodoc:

      def proxied? # :nodoc:
        @proxied
      end

      # Seconds since this connection was established. nil if not
      # connected; infinity if the connection has been explicitly
      # retired.
      def connection_age # :nodoc:
        if @raw_connection && @connected_since
          Process.clock_gettime(Process::CLOCK_MONOTONIC) - @connected_since
        end
      end

      # Mark the connection as needing to be retired, as if the age has
      # exceeded the maximum allowed.
      def force_retirement # :nodoc:
        @connected_since &&= -Float::INFINITY
      end

      def unprepared_statement
        cache = prepared_statements_disabled_cache.add?(object_id) if @prepared_statements
        yield
      ensure
        cache&.delete(object_id)
      end

      # Returns the human-readable name of the adapter. Use mixed case - one
      # can always use downcase if needed.
      #
      #: () -> String
      def adapter_name
        self.class::ADAPTER_NAME
      end

      # Does the database for this adapter exist?
      #
      #: (Hash[String | Symbol, top]) -> bool
      def self.database_exists?(config)
        new(config).database_exists?
      end

      #: () -> bool
      def database_exists?
        connect!
        true
      rescue ActiveRecord::NoDatabaseError
        false
      end

      # Does this adapter support DDL rollbacks in transactions? That is, would
      # CREATE TABLE or ALTER TABLE get rolled back by a transaction?
      #
      #: () -> bool
      def supports_ddl_transactions?
        false
      end

      #: () -> bool
      def supports_bulk_alter?
        false
      end

      # Does this adapter support savepoints?
      #
      #: () -> bool
      def supports_savepoints?
        false
      end

      # Do TransactionRollbackErrors on savepoints affect the parent
      # transaction?
      #
      #: () -> bool
      def savepoint_errors_invalidate_transactions?
        false
      end

      #: () -> bool
      def supports_restart_db_transaction?
        false
      end

      # Does this adapter support application-enforced advisory locking?
      #
      #: () -> bool
      def supports_advisory_locks?
        false
      end

      # Should primary key values be selected from their corresponding
      # sequence before the insert statement? If `true`, next_sequence_value
      # is called before each insert to set the record's primary key.
      #
      #: (?String?) -> bool
      def prefetch_primary_key?(table_name = nil)
        false
      end

      #: () -> bool
      def supports_partitioned_indexes?
        false
      end

      # Does this adapter support index sort order?
      #
      #: () -> bool
      def supports_index_sort_order?
        false
      end

      # Does this adapter support partial indices?
      #
      #: () -> bool
      def supports_partial_index?
        false
      end

      # Does this adapter support including non-key columns?
      #
      #: () -> bool
      def supports_index_include?
        false
      end

      # Does this adapter support expression indices?
      #
      #: () -> bool
      def supports_expression_index?
        false
      end

      # Does this adapter support explain?
      #
      #: () -> bool
      def supports_explain?
        false
      end

      # Does this adapter support setting the isolation level for a transaction?
      #
      #: () -> bool
      def supports_transaction_isolation?
        false
      end

      # Does this adapter support database extensions?
      #
      #: () -> bool
      def supports_extensions?
        false
      end

      # Does this adapter support creating indexes in the same statement as
      # creating the table?
      #
      #: () -> bool
      def supports_indexes_in_create?
        false
      end

      # Does this adapter support creating foreign key constraints?
      #
      #: () -> bool
      def supports_foreign_keys?
        false
      end

      # Does this adapter support creating invalid constraints?
      #
      #: () -> bool
      def supports_validate_constraints?
        false
      end

      # Does this adapter support creating deferrable constraints?
      #
      #: () -> bool
      def supports_deferrable_constraints?
        false
      end

      # Does this adapter support NOT ENFORCED foreign key constraints?
      #
      #: () -> bool
      def supports_enforced_foreign_keys?
        false
      end

      # Does this adapter support NOT ENFORCED check constraints?
      #
      #: () -> bool
      def supports_enforced_check_constraints?
        false
      end

      # Does this adapter support changing an existing check constraint between
      # ENFORCED and NOT ENFORCED?
      #
      #: () -> bool
      def supports_altering_enforced_check_constraints?
        false
      end

      # Does this adapter support creating check constraints?
      #
      #: () -> bool
      def supports_check_constraints?
        false
      end

      # Does this adapter support creating exclusion constraints?
      #
      #: () -> bool
      def supports_exclusion_constraints?
        false
      end

      # Does this adapter support creating unique constraints?
      #
      #: () -> bool
      def supports_unique_constraints?
        false
      end

      # Does this adapter support views?
      #
      #: () -> bool
      def supports_views?
        false
      end

      # Does this adapter support materialized views?
      #
      #: () -> bool
      def supports_materialized_views?
        false
      end

      def supports_datetime_with_precision?
        true
      end
      deprecate :supports_datetime_with_precision?, deprecator: ActiveRecord.deprecator

      # Does this adapter support JSON data type?
      #
      #: () -> bool
      def supports_json?
        false
      end

      # Does this adapter support metadata comments on database objects (tables, columns, indexes)?
      #
      #: () -> bool
      def supports_comments?
        false
      end

      # Can comments for tables, columns, and indexes be specified in create/alter table statements?
      #
      #: () -> bool
      def supports_comments_in_create?
        false
      end

      # Does this adapter support virtual columns?
      #
      #: () -> bool
      def supports_virtual_columns?
        false
      end

      # Does this adapter support foreign/external tables?
      #
      #: () -> bool
      def supports_foreign_tables?
        false
      end

      # Does this adapter support optimizer hints?
      #
      #: () -> bool
      def supports_optimizer_hints?
        false
      end

      #: () -> bool
      def supports_common_table_expressions?
        false
      end

      # Does this adapter support window functions, such as +ROW_NUMBER()+?
      #
      #: () -> bool
      def supports_window_functions?
        false
      end

      # Does this adapter support +LATERAL+ subqueries in +JOIN+ clauses?
      #
      #: () -> bool
      def supports_lateral_joins?
        false
      end

      # Does the database read all of the rows of the joins nested in an outer
      # join, even if only a few of them are looked for?
      def materializes_nested_joins? # :nodoc:
        false
      end

      # Can this adapter write an Arel::Nodes::ValuesTable, a table of literal
      # rows for a query to join against?
      #
      #: () -> bool
      def supports_values_table? # :nodoc:
        false
      end

      #: () -> bool
      def supports_lazy_transactions?
        false
      end

      #: () -> bool
      def supports_insert_returning?
        false
      end

      #: () -> bool
      def supports_update_returning?
        false
      end

      #: () -> bool
      def supports_insert_on_duplicate_skip?
        false
      end

      #: () -> bool
      def supports_insert_on_duplicate_update?
        false
      end

      #: () -> bool
      def supports_insert_conflict_target?
        false
      end

      #: () -> bool
      def supports_concurrent_connections?
        true
      end

      #: () -> bool
      def supports_nulls_not_distinct?
        false
      end

      #: () -> bool
      def supports_disabling_indexes?
        false
      end

      # Whether `(a, b) > (x, y)` reads an index on `(a, b)` from `(x, y)`.
      def supports_row_value_comparison? # :nodoc:
        false
      end

      # Whether row value comparisons plan better as `a >= x AND (a, b) > (x, y)`.
      def row_value_comparison_needs_leading_bound? # :nodoc:
        false
      end

      def return_value_after_insert?(column) # :nodoc:
        column.auto_populated_on_insert?
      end

      def return_value_after_update?(column)
        column.auto_populated_on_update?
      end

      def async_enabled? # :nodoc:
        supports_concurrent_connections? &&
          !ActiveRecord.async_query_executor.nil? && !pool.async_executor.nil?
      end

      # This is meant to be implemented by the adapters that support extensions
      def disable_extension(name, **)
      end

      # This is meant to be implemented by the adapters that support extensions
      def enable_extension(name, **)
      end

      # This is meant to be implemented by the adapters that support custom enum types
      def create_enum(...) # :nodoc:
      end

      # This is meant to be implemented by the adapters that support custom enum types
      def drop_enum(...) # :nodoc:
      end

      # This is meant to be implemented by the adapters that support custom enum types
      def rename_enum(...) # :nodoc:
      end

      # This is meant to be implemented by the adapters that support custom enum types
      def add_enum_value(...) # :nodoc:
      end

      # This is meant to be implemented by the adapters that support custom enum types
      def rename_enum_value(...) # :nodoc:
      end

      # This is meant to be implemented by the adapters that support virtual tables
      def create_virtual_table(*) # :nodoc:
      end

      # This is meant to be implemented by the adapters that support virtual tables
      def drop_virtual_table(*) # :nodoc:
      end

      # Lock used to read an existing record after a duplicate INSERT in a transaction.
      def create_or_find_by_lock # :nodoc:
        true
      end

      def advisory_locks_enabled? # :nodoc:
        supports_advisory_locks? && @advisory_locks_enabled
      end

      # This is meant to be implemented by the adapters that support advisory
      # locks
      #
      # Return true if we got the lock, otherwise false
      def get_advisory_lock(lock_id) # :nodoc:
      end

      # This is meant to be implemented by the adapters that support advisory
      # locks.
      #
      # Return true if we released the lock, otherwise false
      def release_advisory_lock(lock_id) # :nodoc:
      end

      # A list of extensions, to be filled in by adapters that support them.
      #
      #: () -> Array[String]
      def extensions
        []
      end

      # A list of index algorithms, to be filled by adapters that support them.
      #
      #: () -> Hash[Symbol, String]
      def index_algorithms
        {}
      end

      # REFERENTIAL INTEGRITY ====================================

      # Override to turn off referential integrity while executing `&block`.
      def disable_referential_integrity
        yield
      end

      # Override to check all foreign key constraints in a database.
      # The adapter should raise a `ActiveRecord::StatementInvalid` if foreign key
      # constraints are not met.
      #
      #: () -> void
      def check_all_foreign_keys_valid!
      end

      # CONNECTION MANAGEMENT ====================================

      # Checks whether the connection to the database was established. This doesn't
      # include checking whether the database is actually capable of responding, i.e.
      # whether the connection is stale.
      #
      #: () -> bool
      def connected?
        !@raw_connection.nil?
      end

      # Checks whether the connection to the database is still active. This includes
      # checking whether the database is actually capable of responding, i.e. whether
      # the connection isn't stale.
      def active?
      end

      # Disconnects from the database if already connected, and establishes a new
      # connection with the database. Implementors should define private #reconnect
      # instead.
      def reconnect!(restore_transactions: false)
        budget = build_retry_budget(allow_retry: true, reconnectable: false)

        @lock.synchronize do
          if @thrown_away
            # The pool no longer has this connection, so nothing would ever
            # close a new one.
            raise ConnectionNotEstablished.new("Cannot reconnect a connection that was thrown away", connection_pool: @pool)
          end

          if restore_transactions && !transaction_manager.restorable?
            # The open transaction already sent queries, so a new connection
            # cannot bring it back, and returning without it would let the
            # rest of the block run outside any transaction. Leave the
            # connection and the transactions as they are: the block's
            # rollback deals with them, as after a failed query.
            @verified = false
            raise ConnectionFailed.new(
              "Cannot reconnect inside a transaction that already sent queries: " \
              "it cannot be restored on a new connection. Roll it back first.",
              connection_pool: @pool
            )
          end

          keep_transactions_on_failure(restore_transactions) do
            attempt_configure_connection do
              @allow_preconnect = false

              reconnect
              @needs_reconnect = false

              enable_lazy_transactions!
              @raw_connection_dirty = false
              @last_activity = @connected_since = Process.clock_gettime(Process::CLOCK_MONOTONIC)
              @verified = true
              @allow_preconnect = true

              reset_transaction(restore: restore_transactions) do
                clear_cache!(new_connection: true)
                configure_connection
              end
            rescue => original_exception
              translated_exception = translate_exception_class(original_exception, nil, nil)

              # A start_transaction.active_record subscriber of the restore
              # can write before it fails: a retry would return without the
              # transactions, so raise and keep them.
              restorable = !restore_transactions || transaction_manager.restorable?

              if restorable && retryable_connection_error?(translated_exception) && budget.consume
                backoff(budget)
                retry
              end

              raise translated_exception
            end
          end
        end
      end

      # Disconnects from the database if already connected. Otherwise, this
      # method does nothing.
      #
      #: () -> void
      def disconnect!
        @lock.synchronize do
          clear_cache!(new_connection: true)
          reset_transaction
          @raw_connection_dirty = false
          @connected_since = nil
          @last_activity = nil
          @verified = false
          @needs_reconnect = false
        end
      end

      # Immediately forget this connection ever existed. Unlike disconnect!,
      # this will not communicate with the server.
      #
      # After calling this method, the behavior of all other methods becomes
      # undefined. This is called internally just before a forked process gets
      # rid of a connection that belonged to its parent.
      #
      #: () -> void
      def discard!
        # This should be overridden by concrete adapters.
      end

      # Reset the state of this connection, directing the DBMS to clear
      # transactions and other connection-related server-side state. Usually a
      # database-dependent operation.
      #
      # If a database driver or protocol does not support such a feature,
      # implementors may alias this to #reconnect!. Otherwise, implementors
      # should call super immediately after resetting the connection (and while
      # still holding @lock).
      #
      #: () -> void
      def reset!
        attempt_configure_connection do
          clear_cache!(new_connection: true)
          reset_transaction
          configure_connection
        end
      end

      # Whether the server may still be running a query this connection sent
      # and gave up on.
      def query_in_progress? # :nodoc:
        false
      end

      # Removes the connection from the pool and disconnect it.
      #
      #: () -> void
      def throw_away!
        # An interrupt between these steps would leave a connection no pool
        # has, connected, or one the pool has that refuses to reconnect.
        Thread.handle_interrupt(Object => :never) do
          pool.remove self
          # The pool keeps its pinned connection, and a connection without a
          # pool belongs to its caller: both connect again.
          @thrown_away = true unless pinned || pool.is_a?(NullPool)
          disconnect!
        end
      end

      # Clear any caching the database adapter may be doing.
      def clear_cache!(new_connection: false)
        if @statements
          @lock.synchronize do
            if new_connection
              @statements.reset
            else
              @statements.clear
            end
          end
        end
      end

      # Returns `true` if its required to reload the connection between requests for development mode.
      #
      #: () -> bool
      def requires_reloading?
        false
      end

      def verify
        return if @verified
        return if (last_activity = seconds_since_last_activity) && last_activity < verify_timeout
        # A transaction that already sent queries cannot be restored, so there
        # is nothing to repair here: its next query raises, as on any
        # connection lost inside such a transaction.
        return unless transaction_manager.restorable?
        verify!
      end

      # Checks whether the connection to the database is still active (i.e. not stale).
      # This is done under the hood by calling #active?. If the connection
      # is no longer active, then this method will reconnect to the database.
      #
      #: () -> void
      def verify!
        if @needs_reconnect || !active?
          @lock.synchronize do
            if @unconfigured_connection
              attempt_configure_connection do
                @raw_connection = @unconfigured_connection
                @unconfigured_connection = nil
                @needs_reconnect = false
                configure_connection
                @last_activity = Process.clock_gettime(Process::CLOCK_MONOTONIC)
                @verified = true
                @allow_preconnect = true
              end
              return
            end

            # An active? past the deadline discards the connection and its transactions.
            transaction_manager.raise_if_aborted unless connected?

            reconnect!(restore_transactions: true)
            # A start_transaction.active_record subscriber of the restore can
            # lose the connection and rescue the error. Leave the connection
            # unverified, so the next commit reconnects while its transaction
            # is still on the stack.
            return if @needs_reconnect

            # One that exceeds the deadline discards the connection instead.
            unless connected?
              transaction_manager.raise_if_aborted
              raise ConnectionNotEstablished.new("The connection was discarded while restoring transactions", connection_pool: @pool)
            end
          end
        end

        @last_activity = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        @verified = true
      end

      def connect!
        verify!
        self
      end

      def clean! # :nodoc:
        _run_checkout_callbacks do
          @raw_connection_dirty = false
          @verified = nil
        end
        self
      end

      def verified? # :nodoc:
        @verified
      end

      def needs_reconnect? # :nodoc:
        @needs_reconnect
      end

      # Provides access to the underlying database driver for this adapter. For
      # example, this method returns a Mysql2::Client object in case of Mysql2Adapter,
      # and a PG::Connection object in case of PostgreSQLAdapter.
      #
      # This is useful for when you need to call a proprietary method such as
      # PostgreSQL's lo_* methods.
      #
      # Active Record cannot track if the database is getting modified using
      # this client. If that is the case, generally you'll want to invalidate
      # the query cache using `ActiveRecord::Base.clear_query_cache`.
      #
      #: () -> top
      def raw_connection
        with_raw_connection do |conn|
          disable_lazy_transactions!
          @raw_connection_dirty = true
          conn
        end
      end

      def case_sensitive_comparison(attribute, value) # :nodoc:
        attribute.eq(value)
      end

      def case_insensitive_comparison(attribute, value) # :nodoc:
        column = column_for_attribute(attribute)

        if can_perform_case_insensitive_comparison_for?(column)
          attribute.lower.eq(attribute.relation.lower(value))
        else
          attribute.eq(value)
        end
      end

      def can_perform_case_insensitive_comparison_for?(column)
        true
      end
      private :can_perform_case_insensitive_comparison_for?

      # Check the connection back in to the connection pool
      #
      #: () -> void
      def close
        pool.checkin self
      end

      def default_index_type?(index) # :nodoc:
        index.using.nil?
      end

      # Called by ActiveRecord::InsertAll,
      # Passed an instance of ActiveRecord::InsertAll::Builder,
      # This method implements standard bulk inserts for all databases, but
      # should be overridden by adapters to implement common features with
      # non-standard syntax like handling duplicates or returning values.
      def build_insert_sql(insert) # :nodoc:
        if insert.skip_duplicates? || insert.update_duplicates?
          raise NotImplementedError, "#{self.class} should define `build_insert_sql` to implement adapter-specific logic for handling duplicates during INSERT"
        end

        "INSERT #{insert.into} #{insert.values_list}"
      end

      def get_database_version # :nodoc:
      end

      def database_version # :nodoc:
        pool.server_version(self)
      end

      def check_version # :nodoc:
      end

      # Returns the version identifier of the schema currently available in
      # the database. This is generally equal to the number of the highest-
      # numbered migration that has been executed, or 0 if no schema
      # information is present / the database is empty.
      #
      #: () -> Integer?
      def schema_version
        pool.migration_context.current_version
      end

      class << self
        def register_class_with_precision(mapping, key, klass, **kwargs) # :nodoc:
          mapping.register_type(key) do |*args|
            precision = extract_precision(args.last)
            klass.new(precision: precision, **kwargs).freeze
          end
        end

        def extended_type_map(default_timezone:) # :nodoc:
          Type::TypeMap.new(self::TYPE_MAP).tap do |m|
            register_class_with_precision m, %r(\A[^\(]*time)i, Type::Time, timezone: default_timezone
            register_class_with_precision m, %r(\A[^\(]*datetime)i, Type::DateTime, timezone: default_timezone
            m.alias_type %r(\A[^\(]*timestamp)i, "datetime"
          end
        end

        def valid_type?(type) # :nodoc:
          !native_database_types[type].nil?
        end

        private
          def initialize_type_map(m)
            register_class_with_limit m, %r(boolean)i,       Type::Boolean
            register_class_with_limit m, %r(char)i,          Type::String
            register_class_with_limit m, %r(binary)i,        Type::Binary
            register_class_with_limit m, %r(text)i,          Type::Text
            register_class_with_precision m, %r(date)i,      Type::Date
            register_class_with_precision m, %r(time)i,      Type::Time
            register_class_with_precision m, %r(datetime)i,  Type::DateTime
            register_class_with_limit m, %r(float)i,         Type::Float
            register_class_with_limit m, %r(int)i,           Type::Integer

            m.alias_type %r(blob)i,      "binary"
            m.alias_type %r(clob)i,      "text"
            m.alias_type %r(timestamp)i, "datetime"
            m.alias_type %r(numeric)i,   "decimal"
            m.alias_type %r(number)i,    "decimal"
            m.alias_type %r(double)i,    "float"

            m.register_type %r(^json)i, Type::Json.new.freeze

            m.register_type(%r(decimal)i) do |sql_type|
              scale = extract_scale(sql_type)
              precision = extract_precision(sql_type)

              if scale == 0
                # FIXME: Remove this class as well
                Type::DecimalWithoutScale.new(precision: precision).freeze
              else
                Type::Decimal.new(precision: precision, scale: scale).freeze
              end
            end
          end

          def register_class_with_limit(mapping, key, klass)
            mapping.register_type(key) do |*args|
              limit = extract_limit(args.last)
              klass.new(limit: limit).freeze
            end
          end

          def extract_scale(sql_type)
            case sql_type
            when /\((\d+)\)/ then 0
            when /\((\d+)(,(\d+))\)/ then $3.to_i
            end
          end

          def extract_precision(sql_type)
            $1.to_i if sql_type =~ /\((\d+)(,\d+)?\)/
          end

          def extract_limit(sql_type)
            $1.to_i if sql_type =~ /\((.*)\)/
          end
      end

      TYPE_MAP = Type::TypeMap.new.tap { |m| initialize_type_map(m) }
      EXTENDED_TYPE_MAPS = Concurrent::Map.new

      def retryable_failure?(exception, budget) # :nodoc:
        budget&.available? &&
          (retryable_query_error?(exception) ||
            (budget.reconnectable? && retryable_connection_error?(exception)))
      end

      # Consume from `budget` if `exception` warrants another attempt. Query retries
      # back off here; connection retries consume the reconnect allowance and rely
      # on the caller to ensure connection readiness before executing again.
      def attempt_retry(exception, budget) # :nodoc:
        return false unless retryable_failure?(exception, budget) && budget.consume

        if retryable_query_error?(exception)
          backoff(budget)
        else
          budget.reconnect_consumed!
        end

        true
      end

      def abandon_connection(error) # :nodoc:
        @lock.synchronize do
          # A deadline is like a timeout, we can't reasonably ensure the
          # connection was left in a clean state, so we disconnect!
          transactions = @transaction_manager
          begin
            disconnect!
          ensure
            # Keep the abandoned transactions so their next query raises rather than autocommits,
            # even if an interrupt arrives once disconnect! replaced them. Only a line hook
            # (a TracePoint) could interrupt this assignment itself.
            @transaction_manager = transactions
          end
          # Only once the connection is closed: invalidated transactions send no ROLLBACK,
          # so an interrupt before the close would leave one open on the server.
          transactions.abandon!(error)
        end
      end

      def downgrade_connection_after_error(exception) # :nodoc:
        if exception.is_a?(ActiveRecord::DeadlineExceededError)
          abandon_connection(exception)
        elsif !retryable_query_error?(exception)
          # Barring a known-retryable error inside the query (regardless of
          # whether we were in a _position_ to retry it), we should infer that
          # there's likely a real problem with the connection.
          @last_activity = nil
          @verified = false

          if retryable_connection_error?(exception)
            @needs_reconnect = true
          end
        end
      end

      private
        # Queries issued while the connection is being configured must not
        # reconnect. `reconnect!` is already in progress and owns the retry
        # budget. Nesting another `reconnect!` gives that call a fresh budget
        # and overflows the stack when the server accepts login and then drops
        # the first real query.
        def reconnect_can_restore_state?
          !@configuring_connection && transaction_manager.restorable? && !@raw_connection_dirty
        end

        # Lock the monitor, ensure we're properly connected and
        # transactions are materialized, and then yield the underlying
        # raw connection object.
        #
        # If `allow_retry` is true, a connection-related exception will
        # cause an automatic reconnect and re-run of the block, up to
        # the connection's configured `connection_retries` setting
        # and the configured `retry_deadline` limit. (Note that when
        # `allow_retry` is true, it's possible to return without having marked
        # the connection as verified. If the block is guaranteed to exercise the
        # connection, consider calling `verified!` to avoid needless
        # verification queries in subsequent calls.)
        #
        # If `materialize_transactions` is false, the block will be run without
        # ensuring virtual transactions have been materialized in the DB
        # server's state. The active transaction will also remain clean
        # (if it is not already dirty), meaning it's able to be restored
        # by reconnecting and opening an equivalent-depth set of new
        # transactions. This should only be used by transaction control
        # methods, and internal transaction-agnostic queries.
        #
        ###
        #
        # It's not the primary use case, so not something to optimize
        # for, but note that this method does need to be re-entrant:
        # `materialize_transactions` will re-enter if it has work to do,
        # and the yield block can also do so under some circumstances.
        #
        # In the latter case, we really ought to guarantee the inner
        # call will not reconnect (which would interfere with the
        # still-yielded connection in the outer block), but we currently
        # provide no special enforcement there.
        #
        def with_raw_connection(allow_retry: false, materialize_transactions: true)
          @lock.synchronize do
            reconnectable = ensure_connection_ready(allow_retry:, materialize_transactions:)
            transaction_manager.raise_if_aborted if materialize_transactions

            budget = build_retry_budget(allow_retry:, reconnectable:)

            begin
              yield @raw_connection
            rescue => original_exception
              translated_exception = translate_exception_class(original_exception, nil, nil)
              invalidate_transaction(translated_exception)
              downgrade_connection_after_error(translated_exception)

              if attempt_retry(translated_exception, budget)
                if retryable_connection_error?(translated_exception)
                  ensure_connection_ready(allow_retry:, materialize_transactions: false)
                  transaction_manager.raise_if_aborted if materialize_transactions
                  # The reconnect has its own budget, so it can run past this
                  # query's deadline: never re-send the query once it has.
                  raise translated_exception if budget.expired?
                end
                retry
              end

              raise translated_exception
            rescue Exception
              # A non-StandardError (a Timeout, or a fiber scheduler's cancel) abandoned
              # the query partway through, so we mark the connection unverified, just as
              # a failed query would, forcing a reconnect before it's used again.
              @last_activity = nil
              @verified = false
              raise
            ensure
              dirty_current_transaction if materialize_transactions
            end
          end
        end

        # Mark the connection as verified. Call this inside a
        # `with_raw_connection` block only when the block is guaranteed to
        # exercise the raw connection.
        def verified!
          @last_activity = Process.clock_gettime(Process::CLOCK_MONOTONIC)
          @verified = true
        end

        def retryable_connection_error?(exception)
          (exception.is_a?(ConnectionNotEstablished) && !exception.is_a?(ConnectionNotDefined)) ||
            exception.is_a?(ConnectionFailed)
        end

        def invalidate_transaction(exception)
          return unless exception.is_a?(TransactionRollbackError)
          return unless savepoint_errors_invalidate_transactions?

          transaction_manager.abort!(exception)
        end

        def retryable_query_error?(exception)
          # We definitely can't retry if we were inside an invalidated transaction.
          return false if current_transaction.invalidated?

          exception.is_a?(Deadlocked) || exception.is_a?(SerializationFailure) ||
            exception.is_a?(LockWaitTimeout)
        end

        def build_retry_budget(allow_retry:, reconnectable:, deadline: nil)
          RetryBudget.new(
            retries: allow_retry ? connection_retries : 0,
            deadline: retry_deadline && Process.clock_gettime(Process::CLOCK_MONOTONIC) + retry_deadline,
            reconnectable: reconnectable,
            executor_deadline: deadline || ActiveSupport.deadline,
          )
        end

        # Ensure the connection is ready to execute a query.
        # Returns whether reconnect-and-restore is available for retry decisions.
        def ensure_connection_ready(allow_retry:, materialize_transactions:)
          unless connected?
            if reconnect_can_restore_state?
              connect!
            elsif @raw_connection.nil?
              # A reconnect failed inside a transaction that cannot be
              # restored, and kept it: a new connection would be outside it.
              # A closed connection is left to the adapter, which raises on it.
              transaction_manager.raise_if_aborted
              raise ConnectionNotEstablished.new(
                "The connection was lost inside a transaction that cannot be restored",
                connection_pool: @pool
              )
            end
          end
          self.materialize_transactions if materialize_transactions

          reconnectable = reconnect_can_restore_state?
          unless skip_verification?(allow_retry:, reconnectable:)
            check_deadline!
            verify!
          end
          reconnectable
        end

        # Decide whether the connection can be used without verification.
        def skip_verification?(allow_retry:, reconnectable:)
          if @verified && connected? && !@needs_reconnect
            true
          elsif !@needs_reconnect && (last_activity = seconds_since_last_activity) && last_activity < verify_timeout
            true
          elsif reconnectable
            if @needs_reconnect
              false
            elsif allow_retry
              true
            else
              false
            end
          else
            true
          end
        end

        def backoff(budget)
          delay = 0.1 * budget.attempts_used
          # The retry would be past the deadline by the time the delay is over.
          deadline_exceeded! if budget.executor_deadline.exceeded?(minimum: delay)
          sleep delay
        end

        def reconnect
          raise NotImplementedError.new("#{self.class} should define `reconnect` to implement adapter-specific logic for reconnecting to the database")
        end

        # Returns a raw connection for internal use with methods that are known
        # to both be thread-safe and not rely upon actual server communication.
        # This is useful for e.g. string escaping methods.
        def any_raw_connection
          @raw_connection || valid_raw_connection
        end

        # Similar to any_raw_connection, but ensures it is validated and
        # connected. Any method called on this result still needs to be
        # independently thread-safe, so it probably shouldn't talk to the
        # server... but some drivers fail if they know the connection has gone
        # away.
        def valid_raw_connection
          (@verified && @raw_connection) ||
            # `allow_retry: false`, to force verification: the block won't
            # raise, so a retry wouldn't help us get the valid connection we
            # need.
            with_raw_connection(allow_retry: false, materialize_transactions: false) { |conn| conn }
        end

        def extended_type_map_key
          if @default_timezone
            { default_timezone: @default_timezone }
          end
        end

        def type_map
          if key = extended_type_map_key
            self.class::EXTENDED_TYPE_MAPS.compute_if_absent(key) do
              self.class.extended_type_map(**key)
            end
          else
            self.class::TYPE_MAP
          end
        end

        def translate_exception_class(native_error, sql, binds)
          return native_error if native_error.is_a?(ActiveRecordError)

          message = "#{native_error.class.name}: #{native_error.message}"

          active_record_error = translate_exception(
            native_error, message: message, sql: sql, binds: binds
          )
          return active_record_error if active_record_error.equal?(native_error)

          active_record_error.set_backtrace(native_error.backtrace)

          begin
            raise active_record_error, cause: native_error
          rescue => error
            error
          end
        end

        def log(sql, name = "SQL", binds = [], type_casted_binds = [], async: false, allow_retry: false, &block)
          ActiveRecord.deprecator.warn(<<-MSG.squish)
            `log` is deprecated and will be removed in Rails 8.3.
            Queries executed through a `QueryIntent` are instrumented automatically.
          MSG

          instrumenter.instrument(
            "sql.active_record",
            sql:               sql,
            name:              name,
            binds:             binds,
            type_casted_binds: type_casted_binds,
            async:             async,
            allow_retry:       allow_retry,
            connection:        self,
            transaction:       current_transaction.user_transaction.presence,
            affected_rows:     0,
            row_count:         0,
            &block
          )
        rescue ActiveRecord::StatementInvalid => ex
          raise ex.set_query(sql, binds)
        end

        def instrumenter # :nodoc:
          if sql_notifications?
            ActiveSupport::IsolatedExecutionState[:active_record_instrumenter] ||= ActiveSupport::Notifications.instrumenter
          else
            ActiveSupport::Notifications.null_instrumenter
          end
        end

        def translate_exception(exception, message:, sql:, binds:)
          # override in derived class
          case exception
          when RuntimeError, ActiveRecord::ActiveRecordError
            exception
          else
            ActiveRecord::StatementInvalid.new(message, sql: sql, binds: binds, connection_pool: @pool)
          end
        end

        def column_for(table_name, column_name)
          column_name = column_name.to_s
          columns(table_name).detect { |c| c.name == column_name } ||
            raise(ActiveRecordError, "No such column: #{table_name}.#{column_name}")
        end

        def column_for_attribute(attribute)
          table_name = attribute.relation.name
          schema_cache.columns_hash(table_name)[attribute.name.to_s]
        end

        def collector
          if prepared_statements
            Arel::Collectors::SQLStringWithBinds.new
          else
            Arel::Collectors::SubstituteBinds.new(self)
          end
        end

        def arel_visitor
          Arel::Visitors::ToSql.new(self)
        end

        def build_statement_pool
        end

        # Perform any necessary initialization upon the newly-established
        # @raw_connection -- this is the place to modify the adapter's
        # connection settings, run queries to configure any application-global
        # "session" variables, etc.
        #
        # Implementations may assume this method will only be called while
        # holding @lock (or from #initialize).
        def configure_connection
          check_version
        end

        def attempt_configure_connection
          already_configuring = @configuring_connection
          @configuring_connection = true
          yield
        rescue Exception # Need to handle things such as Timeout::ExitException
          disconnect!
          raise
        ensure
          @configuring_connection = already_configuring
        end

        # A failed reconnect disconnects, which drops the transactions. The
        # block they belong to is still running, and what it does next would
        # run outside any transaction: put them back, so its next query
        # reconnects and restores them, or raises.
        #
        # Inherit the caller's interrupt mask while reconnecting. Defer
        # interrupts only while putting the transactions back.
        def keep_transactions_on_failure(restore_transactions)
          return yield unless restore_transactions

          transactions = @transaction_manager
          completed = false
          begin
            result = yield
            completed = true
            result
          ensure
            begin
              unless completed
                Thread.handle_interrupt(Object => :never) do
                  @transaction_manager = transactions
                  @needs_reconnect = true
                end
              end
            rescue Exception
              # Interrupted before the repair was masked. Both writes are idempotent.
              Thread.handle_interrupt(Object => :never) do
                unless completed
                  @transaction_manager = transactions
                  @needs_reconnect = true
                end
              end
              raise
            end
          end
        end

        def default_prepared_statements
          true
        end

        def warning_ignored?(warning)
          ActiveRecord.db_warnings_ignore.any? do |warning_matcher|
            warning.message.match?(warning_matcher) || warning.code.to_s.match?(warning_matcher)
          end
        end
    end
  end
end
