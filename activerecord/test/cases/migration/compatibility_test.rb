# frozen_string_literal: true

require "cases/helper"
require "support/schema_dumping_helper"

module ActiveRecord
  class Migration
    class CompatibilityTest < ActiveRecord::TestCase
      skip_under_ractor_proxy

      attr_reader :connection
      self.use_transactional_tests = false

      class TestModel < ActiveRecord::Base
        self.table_name = :testings
      end

      def setup
        super
        @connection = ActiveRecord::Base.lease_connection
        @pool = ActiveRecord::Base.connection_pool
        @schema_migration = @pool.schema_migration
        @internal_metadata = @pool.internal_metadata
        @verbose_was = ActiveRecord::Migration.verbose
        ActiveRecord::Migration.verbose = false

        connection.create_table :testings do |t|
          t.column :foo, :string, limit: 5
          t.column :bar, :string, limit: 100
        end
      end

      teardown do
        connection.drop_table :testings rescue nil
        connection.drop_table :compat_tabledef rescue nil
        connection.drop_table :behavior_tabledef rescue nil
        ActiveRecord::Migration.verbose = @verbose_was
        @schema_migration.delete_all_versions rescue nil
      end

      def test_third_party_resolver_derives_version_mapping
        namespace = Module.new do
          const_set(:V7_0, Class.new(ActiveRecord::Migration::CompatibilityBehavior))
          const_set(:V6_1, Class.new(const_get(:V7_0)))
          extend ActiveRecord::Migration::CompatibilityBehavior::Resolver
        end

        assert_same namespace::V7_0, namespace.for(ActiveRecord::Migration[7.0])
        assert_same namespace::V6_1, namespace.for(ActiveRecord::Migration[6.1])
        assert_same namespace::V6_1, namespace.for(ActiveRecord::Migration[5.2])
        assert_same ActiveRecord::Migration::CompatibilityBehavior, namespace.for(ActiveRecord::Migration[7.1])
      end

      def test_adapter_subclass_inherits_bundled_behaviors
        skip unless current_adapter?(:PostgreSQLAdapter)

        adapter_class = Class.new(ActiveRecord::ConnectionAdapters::PostgreSQLAdapter) do
          const_set(:ADAPTER_NAME, "PostgreSQLFork")
        end
        subclass_connection = adapter_class.new(ActiveRecord::Base.connection_db_config.configuration_hash)
        begin
          with_postgresql_datetime_type(:timestamptz) do
            migration = Class.new(ActiveRecord::Migration[6.1]) {
              def up
                create_table(:behavior_tabledef, force: true) { |t| t.datetime :published_at }
              end
            }.new
            migration.exec_migration(subclass_connection, :up)
          end

          column = connection.columns(:behavior_tabledef).find { |c| c.name == "published_at" }
          assert_match(/without time zone/, column.sql_type)
        ensure
          subclass_connection.disconnect!
        end
      end

      def test_verbose_output_shows_executed_arguments
        behavior_class = Class.new(ActiveRecord::Migration::CompatibilityBehavior) do
          def add_column(table_name, column_name, type, **options)
            options[:null] = false
            super
          end
        end
        namespace = Module.new do
          const_set(:V7_0, behavior_class)
          extend ActiveRecord::Migration::CompatibilityBehavior::Resolver
        end

        migration = Class.new(ActiveRecord::Migration[7.0]) {
          def migrate(x)
            add_column :testings, :extra, :string
          end
        }.new

        output = capture(:stdout) do
          ActiveRecord::Migration.verbose = true
          connection.stub(:compatibility_behavior_for, ->(klass) { namespace.for(klass) }) do
            ActiveRecord::Migrator.new(:up, [migration], @schema_migration, @internal_metadata).migrate
          end
        ensure
          ActiveRecord::Migration.verbose = false
        end

        assert_match(/add_column\(:testings, :extra, :string, \{:?null(: |=>)false\}\)/, output)
        assert_true connection.column_exists?(:testings, :extra, null: false)
      end

      def test_behavior_table_definition_modules_resolve_oldest_version_first
        order = []
        v7_0 = Class.new(ActiveRecord::Migration::CompatibilityBehavior)
        v7_0.const_set(:TableDefinition, Module.new do
          define_method(:column) do |name, type, **options|
            order << :v7_0
            super(name, type, **options)
          end
        end)
        v6_1 = Class.new(v7_0)
        v6_1.const_set(:TableDefinition, Module.new do
          define_method(:column) do |name, type, **options|
            order << [:v6_1, options.key?(:_skip_validate_options)]
            super(name, type, **options)
          end
        end)
        namespace = Module.new do
          const_set(:V7_0, v7_0)
          const_set(:V6_1, v6_1)
          extend ActiveRecord::Migration::CompatibilityBehavior::Resolver
        end

        connection.stub(:compatibility_behavior_for, ->(klass) { namespace.for(klass) }) do
          migration = Class.new(ActiveRecord::Migration[6.1]) {
            def migrate(x)
              create_table(:behavior_tabledef, force: true) { |t| t.string :name }
            end
          }.new
          ActiveRecord::Migrator.new(:up, [migration], @schema_migration, @internal_metadata).migrate
        end

        # The framework's V7_0 module has already run (its marker is present)
        # when the oldest behavior module runs; the newer behavior module
        # runs last, as `super` from V6_1 reaches V7_0.
        assert_equal [[:v6_1, true], :v7_0], order
      end

      def test_compatibility_behavior_is_resolved_per_exec_migration
        namespace = Module.new do
          const_set(:V7_0, Class.new(ActiveRecord::Migration::CompatibilityBehavior))
          extend ActiveRecord::Migration::CompatibilityBehavior::Resolver
        end
        migration = Class.new(ActiveRecord::Migration[7.0]) {
          attr_reader :seen
          def up
            @seen = compatibility_behavior.class
          end
        }.new

        connection.stub(:compatibility_behavior_for, ->(klass) { namespace.for(klass) }) do
          migration.exec_migration(connection, :up)
        end
        assert_same namespace::V7_0, migration.seen

        migration.exec_migration(connection, :up)
        assert_same connection.compatibility_behavior_for(ActiveRecord::Migration[7.0]), migration.seen
      end

      def test_behavior_override_of_aliased_operation_applies_through_the_alias
        behavior_class = Class.new(ActiveRecord::Migration::CompatibilityBehavior) do
          def add_reference(table_name, ref_name, **options)
            options[:null] = false
            super
          end
          alias :add_belongs_to :add_reference
        end
        namespace = Module.new do
          const_set(:V8_0, behavior_class)
          extend ActiveRecord::Migration::CompatibilityBehavior::Resolver
        end

        connection.stub(:compatibility_behavior_for, ->(klass) { namespace.for(klass) }) do
          migration = Class.new(ActiveRecord::Migration[8.0]) {
            def migrate(x)
              add_belongs_to :testings, :thing
            end
          }.new
          ActiveRecord::Migrator.new(:up, [migration], @schema_migration, @internal_metadata).migrate
        end

        assert_true connection.column_exists?(:testings, :thing_id, null: false)
      end

      def test_verbose_output_shows_table_names_as_written_with_prefix
        prefix_was = ActiveRecord::Base.table_name_prefix
        ActiveRecord::Base.table_name_prefix = "p_"

        migration = Class.new(ActiveRecord::Migration[7.0]) {
          def up
            create_table(:things) { |t| t.string :name }
            create_table(:widgets) { |t| t.bigint :thing_id }
            add_foreign_key :widgets, :things
            remove_foreign_key :widgets, :things
            rename_table :things, :others
          end
        }.new

        output = capture(:stdout) do
          ActiveRecord::Migration.verbose = true
          migration.migrate(:up)
        ensure
          ActiveRecord::Migration.verbose = false
        end

        assert_match(/create_table\(:things[,)]/, output)
        assert_match(/remove_foreign_key\(:widgets, :things\)/, output)
        assert_match(/rename_table\(:things, :others\)/, output)
        assert connection.table_exists?(:p_others)
        assert_not connection.table_exists?(:things)
      ensure
        ActiveRecord::Base.table_name_prefix = prefix_was
        connection.drop_table :p_widgets rescue nil
        connection.drop_table :p_others rescue nil
        connection.drop_table :p_things rescue nil
      end

      def test_create_table_on_5_1_uses_innodb_on_mysql
        skip unless current_adapter?(:Mysql2Adapter, :TrilogyAdapter)

        # InnoDB is the server default, so the table itself cannot show the
        # injection; the verbose output shows the options as executed.
        migration = Class.new(ActiveRecord::Migration[5.1]) {
          def up
            create_table(:compat_engine) { |t| t.string :name }
          end
        }.new

        begin
          output = capture(:stdout) do
            ActiveRecord::Migration.verbose = true
            migration.migrate(:up)
          ensure
            ActiveRecord::Migration.verbose = false
          end

          assert_match(/create_table\(:compat_engine, \{:?options(: |=>)"ENGINE=InnoDB"\}\)/, output)
          assert connection.table_exists?(:compat_engine)
        ensure
          connection.drop_table :compat_engine rescue nil
        end
      end

      def test_create_table_on_5_1_keeps_explicit_options_on_mysql
        skip unless current_adapter?(:Mysql2Adapter, :TrilogyAdapter)

        migration = Class.new(ActiveRecord::Migration[5.1]) {
          def up
            create_table(:compat_engine, options: "ENGINE=InnoDB ROW_FORMAT=DYNAMIC") { |t| t.string :name }
          end
        }.new

        begin
          migration.migrate(:up)

          assert_match(/ROW_FORMAT=DYNAMIC/, connection.table_options(:compat_engine)[:options])
        ensure
          connection.drop_table :compat_engine rescue nil
        end
      end

      def test_change_column_on_7_0_keeps_explicit_collation_on_mysql
        skip unless current_adapter?(:Mysql2Adapter, :TrilogyAdapter)

        migration = Class.new(ActiveRecord::Migration[7.0]) {
          def up
            change_column :testings, :foo, :string, collation: "utf8mb4_bin"
          end
        }.new
        migration.migrate(:up)

        assert_equal "utf8mb4_bin", connection.columns(:testings).find { |c| c.name == "foo" }.collation
      end

      def test_create_table_with_uuid_primary_key_on_5_0_defaults_to_uuid_generate_v4_on_postgresql
        skip unless current_adapter?(:PostgreSQLAdapter)

        migration = Class.new(ActiveRecord::Migration[5.0]) {
          def up
            create_table(:compat_uuid, id: :uuid) { |t| t.string :name }
            create_table(:compat_uuid_explicit, id: :uuid, default: -> { "gen_random_uuid()" }) { |t| t.string :name }
          end
        }.new

        begin
          migration.migrate(:up)

          assert_equal "uuid_generate_v4()", connection.columns(:compat_uuid).find { |c| c.name == "id" }.default_function
          assert_equal "gen_random_uuid()", connection.columns(:compat_uuid_explicit).find { |c| c.name == "id" }.default_function
        ensure
          connection.drop_table :compat_uuid rescue nil
          connection.drop_table :compat_uuid_explicit rescue nil
        end
      end

      def test_create_table_with_uuid_primary_key_on_5_1_keeps_current_default_on_postgresql
        skip unless current_adapter?(:PostgreSQLAdapter)

        migration = Class.new(ActiveRecord::Migration[5.1]) {
          def up
            create_table(:compat_uuid, id: :uuid) { |t| t.string :name }
          end
        }.new

        begin
          migration.migrate(:up)

          assert_equal "gen_random_uuid()", connection.columns(:compat_uuid).find { |c| c.name == "id" }.default_function
        ensure
          connection.drop_table :compat_uuid rescue nil
        end
      end

      def test_add_column_and_change_column_datetime_on_6_1_use_timestamp_without_time_zone_on_postgresql
        skip unless current_adapter?(:PostgreSQLAdapter)

        with_postgresql_datetime_type(:timestamptz) do
          migration = Class.new(ActiveRecord::Migration[6.1]) {
            def up
              add_column :testings, :added_at, :datetime
              add_column :testings, :changed_at, :timestamptz
              change_column :testings, :changed_at, :datetime
            end
          }.new
          migration.migrate(:up)

          columns = connection.columns(:testings)
          assert_match(/without time zone/, columns.find { |c| c.name == "added_at" }.sql_type)
          assert_match(/without time zone/, columns.find { |c| c.name == "changed_at" }.sql_type)
        end
      end

      def test_add_column_datetime_on_7_0_uses_datetime_type_on_postgresql
        skip unless current_adapter?(:PostgreSQLAdapter)

        with_postgresql_datetime_type(:timestamptz) do
          migration = Class.new(ActiveRecord::Migration[7.0]) {
            def up
              add_column :testings, :added_at, :datetime
            end
          }.new
          migration.migrate(:up)

          assert_match(/with time zone/, connection.columns(:testings).find { |c| c.name == "added_at" }.sql_type)
        end
      end

      def test_change_column_on_5_1_applies_comment_follow_up_on_postgresql
        skip unless current_adapter?(:PostgreSQLAdapter)

        migration = Class.new(ActiveRecord::Migration[5.1]) {
          def up
            change_column :testings, :foo, :string, limit: 10, comment: "legacy comment"
          end
        }.new
        migration.migrate(:up)

        column = connection.columns(:testings).find { |c| c.name == "foo" }
        assert_equal 10, column.limit
        assert_equal "legacy comment", column.comment
      end

      def test_schema_load_applies_declared_version_compatibility_on_postgresql
        skip unless current_adapter?(:PostgreSQLAdapter)

        with_postgresql_datetime_type(:timestamptz) do
          ActiveRecord::Schema[6.1].define do
            create_table(:compat_tabledef, force: true) { |t| t.datetime :published_at }
          end
          column = connection.columns(:compat_tabledef).find { |c| c.name == "published_at" }
          assert_match(/without time zone/, column.sql_type)

          ActiveRecord::Schema.define do
            create_table(:compat_tabledef, force: true) { |t| t.datetime :published_at }
          end
          column = connection.columns(:compat_tabledef).find { |c| c.name == "published_at" }
          assert_match(/with time zone/, column.sql_type)
        end
      end

      def test_integer_like_primary_keys_on_8_1_are_serial_on_postgresql
        skip unless current_adapter?(:PostgreSQLAdapter)

        migration = Class.new(ActiveRecord::Migration[8.1]) {
          def up
            create_table(:compat_pk_default)
            create_table(:compat_pk_bigint, id: :bigint)
            create_table(:compat_pk_integer, id: :integer)
            create_table(:compat_pk_hash, id: { type: :integer })
            create_table(:compat_pk_block, id: false) { |t| t.primary_key :id }
            create_table(:compat_pk_added, id: false) { |t| t.string :name }
            add_column :compat_pk_added, :id, :primary_key
            create_table(:compat_pk_identity, id: :bigint, identity: true)
            create_table(:compat_pk_no_default, id: :bigint, default: nil)
          end
        }.new

        begin
          migration.migrate(:up)

          { compat_pk_default: "bigint", compat_pk_bigint: "bigint", compat_pk_integer: "integer",
            compat_pk_hash: "integer", compat_pk_block: "bigint", compat_pk_added: "bigint" }.each do |table, sql_type|
            column = connection.columns(table).find { |c| c.name == "id" }
            assert_equal sql_type, column.sql_type, table
            assert_predicate column, :serial?, table
            assert_equal "id", connection.primary_key(table), table
          end

          column = connection.columns(:compat_pk_identity).find { |c| c.name == "id" }
          assert_predicate column, :identity?

          column = connection.columns(:compat_pk_no_default).find { |c| c.name == "id" }
          assert_not_predicate column, :auto_incremented_by_db?
        ensure
          %i(compat_pk_default compat_pk_bigint compat_pk_integer compat_pk_hash compat_pk_block
             compat_pk_added compat_pk_identity compat_pk_no_default).each do |table|
            connection.drop_table table, if_exists: true
          end
        end
      end

      def test_primary_key_options_on_8_1_keep_serial_on_postgresql
        skip unless current_adapter?(:PostgreSQLAdapter)

        migration = Class.new(ActiveRecord::Migration[8.1]) {
          def up
            create_table(:compat_pk_hash_limit, id: { type: :integer }, limit: 8)
            create_table(:compat_pk_hash_default, id: { type: :bigint }, default: 42)
            create_table(:compat_pk_default_nil, default: nil)
            create_table(:compat_pk_string, id: "integer")
            create_table(:compat_pk_changed, id: false) { |t| t.string :name }
            change_table(:compat_pk_changed) { |t| t.primary_key :id }
            create_table(:compat_pk_changed_bulk, id: false) { |t| t.string :name }
            change_table(:compat_pk_changed_bulk, bulk: true) { |t| t.primary_key :id }
          end
        }.new

        begin
          migration.migrate(:up)

          { compat_pk_hash_limit: "bigint", compat_pk_default_nil: "bigint", compat_pk_string: "integer",
            compat_pk_changed: "bigint", compat_pk_changed_bulk: "bigint" }.each do |table, sql_type|
            column = connection.columns(table).find { |c| c.name == "id" }
            assert_equal sql_type, column.sql_type, table
            assert_predicate column, :serial?, table
            assert_equal "id", connection.primary_key(table), table
          end

          column = connection.columns(:compat_pk_hash_default).find { |c| c.name == "id" }
          assert_equal "42", column.default
          assert_not_predicate column, :auto_incremented_by_db?
        ensure
          %i(compat_pk_hash_limit compat_pk_hash_default compat_pk_default_nil compat_pk_string
             compat_pk_changed compat_pk_changed_bulk).each do |table|
            connection.drop_table table, if_exists: true
          end
        end
      end

      def test_primary_keys_added_to_a_table_on_8_1_are_serial_on_postgresql
        skip unless current_adapter?(:PostgreSQLAdapter)

        tables = %i(compat_pk_columns compat_pk_reference compat_pk_belongs_to compat_pk_created
                    compat_pk_changed compat_pk_changed_belongs_to compat_pk_changed_bulk
                    compat_pk_reference_type compat_pk_reference_string_type
                    compat_pk_changed_type compat_pk_changed_bulk_type)

        migration = Class.new(ActiveRecord::Migration[8.1]) {
          define_method(:up) do
            (tables - [:compat_pk_created]).each do |table|
              create_table(table, id: false) { |t| t.string :name }
            end

            revert { remove_columns :compat_pk_columns, :user_id, type: :primary_key }
            add_reference :compat_pk_reference, :user, primary_key: true
            add_belongs_to :compat_pk_belongs_to, :user, primary_key: true
            create_table(:compat_pk_created, id: false) { |t| t.references :user, primary_key: true }
            change_table(:compat_pk_changed) { |t| t.references :user, primary_key: true }
            change_table(:compat_pk_changed_belongs_to) { |t| t.belongs_to :user, primary_key: true }
            change_table(:compat_pk_changed_bulk, bulk: true) { |t| t.references :user, primary_key: true }
            add_reference :compat_pk_reference_type, :user, type: :primary_key
            add_reference :compat_pk_reference_string_type, :user, type: "primary_key"
            change_table(:compat_pk_changed_type) { |t| t.references :user, type: :primary_key }
            change_table(:compat_pk_changed_bulk_type, bulk: true) { |t| t.references :user, type: :primary_key }
          end
        }.new

        begin
          migration.migrate(:up)

          tables.each do |table|
            column = connection.columns(table).find { |c| c.name == "user_id" }
            assert_equal "bigint", column.sql_type, table
            assert_predicate column, :serial?, table
            assert_equal "user_id", connection.primary_key(table), table
          end
        ensure
          tables.each { |table| connection.drop_table table, if_exists: true }
        end
      end

      def test_schema_load_keeps_serial_primary_keys_on_8_1_on_postgresql
        skip unless current_adapter?(:PostgreSQLAdapter)

        begin
          ActiveRecord::Schema[8.1].define do
            create_table(:compat_pk_default, force: true) { |t| t.string :name }
          end
          assert_predicate connection.columns(:compat_pk_default).find { |c| c.name == "id" }, :serial?

          ActiveRecord::Schema.define do
            create_table(:compat_pk_default, force: true) { |t| t.string :name }
          end
          assert_predicate connection.columns(:compat_pk_default).find { |c| c.name == "id" }, :identity?
        ensure
          connection.drop_table :compat_pk_default, if_exists: true
        end
      end

      def test_remove_index_honors_table_name_prefix_on_4_2
        prefix_was = ActiveRecord::Base.table_name_prefix
        ActiveRecord::Base.table_name_prefix = "p_"
        begin
          connection.create_table :p_testings, force: true do |t|
            t.string :foo, index: true
          end

          migration = Class.new(ActiveRecord::Migration[4.2]) {
            def up
              remove_index :testings, :foo
            end
          }.new
          migration.migrate(:up)

          assert_empty connection.indexes(:p_testings)
        ensure
          ActiveRecord::Base.table_name_prefix = prefix_was
          connection.drop_table :p_testings rescue nil
        end
      end

      def test_index_exists_honors_table_name_prefix_on_4_2
        prefix_was = ActiveRecord::Base.table_name_prefix
        ActiveRecord::Base.table_name_prefix = "p_"
        begin
          connection.create_table :p_testings, force: true do |t|
            t.string :foo, index: true
          end

          seen = nil
          migration = Class.new(ActiveRecord::Migration[4.2]) {
            define_method(:up) { seen = index_exists?(:testings, :foo) }
          }.new
          migration.migrate(:up)

          assert seen, "index_exists? did not see the prefixed index"
        ensure
          ActiveRecord::Base.table_name_prefix = prefix_was
          connection.drop_table :p_testings rescue nil
        end
      end

      def test_change_column_with_default_honors_table_name_prefix_on_5_1
        skip unless current_adapter?(:PostgreSQLAdapter)

        prefix_was = ActiveRecord::Base.table_name_prefix
        ActiveRecord::Base.table_name_prefix = "p_"
        begin
          connection.create_table :p_testings, force: true do |t|
            t.string :foo
          end

          migration = Class.new(ActiveRecord::Migration[5.1]) {
            def up
              change_column :testings, :foo, :string, default: "expected"
            end
          }.new
          migration.migrate(:up)

          assert_equal "expected", connection.columns(:p_testings).find { |c| c.name == "foo" }.default
        ensure
          ActiveRecord::Base.table_name_prefix = prefix_was
          connection.drop_table :p_testings rescue nil
        end
      end

      def test_adapter_subclass_can_cancel_an_inherited_adjustment
        skip unless current_adapter?(:PostgreSQLAdapter)

        adapter_class = Class.new(ActiveRecord::ConnectionAdapters::PostgreSQLAdapter) do
          const_set(:ADAPTER_NAME, "PostgreSQLFork")

          def compatibility_behavior_for(migration_class)
            Class.new(ActiveRecord::ConnectionAdapters::PostgreSQL::CompatibilityBehavior.for(migration_class)) do
              def disable_extension(name, **options)
                super(name, force: false, **options)
              end
            end
          end
        end
        subclass_connection = adapter_class.new(ActiveRecord::Base.connection_db_config.configuration_hash)
        enable_extension!(:hstore, connection)
        begin
          migration = Class.new(ActiveRecord::Migration[7.0]) {
            def up
              disable_extension :hstore
            end
          }.new

          assert_no_queries_match(/CASCADE/) do
            migration.exec_migration(subclass_connection, :up)
          end
          assert_not subclass_connection.extension_enabled?(:hstore)
        ensure
          subclass_connection.disconnect!
          disable_extension!(:hstore, connection)
        end
      end

      def test_migration_doesnt_remove_named_index
        connection.add_index :testings, :foo, name: "custom_index_name"

        migration = Class.new(ActiveRecord::Migration[4.2]) {
          def version; 101 end
          def migrate(x)
            remove_index :testings, :foo
          end
        }.new

        assert_true connection.index_exists?(:testings, :foo, name: "custom_index_name")
        assert_raise(StandardError) { ActiveRecord::Migrator.new(:up, [migration], @schema_migration, @internal_metadata).migrate }
        assert_true connection.index_exists?(:testings, :foo, name: "custom_index_name")
      end

      def test_migration_does_remove_unnamed_index
        connection.add_index :testings, :bar

        migration = Class.new(ActiveRecord::Migration[4.2]) {
          def version; 101 end
          def migrate(x)
            remove_index :testings, :bar
          end
        }.new

        assert_true connection.index_exists?(:testings, :bar)
        ActiveRecord::Migrator.new(:up, [migration], @schema_migration, @internal_metadata).migrate
        assert_false connection.index_exists?(:testings, :bar)
      end

      def test_references_does_not_add_index_by_default
        migration = Class.new(ActiveRecord::Migration[4.2]) {
          def migrate(x)
            create_table :more_testings do |t|
              t.references :foo
              t.belongs_to :bar, index: false
            end
          end
        }.new

        ActiveRecord::Migrator.new(:up, [migration], @schema_migration, @internal_metadata).migrate

        assert_false connection.index_exists?(:more_testings, :foo_id)
        assert_false connection.index_exists?(:more_testings, :bar_id)
      ensure
        connection.drop_table :more_testings rescue nil
      end

      def test_timestamps_have_null_constraints_if_not_present_in_migration_of_create_table
        migration = Class.new(ActiveRecord::Migration[4.2]) {
          def migrate(x)
            create_table :more_testings do |t|
              t.timestamps
            end
          end
        }.new

        ActiveRecord::Migrator.new(:up, [migration], @schema_migration, @internal_metadata).migrate

        assert_true connection.column_exists?(:more_testings, :created_at, null: true)
        assert_true connection.column_exists?(:more_testings, :updated_at, null: true)
      ensure
        connection.drop_table :more_testings rescue nil
      end

      def test_timestamps_have_null_constraints_if_not_present_in_migration_of_change_table
        migration = Class.new(ActiveRecord::Migration[4.2]) {
          def migrate(x)
            change_table :testings do |t|
              t.timestamps
            end
          end
        }.new

        ActiveRecord::Migrator.new(:up, [migration], @schema_migration, @internal_metadata).migrate

        assert_true connection.column_exists?(:testings, :created_at, null: true)
        assert_true connection.column_exists?(:testings, :updated_at, null: true)
      end

      if ActiveRecord::Base.lease_connection.supports_bulk_alter?
        def test_timestamps_have_null_constraints_if_not_present_in_migration_of_change_table_with_bulk
          migration = Class.new(ActiveRecord::Migration[4.2]) {
            def migrate(x)
              change_table :testings, bulk: true do |t|
                t.timestamps
              end
            end
          }.new

          ActiveRecord::Migrator.new(:up, [migration], @schema_migration, @internal_metadata).migrate

          assert_true connection.column_exists?(:testings, :created_at, null: true)
          assert_true connection.column_exists?(:testings, :updated_at, null: true)
        end
      end

      def test_timestamps_have_null_constraints_if_not_present_in_migration_for_adding_timestamps_to_existing_table
        migration = Class.new(ActiveRecord::Migration[4.2]) {
          def migrate(x)
            add_timestamps :testings
          end
        }.new

        ActiveRecord::Migrator.new(:up, [migration], @schema_migration, @internal_metadata).migrate

        assert_true connection.column_exists?(:testings, :created_at, null: true)
        assert_true connection.column_exists?(:testings, :updated_at, null: true)
      end

      def test_timestamps_doesnt_set_precision_on_create_table
        migration = Class.new(ActiveRecord::Migration[5.2]) {
          def migrate(x)
            create_table :more_testings do |t|
              t.timestamps
            end
          end
        }.new

        ActiveRecord::Migrator.new(:up, [migration], @schema_migration, @internal_metadata).migrate

        assert_true connection.column_exists?(:more_testings, :created_at, null: false, **precision_implicit_default)
        assert_true connection.column_exists?(:more_testings, :updated_at, null: false, **precision_implicit_default)
      ensure
        connection.drop_table :more_testings rescue nil
      end

      def test_timestamps_doesnt_set_precision_on_change_table
        migration = Class.new(ActiveRecord::Migration[5.2]) {
          def migrate(x)
            change_table :testings do |t|
              t.timestamps default: Time.now
            end
          end
        }.new

        ActiveRecord::Migrator.new(:up, [migration], @schema_migration, @internal_metadata).migrate

        assert_true connection.column_exists?(:testings, :created_at, null: false, **precision_implicit_default)
        assert_true connection.column_exists?(:testings, :updated_at, null: false, **precision_implicit_default)
      end

      if ActiveRecord::Base.lease_connection.supports_bulk_alter?
        def test_timestamps_doesnt_set_precision_on_change_table_with_bulk
          migration = Class.new(ActiveRecord::Migration[5.2]) {
            def migrate(x)
              change_table :testings, bulk: true do |t|
                t.timestamps
              end
            end
          }.new

          ActiveRecord::Migrator.new(:up, [migration], @schema_migration, @internal_metadata).migrate

          assert_true connection.column_exists?(:testings, :created_at, null: false, **precision_implicit_default)
          assert_true connection.column_exists?(:testings, :updated_at, null: false, **precision_implicit_default)
        end
      end

      def test_timestamps_doesnt_set_precision_on_add_timestamps
        migration = Class.new(ActiveRecord::Migration[5.2]) {
          def migrate(x)
            add_timestamps :testings, default: Time.now
          end
        }.new

        ActiveRecord::Migrator.new(:up, [migration], @schema_migration, @internal_metadata).migrate

        assert_true connection.column_exists?(:testings, :created_at, null: false, **precision_implicit_default)
        assert_true connection.column_exists?(:testings, :updated_at, null: false, **precision_implicit_default)
      end

      def test_legacy_migrations_raises_exception_when_inherited
        e = assert_raises(StandardError) do
          class_eval("class LegacyMigration < ActiveRecord::Migration; end")
        end
        assert_match(/LegacyMigration < ActiveRecord::Migration\[\d\.\d\]/, e.message)
      end

      def test_legacy_migrations_not_raise_exception_on_reverting_transaction
        migration = Class.new(ActiveRecord::Migration[5.2]) {
          def change
            transaction do
              execute "select 1"
            end
          end
        }.new

        assert_nothing_raised do
          migration.migrate(:down)
        end
      end

      if ActiveRecord::Base.lease_connection.supports_comments?
        def test_change_column_comment_can_be_reverted
          migration = Class.new(ActiveRecord::Migration[5.2]) {
            def migrate(x)
              revert do
                change_column_comment(:testings, :foo, "comment")
              end
            end
          }.new

          ActiveRecord::Migrator.new(:up, [migration], @schema_migration, @internal_metadata).migrate
          assert_true connection.column_exists?(:testings, :foo, comment: "comment")
        end

        def test_change_table_comment_can_be_reverted
          migration = Class.new(ActiveRecord::Migration[5.2]) {
            def migrate(x)
              revert do
                change_table_comment(:testings, "comment")
              end
            end
          }.new

          ActiveRecord::Migrator.new(:up, [migration], @schema_migration, @internal_metadata).migrate

          assert_equal "comment", connection.table_comment("testings")
        end
      end

      def test_create_table_allows_duplicate_column_names
        migration = Class.new(ActiveRecord::Migration[5.2]) {
          def migrate(x)
            create_table :tests do |t|
              t.integer :some_id
              t.string :some_id
            end
          end
        }.new

        ActiveRecord::Migrator.new(:up, [migration], @schema_migration, @internal_metadata).migrate

        column = connection.columns(:tests).find { |column| column.name == "some_id" }
        assert_equal :string, column.type
      ensure
        connection.drop_table :tests, if_exists: true
      end

      if current_adapter?(:PostgreSQLAdapter)
        class Testing < ActiveRecord::Base
        end

        def test_legacy_change_column_with_null_executes_update
          migration = Class.new(ActiveRecord::Migration[5.1]) {
            def migrate(x)
              change_column :testings, :foo, :string, limit: 10, null: false, default: "foobar"
            end
          }.new

          Testing.create!
          ActiveRecord::Migrator.new(:up, [migration], @schema_migration, @internal_metadata).migrate
          assert_equal ["foobar"], Testing.all.map(&:foo)
        ensure
          ActiveRecord::Base.clear_cache!
        end
      end

      def test_timestamps_sets_default_precision_on_create_table
        migration = Class.new(ActiveRecord::Migration[6.1]) {
          def migrate(x)
            create_table :more_testings do |t|
              t.timestamps
            end
          end
        }.new

        ActiveRecord::Migrator.new(:up, [migration], @schema_migration, @internal_metadata).migrate

        assert_true connection.column_exists?(:more_testings, :created_at, precision: 6)
        assert_true connection.column_exists?(:more_testings, :updated_at, precision: 6)
      ensure
        connection.drop_table :more_testings rescue nil
      end

      def test_datetime_doesnt_set_precision_on_add_column_5_0
        migration = Class.new(ActiveRecord::Migration[5.0]) {
          def migrate(x)
            add_column :testings, :published_at, :datetime, default: Time.now
          end
        }.new

        ActiveRecord::Migrator.new(:up, [migration], @schema_migration, @internal_metadata).migrate

        assert_true connection.column_exists?(:testings, :published_at, **precision_implicit_default)
      end

      def test_datetime_doesnt_set_precision_on_add_column_6_1
        migration = Class.new(ActiveRecord::Migration[6.1]) {
          def migrate(x)
            add_column :testings, :published_at, :datetime, default: Time.now
          end
        }.new

        ActiveRecord::Migrator.new(:up, [migration], @schema_migration, @internal_metadata).migrate

        assert_true connection.column_exists?(:testings, :published_at, **precision_implicit_default)
      end

      def test_change_table_allows_if_exists_option_on_7_0
        migration = Class.new(ActiveRecord::Migration[7.0]) {
          def migrate(x)
            change_table(:testings) do |t|
              t.remove :foo, if_exists: true
            end
          end
        }.new

        ActiveRecord::Migrator.new(:up, [migration], @schema_migration, @internal_metadata).migrate

        assert_false connection.column_exists?(:testings, :foo)
      end

      def test_add_reference_allows_if_exists_option_on_7_0
        migration = Class.new(ActiveRecord::Migration[7.0]) {
          def migrate(x)
            add_reference :testings, :widget, if_not_exists: true
          end
        }.new

        ActiveRecord::Migrator.new(:up, [migration], @schema_migration, @internal_metadata).migrate

        assert_true connection.column_exists?(:testings, :widget_id)
      end

      def test_references_on_create_table_on_6_0
        migration = Class.new(ActiveRecord::Migration[6.0]) {
          def migrate(x)
            create_table :more_testings do |t|
              t.references :testings
            end
          end
        }.new

        ActiveRecord::Migrator.new(:up, [migration], @schema_migration, @internal_metadata).migrate

        column = connection.columns(:more_testings).find { |el| el.name == "testings_id" }

        if current_adapter?(:SQLite3Adapter)
          assert_match(/integer/i, column.sql_type)
        else
          assert_predicate(column, :bigint?)
        end
      ensure
        connection.drop_table :more_testings rescue nil
      end

      def test_add_index_errors_on_too_long_name_7_0
        migration = Class.new(ActiveRecord::Migration[7.0]) {
          def migrate(x)
            add_column :testings, :very_long_column_name_to_test_with, :string
            add_index :testings, [:foo, :bar, :very_long_column_name_to_test_with]
          end
        }.new

        error = assert_raises(StandardError) do
          ActiveRecord::Migrator.new(:up, [migration], @schema_migration, @internal_metadata).migrate
        end

        assert_match(/index_testings_on_foo_and_bar_and_very_long_column_name_to_test_with/i, error.message)
        assert_match(/is too long/i, error.message)
      end

      def test_create_table_add_index_errors_on_too_long_name_7_0
        migration = Class.new(ActiveRecord::Migration[7.0]) {
          def migrate(x)
            create_table :more_testings do |t|
              t.integer :foo
              t.integer :bar
              t.integer :very_long_column_name_to_test_with
              t.index [:foo, :bar, :very_long_column_name_to_test_with]
            end
          end
        }.new

        error = assert_raises(StandardError) do
          ActiveRecord::Migrator.new(:up, [migration], @schema_migration, @internal_metadata).migrate
        end

        assert_match(/index_more_testings_on_foo_and_bar_and_very_long_column_name_to_test_with/i, error.message)
        assert_match(/is too long/i, error.message)
      ensure
        connection.drop_table :more_testings rescue nil
      end

      def test_rename_table_errors_on_too_long_index_name_7_0
        long_table_name = "a" * connection.table_name_length

        migration = Class.new(ActiveRecord::Migration[7.0]) {
          def migrate(x)
            add_index :testings, :foo
            long_table_name = "a" * connection.table_name_length
            rename_table :testings, long_table_name
          end
        }.new

        error = assert_raises(StandardError) do
          ActiveRecord::Migrator.new(:up, [migration], @schema_migration, @internal_metadata).migrate
        end

        assert_match(/index_#{long_table_name}_on_foo/i, error.message)
        assert_match(/is too long/i, error.message)
      ensure
        connection.drop_table long_table_name, if_exists: true
      end

      if current_adapter?(:Mysql2Adapter, :TrilogyAdapter)
        def test_change_table_collation_not_unset_7_0
          migration = Class.new(ActiveRecord::Migration[7.0]) {
            def migrate(x)
              add_column :testings, :txt_collated, :string, charset: "utf8mb4", collation: "utf8mb4_general_ci"
              change_column :testings, :txt_collated, :string, default: "hi", collation: "utf8mb4_esperanto_ci"
            end
          }.new
          ActiveRecord::Migrator.new(:up, [migration], @schema_migration, @internal_metadata).migrate
          column = @connection.columns(:testings).find { |c| c.name == "txt_collated" }
          assert_equal "hi", column.default
          assert_equal "utf8mb4_esperanto_ci", column.collation
        end
      end

      def test_add_reference_on_6_0_keeps_explicit_type
        create_migration = Class.new(ActiveRecord::Migration[6.0]) {
          def version; 100 end
          def migrate(x)
            create_table :more_testings do |t|
              t.string :test
            end
          end
        }.new

        migration = Class.new(ActiveRecord::Migration[6.0]) {
          def version; 101 end
          def migrate(x)
            add_reference :more_testings, :testings, type: :bigint
          end
        }.new

        ActiveRecord::Migrator.new(:up, [create_migration, migration], @schema_migration, @internal_metadata).migrate

        column = connection.columns(:more_testings).find { |el| el.name == "testings_id" }
        assert_predicate(column, :bigint?)
      ensure
        connection.drop_table :more_testings rescue nil
      end

      def test_add_reference_on_6_0
        create_migration = Class.new(ActiveRecord::Migration[6.0]) {
          def version; 100 end
          def migrate(x)
            create_table :more_testings do |t|
              t.string :test
            end
          end
        }.new

        migration = Class.new(ActiveRecord::Migration[6.0]) {
          def version; 101 end
          def migrate(x)
            add_reference :more_testings, :testings
          end
        }.new

        ActiveRecord::Migrator.new(:up, [create_migration, migration], @schema_migration, @internal_metadata).migrate

        column = connection.columns(:more_testings).find { |el| el.name == "testings_id" }

        if current_adapter?(:SQLite3Adapter)
          assert_match(/integer/i, column.sql_type)
        else
          assert_predicate(column, :bigint?)
        end
      ensure
        connection.drop_table :more_testings rescue nil
      end

      def test_create_table_on_7_0
        long_table_name = "a" * (connection.table_name_length + 1)
        migration = Class.new(ActiveRecord::Migration[7.0]) {
          @@long_table_name = long_table_name
          def version; 100 end
          def migrate(x)
            create_table @@long_table_name
          end
        }.new

        if current_adapter?(:Mysql2Adapter, :TrilogyAdapter)
          # MySQL does not allow to create table names longer than limit
          error = assert_raises(StandardError) do
            ActiveRecord::Migrator.new(:up, [migration], @schema_migration, @internal_metadata).migrate
          end
          if connection.mariadb?
            assert_match(/Incorrect table name '#{long_table_name}'/i, error.message)
          else
            assert_match(/Identifier name '#{long_table_name}' is too long/i, error.message)
          end
        else
          ActiveRecord::Migrator.new(:up, [migration], @schema_migration, @internal_metadata).migrate
          assert connection.table_exists?(long_table_name)
        end
      ensure
        connection.drop_table(long_table_name) rescue nil
      end

      def test_rename_table_on_7_0
        long_table_name = "a" * (connection.table_name_length + 1)
        connection.create_table(:more_testings)

        migration = Class.new(ActiveRecord::Migration[7.0]) {
          @@long_table_name = long_table_name
          def version; 100 end
          def migrate(x)
            rename_table :more_testings, @@long_table_name
          end
        }.new

        if current_adapter?(:Mysql2Adapter, :TrilogyAdapter)
          # MySQL does not allow to create table names longer than limit
          error = assert_raises(StandardError) do
            ActiveRecord::Migrator.new(:up, [migration], @schema_migration, @internal_metadata).migrate
          end
          if connection.mariadb?
            assert_match(/Incorrect table name '#{long_table_name}'/i, error.message)
          else
            assert_match(/Identifier name '#{long_table_name}' is too long/i, error.message)
          end
        else
          ActiveRecord::Migrator.new(:up, [migration], @schema_migration, @internal_metadata).migrate
          assert connection.table_exists?(long_table_name)
          assert_not connection.table_exists?(:more_testings)
          assert connection.table_exists?(long_table_name)
        end
      ensure
        connection.drop_table(:more_testings) rescue nil
        connection.drop_table(long_table_name) rescue nil
      end

      def test_invert_rename_table_on_7_0
        connection.create_table(:more_testings)

        migration = Class.new(ActiveRecord::Migration[7.0]) {
          def change
            rename_table :more_testings, :new_more_testings
          end
        }.new

        migration.migrate(:up)
        assert connection.table_exists?(:new_more_testings)
        assert_not connection.table_exists?(:more_testings)

        migration.migrate(:down)
        assert_not connection.table_exists?(:new_more_testings)
        assert connection.table_exists?(:more_testings)
      ensure
        connection.drop_table(:more_testings) rescue nil
        connection.drop_table(:new_more_testings) rescue nil
      end

      def test_change_column_null_with_non_boolean_arguments_raises_in_a_migration
        migration = Class.new(ActiveRecord::Migration[7.1]) do
          def up
            add_column :testings, :name, :string
            change_column_null :testings, :name, from: true, to: false
          end
        end
        e = assert_raise(StandardError) do
          ActiveRecord::Migrator.new(:up, [migration], @schema_migration, @internal_metadata).migrate
        end
        assert_includes e.message, "change_column_null expects a boolean value (true for NULL, false for NOT NULL). Got: #{{ from: true, to: false }}"
      end

      def test_change_column_null_with_non_boolean_arguments_does_not_raise_in_old_rails_versions
        migration = Class.new(ActiveRecord::Migration[7.0]) do
          def up
            add_column :testings, :name, :string
            change_column_null :testings, :name, from: true, to: false
          end
        end
        assert_nothing_raised do
          ActiveRecord::Migrator.new(:up, [migration], @schema_migration, @internal_metadata).migrate
        end
        assert_difference("TestModel.count" => 1) do
          TestModel.create!(name: nil)
        end
      end

      def test_change_column_null_with_boolean_arguments_does_not_raise_in_old_rails_versions
        migration = Class.new(ActiveRecord::Migration[7.0]) do
          def up
            add_column :testings, :name, :string
            change_column_null :testings, :name, false
          end
        end
        assert_nothing_raised do
          ActiveRecord::Migrator.new(:up, [migration], @schema_migration, @internal_metadata).migrate
        end
        assert_raise(ActiveRecord::NotNullViolation) do
          TestModel.create!(name: nil)
        end
      end

      if current_adapter?(:PostgreSQLAdapter)
        def test_disable_extension_on_7_0
          enable_extension!(:hstore, connection)

          migration = Class.new(ActiveRecord::Migration[7.0]) do
            def up
              add_column :testings, :settings, :hstore
              disable_extension :hstore
            end
          end

          ActiveRecord::Migrator.new(:up, [migration], @schema_migration, @internal_metadata).migrate
          assert_not connection.extension_enabled?(:hstore)
        ensure
          disable_extension!(:hstore, connection)
        end

        def test_legacy_add_foreign_key_with_deferrable_true
          migration = Class.new(ActiveRecord::Migration[7.0]) {
            def migrate(x)
              create_table :sub_testings do |t|
                t.bigint :testing_id
              end

              add_foreign_key(:sub_testings, :testings, name: "deferrable_foreign_key", deferrable: true)
            end
          }.new

          ActiveRecord::Migrator.new(:up, [migration], @schema_migration, @internal_metadata).migrate

          foreign_keys = Testing.lease_connection.foreign_keys("sub_testings")
          assert_equal 1, foreign_keys.size
          assert_equal :immediate, foreign_keys.first.deferrable
        ensure
          connection.drop_table(:sub_testings, if_exists: true)
          ActiveRecord::Base.clear_cache!
        end
      end

      if current_adapter?(:Mysql2Adapter, :TrilogyAdapter)
        def test_change_column_on_7_0
          migration = Class.new(ActiveRecord::Migration[7.0]) do
            def up
              execute("ALTER TABLE testings CONVERT TO CHARACTER SET utf32")
              change_column(:testings, :foo, "varchar(255) CHARACTER SET ascii")
            end
          end
          assert_nothing_raised do
            ActiveRecord::Migrator.new(:up, [migration], @schema_migration, @internal_metadata).migrate
          end
        end
      end

      def test_remove_foreign_key_on_8_1
        connection.create_table(:sub_testings) do |t|
          t.references :testing, foreign_key: true, type: :bigint
          t.references :experiment, foreign_key: { to_table: :testings }, type: :bigint
        end

        migration = Class.new(ActiveRecord::Migration[8.1]) do
          def up
            change_table(:sub_testings) do |t|
              t.remove_foreign_key :testings
              t.remove_foreign_key :testings, column: :experiment_id
            end
          end
        end

        ActiveRecord::Migrator.new(:up, [migration], @schema_migration, @internal_metadata).migrate

        foreign_keys = @connection.foreign_keys("sub_testings")
        assert_equal 0, foreign_keys.size
      ensure
        connection.drop_table(:sub_testings, if_exists: true)
        ActiveRecord::Base.clear_cache!
      end

      def test_remove_foreign_key_on_8_0
        connection.create_table(:sub_testings) do |t|
          t.references :testing, foreign_key: true, type: :bigint
          t.references :experiment, foreign_key: { to_table: :testings }, type: :bigint
        end

        migration = Class.new(ActiveRecord::Migration[8.0]) do
          def up
            change_table(:sub_testings) do |t|
              t.remove_foreign_key :testings
              t.remove_foreign_key :testings, column: :experiment_id
            end
          end
        end

        assert_raise(StandardError, match: /Table 'sub_testings' has no foreign key for testings$/) {
          ActiveRecord::Migrator.new(:up, [migration], @schema_migration, @internal_metadata).migrate
        }

        foreign_keys = @connection.foreign_keys("sub_testings")
        if current_adapter?(:PostgreSQLAdapter, :SQLite3Adapter)
          assert_equal 2, foreign_keys.size
        else
          assert_equal 1, foreign_keys.size
        end
      ensure
        connection.drop_table(:sub_testings, if_exists: true)
        ActiveRecord::Base.clear_cache!
      end

      def test_remove_foreign_key_on_7_0
        connection.create_table(:sub_testings) do |t|
          t.references :testing, foreign_key: true, type: :bigint
        end

        migration = Class.new(ActiveRecord::Migration[7.0]) do
          def up
            remove_foreign_key :sub_testings, column: "testing_id"
          end
        end

        ActiveRecord::Migrator.new(:up, [migration], @schema_migration, @internal_metadata).migrate

        foreign_keys = @connection.foreign_keys("sub_testings")
        assert_equal 0, foreign_keys.size
      ensure
        connection.drop_table(:sub_testings, if_exists: true)
        ActiveRecord::Base.clear_cache!
      end

      private
        def precision_implicit_default
          if current_adapter?(:Mysql2Adapter, :TrilogyAdapter)
            { precision: 0 }
          elsif current_adapter?(:PostgreSQLAdapter)
            { precision: 6 }
          else
            { precision: nil }
          end
        end
    end
  end
end

module NoOptionValidationTestCases
  def test_options_are_not_validated
    migration = Class.new(migration_class) {
      def migrate(x)
        create_table :tests, wrong_id: false do |t|
          t.references :some_table, wrong_primary_key: true
          t.integer :some_id, wrong_unique: true
          t.string :some_string_column, wrong_null: false
        end

        add_column :tests, "last_name", :string, wrong_precision: true

        change_column :tests, :some_id, :float, wrong_index: true

        add_reference :tests, :another_table, invalid_option: :something

        change_table :tests do |t|
          t.change :some_id, :float, null: false, wrong_index: true
          t.integer :another_id, wrong_unique: true
          t.references :yet_another_table, bad: :option
        end
      end
    }.new

    ActiveRecord::Migrator.new(:up, [migration], @schema_migration, @internal_metadata).migrate

    assert connection.table_exists?(:tests)
  ensure
    connection.drop_table :tests, if_exists: true
  end
end

module DefaultPrecisionImplicitTestCases
  def test_datetime_doesnt_set_precision_on_change_table
    create_migration = Class.new(migration_class) {
      def migrate(x)
        create_table :more_testings do |t|
          t.datetime :published_at
        end
      end
    }.new(nil, 1)

    change_migration = Class.new(migration_class) {
      def migrate(x)
        change_table :more_testings do |t|
          t.change :published_at, :datetime, default: Time.now
        end
      end
    }.new(nil, 2)

    ActiveRecord::Migrator.new(:up, [create_migration, change_migration], @schema_migration, @internal_metadata).migrate

    assert_true connection.column_exists?(:more_testings, :published_at, **precision_implicit_default)
  ensure
    connection.drop_table :more_testings rescue nil
  end

  def test_datetime_doesnt_set_precision_on_create_table
    migration = Class.new(migration_class) {
      def migrate(x)
        create_table :more_testings do |t|
          t.datetime :published_at
        end
      end
    }.new

    ActiveRecord::Migrator.new(:up, [migration], @schema_migration, @internal_metadata).migrate

    assert_true connection.column_exists?(:more_testings, :published_at, **precision_implicit_default)
  ensure
    connection.drop_table :more_testings rescue nil
  end

  def test_datetime_doesnt_set_precision_on_change_column
    create_migration = Class.new(migration_class) {
      def migrate(x)
        create_table :more_testings do |t|
          t.date :published_at
        end
      end
    }.new(nil, 0)

    change_migration = Class.new(migration_class) {
      def migrate(x)
        change_column :more_testings, :published_at, :datetime
      end
    }.new(nil, 1)

    ActiveRecord::Migrator.new(:up, [create_migration, change_migration], @schema_migration, @internal_metadata).migrate

    assert_true connection.column_exists?(:more_testings, :published_at, **precision_implicit_default)
  ensure
    connection.drop_table :more_testings rescue nil
  end

  private
    def precision_implicit_default
      if current_adapter?(:Mysql2Adapter, :TrilogyAdapter)
        { precision: 0 }
      elsif current_adapter?(:PostgreSQLAdapter)
        { precision: 6 }
      else
        { precision: nil }
      end
    end
end

module DefaultPrecisionSixTestCases
  def test_datetime_sets_precision_6_on_change_table
    create_migration = Class.new(migration_class) {
      def migrate(x)
        create_table :more_testings do |t|
          t.datetime :published_at
        end
      end
    }.new(nil, 1)

    change_migration = Class.new(migration_class) {
      def migrate(x)
        change_table :more_testings do |t|
          t.change :published_at, :datetime, default: Time.now
        end
      end
    }.new(nil, 2)

    ActiveRecord::Migrator.new(:up, [create_migration, change_migration], @schema_migration, @internal_metadata).migrate

    assert_true connection.column_exists?(:more_testings, :published_at, precision: 6)
  ensure
    connection.drop_table :more_testings rescue nil
  end

  def test_datetime_sets_precision_6_on_create_table
    migration = Class.new(migration_class) {
      def migrate(x)
        create_table :more_testings do |t|
          t.datetime :published_at
        end
      end
    }.new

    ActiveRecord::Migrator.new(:up, [migration], @schema_migration, @internal_metadata).migrate

    assert_true connection.column_exists?(:more_testings, :published_at, precision: 6)
  ensure
    connection.drop_table :more_testings rescue nil
  end

  def test_datetime_sets_precision_6_on_change_column
    create_migration = Class.new(migration_class) {
      def migrate(x)
        create_table :more_testings do |t|
          t.date :published_at
        end
      end
    }.new(nil, 0)

    change_migration = Class.new(migration_class) {
      def migrate(x)
        change_column :more_testings, :published_at, :datetime
      end
    }.new(nil, 1)

    ActiveRecord::Migrator.new(:up, [create_migration, change_migration], @schema_migration, @internal_metadata).migrate

    assert_true connection.column_exists?(:more_testings, :published_at, precision: 6)
  ensure
    connection.drop_table :more_testings rescue nil
  end
end

class BaseCompatibilityTest < ActiveRecord::TestCase
  skip_under_ractor_proxy

  attr_reader :connection

  def setup
    @connection = ActiveRecord::Base.lease_connection
    @pool = ActiveRecord::Base.connection_pool
    @schema_migration = @pool.schema_migration
    @internal_metadata = @pool.internal_metadata

    @verbose_was = ActiveRecord::Migration.verbose
    ActiveRecord::Migration.verbose = false
  end

  def teardown
    ActiveRecord::Migration.verbose = @verbose_was
    @schema_migration.delete_all_versions rescue nil
  end
end

class CompatibilityTest7_0 < BaseCompatibilityTest
  include DefaultPrecisionSixTestCases
  include NoOptionValidationTestCases

  private
    def migration_class
      ActiveRecord::Migration[7.0]
    end
end

class CompatibilityTest6_1 < BaseCompatibilityTest
  include DefaultPrecisionImplicitTestCases
  include NoOptionValidationTestCases

  private
    def migration_class
      ActiveRecord::Migration[6.1]
    end
end

class CompatibilityTest6_0 < BaseCompatibilityTest
  include DefaultPrecisionImplicitTestCases
  include NoOptionValidationTestCases

  private
    def migration_class
      ActiveRecord::Migration[6.0]
    end
end

class CompatibilityTest5_2 < BaseCompatibilityTest
  include DefaultPrecisionImplicitTestCases
  include NoOptionValidationTestCases

  private
    def migration_class
      ActiveRecord::Migration[5.2]
    end
end

class CompatibilityTest5_1 < BaseCompatibilityTest
  include DefaultPrecisionImplicitTestCases
  include NoOptionValidationTestCases

  private
    def migration_class
      ActiveRecord::Migration[5.1]
    end
end

class CompatibilityTest5_0 < BaseCompatibilityTest
  include DefaultPrecisionImplicitTestCases
  include NoOptionValidationTestCases

  private
    def migration_class
      ActiveRecord::Migration[5.0]
    end
end

class CompatibilityTest4_2 < BaseCompatibilityTest
  include DefaultPrecisionImplicitTestCases
  include NoOptionValidationTestCases

  private
    def migration_class
      ActiveRecord::Migration[4.2]
    end
end

module LegacyPolymorphicReferenceIndexTestCases
  attr_reader :connection

  def self.included(base)
    base.skip_under_ractor_proxy
  end

  def setup
    @connection = ActiveRecord::Base.lease_connection
    @pool = ActiveRecord::Base.connection_pool
    @schema_migration = @pool.schema_migration
    @internal_metadata = @pool.internal_metadata
    @verbose_was = ActiveRecord::Migration.verbose
    ActiveRecord::Migration.verbose = false

    connection.create_table :testings, if_not_exists: true
  end

  def teardown
    ActiveRecord::Migration.verbose = @verbose_was
    @schema_migration.delete_all_versions rescue nil
    connection.drop_table :testings rescue nil
  end

  def test_create_table_with_polymorphic_reference_uses_all_column_names_in_index
    migration = Class.new(migration_class) {
      def migrate(x)
        create_table :more_testings do |t|
          t.references :widget, polymorphic: true, index: true
          t.belongs_to :gizmo, polymorphic: true, index: true
        end
      end
    }.new

    ActiveRecord::Migrator.new(:up, [migration], @schema_migration, @internal_metadata).migrate

    assert_true connection.index_exists?(:more_testings, [:widget_type, :widget_id], name: :index_more_testings_on_widget_type_and_widget_id)
    assert_true connection.index_exists?(:more_testings, [:gizmo_type, :gizmo_id], name: :index_more_testings_on_gizmo_type_and_gizmo_id)
  ensure
    connection.drop_table :more_testings rescue nil
  end

  def test_change_table_with_polymorphic_reference_uses_all_column_names_in_index
    migration = Class.new(migration_class) {
      def migrate(x)
        change_table :testings do |t|
          t.references :widget, polymorphic: true, index: true
          t.belongs_to :gizmo, polymorphic: true, index: true
        end
      end
    }.new

    ActiveRecord::Migrator.new(:up, [migration], @schema_migration, @internal_metadata).migrate

    assert_true connection.index_exists?(:testings, [:widget_type, :widget_id], name: :index_testings_on_widget_type_and_widget_id)
    assert_true connection.index_exists?(:testings, [:gizmo_type, :gizmo_id], name: :index_testings_on_gizmo_type_and_gizmo_id)
  end

  def test_create_join_table_with_polymorphic_reference_uses_all_column_names_in_index
    migration = Class.new(migration_class) {
      def migrate(x)
        create_join_table :more, :testings do |t|
          t.references :widget, polymorphic: true, index: true
          t.belongs_to :gizmo, polymorphic: true, index: true
        end
      end
    }.new

    ActiveRecord::Migrator.new(:up, [migration], @schema_migration, @internal_metadata).migrate

    assert_true connection.index_exists?(:more_testings, [:widget_type, :widget_id], name: :index_more_testings_on_widget_type_and_widget_id)
    assert_true connection.index_exists?(:more_testings, [:gizmo_type, :gizmo_id], name: :index_more_testings_on_gizmo_type_and_gizmo_id)
  ensure
    connection.drop_table :more_testings rescue nil
  end

  def test_polymorphic_add_reference_uses_all_column_names_in_index
    migration = Class.new(migration_class) {
      def migrate(x)
        add_reference :testings, :widget, polymorphic: true, index: true
        add_belongs_to :testings, :gizmo, polymorphic: true, index: true
      end
    }.new

    ActiveRecord::Migrator.new(:up, [migration], @schema_migration, @internal_metadata).migrate

    assert_true connection.index_exists?(:testings, [:widget_type, :widget_id], name: :index_testings_on_widget_type_and_widget_id)
    assert_true connection.index_exists?(:testings, [:gizmo_type, :gizmo_id], name: :index_testings_on_gizmo_type_and_gizmo_id)
  end
end

module LegacyPolymorphicReferenceIndexTest
  class V6_0 < ActiveRecord::TestCase
    include LegacyPolymorphicReferenceIndexTestCases

    self.use_transactional_tests = false

    private
      def migration_class
        ActiveRecord::Migration[6.0]
      end
  end

  class V5_2 < V6_0
    private
      def migration_class
        ActiveRecord::Migration[5.2]
      end
  end

  class V5_1 < V6_0
    private
      def migration_class
        ActiveRecord::Migration[5.1]
      end
  end

  class V5_0 < V6_0
    private
      def migration_class
        ActiveRecord::Migration[5.0]
      end
  end

  class V4_2 < V6_0
    private
      def migration_class
        ActiveRecord::Migration[4.2]
      end
  end
end

module LegacyPrimaryKeyTestCases
  extend ActiveSupport::Concern
  include SchemaDumpingHelper

  class LegacyPrimaryKey < ActiveRecord::Base
  end

  included do
    skip_under_ractor_proxy

    def setup
      @migration = nil
      @verbose_was = ActiveRecord::Migration.verbose
      ActiveRecord::Migration.verbose = false
    end

    def teardown
      @migration.migrate(:down) if @migration
      ActiveRecord::Migration.verbose = @verbose_was
      ActiveRecord::Base.connection_pool.schema_migration.delete_all_versions rescue nil
      LegacyPrimaryKey.reset_column_information
    end

    def test_legacy_primary_key_should_be_auto_incremented
      @migration = Class.new(migration_class) {
        def change
          create_table :legacy_primary_keys do |t|
            t.references :legacy_ref
          end
        end
      }.new

      @migration.migrate(:up)

      assert_legacy_primary_key

      legacy_ref = LegacyPrimaryKey.columns_hash["legacy_ref_id"]
      assert_not_predicate legacy_ref, :bigint?

      record1 = LegacyPrimaryKey.create!
      assert_not_nil record1.id

      record1.destroy

      record2 = LegacyPrimaryKey.create!
      assert_not_nil record2.id
      assert_operator record2.id, :>, record1.id
    end

    def test_legacy_integer_primary_key_should_not_be_auto_incremented
      skip if current_adapter?(:SQLite3Adapter)

      @migration = Class.new(migration_class) {
        def change
          create_table :legacy_primary_keys, id: :integer do |t|
          end
        end
      }.new

      @migration.migrate(:up)

      assert_raises(ActiveRecord::NotNullViolation) do
        LegacyPrimaryKey.create!
      end

      schema = dump_table_schema "legacy_primary_keys"
      assert_match %r{create_table "legacy_primary_keys", id: :integer, default: nil}, schema
    end

    def test_legacy_primary_key_in_create_table_should_be_integer
      @migration = Class.new(migration_class) {
        def change
          create_table :legacy_primary_keys, id: false do |t|
            t.primary_key :id
          end
        end
      }.new

      @migration.migrate(:up)

      assert_legacy_primary_key
    end

    def test_legacy_primary_key_in_change_table_should_be_integer
      @migration = Class.new(migration_class) {
        def change
          create_table :legacy_primary_keys, id: false do |t|
            t.integer :dummy
          end
          change_table :legacy_primary_keys do |t|
            t.primary_key :id
          end
        end
      }.new

      @migration.migrate(:up)

      assert_legacy_primary_key
    end

    def test_add_column_with_legacy_primary_key_should_be_integer
      @migration = Class.new(migration_class) {
        def change
          create_table :legacy_primary_keys, id: false do |t|
            t.integer :dummy
          end
          add_column :legacy_primary_keys, :id, :primary_key
        end
      }.new

      @migration.migrate(:up)

      assert_legacy_primary_key
    end

    def test_legacy_join_table_foreign_keys_should_be_integer
      @migration = Class.new(migration_class) {
        def change
          create_join_table :apples, :bananas do |t|
          end
        end
      }.new

      @migration.migrate(:up)

      schema = dump_table_schema "apples_bananas"
      assert_match %r{integer "apple_id", null: false}, schema
      assert_match %r{integer "banana_id", null: false}, schema
    end

    def test_legacy_join_table_column_options_should_be_overwritten
      @migration = Class.new(migration_class) {
        def change
          create_join_table :apples, :bananas, column_options: { type: :bigint } do |t|
          end
        end
      }.new

      @migration.migrate(:up)

      schema = dump_table_schema "apples_bananas"
      assert_match %r{bigint "apple_id", null: false}, schema
      assert_match %r{bigint "banana_id", null: false}, schema
    end

    if current_adapter?(:Mysql2Adapter, :TrilogyAdapter)
      def test_legacy_bigint_primary_key_should_be_auto_incremented
        @migration = Class.new(migration_class) {
          def change
            create_table :legacy_primary_keys, id: :bigint
          end
        }.new

        @migration.migrate(:up)

        legacy_pk = LegacyPrimaryKey.columns_hash["id"]
        assert_predicate legacy_pk, :bigint?
        assert_predicate legacy_pk, :auto_increment?

        schema = dump_table_schema "legacy_primary_keys"
        assert_match %r{create_table "legacy_primary_keys", (?!id: :bigint, default: nil)}, schema
      end

      def test_legacy_bigint_primary_key_with_explicit_nil_default_should_not_be_auto_incremented
        @migration = Class.new(migration_class) {
          def change
            create_table :legacy_primary_keys, id: :bigint, default: nil
          end
        }.new

        @migration.migrate(:up)

        legacy_pk = LegacyPrimaryKey.columns_hash["id"]
        assert_predicate legacy_pk, :bigint?
        assert_not legacy_pk.auto_increment?
      end
    else
      def test_legacy_bigint_primary_key_should_not_be_auto_incremented
        @migration = Class.new(migration_class) {
          def change
            create_table :legacy_primary_keys, id: :bigint do |t|
            end
          end
        }.new

        @migration.migrate(:up)

        assert_raises(ActiveRecord::NotNullViolation) do
          LegacyPrimaryKey.create!
        end

        schema = dump_table_schema "legacy_primary_keys"
        assert_match %r{create_table "legacy_primary_keys", id: :bigint, default: nil}, schema
      end
    end

    private
      def assert_legacy_primary_key
        assert_equal "id", LegacyPrimaryKey.primary_key

        legacy_pk = LegacyPrimaryKey.columns_hash["id"]

        assert_equal :integer, legacy_pk.type
        assert_not_predicate legacy_pk, :bigint?
        assert_not legacy_pk.null

        if current_adapter?(:Mysql2Adapter, :TrilogyAdapter, :PostgreSQLAdapter)
          schema = dump_table_schema "legacy_primary_keys"
          assert_match %r{create_table "legacy_primary_keys", id: :(?:integer|serial), (?!default: nil)}, schema
        end
      end
  end
end

module LegacyPrimaryKeyTest
  class V5_0 < ActiveRecord::TestCase
    include LegacyPrimaryKeyTestCases

    self.use_transactional_tests = false

    private
      def migration_class
        ActiveRecord::Migration[5.0]
      end
  end

  class V4_2 < ActiveRecord::TestCase
    include LegacyPrimaryKeyTestCases

    self.use_transactional_tests = false

    private
      def migration_class
        ActiveRecord::Migration[4.2]
      end
  end
end
