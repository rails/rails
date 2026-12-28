# frozen_string_literal: true

require "cases/helper"
require "active_record/tasks/database_tasks"
require "support/client_binaries_helper"

class MariadbClientSslModeTest < ActiveRecord::AbstractMysqlTestCase
  include ClientBinariesHelper

  MARIADB_OPTIONS = {
    "disabled" => ["--skip-ssl", "--skip-ssl-verify-server-cert"],
    "preferred" => ["--ssl", "--skip-ssl-verify-server-cert"],
    "required" => ["--ssl", "--ssl-verify-server-cert"],
    "verify_ca" => ["--ssl", "--ssl-verify-server-cert"],
    "verify_identity" => ["--ssl", "--ssl-verify-server-cert"]
  }.freeze

  def setup
    @adapter = ActiveRecord::Base.connection_db_config.adapter
    @configuration = { "adapter" => @adapter, "database" => "test-db" }
    stub_path
  end

  def teardown
    restore_path
  end

  def test_structure_dump_passes_ssl_mode_to_mariadb_dump_as_the_options_it_has
    put_on_path("mariadb-dump")

    MARIADB_OPTIONS.each do |ssl_mode, options|
      assert_structure_dump_runs(client_path("mariadb-dump"), *options, "ssl_mode" => ssl_mode)
    end
  end

  def test_structure_dump_accepts_ssl_mode_in_the_other_forms_the_adapters_accept
    put_on_path("mariadb-dump")

    assert_structure_dump_runs(client_path("mariadb-dump"), "--ssl", "--ssl-verify-server-cert", "ssl_mode" => "VERIFY_IDENTITY")
    assert_structure_dump_runs(client_path("mariadb-dump"), "--ssl", "--ssl-verify-server-cert", "ssl_mode" => "SSL_MODE_REQUIRED")
    assert_structure_dump_runs(client_path("mariadb-dump"), "--ssl", "--skip-ssl-verify-server-cert", "ssl_mode" => :preferred)
  end

  def test_structure_dump_passes_an_unknown_ssl_mode_to_mariadb_dump_as_it_is
    put_on_path("mariadb-dump")

    assert_structure_dump_runs(client_path("mariadb-dump"), "--ssl-mode=bogus", "ssl_mode" => "bogus")
  end

  def test_structure_dump_passes_ssl_mode_to_mariadb_dump_after_the_other_ssl_options
    put_on_path("mariadb-dump")
    ssl_ca = @adapter == "trilogy" ? "ssl_ca" : "sslca"

    assert_structure_dump_runs(
      client_path("mariadb-dump"), "--ssl-ca=/path/to/ca.pem", "--skip-ssl", "--skip-ssl-verify-server-cert",
      "ssl_mode" => "disabled", ssl_ca => "/path/to/ca.pem"
    )
  end

  def test_structure_dump_passes_ssl_mode_to_mysqldump
    put_on_path("mysqldump")

    assert_structure_dump_runs(client_path("mysqldump"), "--ssl-mode=required", "ssl_mode" => "required")
  end

  def test_structure_dump_passes_ssl_mode_to_mysqldump_when_mysql_structure_client_is_mysql
    put_on_path("mariadb-dump", "mysqldump")

    ActiveRecord::Tasks::DatabaseTasks.with(mysql_structure_client: :mysql) do
      assert_structure_dump_runs(client_path("mysqldump"), "--ssl-mode=required", "ssl_mode" => "required")
    end
  end

  def test_structure_dump_passes_ssl_mode_to_mysqldump_that_is_a_link_to_mariadb_dump
    put_on_path("mariadb-dump")
    File.symlink(client_path("mariadb-dump"), client_path("mysqldump"))

    ActiveRecord::Tasks::DatabaseTasks.with(mysql_structure_client: :mysql) do
      assert_structure_dump_runs(client_path("mysqldump"), "--ssl-mode=required", "ssl_mode" => "required")
    end
  end

  def test_structure_dump_passes_the_options_of_mariadb_dump_when_it_is_not_on_the_path
    ActiveRecord::Tasks::DatabaseTasks.with(mysql_structure_client: :mariadb) do
      assert_structure_dump_runs("mariadb-dump", "--ssl", "--ssl-verify-server-cert", "ssl_mode" => "required")
    end
  end

  def test_structure_load_passes_ssl_mode_to_mariadb_as_the_options_it_has
    put_on_path("mariadb")
    filename = "awesome-file.sql"
    expected_command = [client_path("mariadb"), "--ssl", "--ssl-verify-server-cert", "--database", "test-db", { in: filename }]

    assert_called_with(Kernel, :system, expected_command, returns: true) do
      ActiveRecord::Tasks::DatabaseTasks.structure_load(@configuration.merge("ssl_mode" => "required"), filename)
    end
  end

  def test_structure_load_passes_ssl_mode_to_mysql
    put_on_path("mysql")
    filename = "awesome-file.sql"
    expected_command = [client_path("mysql"), "--ssl-mode=required", "--database", "test-db", { in: filename }]

    assert_called_with(Kernel, :system, expected_command, returns: true) do
      ActiveRecord::Tasks::DatabaseTasks.structure_load(@configuration.merge("ssl_mode" => "required"), filename)
    end
  end

  def test_dbconsole_passes_ssl_mode_to_mariadb_as_the_options_it_has
    MARIADB_OPTIONS.each do |ssl_mode, options|
      assert_equal [*options, "db"], dbconsole_args(found: "/usr/bin/mariadb", ssl_mode: ssl_mode)
    end
  end

  def test_dbconsole_passes_ssl_mode_to_mariadb_exe_as_the_options_it_has
    assert_equal ["--ssl", "--ssl-verify-server-cert", "db"], dbconsole_args(found: "C:/mariadb/bin/mariadb.exe", ssl_mode: "required")
    assert_equal ["--ssl", "--ssl-verify-server-cert", "db"], dbconsole_args(found: "C:/MariaDB/bin/MariaDB.EXE", ssl_mode: "required")
  end

  def test_dbconsole_passes_ssl_mode_to_mysql
    assert_equal ["--ssl-mode=required", "db"], dbconsole_args(found: "/usr/bin/mysql", ssl_mode: "required")
  end

  def test_dbconsole_passes_ssl_mode_to_a_command_whose_name_only_starts_with_mariadb
    assert_equal ["--ssl-mode=required", "db"], dbconsole_args(found: "/usr/local/bin/mariadb-wrapper", ssl_mode: "required")
    assert_equal ["--ssl-mode=required", "db"], dbconsole_args(found: "/usr/local/bin/mariadb.sh", ssl_mode: "required")
  end

  def test_dbconsole_runs_mariadb_with_the_options_it_has_when_mysql_is_on_the_path_too
    put_on_path("mysql", "mariadb")
    adapter_class = ActiveRecord::Base.connection_db_config.adapter_class
    db_config = ActiveRecord::DatabaseConfigurations::HashConfig.new(
      "test", "primary", { adapter: @adapter, database: "db", username: "user", password: "qwerty", ssl_mode: "required" }
    )
    executed = nil

    adapter_class.stub(:exec, ->(*args) { executed = args }) do
      adapter_class.dbconsole(db_config)
    end

    assert_equal [client_path("mariadb"), "--user=user", "--ssl", "--ssl-verify-server-cert", "-p", "db"], executed
  end

  private
    def assert_structure_dump_runs(command, *options, **configuration)
      filename = "awesome-file.sql"
      expected_command = [command, *options, "--result-file", filename, "--no-data", "--routines", "--skip-comments", "test-db", {}]

      assert_called_with(Kernel, :system, expected_command, returns: true) do
        ActiveRecord::Tasks::DatabaseTasks.structure_dump(@configuration.merge(configuration), filename)
      end
    end

    def dbconsole_args(found:, **configuration)
      adapter_class = ActiveRecord::Base.connection_db_config.adapter_class
      db_config = ActiveRecord::DatabaseConfigurations::HashConfig.new("test", "primary", { adapter: @adapter, database: "db", **configuration })
      executed = nil

      adapter_class.stub(:find_cmd, found) do
        adapter_class.stub(:exec, ->(*args) { executed = args }) do
          adapter_class.dbconsole(db_config)
        end
      end

      assert_equal found, executed.shift
      executed
    end
end
