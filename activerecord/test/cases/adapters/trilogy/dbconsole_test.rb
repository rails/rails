# frozen_string_literal: true

require "cases/helper"

module ActiveRecord
  module ConnectionAdapters
    class TrilogyDbConsoleTest < ActiveRecord::TrilogyTestCase
      def test_trilogy
        config = make_db_config(adapter: "trilogy", database: "db")

        assert_find_cmd_and_exec_called_with([%w[mariadb mysql], "db"]) do
          TrilogyAdapter.dbconsole(config)
        end
      end

      def test_mysql_full
        config = make_db_config(
          adapter:     "trilogy",
          database:    "db",
          host:        "localhost",
          port:        1234,
          socket:      "socket",
          username:    "user",
          password:    "qwerty",
          encoding:    "UTF-8",
          ssl_ca:      "/path/to/ca-cert.pem",
          ssl_cert:    "/path/to/client-cert.pem",
          ssl_capath:  "/path/to/cacerts",
          ssl_cipher:  "DHE-RSA-AES256-SHA",
          ssl_key:     "/path/to/client-key.pem",
          ssl_crl:     "/path/to/crl.pem",
          ssl_crlpath: "/path/to/crls",
          ssl_mode:    "VERIFY_IDENTITY"
        )

        args = [
          %w[mariadb mysql],
          "--host=localhost",
          "--port=1234",
          "--socket=socket",
          "--user=user",
          "--default-character-set=UTF-8",
          "--ssl-mode=VERIFY_IDENTITY",
          "--ssl-ca=/path/to/ca-cert.pem",
          "--ssl-cert=/path/to/client-cert.pem",
          "--ssl-capath=/path/to/cacerts",
          "--ssl-cipher=DHE-RSA-AES256-SHA",
          "--ssl-key=/path/to/client-key.pem",
          "--ssl-crl=/path/to/crl.pem",
          "--ssl-crlpath=/path/to/crls",
          "-p", "db"
        ]

        assert_find_cmd_and_exec_called_with(args) do
          TrilogyAdapter.dbconsole(config)
        end
      end

      def test_mysql_ignores_ssl_options_trilogy_does_not_accept
        config = make_db_config(
          adapter:   "trilogy",
          database:  "db",
          sslca:     "/path/to/ca-cert.pem",
          sslcapath: "/path/to/cacerts"
        )

        assert_find_cmd_and_exec_called_with([%w[mariadb mysql], "db"]) do
          TrilogyAdapter.dbconsole(config)
        end
      end

      def test_mysql_passes_trilogy_ssl_mode_constants_to_mariadb_as_the_options_it_has
        {
          ::Trilogy::SSL_DISABLED => %w[--skip-ssl --skip-ssl-verify-server-cert],
          ::Trilogy::SSL_PREFERRED_NOVERIFY => %w[--ssl --skip-ssl-verify-server-cert],
          ::Trilogy::SSL_REQUIRED_NOVERIFY => %w[--ssl --ssl-verify-server-cert],
          ::Trilogy::SSL_VERIFY_CA => %w[--ssl --ssl-verify-server-cert],
          ::Trilogy::SSL_VERIFY_IDENTITY => %w[--ssl --ssl-verify-server-cert]
        }.each do |ssl_mode, options|
          config = make_db_config(adapter: "trilogy", database: "db", ssl_mode: ssl_mode)

          assert_find_cmd_and_exec_called_with([%w[mariadb mysql], *options, "db"], found: "/usr/bin/mariadb") do
            TrilogyAdapter.dbconsole(config)
          end
        end
      end

      def test_mysql_passes_an_unknown_trilogy_ssl_mode_constant_to_mariadb_as_it_is
        config = make_db_config(adapter: "trilogy", database: "db", ssl_mode: 99)

        assert_find_cmd_and_exec_called_with([%w[mariadb mysql], "--ssl-mode=99", "db"], found: "/usr/bin/mariadb") do
          TrilogyAdapter.dbconsole(config)
        end
      end

      def test_mysql_include_password
        config = make_db_config(adapter: "trilogy", database: "db", username: "user", password: "qwerty")

        assert_find_cmd_and_exec_called_with([%w[mariadb mysql], "--user=user", "--password=qwerty", "db"]) do
          TrilogyAdapter.dbconsole(config, include_password: true)
        end
      end

      private
        def make_db_config(config)
          ActiveRecord::DatabaseConfigurations::HashConfig.new("test", "primary", config)
        end

        def assert_find_cmd_and_exec_called_with(args, found: "mysql", &block)
          commands, *argv = args

          assert_called_with(TrilogyAdapter, :find_cmd, [commands], returns: found) do
            assert_called_with(TrilogyAdapter, :exec, [found, *argv], &block)
          end
        end
    end
  end
end
