# frozen_string_literal: true

require "generators/generators_test_helper"
require "rails/generators/rails/db/system/change/change_generator"

module Rails
  module Generators
    module Db
      module System
        class ChangeGeneratorTest < Rails::Generators::TestCase
          include GeneratorsTestHelper

          setup do
            copy_gemfile <<~ENTRY
              # Use sqlite3 as the database for Active Record
              gem "sqlite3"
            ENTRY

            copy_dockerfile
            copy_devcontainer_files
          end

          test "change to invalid database" do
            output = capture(:stderr) do
              run_generator ["--to", "invalid-db"]
            end

            assert_match <<~MSG.squish, output
              Invalid value for --to option.
              Supported preconfigurations are:
              mysql, trilogy, postgresql, sqlite3, mariadb-mysql, mariadb-trilogy.
            MSG
          end

          test "change to postgresql" do
            run_generator ["--to", "postgresql"]

            assert_file("config/database.yml") do |content|
              assert_match "adapter: postgresql", content
              assert_match "database: tmp_production", content
              assert_match "host: <%= ENV[\"DB_HOST\"] %>", content
            end

            assert_file("Gemfile") do |content|
              assert_match "# Use pg as the database for Active Record", content
              assert_match 'gem "pg", "~> 1.1"', content
            end

            assert_file("Dockerfile") do |content|
              assert_match "g++ gcc git libpq-dev libyaml-dev make pkg-config", content
              assert_match "curl libjemalloc2 libvips postgresql-client", content
            end

            assert_devcontainer_json_file do |content|
              assert_equal "postgres", content["containerEnv"]["DB_HOST"]
              assert_includes content["features"].keys, "ghcr.io/rails/devcontainer/features/postgres-client"
            end

            assert_compose_file do |compose_config|
              assert_includes compose_config["services"]["rails-app"]["depends_on"], "postgres"

              expected_postgres_config = {
                "image" => "postgres:18",
                "restart" => "unless-stopped",
                "networks" => ["default"],
                "volumes" => ["postgres-data:/var/lib/postgresql"],
                "environment" => {
                  "POSTGRES_USER" => "postgres",
                  "POSTGRES_PASSWORD" => "postgres"
                }
              }

              assert_equal expected_postgres_config, compose_config["services"]["postgres"]
              assert_includes compose_config["volumes"].keys, "postgres-data"
            end
          end

          test "changing to postgresql removes the sqlite3 devcontainer feature" do
            devcontainer_file = File.join(destination_root, ".devcontainer/devcontainer.json")
            devcontainer = JSON.parse(File.read(devcontainer_file), allow_comments: true)
            devcontainer["features"]["ghcr.io/rails/devcontainer/features/sqlite3"] = {}
            File.write(devcontainer_file, JSON.pretty_generate(devcontainer))

            run_generator ["--to", "postgresql"]

            assert_devcontainer_json_file do |content|
              assert_not_includes content["features"].keys, "ghcr.io/rails/devcontainer/features/sqlite3"
              assert_includes content["features"].keys, "ghcr.io/rails/devcontainer/features/postgres-client"
            end
          end

          test "change to mysql" do
            run_generator ["--to", "mysql"]

            assert_file("config/database.yml") do |content|
              assert_match "adapter: mysql2", content
              assert_match "database: tmp_production", content
            end

            assert_file("Gemfile") do |content|
              assert_match "# Use mysql2 as the database for Active Record", content
              assert_match 'gem "mysql2", "~> 0.5"', content
            end

            assert_file("Dockerfile") do |content|
              assert_match "default-libmysqlclient-dev g++ gcc git libyaml-dev make pkg-config", content
              assert_match "curl default-mysql-client libjemalloc2 libvips", content
            end

            assert_devcontainer_json_file do |content|
              assert_equal "mysql", content["containerEnv"]["DB_HOST"]
              assert_equal({}, content["features"]["ghcr.io/rails/devcontainer/features/mysql-client"])
            end

            assert_compose_file do |compose_config|
              assert_includes compose_config["services"]["rails-app"]["depends_on"], "mysql"

              expected_mysql_config = {
                "image" => "mysql:9.7",
                "restart" => "unless-stopped",
                "environment" => {
                  "MYSQL_ALLOW_EMPTY_PASSWORD" => "true",
                  "MYSQL_ROOT_HOST" => "%"
                },
                "volumes" => ["mysql-data:/var/lib/mysql"],
                "networks" => ["default"],
              }

              assert_equal expected_mysql_config, compose_config["services"]["mysql"]
              assert_includes compose_config["volumes"].keys, "mysql-data"
            end
          end

          test "change to sqlite3" do
            run_generator ["--to", "sqlite3"]

            assert_file("config/database.yml") do |content|
              assert_match "adapter: sqlite3", content
              assert_match "storage/development.sqlite3", content
            end

            assert_file("Gemfile") do |content|
              assert_match "# Use sqlite3 as the database for Active Record", content
              assert_match 'gem "sqlite3", ">= 2.1"', content
            end

            assert_file("Dockerfile") do |content|
              assert_match "g++ gcc git libyaml-dev make pkg-config", content
              assert_match "curl libjemalloc2 libvips sqlite3", content
            end

            assert_devcontainer_json_file do |content|
              assert_not_includes content["containerEnv"].keys, "DB_HOST"
            end
          end

          test "change to trilogy" do
            run_generator ["--to", "trilogy"]

            assert_file("config/database.yml") do |content|
              assert_match "adapter: trilogy", content
              assert_match "database: tmp_production", content
            end

            assert_file("Gemfile") do |content|
              assert_match "# Use trilogy as the database for Active Record", content
              assert_match 'gem "trilogy", "~> 2.7"', content
            end

            assert_file("Dockerfile") do |content|
              assert_match "g++ gcc git libyaml-dev make pkg-config", content
              assert_match "curl default-mysql-client libjemalloc2 libvips", content
              assert_no_match "default-libmysqlclient-dev", content
            end
          end

          test "change to mariadb" do
            run_generator ["--to", "mariadb-mysql"]

            assert_devcontainer_json_file do |content|
              assert_match "mariadb", content["containerEnv"]["DB_HOST"]
            end

            assert_compose_file do |compose_config|
              assert_includes compose_config["services"]["rails-app"]["depends_on"], "mariadb"

              expected_mariadb_config = {
                "image" => "mariadb:10.5",
                "restart" => "unless-stopped",
                "networks" => ["default"],
                "volumes" => ["mariadb-data:/var/lib/mysql"],
                "environment" => {
                  "MARIADB_ALLOW_EMPTY_ROOT_PASSWORD" => "true",
                },
              }

              assert_equal expected_mariadb_config, compose_config["services"]["mariadb"]
              assert_includes compose_config["volumes"].keys, "mariadb-data"
            end
          end

          test "changing the database preserves unrelated Gemfile entries" do
            entries = <<~GEMS
              # The sqlite3 adapter is also used by another app.
              gem "solid_queue" # also supports sqlite3
              gem "pg_search", require: "pg"
              gem "activerecord-postgis-adapter" # uses pg
              gem "my-pg-helper"
              gem "pg" + "-search"
              example = <<~RUBY
                # Use sqlite3 as the database for Active Record
                gem "sqlite3", ">= 2.1"
              RUBY
            GEMS
            copy_gemfile <<~GEMS
              # Use sqlite3 as the database for Active Record
              gem "sqlite3"
              #{entries}
            GEMS

            run_generator ["--to", "postgresql"]

            assert_file("Gemfile") do |content|
              assert_includes content, %(gem "pg", "~> 1.1"\n#{entries})
            end
          end

          test "changing a grouped database gem updates the generated comment and version" do
            copy_gemfile <<~GEMS
              # Use postgresql as the database for Active Record
              group :production do
                self.gem('pg',
                  # Keep production on a supported adapter version.
                  '>= 1.1', '< 2', require: false) # production adapter
              end
            GEMS

            run_generator ["--to", "mysql"]

            assert_file("Gemfile") do |content|
              assert_includes content, <<~GEMS
                # Use mysql2 as the database for Active Record
                group :production do
                  self.gem("mysql2",
                    # Keep production on a supported adapter version.
                    "~> 0.5", require: false) # production adapter
                end
              GEMS
            end
          end

          test "changing the database preserves custom adapter arguments" do
            copy_gemfile <<~GEMS
              adapter_options = { require: false, platforms: :mri }
              gem "sqlite3", ">= 2.1", adapter_options
            GEMS
            gemfile = File.join(destination_root, "Gemfile")
            original = File.read(gemfile)

            run_generator ["--to", "mysql"]
            assert_equal original.sub('"sqlite3", ">= 2.1"', '"mysql2", "~> 0.5"'), File.read(gemfile)
          end

          test "a malformed Gemfile leaves the database configuration untouched" do
            copy_gemfile "gem("
            output = capture(:stderr) { run_generator ["--to", "mysql"] }

            assert_match "Could not update Gemfile", output
            assert_no_file "config/database.yml"
          end

          test "change from versioned gem to other versioned gem" do
            run_generator ["--to", "sqlite3"]
            run_generator ["--to", "mysql", "--force"]

            assert_file("config/database.yml") do |content|
              assert_match "adapter: mysql2", content
              assert_match "database: tmp_production", content
            end

            assert_file("Gemfile") do |content|
              assert_match "# Use mysql2 as the database for Active Record", content
              assert_match 'gem "mysql2", "~> 0.5"', content
            end
          end

          test "change from a gem whose name extends a database name" do
            run_generator ["--to", "mysql"]
            run_generator ["--to", "postgresql", "--force"]

            assert_file("Gemfile") do |content|
              assert_match "# Use pg as the database for Active Record\n", content
              assert_match 'gem "pg", "~> 1.1"', content
            end
          end

          test "change database build packages with additional Dockerfile packages" do
            dockerfile = File.join(destination_root, "Dockerfile")
            content = File.read(dockerfile).sub("make pkg-config", "make node-gyp pkg-config python-is-python3")
            File.write(dockerfile, content)

            run_generator ["--to", "mysql"]
            run_generator ["--to", "postgresql", "--force"]

            assert_file("Dockerfile") do |content|
              assert_match "g++ gcc git libpq-dev libyaml-dev make node-gyp pkg-config python-is-python3", content
              assert_no_match "default-libmysqlclient-dev", content
            end

            run_generator ["--to", "sqlite3", "--force"]

            assert_file("Dockerfile") do |content|
              assert_match "g++ gcc git libyaml-dev make node-gyp pkg-config python-is-python3", content
              assert_no_match "libpq-dev", content
            end
          end

          test "change database build packages in an older Dockerfile" do
            dockerfile = File.join(destination_root, "Dockerfile")
            content = File.read(dockerfile).sub(
              "g++ gcc git libyaml-dev make pkg-config", "build-essential git libyaml-dev pkg-config"
            )
            File.write(dockerfile, content)

            run_generator ["--to", "postgresql"]

            assert_file("Dockerfile") do |content|
              assert_match "build-essential git libpq-dev libyaml-dev pkg-config", content
            end

            run_generator ["--to", "mysql", "--force"]

            assert_file("Dockerfile") do |content|
              assert_match "build-essential default-libmysqlclient-dev git libyaml-dev pkg-config", content
              assert_no_match "libpq-dev", content
            end
          end

          test "change database runtime packages without libvips" do
            dockerfile = File.join(destination_root, "Dockerfile")
            content = File.read(dockerfile).sub("curl libjemalloc2 libvips sqlite3", "curl libjemalloc2 sqlite3")
            File.write(dockerfile, content)

            run_generator ["--to", "postgresql"]

            assert_file("Dockerfile") do |content|
              assert_match "curl libjemalloc2 postgresql-client", content
              assert_no_match "libvips", content
              assert_no_match "sqlite3", content
            end

            run_generator ["--to", "mysql", "--force"]

            assert_file("Dockerfile") do |content|
              assert_match "curl default-mysql-client libjemalloc2", content
              assert_no_match "libvips", content
              assert_no_match "postgresql-client", content
            end
          end

          test "change from db with devcontainer service to one without" do
            copy_minimal_devcontainer_compose_file

            run_generator ["--to", "mysql"]
            run_generator ["--to", "sqlite3", "--force"]

            assert_devcontainer_json_file do |content|
              assert_not_includes content["containerEnv"].keys, "DB_HOST"
              assert_not_includes content["features"].keys, "ghcr.io\/rails\/devcontainer\/features\/mysql-client"
            end

            assert_compose_file do |compose_config|
              assert_not_includes compose_config["services"]["rails-app"].keys, "depends_on"
              assert_not_includes compose_config["services"].keys, "mysql"
              assert_not_includes compose_config.keys, "volumes"
            end
          end
        end
      end
    end
  end
end
