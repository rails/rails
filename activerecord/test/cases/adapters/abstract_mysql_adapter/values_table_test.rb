# frozen_string_literal: true

require "cases/helper"

module ActiveRecord
  module ConnectionAdapters
    class AbstractMysqlAdapter
      class ValuesTableTest < ActiveRecord::AbstractMysqlTestCase
        def setup
          @connection = ActiveRecord::Base.lease_connection
          rows = [ [ 1, 2 ], [ 3, 4 ] ].map do |row|
            row.map { |value| Arel::Nodes::BindParam.new(value) }
          end
          @values_table = Arel::Nodes::ValuesTable.new("owners", [ "id", "author_id" ], rows)
        end

        def test_values_table_is_a_table_value_constructor
          with_database_version("8.0.19") do
            assert_equal "(VALUES ROW(?, ?), ROW(?, ?)) AS `owners`(`id`, `author_id`)", to_sql
          end
        end

        # MariaDB's table value constructor takes the rows bare.
        def test_values_table_on_mariadb_is_a_table_value_constructor
          with_database_version("11.7.0", mariadb: true) do
            assert_equal "(VALUES (?, ?), (?, ?)) AS `owners`(`id`, `author_id`)", to_sql
          end
        end

        # The `VALUES` table value constructor arrived in 8.0.19.
        def test_values_table_before_8_0_19_selects_the_rows
          with_database_version("8.0.18") do
            assert_equal "(SELECT ? AS `id`, ? AS `author_id` UNION ALL SELECT ?, ?) AS `owners`", to_sql
          end
        end

        # MariaDB has had the column alias list to name one with since 11.7.
        def test_values_table_on_mariadb_before_11_7_selects_the_rows
          with_database_version("11.6.2", mariadb: true) do
            assert_equal "(SELECT ? AS `id`, ? AS `author_id` UNION ALL SELECT ?, ?) AS `owners`", to_sql
          end
        end

        private
          def to_sql
            @connection.visitor.compile(@values_table, Arel::Collectors::SQLString.new)
          end

          def with_database_version(version, mariadb: false, &block)
            @connection.stub(:mariadb?, mariadb) do
              @connection.stub(:database_version, AbstractAdapter::Version.new(version), &block)
            end
          end
      end
    end
  end
end
