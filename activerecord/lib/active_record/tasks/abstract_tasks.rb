# frozen_string_literal: true

module ActiveRecord
  module Tasks # :nodoc:
    class AbstractTasks # :nodoc:
      def self.using_database_configurations?
        true
      end

      def initialize(db_config)
        @db_config = db_config
        @configuration_hash = db_config.configuration_hash
      end

      def charset
        connection.encoding
      end

      def collation
        connection.collation
      end

      def check_current_protected_environment!(db_config, migration_class, expected_environment: nil)
        with_temporary_pool(db_config, migration_class) do |pool|
          migration_context = pool.migration_context
          current = expected_environment || migration_context.current_environment
          stored  = migration_context.last_stored_environment

          if migration_context.protected_environment?
            raise ActiveRecord::ProtectedEnvironmentError.new(stored)
          end

          if stored && stored != current
            raise ActiveRecord::EnvironmentMismatchError.new(current: current, stored: stored)
          end
        rescue ActiveRecord::NoDatabaseError
        rescue ActiveRecord::NoEnvironmentInSchemaError
          raise unless expected_environment

          raise ActiveRecord::NoEnvironmentInSchemaError.new(environment: expected_environment), cause: nil
        end
      end

      private
        attr_reader :db_config, :configuration_hash

        def connection
          ActiveRecord::Base.lease_connection
        end

        def establish_connection(config = db_config)
          ActiveRecord::Base.establish_connection(config)
        end

        # The database a task operates on is not necessarily the one
        # +ActiveRecord::Base+ is connected to, so anything read out of the
        # database itself has to come from a connection to +db_config+.
        def with_target_connection
          connection = db_config.new_connection
          yield connection
        ensure
          connection&.disconnect!
        end

        def configuration_hash_without_database
          configuration_hash.merge(database: nil)
        end

        def find_cmd(*commands)
          ConnectionAdapters::AbstractAdapter.find_cmd(commands) || commands.last
        end

        def run_cmd(cmd, *args, **opts)
          fail run_cmd_error(cmd, args, opts) unless Kernel.system(cmd, *args, opts)
        end

        def run_cmd_error(cmd, args, opts = {})
          msg = +"failed to execute:\n"
          msg << "#{cmd} #{filter_sensitive_args(args).join(' ')}"
          msg << " < #{opts[:in]}" if opts[:in]
          msg << " > #{opts[:out]}" if opts[:out]
          msg << "\n\n"
          msg << "Please check the output above for any errors and make sure that `#{cmd}` is installed in your PATH and has proper permissions.\n\n"
          msg
        end

        # The failed command is echoed back, so anything secret it was given has
        # to be kept out of the message.
        def filter_sensitive_args(args)
          filtered = "--password=#{ActiveSupport::ParameterFilter::FILTERED}"
          args.map { |arg| arg.to_s.sub(/\A--password=.+/m, filtered) }
        end

        def with_temporary_pool(db_config, migration_class, clobber: false)
          original_db_config = migration_class.connection_db_config
          pool = migration_class.connection_handler.establish_connection(db_config, clobber: clobber)

          yield pool
        ensure
          migration_class.connection_handler.establish_connection(original_db_config, clobber: clobber)
        end
    end
  end
end
