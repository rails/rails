# frozen_string_literal: true

#--
# Copyright (c) David Heinemeier Hansson
#
# Permission is hereby granted, free of charge, to any person obtaining
# a copy of this software and associated documentation files (the
# "Software"), to deal in the Software without restriction, including
# without limitation the rights to use, copy, modify, merge, publish,
# distribute, sublicense, and/or sell copies of the Software, and to
# permit persons to whom the Software is furnished to do so, subject to
# the following conditions:
#
# The above copyright notice and this permission notice shall be
# included in all copies or substantial portions of the Software.
#
# THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND,
# EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF
# MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND
# NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE
# LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION
# OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION
# WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
#++

require "active_support"
require "active_support/rails"
require "active_support/ordered_options"
require "active_support/core_ext/array/conversions"
require "active_model"
require "yaml"
require "zlib"

# Loaded with ActiveRecord::Base, rather than by every process that requires Active Record.
autoload :Arel, "arel"

require "active_record/version"
require "active_record/deprecator"
require "active_model/attribute_set"
require "active_record/errors"

# :markup: rdoc
# :include: ../README.rdoc
module ActiveRecord
  extend ActiveSupport::Autoload

  autoload :AssociationLink, "active_record/association_route"
  autoload :Base
  autoload :Callbacks
  autoload :ConnectionHandling
  autoload :Core
  autoload :CounterCache
  autoload :DelegatedType
  autoload :DestroyAssociationAsyncJob
  autoload :DynamicMatchers
  autoload :Encryption
  autoload :Enum
  autoload :Explain
  autoload :FixtureSet, "active_record/fixtures"
  autoload :FilterAttributeHandler
  autoload :Inheritance
  autoload :Integration
  autoload :InternalMetadata
  autoload :Key
  autoload :LogSubscriber
  autoload :Marshalling
  autoload :Migration
  autoload :Migrator, "active_record/migration"
  autoload :ModelSchema
  autoload :NestedAttributes
  autoload :NoTouching
  autoload :Persistence
  autoload :QueryCache
  autoload :QueryLogs
  autoload :Querying
  autoload :ReadonlyAttributes
  autoload :RecordInvalid, "active_record/validations"
  autoload :Reflection
  autoload :RuntimeRegistry
  autoload :Sanitization
  autoload :Schema
  autoload :SchemaDumper
  autoload :SchemaMigration
  autoload :Scoping
  autoload :SecurePassword
  autoload :SecureToken
  autoload :Serialization
  autoload :SignedId
  autoload :Store
  autoload :Suppressor
  autoload :TestDatabases
  autoload :TestFixtures, "active_record/fixtures"
  autoload :Timestamp
  autoload :TokenFor
  autoload :TouchLater
  autoload :Transactions
  autoload :Translation
  autoload :Validations

  eager_autoload do
    autoload :Aggregations
    autoload :AssociationRelation
    autoload :AssociationRoute
    autoload :Associations
    autoload :AsynchronousQueriesTracker
    autoload :AttributeAssignment
    autoload :AttributeMethods
    autoload :AutosaveAssociation
    autoload :ConnectionAdapters
    autoload :DisableJoinsAssociationRelation
    autoload :FutureResult
    autoload :LegacyYamlAdapter
    autoload :Promise
    autoload :Relation
    autoload :Result
    autoload :StatementCache
    autoload :TableMetadata
    autoload :Transaction
    autoload :Type

    autoload_under "relation" do
      autoload :Batches
      autoload :Calculations
      autoload :Delegation
      autoload :FinderMethods
      autoload :PredicateBuilder
      autoload :QueryMethods
      autoload :SpawnMethods
    end
  end

  module Coders # :nodoc:
    autoload :ColumnSerializer, "active_record/coders/column_serializer"
    autoload :JSON, "active_record/coders/json"
    autoload :YAMLColumn, "active_record/coders/yaml_column"
  end

  module AttributeMethods
    extend ActiveSupport::Autoload

    autoload :CompositePrimaryKey

    eager_autoload do
      autoload :BeforeTypeCast
      autoload :Dirty
      autoload :PrimaryKey
      autoload :Query
      autoload :Read
      autoload :Serialization
      autoload :TimeZoneConversion
      autoload :Write
    end
  end

  module Locking
    extend ActiveSupport::Autoload

    eager_autoload do
      autoload :Optimistic
      autoload :Pessimistic
    end
  end

  module Scoping
    extend ActiveSupport::Autoload

    eager_autoload do
      autoload :Default
      autoload :Named
    end
  end

  module Middleware
    extend ActiveSupport::Autoload

    autoload :DatabaseSelector
    autoload :ShardSelector
  end

  module Tasks
    extend ActiveSupport::Autoload

    autoload :DatabaseTasks
    autoload :AbstractTasks, "active_record/tasks/abstract_tasks"
    autoload :MySQLDatabaseTasks, "active_record/tasks/mysql_database_tasks"
    autoload :PostgreSQLDatabaseTasks, "active_record/tasks/postgresql_database_tasks"
    autoload :SQLiteDatabaseTasks, "active_record/tasks/sqlite_database_tasks"
  end

  singleton_class.attr_accessor :disable_prepared_statements
  self.disable_prepared_statements = false

  ##
  # :singleton-method: lazily_load_schema_cache
  # Lazily load the schema cache. This option will load the schema cache
  # when a connection is established rather than on boot.
  singleton_class.attr_accessor :lazily_load_schema_cache
  self.lazily_load_schema_cache = false

  ##
  # :singleton-method: protected_environments
  # The array of names of environments where destructive actions should be
  # prohibited. By default, the value is `["production"]`.
  singleton_class.attr_reader :protected_environments

  # Sets an array of names of environments where destructive actions should be
  # prohibited.
  #
  #: (Array[String | Symbol]) -> void
  def self.protected_environments=(environments)
    @protected_environments = environments.map(&:to_s)
  end
  self.protected_environments = ["production"]

  # A list of tables or regex's to match tables to ignore when dumping the
  # schema cache.
  def self.schema_cache_ignored_tables
    deprecator.warn(<<~MSG)
      `config.active_record.schema_cache_ignored_tables` is deprecated and will be removed.
      Use `config.active_record.schema_ignored_tables` instead.
    MSG

    schema_ignored_tables
  end

  # Sets a list of tables or regex's to match tables to ignore when dumping the
  # schema cache.
  def self.schema_cache_ignored_tables=(tables)
    deprecator.warn(<<~MSG)
      `config.active_record.schema_cache_ignored_tables` is deprecated and will be removed.
      Use `config.active_record.schema_ignored_tables` instead.
    MSG

    self.schema_ignored_tables = tables
  end

  ##
  # :singleton-method: schema_ignored_tables
  # A list of tables or regex's to match tables to ignore when dumping the
  # schema cache and the schema file. For example if this is set to +[/^\_/]+
  # tables named with an underscore are dumped to neither.
  singleton_class.attr_accessor :schema_ignored_tables
  self.schema_ignored_tables = []

  # ActiveRecord.schema_ignored_table?(:developers)
  #
  #: (Symbol | String) -> bool
  def self.schema_ignored_table?(table_name)
    schema_ignored_tables.any? { |ignored| ignored === table_name }
  end

  singleton_class.alias_method :schema_cache_ignored_table?, :schema_ignored_table?
  ActiveRecord.deprecator.deprecate_methods(
    singleton_class,
    schema_cache_ignored_table?: :schema_ignored_table?
  )

  singleton_class.attr_accessor :database_cli
  self.database_cli = { postgresql: "psql", mysql: %w[mariadb mysql], sqlite: "sqlite3" }

  singleton_class.attr_reader :default_timezone

  # Determines whether to use Time.utc (using :utc) or Time.local (using :local) when pulling
  # dates and times from the database. This is set to :utc by default.
  def self.default_timezone=(default_timezone)
    unless %i(local utc).include?(default_timezone)
      raise ArgumentError, "default_timezone must be either :utc (default) or :local."
    end

    @default_timezone = default_timezone
  end

  self.default_timezone = :utc

  ##
  # :singleton-method: db_warnings_action
  # The action to take when database query produces warning.
  # Must be one of :ignore, :log, :raise, :report, or a custom proc.
  # The default is :ignore.
  singleton_class.attr_reader :db_warnings_action

  def self.db_warnings_action=(action)
    @db_warnings_action =
      case action
      when :ignore
        nil
      when :log
        ->(warning) do
          warning_message = "[#{warning.class}] #{warning.message}"
          warning_message += " (#{warning.code})" if warning.code
          ActiveRecord::Base.logger.warn(warning_message)
        end
      when :raise
        ->(warning) { raise warning }
      when :report
        ->(warning) { Rails.error.report(warning, handled: true) }
      when Proc
        action
      else
        raise ArgumentError, "db_warnings_action must be one of :ignore, :log, :raise, :report, or a custom proc."
      end
  end

  self.db_warnings_action = :ignore

  ##
  # :singleton-method: db_warnings_ignore
  # Specify allowlist of database warnings.
  # Can be a string, regular expression, or an error code from the database.
  #
  # ```
  # ActiveRecord::Base.db_warnings_ignore = [/`SHOW WARNINGS` did not return the warnings/, "01000"]
  # ```
  singleton_class.attr_accessor :db_warnings_ignore
  self.db_warnings_ignore = []

  singleton_class.attr_accessor :writing_role
  self.writing_role = :writing

  singleton_class.attr_accessor :reading_role
  self.reading_role = :reading

  ##
  # :singleton-method: async_query_executor
  # Sets the async_query_executor for an application. By default the thread pool executor
  # set to `nil` which will not run queries in the background. Applications must configure
  # a thread pool executor to use this feature. Options are:
  #
  # ```
  # * nil - Does not initialize a thread pool executor. Any async calls will be
  # run in the foreground.
  # * :global_thread_pool - Initializes a single +Concurrent::ThreadPoolExecutor+
  # that uses the +async_query_concurrency+ for the +max_threads+ value.
  # * :multi_thread_pool - Initializes a +Concurrent::ThreadPoolExecutor+ for each
  # database connection. The initializer values are defined in the configuration hash.
  # ```
  singleton_class.attr_accessor :async_query_executor
  self.async_query_executor = nil

  def self.global_thread_pool_async_query_executor # :nodoc:
    concurrency = global_executor_concurrency || 4
    @global_thread_pool_async_query_executor ||= Concurrent::ThreadPoolExecutor.new(
      name: "ActiveRecord-global-async-query-executor",
      min_threads: 0,
      max_threads: concurrency,
      max_queue: concurrency * 4,
      fallback_policy: :caller_runs
    )
  end

  # Set the `global_executor_concurrency`. This configuration value can only be used
  # with the global thread pool async query executor.
  #
  #: (Integer?) -> void
  def self.global_executor_concurrency=(global_executor_concurrency)
    if self.async_query_executor.nil? || self.async_query_executor == :multi_thread_pool
      raise ArgumentError, "`global_executor_concurrency` cannot be set when the executor is nil or set to `:multi_thread_pool`. For multiple thread pools, please set the concurrency in your database configuration."
    end

    @global_executor_concurrency = global_executor_concurrency
  end

  def self.global_executor_concurrency # :nodoc:
    @global_executor_concurrency ||= nil
  end

  @permanent_connection_checkout = true
  singleton_class.attr_reader :permanent_connection_checkout

  # Defines whether `ActiveRecord::Base.connection` is allowed, deprecated, or entirely disallowed.
  #
  #: (true | :deprecated | :disallowed) -> void
  def self.permanent_connection_checkout=(value)
    unless [true, :deprecated, :disallowed].include?(value)
      raise ArgumentError, "permanent_connection_checkout must be one of: `true`, `:deprecated` or `:disallowed`"
    end
    @permanent_connection_checkout = value
  end

  singleton_class.attr_accessor :index_nested_attribute_errors
  self.index_nested_attribute_errors = false

  ##
  # :singleton-method: verbose_query_logs
  #
  # Specifies if the methods calling database queries should be logged below
  # their relevant queries. Defaults to false.
  singleton_class.attr_accessor :verbose_query_logs
  self.verbose_query_logs = false

  ##
  # :singleton-method: queues
  #
  # Specifies the names of the queues used by background jobs.
  singleton_class.attr_accessor :queues
  self.queues = {}

  singleton_class.attr_accessor :maintain_test_schema
  self.maintain_test_schema = nil

  singleton_class.attr_accessor :_raise_on_assign_to_attr_readonly # :nodoc:
  self._raise_on_assign_to_attr_readonly = true

  def self.raise_on_assign_to_attr_readonly=(value)
    deprecator.warn(<<~MSG)
     `config.active_record.raise_on_assign_to_attr_readonly` is deprecated and will be removed in Rails 8.3.
    MSG
    @_raise_on_assign_to_attr_readonly = value
  end

  singleton_class.attr_accessor :belongs_to_required_validates_foreign_key
  self.belongs_to_required_validates_foreign_key = true

  singleton_class.attr_accessor :before_committed_on_all_records
  self.before_committed_on_all_records = false

  singleton_class.attr_accessor :run_after_transaction_callbacks_in_order_defined
  self.run_after_transaction_callbacks_in_order_defined = false

  ##
  # :singleton-method: association_scope_keeps_owner_conditions
  # Specifies whether an association always applies the conditions tying the
  # records to the owner (the key and the polymorphic type of +as:+), even
  # when its scope removes or replaces them with +unscope+ or +rewhere+.
  # When false, the scope can remove them, which is deprecated.
  singleton_class.attr_accessor :association_scope_keeps_owner_conditions
  self.association_scope_keeps_owner_conditions = false

  ##
  # :singleton-method: enum_array_uses_column_type
  # Specifies whether an enum declared with an Array stores the names of its
  # values on a string, text or database enum column, instead of their
  # positions. When false, it stores their positions, which is deprecated.
  singleton_class.attr_accessor :enum_array_uses_column_type
  self.enum_array_uses_column_type = false

  ##
  # :singleton-method: association_scope_keeps_sti_type_condition
  # Specifies whether an association always applies the STI type conditions
  # of the classes it loads and loads through, even when its scope removes
  # them, e.g. with +unscope+ or +rewhere+. When false, the scope can remove
  # them, which is deprecated.
  singleton_class.attr_accessor :association_scope_keeps_sti_type_condition
  self.association_scope_keeps_sti_type_condition = false

  ##
  # :singleton-method: association_scope_keeps_source_type_condition
  # Specifies whether a <tt>has_many :through</tt> association always applies
  # the condition on the type of its polymorphic source that +source_type:+
  # adds, even when its scope removes or replaces it, e.g. with +unscope+ or
  # +rewhere+. When false, the scope can remove it, which is deprecated.
  singleton_class.attr_accessor :association_scope_keeps_source_type_condition
  self.association_scope_keeps_source_type_condition = false

  ##
  # :singleton-method: nested_attributes_reject_if_uses_record_context
  # Specifies whether a +:reject_if+ proc given to +accepts_nested_attributes_for+
  # is evaluated in the context of the record. When false, it is evaluated in
  # the context it was defined in.
  singleton_class.attr_accessor :nested_attributes_reject_if_uses_record_context
  self.nested_attributes_reject_if_uses_record_context = false

  ##
  # :singleton-method: shuffle_unordered_selects
  # Shuffles the rows of every `SELECT` Active Record generates that has no
  # +ORDER BY+ clause.
  #
  # The order of such a query is not specified, and databases are free to
  # return its rows in any order. Enabling this option makes that explicit, so
  # code (and tests) that accidentally rely on the order a given database
  # happens to return today fails loudly instead of breaking later.
  #
  # It is meant to be enabled in the test or development environments only.
  #
  # Rows are shuffled after the database has returned them, so queries built from
  # raw SQL strings are left untouched (Active Record cannot tell whether they are
  # ordered), and queries ending in +LIMIT 1+ are unaffected because the database
  # has already picked the row.
  singleton_class.attr_accessor :shuffle_unordered_selects
  self.shuffle_unordered_selects = false

  ##
  # :singleton-method: where_association_uses_subquery
  # Matches the association in <tt>where.associated</tt> and <tt>where.missing</tt>
  # with a subquery, rather than by joining it.
  #
  # A join returns one row per associated record, so <tt>where.associated</tt>
  # returned a record once per associated record it has, and
  # <tt>where.missing</tt> matched a record as soon as one of its rows had no
  # match, rather than none of them.
  #
  # The associated table is not joined with this enabled, so conditions on it
  # have to be combined with an explicit join:
  #
  #   Post.joins(:comments).where.associated(:comments).merge(Comment.where(approved: true))
  singleton_class.attr_accessor :where_association_uses_subquery
  self.where_association_uses_subquery = false

  singleton_class.attr_accessor :application_record_class
  self.application_record_class = nil

  ##
  # :singleton-method: action_on_strict_loading_violation
  # Set the application to log or raise when an association violates strict loading.
  # Defaults to :raise.
  singleton_class.attr_accessor :action_on_strict_loading_violation
  self.action_on_strict_loading_violation = :raise

  ##
  # :singleton-method: schema_format
  # Specifies the format to use when dumping the database schema with Rails'
  # Rakefile. If :sql, the schema is dumped as (potentially database-
  # specific) SQL statements. If :ruby, the schema is dumped as an
  # ActiveRecord::Schema file which can be loaded into any database that
  # supports migrations. Use :ruby if you want to have different database
  # adapters for, e.g., your development and test environments. This can be
  # overridden per-database in the database configuration.
  singleton_class.attr_accessor :schema_format
  self.schema_format = :ruby

  ##
  # :singleton-method: error_on_ignored_order
  # Specifies if an error should be raised if the query has an order being
  # ignored when doing batch queries. Useful in applications where the
  # scope being ignored is error-worthy, rather than a warning.
  singleton_class.attr_accessor :error_on_ignored_order
  self.error_on_ignored_order = false

  ##
  # :singleton-method: timestamped_migrations
  # Specify whether or not to use timestamps for migration versions
  singleton_class.attr_accessor :timestamped_migrations
  self.timestamped_migrations = true

  ##
  # :singleton-method: validate_migration_timestamps
  # Specify whether or not to validate migration timestamps. When set, an error
  # will be raised if a timestamp is more than a day ahead of the timestamp
  # associated with the current time. `timestamped_migrations` must be set to true.
  singleton_class.attr_accessor :validate_migration_timestamps
  self.validate_migration_timestamps = false

  ##
  # :singleton-method: migration_strategy
  # Specify the global default strategy to use for executing migrations.
  # Individual adapter classes can override this by setting their own migration_strategy.
  singleton_class.attr_accessor :migration_strategy
  self.migration_strategy = Migration::DefaultStrategy

  ##
  # :singleton-method: schema_versions_formatter
  # Specify the formatter used by schema dumper to format versions information.
  singleton_class.attr_accessor :schema_versions_formatter
  self.schema_versions_formatter = Migration::DefaultSchemaVersionsFormatter

  ##
  # :singleton-method: dump_schema_after_migration
  # Specify whether schema dump should happen at the end of the
  # bin/rails db:migrate command. This is true by default, which is useful for the
  # development environment. This should ideally be false in the production
  # environment where dumping schema is rarely needed.
  singleton_class.attr_accessor :dump_schema_after_migration
  self.dump_schema_after_migration = true

  ##
  # :singleton-method: dump_schemas
  # Specifies which database schemas to dump when calling db:schema:dump.
  # If the value is :schema_search_path (the default), any schemas listed in
  # schema_search_path are dumped. Use :all to dump all schemas regardless
  # of schema_search_path, or a string of comma separated schemas for a
  # custom list. PostgreSQL extensions, and the schemas they are dumped with
  # other than public and system schemas, are dumped regardless of this setting.
  singleton_class.attr_accessor :dump_schemas
  self.dump_schemas = :schema_search_path

  ##
  # :singleton-method: dump_schema_migrations
  # Specifies whether to dump the `schema_migrations` table when dumping
  # the database schema in the `:ruby` format.
  singleton_class.attr_accessor :dump_schema_migrations
  self.dump_schema_migrations = false

  ##
  # :singleton-method: dump_schema_migrations_sort_by
  # Specifies the proc used to order versions when dumping the `schema_migrations`
  # table in the `:ruby` format.
  singleton_class.attr_accessor :dump_schema_migrations_sort_by
  self.dump_schema_migrations_sort_by = :reverse

  ##
  # :singleton-method: verify_foreign_keys_for_fixtures
  # If true, Rails will verify all foreign keys in the database after loading fixtures.
  # An error will be raised if there are any foreign key violations, indicating incorrectly
  # written fixtures.
  # Supported by PostgreSQL and SQLite.
  singleton_class.attr_accessor :verify_foreign_keys_for_fixtures
  self.verify_foreign_keys_for_fixtures = false

  singleton_class.attr_accessor :query_transformers
  self.query_transformers = []

  ##
  # :singleton-method: use_yaml_unsafe_load
  # Application configurable boolean that instructs the YAML Coder to use
  # an unsafe load if set to true.
  singleton_class.attr_accessor :use_yaml_unsafe_load
  self.use_yaml_unsafe_load = false

  ##
  # :singleton-method: raise_int_wider_than_64bit
  # Application configurable boolean that denotes whether or not to raise
  # an exception when the PostgreSQLAdapter is provided with an integer that
  # is wider than signed 64bit representation
  singleton_class.attr_accessor :raise_int_wider_than_64bit
  self.raise_int_wider_than_64bit = true

  ##
  # :singleton-method: yaml_column_permitted_classes
  # Application configurable array that provides additional permitted classes
  # to Psych safe_load in the YAML Coder
  singleton_class.attr_accessor :yaml_column_permitted_classes
  self.yaml_column_permitted_classes = [Symbol]

  ##
  # :singleton-method: generate_secure_token_on
  # Controls when to generate a value for `has_secure_token`
  # declarations. Defaults to `:create`.
  singleton_class.attr_accessor :generate_secure_token_on
  self.generate_secure_token_on = :create

  def self.deprecated_associations_options=(options)
    raise ArgumentError, "deprecated_associations_options must be a hash" unless options.is_a?(Hash)

    valid_keys = [:mode, :backtrace]

    invalid_keys = options.keys - valid_keys
    unless invalid_keys.empty?
      inflected_key = invalid_keys.size == 1 ? "key" : "keys"
      raise ArgumentError, "invalid deprecated_associations_options #{inflected_key} #{invalid_keys.map(&:inspect).to_sentence} (valid keys are #{valid_keys.map(&:inspect).to_sentence})"
    end

    options.each do |key, value|
      ActiveRecord::Associations::Deprecation.send("#{key}=", value)
    end
  end

  def self.deprecated_associations_options
    {
      mode: ActiveRecord::Associations::Deprecation.mode,
      backtrace: ActiveRecord::Associations::Deprecation.backtrace
    }
  end

  def self.marshalling_format_version
    Marshalling.format_version
  end

  def self.marshalling_format_version=(value)
    Marshalling.format_version = value
  end

  ##
  # :singleton-method: protocol_adapters
  # Provides a mapping between database protocols/DBMSs and the
  # underlying database adapter to be used. This is used only by the
  # `DATABASE_URL` environment variable.
  #
  # Example
  # -------
  #
  # ```
  # DATABASE_URL="mysql://myuser:mypass@localhost/somedatabase"
  # ```
  #
  # The above URL specifies that MySQL is the desired protocol/DBMS, and the
  # application configuration can then decide which adapter to use. For this example
  # the default mapping is from `mysql` to `mysql2`, but `:trilogy`
  # is also supported.
  #
  # ```
  # ActiveRecord.protocol_adapters.mysql = "mysql2"
  # ```
  #
  # The protocols names are arbitrary, and external database adapters can be
  # registered and set here.
  singleton_class.attr_accessor :protocol_adapters
  self.protocol_adapters = ActiveSupport::InheritableOptions.new(
    {
      sqlite: "sqlite3",
      mysql: "mysql2",
      postgres: "postgresql",
    }
  )

  ##
  # :singleton-method: message_verifiers
  #
  # ActiveSupport::MessageVerifiers instance for Active Record. If you are using
  # Rails, this will be set to `Rails.application.message_verifiers`.
  singleton_class.attr_accessor :message_verifiers

  def self.eager_load!
    super
    ActiveRecord::Locking.eager_load!
    ActiveRecord::Scoping.eager_load!
    ActiveRecord::Associations.eager_load!
    ActiveRecord::AttributeMethods.eager_load!
    ActiveRecord::ConnectionAdapters.eager_load!
    ActiveRecord::Encryption.eager_load!
  end

  # Explicitly closes all database connections in all pools.
  #
  #: () -> void
  def self.disconnect_all!
    ConnectionAdapters::PoolConfig.disconnect_all!
  end

  # Registers a block to be called after all the current transactions have been
  # committed.
  #
  # If there is no currently open transaction, the block is called immediately.
  #
  # If there are multiple nested transactions, the block is called after the outermost one
  # has been committed,
  #
  # If any of the currently open transactions is rolled back, the block is never called.
  #
  # If multiple transactions are open across multiple databases, the block will be invoked
  # if and once all of them have been committed. But note that nesting transactions across
  # two distinct databases is a sharding anti-pattern that comes with a world of hurts.
  def self.after_all_transactions_commit(&block)
    open_transactions = all_open_transactions
    return if open_transactions.any?(&:aborted?)

    if open_transactions.empty?
      yield
    elsif open_transactions.size == 1
      open_transactions.first.after_commit(&block)
    else
      count = open_transactions.size
      callback = -> do
        count -= 1
        block.call if count.zero?
      end
      open_transactions.each do |t|
        t.after_commit(&callback)
      end
      open_transactions = nil # rubocop:disable Lint/UselessAssignment avoid holding it in the closure
    end
  end

  def self.all_open_transactions # :nodoc:
    open_transactions = []
    ConnectionAdapters::ConnectionPool.each_used_pool do |pool|
      if active_connection = pool.active_connection
        current_transaction = active_connection.current_transaction

        # An aborted transaction counts as finalized, but it stays open until its block ends.
        if (current_transaction.open? || current_transaction.aborted?) && current_transaction.joinable?
          open_transactions << current_transaction
        end
      end
    end
    open_transactions
  end

  def self.default_transaction_isolation_level=(isolation_level) # :nodoc:
    ActiveSupport::IsolatedExecutionState[:active_record_transaction_isolation] = isolation_level
  end

  def self.default_transaction_isolation_level # :nodoc:
    ActiveSupport::IsolatedExecutionState[:active_record_transaction_isolation]
  end

  # Sets a transaction isolation level for all connection pools within the block.
  def self.with_transaction_isolation_level(isolation_level, &block)
    original_level = self.default_transaction_isolation_level
    self.default_transaction_isolation_level = isolation_level
    yield
  ensure
    self.default_transaction_isolation_level = original_level
  end
end

ActiveSupport.on_load(:active_record) do
  Arel::Table.engine = self
end

ActiveSupport.on_load(:i18n) do
  I18n.load_path << File.expand_path("active_record/locale/en.yml", __dir__)
end

YAML.load_tags["!ruby/object:ActiveRecord::AttributeSet"] = "ActiveModel::AttributeSet"
YAML.load_tags["!ruby/object:ActiveRecord::Attribute::FromDatabase"] = "ActiveModel::Attribute::FromDatabase"
YAML.load_tags["!ruby/object:ActiveRecord::LazyAttributeHash"] = "ActiveModel::LazyAttributeHash"
YAML.load_tags["!ruby/object:ActiveRecord::ConnectionAdapters::AbstractMysqlAdapter::MysqlString"] = "ActiveRecord::Type::String"
