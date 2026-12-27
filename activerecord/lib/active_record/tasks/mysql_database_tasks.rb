# frozen_string_literal: true

module ActiveRecord
  module Tasks # :nodoc:
    class MySQLDatabaseTasks < AbstractTasks # :nodoc:
      def create
        establish_connection(configuration_hash_without_database)
        connection.create_database(db_config.database, creation_options)
        establish_connection
      end

      def drop
        establish_connection
        connection.drop_database(db_config.database)
      end

      def purge
        establish_connection(configuration_hash_without_database)
        connection.recreate_database(db_config.database, creation_options)
        establish_connection
      end

      def charset
        connection.charset
      end

      def structure_dump(filename, extra_flags)
        command = structure_dump_command
        args = prepare_command_options(command)
        args.concat(["--result-file", "#{filename}"])
        args.concat(["--no-data"])
        args.concat(["--routines"])
        args.concat(["--skip-comments"])

        ignore_tables = ActiveRecord.schema_ignored_tables
        if ignore_tables.any?
          ignored = with_target_connection do |conn|
            conn.data_sources.select { |table| ignore_tables.any? { |pattern| pattern === table } }
          end
          args += ignored.map { |table| "--ignore-table=#{db_config.database}.#{table}" }
        end

        args.concat([db_config.database.to_s])
        args.unshift(*extra_flags) if extra_flags

        run_cmd(command, *args)
      end

      def structure_load(filename, extra_flags)
        command = structure_load_command
        args = prepare_command_options(command)
        args.concat(["--database", db_config.database.to_s])
        args.unshift(*extra_flags) if extra_flags

        run_cmd(command, *args, in: filename)
      end

      private
        def structure_dump_command
          structure_command("mariadb-dump", "mysqldump")
        end

        def structure_load_command
          structure_command("mariadb", "mysql")
        end

        def structure_command(mariadb, mysql)
          case client = DatabaseTasks.mysql_structure_client
          when nil
            find_cmd(mariadb, mysql)
          when :mariadb
            find_cmd(mariadb)
          when :mysql
            find_cmd(mysql)
          else
            raise ArgumentError, "unknown mysql_structure_client #{client.inspect}, expected :mysql or :mariadb"
          end
        end

        def creation_options
          Hash.new.tap do |options|
            options[:charset]     = configuration_hash[:encoding]   if configuration_hash.include?(:encoding)
            options[:collation]   = configuration_hash[:collation]  if configuration_hash.include?(:collation)
          end
        end

        def prepare_command_options(command)
          db_config.adapter_class.cli_args_for(command, configuration_hash)
        end
    end
  end
end
