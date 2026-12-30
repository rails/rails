# frozen_string_literal: true

require "tempfile"

module ActiveRecord
  module Tasks # :nodoc:
    class PostgreSQLDatabaseTasks < AbstractTasks # :nodoc:
      DEFAULT_ENCODING = ENV["CHARSET"] || "utf8"
      ON_ERROR_STOP_1 = "ON_ERROR_STOP=1"
      SQL_COMMENT_BEGIN = "--"

      def create(connection_already_established = false)
        establish_connection(public_schema_config) unless connection_already_established
        translating_maintenance_database_errors { create_database }
        establish_connection
      rescue DatabaseAlreadyExists
        # Do not leave the connection on the maintenance database.
        establish_connection
        raise
      end

      def drop
        establish_connection(public_schema_config)
        translating_maintenance_database_errors { connection.drop_database(db_config.database) }
      end

      def purge
        ActiveRecord::Base.connection_handler.clear_active_connections!(:all)
        drop
        create true
      end

      def structure_dump(filename, extra_flags)
        search_path = \
          case ActiveRecord.dump_schemas
          when :schema_search_path
            configuration_hash[:schema_search_path]
          when :all
            nil
          when String
            ActiveRecord.dump_schemas
          end

        args = ["--schema-only", "--no-privileges", "--no-owner"]
        args.concat(["--file", filename])

        args.concat(Array(extra_flags)) if extra_flags

        unless search_path.blank?
          args += search_path.split(",").map do |part|
            "--schema=#{part.strip}"
          end
        end

        ignore_tables = ActiveRecord.schema_ignored_tables
        dumped_search_path = nil

        with_target_connection do |conn|
          if ignore_tables.any?
            ignored = conn.data_sources.select { |table| ignore_tables.any? { |pattern| pattern === table } }
            args += ignored.flat_map { |table| ["-T", table] }
          end

          dumped_search_path = conn.schema_search_path
        end

        args << db_config.database
        run_cmd("pg_dump", *args)
        remove_sql_header_comments(filename)
        File.open(filename, "a") { |f| f << "SET search_path TO #{dumped_search_path};\n\n" }
      end

      def structure_load(filename, extra_flags)
        args = ["--set", ON_ERROR_STOP_1, "--quiet", "--no-psqlrc", "--output", File::NULL]
        args.concat(Array(extra_flags)) if extra_flags
        args.concat(["--file", filename])
        args << db_config.database
        run_cmd("psql", *args)
      end

      private
        def encoding
          configuration_hash[:encoding] || DEFAULT_ENCODING
        end

        def public_schema_config
          configuration_hash.except(:maintenance_database).merge(database: maintenance_database, schema_search_path: "public")
        end

        def maintenance_database
          configuration_hash[:maintenance_database] || "postgres"
        end

        def create_database
          options = configuration_hash.merge(encoding: encoding)
          connection.create_database(db_config.database, options)
        rescue DatabaseAlreadyExists
          raise unless invalid_database?

          connection.drop_database(db_config.database)
          connection.create_database(db_config.database, options)
        end

        # An interrupted DROP DATABASE leaves an invalid database. PostgreSQL
        # refuses connections to it, and it can only be dropped.
        def invalid_database?
          connection.select_value(<<~SQL.squish, "SCHEMA").present?
            SELECT 1 FROM pg_database
            WHERE datname = #{connection.quote(db_config.database)} AND datconnlimit = -2
          SQL
        end

        def translating_maintenance_database_errors
          yield
        rescue NoDatabaseError => error
          raise ConnectionNotEstablished, (error.cause || error).message
        end

        def psql_env
          {}.tap do |env|
            env["PGHOST"]         = db_config.host                        if db_config.host
            env["PGPORT"]         = configuration_hash[:port].to_s        if configuration_hash[:port]
            env["PGPASSWORD"]     = configuration_hash[:password].to_s    if configuration_hash[:password]
            env["PGUSER"]         = configuration_hash[:username].to_s    if configuration_hash[:username]
            env["PGSSLMODE"]      = configuration_hash[:sslmode].to_s     if configuration_hash[:sslmode]
            env["PGSSLCERT"]      = configuration_hash[:sslcert].to_s     if configuration_hash[:sslcert]
            env["PGSSLKEY"]       = configuration_hash[:sslkey].to_s      if configuration_hash[:sslkey]
            env["PGSSLROOTCERT"]  = configuration_hash[:sslrootcert].to_s if configuration_hash[:sslrootcert]
          end
        end

        def run_cmd(cmd, *args, **opts)
          fail run_cmd_error(cmd, args, opts) unless Kernel.system(psql_env, cmd, *args, **opts)
        end

        def remove_sql_header_comments(filename)
          removing_comments = true
          tempfile = Tempfile.open("uncommented_structure.sql")
          begin
            File.foreach(filename) do |line|
              next if line.start_with?("\\restrict ")

              if line.start_with?("\\unrestrict ")
                removing_comments = true
                next
              end

              unless removing_comments && (line.start_with?(SQL_COMMENT_BEGIN) || line.blank?)
                tempfile << line
                removing_comments = false
              end
            end
          ensure
            tempfile.close
          end
          FileUtils.cp(tempfile.path, filename)
        end
    end
  end
end
