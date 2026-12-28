# frozen_string_literal: true

require "cases/helper"

module ActiveRecord
  class CacheKeyTest < ActiveRecord::TestCase
    self.use_transactional_tests = false

    class CacheMe < ActiveRecord::Base
      self.cache_versioning = false
    end

    class CacheMeWithVersion < ActiveRecord::Base
      self.cache_versioning = true
    end

    class CacheMeWithSingleConnection < CacheMeWithVersion
    end

    setup do
      @connection = ActiveRecord::Base.lease_connection
      ddl_connection = main_ractor_connection(@connection)
      ddl_connection.create_table(:cache_mes, force: true) { |t| t.timestamps }
      ddl_connection.create_table(:cache_me_with_versions, force: true) { |t| t.timestamps }
    end

    teardown do
      @connection.drop_table :cache_mes, if_exists: true
      @connection.drop_table :cache_me_with_versions, if_exists: true
    end

    test "cache_key format is not too precise" do
      record = CacheMe.create
      key = record.cache_key

      assert_equal key, record.reload.cache_key
    end

    test "cache_key has no version when versioning is on" do
      record = CacheMeWithVersion.create
      assert_equal "active_record/cache_key_test/cache_me_with_versions/#{record.id}", record.cache_key
    end

    test "cache_version is only there when versioning is on" do
      assert_predicate CacheMeWithVersion.create.cache_version, :present?
      assert_not_predicate CacheMe.create.cache_version, :present?
    end

    test "cache_key_with_version always has both key and version" do
      r1 = CacheMeWithVersion.create
      assert_equal "active_record/cache_key_test/cache_me_with_versions/#{r1.id}-#{r1.updated_at.utc.to_fs(:usec)}", r1.cache_key_with_version

      r2 = CacheMe.create
      assert_equal "active_record/cache_key_test/cache_mes/#{r2.id}-#{r2.updated_at.utc.to_fs(:usec)}", r2.cache_key_with_version
    end

    test "cache_version is the same when it comes from the DB or from the user" do
      skip("Mysql2, Trilogy, and PostgreSQL don't return a string value for updated_at") if current_adapter?(:Mysql2Adapter, :TrilogyAdapter, :PostgreSQLAdapter)

      record = CacheMeWithVersion.create
      record_from_db = CacheMeWithVersion.find(record.id)
      assert_not_called(record_from_db, :updated_at) do
        record_from_db.cache_version
      end

      assert_equal record.cache_version, record_from_db.cache_version
    end

    test "cache_version does not truncate zeros when timestamp ends in zeros" do
      skip("Mysql2, Trilogy, and PostgreSQL don't return a string value for updated_at") if current_adapter?(:Mysql2Adapter, :TrilogyAdapter, :PostgreSQLAdapter)

      travel_to Time.now.beginning_of_day do
        record = CacheMeWithVersion.create
        record_from_db = CacheMeWithVersion.find(record.id)
        assert_not_called(record_from_db, :updated_at) do
          record_from_db.cache_version
        end

        assert_equal record.cache_version, record_from_db.cache_version
      end
    end

    test "cache_version calls updated_at when the value is generated at create time" do
      record = CacheMeWithVersion.create
      assert_called(record, :updated_at) do
        record.cache_version
      end
    end

    test "cache_version does NOT call updated_at when value is from the database" do
      skip("Mysql2, Trilogy, and PostgreSQL don't return a string value for updated_at") if current_adapter?(:Mysql2Adapter, :TrilogyAdapter, :PostgreSQLAdapter)

      record = CacheMeWithVersion.create
      record_from_db = CacheMeWithVersion.find(record.id)
      assert_not_called(record_from_db, :updated_at) do
        record_from_db.cache_version
      end
    end

    test "cache_version does not wait for a connection when the pool is exhausted" do
      skip("Mysql2, Trilogy, and PostgreSQL don't return a string value for updated_at") if current_adapter?(:Mysql2Adapter, :TrilogyAdapter, :PostgreSQLAdapter)

      begin
        # A second connection to the shared in-memory test database would have an empty schema.
        CacheMeWithSingleConnection.establish_connection(adapter: "sqlite3", database: ":memory:", max_connections: 1, checkout_timeout: 0.001)
        CacheMeWithSingleConnection.with_connection do |connection|
          main_ractor_connection(connection).create_table(:cache_me_with_versions) { |t| t.timestamps }
          record = CacheMeWithSingleConnection.find(CacheMeWithSingleConnection.create!.id)

          assert_equal record.updated_at.utc.to_fs(:usec), Thread.new { record.cache_version }.value
        end
      ensure
        CacheMeWithSingleConnection.remove_connection
      end
    end

    test "cache_version does call updated_at when the default timezone is local" do
      with_env_tz "America/New_York" do
        with_timezone_config default: :local do
          record = CacheMeWithVersion.create
          record_from_db = CacheMeWithVersion.find(record.id)
          assert_called(record_from_db, :updated_at) do
            record_from_db.cache_version
          end

          assert_equal record.updated_at.utc.to_fs(:usec), record_from_db.cache_version
        end
      end
    end

    unless in_memory_db?
      test "cache_version does call updated_at when the timezone of the database is local" do
        with_env_tz "America/New_York" do
          with_timezone_config default: :utc do
            new_config = ActiveRecord::Base.connection_db_config.configuration_hash.merge(default_timezone: "local")
            ActiveRecord::Base.establish_connection(new_config)
            CacheMeWithVersion.reset_column_information

            record = CacheMeWithVersion.create
            record_from_db = CacheMeWithVersion.find(record.id)
            assert_called(record_from_db, :updated_at) do
              record_from_db.cache_version
            end

            assert_equal record.updated_at.utc.to_fs(:usec), record_from_db.cache_version
          end
        end
      ensure
        ActiveRecord::Base.establish_connection :arunit
        CacheMeWithVersion.reset_column_information
        @connection = ActiveRecord::Base.lease_connection
      end

      test "cache_version is the same from the DB and from the user when only the timezone of the database is utc" do
        with_env_tz "America/New_York" do
          with_timezone_config default: :local do
            new_config = ActiveRecord::Base.connection_db_config.configuration_hash.merge(default_timezone: "utc")
            ActiveRecord::Base.establish_connection(new_config)
            model = Class.new(ActiveRecord::Base) do
              self.table_name = "cache_me_with_versions"
              self.cache_versioning = true
              attribute :updated_at, :datetime
            end

            record = model.create
            assert_equal record.cache_version, model.find(record.id).cache_version
          end
        end
      ensure
        ActiveRecord::Base.establish_connection :arunit
        @connection = ActiveRecord::Base.lease_connection
      end
    end

    test "cache_version does call updated_at when it is assigned via a Time object" do
      record = CacheMeWithVersion.create
      record_from_db = CacheMeWithVersion.find(record.id)
      assert_called(record_from_db, :updated_at) do
        record_from_db.updated_at = Time.now
        record_from_db.cache_version
      end
    end

    test "cache_version does call updated_at when it is assigned via a string" do
      record = CacheMeWithVersion.create
      record_from_db = CacheMeWithVersion.find(record.id)
      assert_called(record_from_db, :updated_at) do
        record_from_db.updated_at = Time.now.to_s
        record_from_db.cache_version
      end
    end

    test "cache_version does call updated_at when it is assigned via a hash" do
      record = CacheMeWithVersion.create
      record_from_db = CacheMeWithVersion.find(record.id)
      assert_called(record_from_db, :updated_at) do
        record_from_db.updated_at = { 1 => 2016, 2 => 11, 3 => 12, 4 => 1, 5 => 2, 6 => 3, 7 => 22 }
        record_from_db.cache_version
      end
    end

    test "updated_at on class but not on instance raises an error" do
      record = CacheMeWithVersion.create
      record_from_db = CacheMeWithVersion.where(id: record.id).select(:id).first
      assert_raises(ActiveModel::MissingAttributeError, match: /'updated_at' for .*CacheMeWithVersion/) do
        record_from_db.cache_version
      end
    end
  end
end
