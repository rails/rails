# frozen_string_literal: true

module ActiveRecord
  module Tasks # :nodoc:
    class SQLiteDatabaseTasks < AbstractTasks # :nodoc:
      def initialize(db_config, root = ActiveRecord::Tasks::DatabaseTasks.root)
        @db_config = db_config
        @root = root
      end

      def create
        file = ConnectionAdapters::SQLite3Adapter.resolve_path(db_config.database)
        raise DatabaseAlreadyExists if File.exist?(file)

        establish_connection
        connection
      end

      def drop
        file = ConnectionAdapters::SQLite3Adapter.resolve_path(db_config.database, root: root)
        FileUtils.rm(file)
        FileUtils.rm_f(["#{file}-shm", "#{file}-wal"])
      rescue Errno::ENOENT => error
        raise NoDatabaseError.new(error.message)
      end

      def purge
        connection.disconnect!
        drop
      rescue NoDatabaseError
      ensure
        create
        connection.reconnect!
      end

      def structure_dump(filename, extra_flags)
        args = []
        args.concat(Array(extra_flags)) if extra_flags
        args << db_config.database

        ignore_tables = ActiveRecord.schema_ignored_tables
        if ignore_tables.any?
          condition = with_target_connection do |conn|
            ignored = conn.data_sources.select { |table| ignore_tables.any? { |pattern| pattern === table } }
            ignored.map { |table| conn.quote(table) }.join(", ")
          end
          args << "SELECT sql || ';' FROM sqlite_master WHERE tbl_name NOT IN (#{condition}) ORDER BY tbl_name, type DESC, name"
        else
          args << ".schema --nosys"
        end

        run_cmd("sqlite3", *args, out: filename)
      end

      def structure_load(filename, extra_flags)
        args = []
        args.concat(extra_flags) if extra_flags
        args << db_config.database
        run_cmd("sqlite3", *args, in: filename)
      end

      def check_current_protected_environment!(db_config, migration_class, expected_environment: nil)
        database = db_config.database.to_s
        if expected_environment && database != ":memory:" && !database.start_with?("file:")
          # A connection would create a missing file; URI names must be resolved by SQLite itself.
          return unless File.exist?(ConnectionAdapters::SQLite3Adapter.resolve_path(database, root: root))
        end

        super
      rescue ActiveRecord::StatementInvalid => e
        case e.cause
        when SQLite3::ReadOnlyException
        else
          raise e
        end
      end

      private
        attr_reader :root

        def establish_connection(config = db_config)
          ActiveRecord::Base.establish_connection(config)
          connection.connect!
        end
    end
  end
end
