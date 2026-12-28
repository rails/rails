# frozen_string_literal: true

require "cases/helper"
require "active_record/tasks/database_tasks"
require "support/client_binaries_helper"

class MysqlStructureClientTest < ActiveRecord::AbstractMysqlTestCase
  include ClientBinariesHelper

  def setup
    @configuration = {
      "adapter"  => ActiveRecord::Base.connection_db_config.adapter,
      "database" => "test-db"
    }
    stub_path
  end

  def teardown
    restore_path
  end

  def test_structure_dump_runs_mysqldump_when_mysql_structure_client_is_mysql
    put_on_path("mariadb-dump", "mysqldump")
    filename = "awesome-file.sql"
    expected_command = [client_path("mysqldump"), "--result-file", filename, "--no-data", "--routines", "--skip-comments", "test-db", {}]

    ActiveRecord::Tasks::DatabaseTasks.with(mysql_structure_client: :mysql) do
      assert_called_with(Kernel, :system, expected_command, returns: true) do
        ActiveRecord::Tasks::DatabaseTasks.structure_dump(@configuration, filename)
      end
    end
  end

  def test_structure_dump_runs_mariadb_dump_when_mysql_structure_client_is_mariadb
    put_on_path("mariadb-dump", "mysqldump")
    filename = "awesome-file.sql"
    expected_command = [client_path("mariadb-dump"), "--result-file", filename, "--no-data", "--routines", "--skip-comments", "test-db", {}]

    ActiveRecord::Tasks::DatabaseTasks.with(mysql_structure_client: :mariadb) do
      assert_called_with(Kernel, :system, expected_command, returns: true) do
        ActiveRecord::Tasks::DatabaseTasks.structure_dump(@configuration, filename)
      end
    end
  end

  def test_structure_dump_does_not_run_mariadb_dump_when_mysql_structure_client_is_mysql
    put_on_path("mariadb-dump")
    filename = "awesome-file.sql"
    expected_command = ["mysqldump", "--result-file", filename, "--no-data", "--routines", "--skip-comments", "test-db", {}]

    ActiveRecord::Tasks::DatabaseTasks.with(mysql_structure_client: :mysql) do
      assert_called_with(Kernel, :system, expected_command, returns: true) do
        ActiveRecord::Tasks::DatabaseTasks.structure_dump(@configuration, filename)
      end
    end
  end

  def test_structure_dump_does_not_run_mysqldump_when_mysql_structure_client_is_mariadb
    put_on_path("mysqldump")
    filename = "awesome-file.sql"
    expected_command = ["mariadb-dump", "--result-file", filename, "--no-data", "--routines", "--skip-comments", "test-db", {}]

    ActiveRecord::Tasks::DatabaseTasks.with(mysql_structure_client: :mariadb) do
      assert_called_with(Kernel, :system, expected_command, returns: true) do
        ActiveRecord::Tasks::DatabaseTasks.structure_dump(@configuration, filename)
      end
    end
  end

  def test_structure_dump_raises_on_an_unknown_mysql_structure_client
    error = assert_raises(ArgumentError) do
      ActiveRecord::Tasks::DatabaseTasks.with(mysql_structure_client: :postgresql) do
        ActiveRecord::Tasks::DatabaseTasks.structure_dump(@configuration, "awesome-file.sql")
      end
    end

    assert_equal "unknown mysql_structure_client :postgresql, expected :mysql or :mariadb", error.message
  end

  def test_structure_load_runs_mysql_when_mysql_structure_client_is_mysql
    put_on_path("mariadb", "mysql")
    filename = "awesome-file.sql"
    expected_command = [client_path("mysql"), "--database", "test-db", { in: filename }]

    ActiveRecord::Tasks::DatabaseTasks.with(mysql_structure_client: :mysql) do
      assert_called_with(Kernel, :system, expected_command, returns: true) do
        ActiveRecord::Tasks::DatabaseTasks.structure_load(@configuration, filename)
      end
    end
  end

  def test_structure_load_runs_mariadb_when_mysql_structure_client_is_mariadb
    put_on_path("mariadb", "mysql")
    filename = "awesome-file.sql"
    expected_command = [client_path("mariadb"), "--database", "test-db", { in: filename }]

    ActiveRecord::Tasks::DatabaseTasks.with(mysql_structure_client: :mariadb) do
      assert_called_with(Kernel, :system, expected_command, returns: true) do
        ActiveRecord::Tasks::DatabaseTasks.structure_load(@configuration, filename)
      end
    end
  end

  def test_structure_load_does_not_run_mariadb_when_mysql_structure_client_is_mysql
    put_on_path("mariadb")
    filename = "awesome-file.sql"
    expected_command = ["mysql", "--database", "test-db", { in: filename }]

    ActiveRecord::Tasks::DatabaseTasks.with(mysql_structure_client: :mysql) do
      assert_called_with(Kernel, :system, expected_command, returns: true) do
        ActiveRecord::Tasks::DatabaseTasks.structure_load(@configuration, filename)
      end
    end
  end

  def test_structure_load_does_not_run_mysql_when_mysql_structure_client_is_mariadb
    put_on_path("mysql")
    filename = "awesome-file.sql"
    expected_command = ["mariadb", "--database", "test-db", { in: filename }]

    ActiveRecord::Tasks::DatabaseTasks.with(mysql_structure_client: :mariadb) do
      assert_called_with(Kernel, :system, expected_command, returns: true) do
        ActiveRecord::Tasks::DatabaseTasks.structure_load(@configuration, filename)
      end
    end
  end
end
