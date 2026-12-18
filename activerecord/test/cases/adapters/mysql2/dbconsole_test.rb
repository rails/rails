# frozen_string_literal: true

require "cases/helper"

module ActiveRecord
  module ConnectionAdapters
    class Mysql2DbConsoleTest < ActiveRecord::Mysql2TestCase
      def test_mysql
        config = make_db_config(adapter: "mysql2", database: "db")

        assert_find_cmd_and_exec_called_with([%w[mariadb mysql], "db"]) do
          Mysql2Adapter.dbconsole(config)
        end
      end

      def test_mysql_full
        config = make_db_config(
          adapter:   "mysql2",
          database:  "db",
          host:      "localhost",
          port:      1234,
          socket:    "socket",
          username:  "user",
          password:  "qwerty",
          encoding:  "UTF-8",
          sslca:     "/path/to/ca-cert.pem",
          sslcert:   "/path/to/client-cert.pem",
          sslcapath: "/path/to/cacerts",
          sslcipher: "DHE-RSA-AES256-SHA",
          sslkey:    "/path/to/client-key.pem",
          ssl_mode:  "VERIFY_IDENTITY"
        )

        args = [
          %w[mariadb mysql],
          "--host=localhost",
          "--port=1234",
          "--socket=socket",
          "--user=user",
          "--default-character-set=UTF-8",
          "--ssl-ca=/path/to/ca-cert.pem",
          "--ssl-cert=/path/to/client-cert.pem",
          "--ssl-capath=/path/to/cacerts",
          "--ssl-cipher=DHE-RSA-AES256-SHA",
          "--ssl-key=/path/to/client-key.pem",
          "--ssl-mode=VERIFY_IDENTITY",
          "-p", "db"
        ]

        assert_find_cmd_and_exec_called_with(args) do
          Mysql2Adapter.dbconsole(config)
        end
      end

      def test_mysql_include_password
        config = make_db_config(adapter: "mysql2", database: "db", username: "user", password: "qwerty")

        assert_find_cmd_and_exec_called_with([%w[mariadb mysql], "--user=user", "--password=qwerty", "db"]) do
          Mysql2Adapter.dbconsole(config, include_password: true)
        end
      end

      def test_mysql_can_use_alternative_cli
        ActiveRecord.database_cli[:mysql] = "mycli"
        config = make_db_config(adapter: "mysql2", database: "db", database_cli: "mycli")

        assert_find_cmd_and_exec_called_with(["mycli", "db"], found: "mycli") do
          Mysql2Adapter.dbconsole(config)
        end
      ensure
        ActiveRecord.database_cli[:mysql] = %w[mariadb mysql]
      end

      private
        def make_db_config(config)
          ActiveRecord::DatabaseConfigurations::HashConfig.new("test", "primary", config)
        end

        def assert_find_cmd_and_exec_called_with(args, found: "mysql", &block)
          called_with = nil
          find_cmd_and_exec = ->(commands, &args_for) { called_with = [commands, *args_for.call(found)] }

          Mysql2Adapter.stub(:find_cmd_and_exec, find_cmd_and_exec, &block)

          assert_equal args, called_with
        end
    end
  end
end
