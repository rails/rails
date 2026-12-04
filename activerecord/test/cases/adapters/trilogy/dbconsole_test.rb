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
          called_with = nil
          find_cmd_and_exec = ->(commands, &args_for) { called_with = [commands, *args_for.call(found)] }

          TrilogyAdapter.stub(:find_cmd_and_exec, find_cmd_and_exec, &block)

          assert_equal args, called_with
        end
    end
  end
end
