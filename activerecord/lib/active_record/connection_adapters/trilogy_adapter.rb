# frozen_string_literal: true

require "active_record/connection_adapters/abstract_mysql_adapter"

gem "trilogy", "~> 2.7"
require "trilogy"

require "active_record/connection_adapters/trilogy/database_statements"

module ActiveRecord
  module ConnectionAdapters
    class TrilogyAdapter < AbstractMysqlAdapter
      ER_BAD_DB_ERROR = 1049
      ER_DBACCESS_DENIED_ERROR = 1044
      ER_ACCESS_DENIED_ERROR = 1045

      ADAPTER_NAME = "Trilogy"

      include Trilogy::DatabaseStatements

      # Trilogy spells its SSL options with underscores, and supports certificate
      # revocation lists, which mysql2 does not.
      self.cli_arg_map = cli_arg_map
        .except(:sslca, :sslcert, :sslcapath, :sslcipher, :sslkey)
        .merge(
          ssl_ca: "--ssl-ca",
          ssl_cert: "--ssl-cert",
          ssl_capath: "--ssl-capath",
          ssl_cipher: "--ssl-cipher",
          ssl_key: "--ssl-key",
          ssl_crl: "--ssl-crl",
          ssl_crlpath: "--ssl-crlpath"
        ).freeze

      SSL_MODES = {
        SSL_MODE_DISABLED: ::Trilogy::SSL_DISABLED,
        SSL_MODE_PREFERRED: ::Trilogy::SSL_PREFERRED_NOVERIFY,
        SSL_MODE_REQUIRED: ::Trilogy::SSL_REQUIRED_NOVERIFY,
        SSL_MODE_VERIFY_CA: ::Trilogy::SSL_VERIFY_CA,
        SSL_MODE_VERIFY_IDENTITY: ::Trilogy::SSL_VERIFY_IDENTITY
      }.freeze

      class << self
        def new_client(config)
          config[:ssl_mode] = parse_ssl_mode(config[:ssl_mode]) if config[:ssl_mode]
          ::Trilogy.new(config)
        rescue ::Trilogy::Error => error
          raise translate_connect_error(config, error)
        end

        def parse_ssl_mode(mode)
          return mode if mode.is_a? Integer

          m = mode.to_s.upcase
          m = "SSL_MODE_#{m}" unless m.start_with? "SSL_MODE_"

          SSL_MODES.fetch(m.to_sym, mode)
        end

        def translate_connect_error(config, error)
          case error.error_code
          when ER_DBACCESS_DENIED_ERROR, ER_BAD_DB_ERROR
            ActiveRecord::NoDatabaseError.db_error(config[:database])
          when ER_ACCESS_DENIED_ERROR
            ActiveRecord::DatabaseConnectionError.username_error(config[:username])
          else
            if error.message.include?("TRILOGY_DNS_ERROR")
              ActiveRecord::DatabaseConnectionError.hostname_error(config[:host])
            else
              ActiveRecord::ConnectionNotEstablished.new(error.message)
            end
          end
        end

        private
          def mariadb_ssl_mode_args(ssl_mode)
            ssl_mode = SSL_MODES.key(ssl_mode) || ssl_mode if ssl_mode.is_a?(Integer)
            super
          end

          def initialize_type_map(m)
            super

            m.register_type(%r(char)i) do |sql_type|
              limit = extract_limit(sql_type)
              Type.lookup(:string, adapter: :trilogy, limit: limit)
            end

            m.register_type %r(^enum)i, Type.lookup(:string, adapter: :trilogy)
            m.register_type %r(^set)i,  Type.lookup(:string, adapter: :trilogy)
          end
      end

      def initialize(config, *)
        config = config.dup

        # Trilogy ignores `socket` if `host is set. We want the opposite to allow
        # configuring UNIX domain sockets via `DATABASE_URL`.
        config.delete(:host) if config[:socket]

        # Set FOUND_ROWS capability on the connection so UPDATE queries returns number of rows
        # matched rather than number of rows updated.
        config[:found_rows] = true

        if config[:prepared_statements]
          raise ArgumentError, "Trilogy currently doesn't support prepared statements. Remove `prepared_statements: true` from your database configuration."
        end

        super
      end

      TYPE_MAP = Type::TypeMap.new.tap { |m| initialize_type_map(m) }

      def active?
        @lock.synchronize do
          if connected?
            # ping either raises or return true
            begin
              with_deadline(@raw_connection, &:ping)
            rescue ::Trilogy::Error
              false
            rescue ActiveRecord::DeadlineExceededError => error
              abandon_connection(error)
              false
            else
              verified!
            end
          else
            false
          end
        end
      end

      def discard!
        @lock.synchronize do
          super
          @raw_connection&.discard!
          @raw_connection = nil
        end
      end

      private
        def error_number(exception)
          exception.error_code if exception.respond_to?(:error_code)
        end

        def connect
          check_deadline!
          deadline = ActiveSupport.deadline

          connect_timeout_was = @config.fetch(:connect_timeout, 5) || @config[:write_timeout]
          # Trilogy's connect_timeout doesn't cover the TLS upgrade and the authentication, which wait with these.
          read_timeout_was = @config[:read_timeout]
          write_timeout_was = @config[:write_timeout]

          connect_timeout = clamp_timeout(deadline, connect_timeout_was)
          read_timeout = clamp_timeout(deadline, read_timeout_was)
          write_timeout = clamp_timeout(deadline, write_timeout_was)

          if connect_timeout == connect_timeout_was && read_timeout == read_timeout_was && write_timeout == write_timeout_was
            @raw_connection = self.class.new_client(@config)
          else
            @raw_connection = self.class.new_client(@config.merge(connect_timeout:, read_timeout:, write_timeout:))
            @raw_connection.read_timeout = read_timeout_was
            @raw_connection.write_timeout = write_timeout_was
          end
        rescue ConnectionNotEstablished => ex
          check_deadline!
          raise ex.set_pool(@pool)
        end

        def reconnect
          @raw_connection&.close
          @raw_connection = nil
          connect
        end

        def get_full_version
          with_raw_connection(allow_retry: true, materialize_transactions: false) do |conn|
            conn.server_info[:version]
          end
        end

        def translate_exception(exception, message:, sql:, binds:)
          if exception.is_a?(::Trilogy::TimeoutError) && !exception.error_code
            return ActiveRecord::AdapterTimeout.new(message, sql: sql, binds: binds, connection_pool: @pool)
          end

          case exception
          when ::Trilogy::ConnectionClosed, ::Trilogy::EOFError, ::Trilogy::SSLError
            return ConnectionFailed.new(message, connection_pool: @pool)
          when ::Trilogy::Error
            if exception.is_a?(SystemCallError) || exception.message.include?("TRILOGY_INVALID_SEQUENCE_ID")
              return ConnectionFailed.new(message, connection_pool: @pool)
            end
          end

          super
        end

        ActiveRecord::Type.register(:immutable_string, adapter: :trilogy) do |_, **args|
          Type::ImmutableString.new(true: "1", false: "0", **args)
        end

        ActiveRecord::Type.register(:string, adapter: :trilogy) do |_, **args|
          Type::String.new(true: "1", false: "0", **args)
        end

        ActiveRecord::Type.register(:unsigned_integer, Type::UnsignedInteger, adapter: :trilogy)
    end

    ActiveSupport.run_load_hooks(:active_record_trilogyadapter, TrilogyAdapter)
  end
end
