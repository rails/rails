# frozen_string_literal: true

require "cases/helper"
require "support/connection_helper"

class ActiveSchemaTest < ActiveRecord::AbstractMysqlTestCase
  include ConnectionHelper

  def setup
    ActiveRecord::Base.lease_connection.singleton_class.class_eval do
      alias_method :execute_without_stub, :execute
      def execute(sql, name = nil)
        ActiveSupport::Notifications.instrumenter.instrument(
          "sql.active_record",
          sql: sql,
          name: name,
          connection: self) do
          sql
        end
      end

      alias_method :execute_batch_without_stub, :execute_batch
      def execute_batch(statements, name = nil, **kwargs)
        statements.each do |sql|
          ActiveSupport::Notifications.instrumenter.instrument(
            "sql.active_record",
            sql: sql,
            name: name,
            connection: self) do
            sql
          end
        end.join(";\n")
      end
    end
  end

  teardown do
    reset_pool
  end

  def test_add_index
    expected = "CREATE INDEX `index_people_on_last_name` ON `people` (`last_name`)"
    assert_equal expected, add_index(:people, :last_name, length: nil)

    expected = "CREATE INDEX `index_people_on_last_name` ON `people` (`last_name`(10))"
    assert_equal expected, add_index(:people, :last_name, length: 10)

    expected = "CREATE INDEX `index_people_on_last_name_and_first_name` ON `people` (`last_name`(15), `first_name`(15))"
    assert_equal expected, add_index(:people, [:last_name, :first_name], length: 15)
    assert_equal expected, add_index(:people, ["last_name", "first_name"], length: 15)

    expected = "CREATE INDEX `index_people_on_last_name_and_first_name` ON `people` (`last_name`(15), `first_name`)"
    assert_equal expected, add_index(:people, [:last_name, :first_name], length: { last_name: 15 })
    assert_equal expected, add_index(:people, ["last_name", "first_name"], length: { last_name: 15 })

    expected = "CREATE INDEX `index_people_on_last_name_and_first_name` ON `people` (`last_name`(15), `first_name`(10))"
    assert_equal expected, add_index(:people, [:last_name, :first_name], length: { last_name: 15, first_name: 10 })
    assert_equal expected, add_index(:people, ["last_name", :first_name], length: { last_name: 15, "first_name" => 10 })

    %w(SPATIAL FULLTEXT UNIQUE).each do |type|
      expected = "CREATE #{type} INDEX `index_people_on_last_name` ON `people` (`last_name`)"
      assert_equal expected, add_index(:people, :last_name, type: type)
    end

    %w(btree hash).each do |using|
      expected = "CREATE INDEX `index_people_on_last_name` USING #{using} ON `people` (`last_name`)"
      assert_equal expected, add_index(:people, :last_name, using: using)
    end

    expected = "CREATE INDEX `index_people_on_last_name` USING btree ON `people` (`last_name`(10))"
    assert_equal expected, add_index(:people, :last_name, length: 10, using: :btree)

    %i(default copy inplace instant).each do |algorithm|
      expected = "CREATE INDEX `index_people_on_last_name` USING btree ON `people` (`last_name`(10)) ALGORITHM = #{algorithm.upcase}"
      assert_equal expected, add_index(:people, :last_name, length: 10, using: :btree, algorithm: algorithm)
    end

    with_real_execute do
      add_index(:people, :first_name)
      assert_true index_exists?(:people, :first_name)

      assert_nothing_raised do
        add_index(:people, :first_name, if_not_exists: true)
      end
    end

    assert_raise ArgumentError do
      add_index(:people, :last_name, algorithm: :coyp)
    end

    assert_raise ArgumentError do
      add_index(:people, :last_name, lock: :invalid)
    end

    expected = "CREATE INDEX `index_people_on_last_name_and_first_name` USING btree ON `people` (`last_name`(15), `first_name`(15))"
    assert_equal expected, add_index(:people, [:last_name, :first_name], length: 15, using: :btree)
  end

  def test_add_index_with_lock
    %i(default none shared exclusive).each do |lock|
      expected = "CREATE INDEX `index_people_on_last_name` ON `people` (`last_name`) LOCK = #{lock.upcase}"
      assert_equal expected, add_index(:people, :last_name, lock: lock)
    end
  end

  def test_add_index_with_algorithm_and_lock
    expected = "CREATE INDEX `index_people_on_last_name` ON `people` (`last_name`) ALGORITHM = INPLACE LOCK = NONE"
    assert_equal expected, add_index(:people, :last_name, algorithm: :inplace, lock: :none)
  end

  def test_remove_index_with_algorithm_and_lock
    with_real_execute do
      ActiveRecord::Base.lease_connection.create_table(:delete_me) { |t| t.string :name }
      ActiveRecord::Base.lease_connection.add_index(:delete_me, :name)
      ActiveRecord::Base.lease_connection.remove_index(:delete_me, :name, algorithm: :inplace, lock: :none)
      assert_false ActiveRecord::Base.lease_connection.index_exists?(:delete_me, :name)
    ensure
      ActiveRecord::Base.lease_connection.drop_table(:delete_me) rescue nil
    end
  end

  def test_index_in_create
    %w(SPATIAL FULLTEXT UNIQUE).each do |type|
      expected = /\ACREATE TABLE `people` \(#{type} INDEX `index_people_on_last_name` \(`last_name`\)\)/
      actual = ActiveRecord::Base.lease_connection.create_table(:people, id: false) do |t|
        t.index :last_name, type: type
      end
      assert_match expected, actual
    end

    expected = /\ACREATE TABLE `people` \(INDEX `index_people_on_last_name` USING btree \(`last_name`\(10\)\)\)/
    actual = ActiveRecord::Base.lease_connection.create_table(:people, id: false) do |t|
      t.index :last_name, length: 10, using: :btree
    end
    assert_match expected, actual
  end

  def test_change_column_with_algorithm_and_lock
    with_real_execute do
      ActiveRecord::Base.lease_connection.create_table(:delete_me) { |t| t.string :name, null: true }
      ActiveRecord::Base.lease_connection.change_column(:delete_me, :name, :string, null: false, algorithm: :inplace, lock: :none)
      col = ActiveRecord::Base.lease_connection.columns(:delete_me).find { |c| c.name == "name" }
      assert_not col.null
    ensure
      ActiveRecord::Base.lease_connection.drop_table(:delete_me) rescue nil
    end
  end

  def test_rename_column_with_algorithm_and_lock
    with_real_execute do
      ActiveRecord::Base.lease_connection.create_table(:delete_me) { |t| t.string :name }
      ActiveRecord::Base.lease_connection.rename_column(:delete_me, :name, :full_name, algorithm: :inplace, lock: :none)
      assert_true ActiveRecord::Base.lease_connection.column_exists?(:delete_me, :full_name)
    ensure
      ActiveRecord::Base.lease_connection.drop_table(:delete_me) rescue nil
    end
  end

  def test_remove_column_with_algorithm_and_lock
    with_real_execute do
      ActiveRecord::Base.lease_connection.create_table(:delete_me) { |t| t.string :name; t.string :email }
      expected = "ALTER TABLE `delete_me` DROP COLUMN `name`, ALGORITHM = INPLACE, LOCK = NONE"
      assert_queries_match(expected) do
        ActiveRecord::Base.lease_connection.remove_column(:delete_me, :name, algorithm: :inplace, lock: :none)
      end
      assert_false ActiveRecord::Base.lease_connection.column_exists?(:delete_me, :name)
    ensure
      ActiveRecord::Base.lease_connection.drop_table(:delete_me) rescue nil
    end
  end

  def test_remove_columns_with_algorithm_and_lock
    with_real_execute do
      ActiveRecord::Base.lease_connection.create_table(:delete_me) { |t| t.string :name; t.string :email; t.string :phone }
      expected = "ALTER TABLE `delete_me` DROP COLUMN `name`, DROP COLUMN `email`, ALGORITHM = INPLACE, LOCK = NONE"
      assert_queries_match(expected) do
        ActiveRecord::Base.lease_connection.remove_columns(:delete_me, :name, :email, algorithm: :inplace, lock: :none)
      end
      assert_false ActiveRecord::Base.lease_connection.column_exists?(:delete_me, :name)
      assert_false ActiveRecord::Base.lease_connection.column_exists?(:delete_me, :email)

      assert_raises(ArgumentError) do
        ActiveRecord::Base.lease_connection.remove_columns(:delete_me, :phone, algorithm: :invalid)
      end
      assert_true ActiveRecord::Base.lease_connection.column_exists?(:delete_me, :phone)
    ensure
      ActiveRecord::Base.lease_connection.drop_table(:delete_me) rescue nil
    end
  end

  def test_remove_columns_with_algorithm_and_lock_in_bulk_change
    expected = "ALTER TABLE `people` DROP COLUMN `first_name`, DROP COLUMN `last_name`, ALGORITHM = INPLACE, LOCK = NONE"
    assert_queries_match(expected) do
      ActiveRecord::Base.lease_connection.change_table(:people, bulk: true) do |t|
        t.remove :first_name, :last_name, algorithm: :inplace, lock: :none
      end
    end
  end

  def test_remove_timestamps_with_algorithm_and_lock
    with_real_execute do
      ActiveRecord::Base.lease_connection.create_table(:delete_me) { |t| t.timestamps }
      expected = "ALTER TABLE `delete_me` DROP COLUMN `updated_at`, DROP COLUMN `created_at`, ALGORITHM = INPLACE, LOCK = NONE"
      assert_queries_match(expected) do
        ActiveRecord::Base.lease_connection.remove_timestamps(:delete_me, algorithm: :inplace, lock: :none)
      end
      assert_false ActiveRecord::Base.lease_connection.column_exists?(:delete_me, :updated_at)
      assert_false ActiveRecord::Base.lease_connection.column_exists?(:delete_me, :created_at)
    ensure
      ActiveRecord::Base.lease_connection.drop_table(:delete_me) rescue nil
    end
  end

  def test_remove_timestamps_with_invalid_algorithm
    with_real_execute do
      ActiveRecord::Base.lease_connection.create_table(:delete_me) { |t| t.timestamps }
      assert_raises(ArgumentError) do
        ActiveRecord::Base.lease_connection.remove_timestamps(:delete_me, algorithm: :invalid)
      end
      assert_true ActiveRecord::Base.lease_connection.column_exists?(:delete_me, :updated_at)
      assert_true ActiveRecord::Base.lease_connection.column_exists?(:delete_me, :created_at)
    ensure
      ActiveRecord::Base.lease_connection.drop_table(:delete_me) rescue nil
    end
  end

  def test_remove_timestamps_with_invalid_lock
    with_real_execute do
      ActiveRecord::Base.lease_connection.create_table(:delete_me) { |t| t.timestamps }
      assert_raises(ArgumentError) do
        ActiveRecord::Base.lease_connection.remove_timestamps(:delete_me, lock: :invalid)
      end
      assert_true ActiveRecord::Base.lease_connection.column_exists?(:delete_me, :updated_at)
      assert_true ActiveRecord::Base.lease_connection.column_exists?(:delete_me, :created_at)
    ensure
      ActiveRecord::Base.lease_connection.drop_table(:delete_me) rescue nil
    end
  end

  def test_remove_timestamps_with_algorithm_and_lock_in_bulk_change
    with_real_execute do
      ActiveRecord::Base.lease_connection.create_table(:delete_me) { |t| t.string :name; t.timestamps }
      expected = "ALTER TABLE `delete_me` DROP COLUMN `name`, DROP COLUMN `updated_at`, DROP COLUMN `created_at`, ALGORITHM = INPLACE, LOCK = NONE"
      assert_queries_match(expected) do
        ActiveRecord::Base.lease_connection.change_table(:delete_me, bulk: true) do |t|
          t.remove :name
          t.remove_timestamps algorithm: :inplace, lock: :none
        end
      end
      assert_false ActiveRecord::Base.lease_connection.column_exists?(:delete_me, :name)
      assert_false ActiveRecord::Base.lease_connection.column_exists?(:delete_me, :updated_at)
      assert_false ActiveRecord::Base.lease_connection.column_exists?(:delete_me, :created_at)
    ensure
      ActiveRecord::Base.lease_connection.drop_table(:delete_me) rescue nil
    end
  end

  def test_remove_timestamps_with_algorithm_and_lock_in_change_table
    with_real_execute do
      ActiveRecord::Base.lease_connection.create_table(:delete_me) { |t| t.timestamps }
      expected = "ALTER TABLE `delete_me` DROP COLUMN `updated_at`, DROP COLUMN `created_at`, ALGORITHM = INPLACE, LOCK = NONE"
      assert_queries_match(expected) do
        ActiveRecord::Base.lease_connection.change_table(:delete_me) do |t|
          t.remove_timestamps algorithm: :inplace, lock: :none
        end
      end
      assert_false ActiveRecord::Base.lease_connection.column_exists?(:delete_me, :updated_at)
      assert_false ActiveRecord::Base.lease_connection.column_exists?(:delete_me, :created_at)
    ensure
      ActiveRecord::Base.lease_connection.drop_table(:delete_me) rescue nil
    end
  end

  def test_revert_add_timestamps_with_algorithm_and_lock
    migration = Class.new(ActiveRecord::Migration::Current) do
      def change
        add_timestamps :delete_me, algorithm: :inplace, lock: :none
      end
    end

    with_real_execute do
      ActiveRecord::Base.lease_connection.create_table(:delete_me)
      migration.new.suppress_messages do
        migration.migrate(:up)
        expected = "ALTER TABLE `delete_me` DROP COLUMN `updated_at`, DROP COLUMN `created_at`, ALGORITHM = INPLACE, LOCK = NONE"
        assert_queries_match(expected) do
          migration.migrate(:down)
        end
      end
      assert_false ActiveRecord::Base.lease_connection.column_exists?(:delete_me, :updated_at)
      assert_false ActiveRecord::Base.lease_connection.column_exists?(:delete_me, :created_at)
    ensure
      ActiveRecord::Base.lease_connection.drop_table(:delete_me) rescue nil
    end
  end

  def test_remove_reference_with_algorithm_and_lock
    with_real_execute do
      ActiveRecord::Base.lease_connection.create_table(:delete_me) do |t|
        t.references :user
      end

      expected = "ALTER TABLE `delete_me` DROP COLUMN `user_id`, ALGORITHM = INPLACE, LOCK = NONE"
      assert_queries_match(expected) do
        ActiveRecord::Base.lease_connection.remove_reference(:delete_me, :user, algorithm: :inplace, lock: :none)
      end
      assert_false ActiveRecord::Base.lease_connection.column_exists?(:delete_me, :user_id)
    ensure
      ActiveRecord::Base.lease_connection.drop_table(:delete_me) rescue nil
    end
  end

  def test_remove_references_with_algorithm_and_lock_in_bulk_change
    expected = "ALTER TABLE `people` DROP COLUMN `best_friend_id`, ALGORITHM = INPLACE, LOCK = NONE"
    assert_queries_match(expected) do
      ActiveRecord::Base.lease_connection.change_table(:people, bulk: true) do |t|
        t.remove_references :best_friend, algorithm: :inplace, lock: :none
      end
    end
  end

  def test_add_foreign_key_with_algorithm_and_lock
    with_real_execute do
      ActiveRecord::Base.lease_connection.create_table(:delete_me) { |t| t.references :parent }

      expected = /\AALTER TABLE `delete_me` ADD CONSTRAINT `fk_rails_\w+`\s+FOREIGN KEY \(`parent_id`\)\s+REFERENCES `delete_me` \(`id`\)\s*, ALGORITHM = COPY, LOCK = SHARED\z/
      assert_queries_match(expected) do
        ActiveRecord::Base.lease_connection.add_foreign_key(:delete_me, :delete_me, column: :parent_id, algorithm: :copy, lock: :shared)
      end
      assert_true ActiveRecord::Base.lease_connection.foreign_key_exists?(:delete_me, column: :parent_id)
    ensure
      ActiveRecord::Base.lease_connection.drop_table(:delete_me) rescue nil
    end
  end

  def test_remove_foreign_key_with_algorithm_and_lock
    with_real_execute do
      ActiveRecord::Base.lease_connection.create_table(:delete_me) { |t| t.references :parent, foreign_key: { to_table: :delete_me } }

      expected = /\AALTER TABLE `delete_me` DROP FOREIGN KEY `?fk_rails_\w+`?, ALGORITHM = INPLACE, LOCK = NONE\z/
      assert_queries_match(expected) do
        ActiveRecord::Base.lease_connection.remove_foreign_key(:delete_me, column: :parent_id, algorithm: :inplace, lock: :none)
      end
      assert_false ActiveRecord::Base.lease_connection.foreign_key_exists?(:delete_me, column: :parent_id)
    ensure
      ActiveRecord::Base.lease_connection.drop_table(:delete_me) rescue nil
    end
  end

  def test_remove_foreign_key_with_invalid_algorithm
    with_real_execute do
      ActiveRecord::Base.lease_connection.create_table(:delete_me) { |t| t.references :parent, foreign_key: { to_table: :delete_me } }

      assert_raises(ArgumentError) do
        ActiveRecord::Base.lease_connection.remove_foreign_key(:delete_me, column: :parent_id, algorithm: :invalid)
      end
      assert_true ActiveRecord::Base.lease_connection.foreign_key_exists?(:delete_me, column: :parent_id)
    ensure
      ActiveRecord::Base.lease_connection.drop_table(:delete_me) rescue nil
    end
  end

  def test_add_foreign_key_with_algorithm_and_lock_in_bulk_change
    with_real_execute do
      ActiveRecord::Base.lease_connection.create_table(:delete_me) { |t| t.references :parent }

      expected = /\AALTER TABLE `delete_me` ADD CONSTRAINT `fk_rails_\w+`\s+FOREIGN KEY \(`parent_id`\)\s+REFERENCES `delete_me` \(`id`\)\s*, ALGORITHM = COPY\z/
      assert_queries_match(expected) do
        ActiveRecord::Base.lease_connection.change_table(:delete_me, bulk: true) do |t|
          t.foreign_key :delete_me, column: :parent_id, algorithm: :copy
        end
      end
      assert_true ActiveRecord::Base.lease_connection.foreign_key_exists?(:delete_me, column: :parent_id)
    ensure
      ActiveRecord::Base.lease_connection.drop_table(:delete_me) rescue nil
    end
  end

  def test_remove_reference_with_foreign_key_and_algorithm_and_lock
    with_real_execute do
      ActiveRecord::Base.lease_connection.create_table(:delete_me) { |t| t.references :parent, foreign_key: { to_table: :delete_me } }

      expected = /\AALTER TABLE `delete_me` DROP FOREIGN KEY `?fk_rails_\w+`?, DROP COLUMN `parent_id`, ALGORITHM = INPLACE, LOCK = NONE\z/
      assert_queries_match(expected, count: 1) do
        ActiveRecord::Base.lease_connection.remove_reference(:delete_me, :parent, foreign_key: { to_table: :delete_me }, algorithm: :inplace, lock: :none)
      end
      assert_false ActiveRecord::Base.lease_connection.foreign_key_exists?(:delete_me, column: :parent_id)
      assert_false ActiveRecord::Base.lease_connection.column_exists?(:delete_me, :parent_id)
    ensure
      ActiveRecord::Base.lease_connection.drop_table(:delete_me) rescue nil
    end
  end

  def test_remove_reference_with_foreign_key_and_invalid_algorithm_drops_nothing
    with_real_execute do
      ActiveRecord::Base.lease_connection.create_table(:delete_me) { |t| t.references :parent, foreign_key: { to_table: :delete_me } }

      assert_raises(ArgumentError) do
        ActiveRecord::Base.lease_connection.remove_reference(:delete_me, :parent, foreign_key: { to_table: :delete_me }, algorithm: :invalid)
      end
      assert_true ActiveRecord::Base.lease_connection.foreign_key_exists?(:delete_me, column: :parent_id)
      assert_true ActiveRecord::Base.lease_connection.column_exists?(:delete_me, :parent_id)
    ensure
      ActiveRecord::Base.lease_connection.drop_table(:delete_me) rescue nil
    end
  end

  def test_remove_reference_with_foreign_key_and_algorithm_and_lock_if_exists
    with_real_execute do
      ActiveRecord::Base.lease_connection.create_table(:delete_me) { |t| t.references :parent, foreign_key: { to_table: :delete_me } }

      ActiveRecord::Base.lease_connection.remove_foreign_key(:delete_me, column: :parent_id)
      expected = "ALTER TABLE `delete_me` DROP COLUMN `parent_id`, ALGORITHM = INPLACE, LOCK = NONE"
      assert_queries_match(expected, count: 1) do
        ActiveRecord::Base.lease_connection.remove_reference(:delete_me, :parent, foreign_key: { to_table: :delete_me }, if_exists: true, algorithm: :inplace, lock: :none)
      end
      assert_false ActiveRecord::Base.lease_connection.column_exists?(:delete_me, :parent_id)

      assert_no_queries_match(/ALTER TABLE/) do
        ActiveRecord::Base.lease_connection.remove_reference(:delete_me, :parent, foreign_key: { to_table: :delete_me }, if_exists: true, algorithm: :inplace, lock: :none)
      end
    ensure
      ActiveRecord::Base.lease_connection.drop_table(:delete_me) rescue nil
    end
  end

  def test_remove_reference_with_foreign_key_if_exists_option
    with_real_execute do
      ActiveRecord::Base.lease_connection.create_table(:delete_me) { |t| t.references :parent, foreign_key: { to_table: :delete_me } }

      ActiveRecord::Base.lease_connection.remove_foreign_key(:delete_me, column: :parent_id)
      expected = "ALTER TABLE `delete_me` DROP COLUMN `parent_id`, ALGORITHM = INPLACE, LOCK = NONE"
      assert_queries_match(expected, count: 1) do
        ActiveRecord::Base.lease_connection.remove_reference(:delete_me, :parent, foreign_key: { to_table: :delete_me, if_exists: true }, algorithm: :inplace, lock: :none)
      end
      assert_false ActiveRecord::Base.lease_connection.column_exists?(:delete_me, :parent_id)
    ensure
      ActiveRecord::Base.lease_connection.drop_table(:delete_me) rescue nil
    end
  end

  def test_remove_reference_with_foreign_key_drops_other_foreign_keys_on_the_column
    with_real_execute do
      connection = ActiveRecord::Base.lease_connection
      connection.create_table(:delete_me_too)
      connection.create_table(:delete_me) { |t| t.references :parent }
      connection.add_foreign_key :delete_me, :delete_me, column: :parent_id, name: "fk_delete_me_a"
      connection.add_foreign_key :delete_me, :delete_me_too, column: :parent_id, name: "fk_delete_me_b"

      expected = /\AALTER TABLE `delete_me` DROP FOREIGN KEY `?fk_delete_me_a`?, DROP FOREIGN KEY `?fk_delete_me_b`?, DROP COLUMN `parent_id`\z/
      assert_queries_match(expected, count: 1) do
        connection.remove_reference(:delete_me, :parent, foreign_key: { to_table: :delete_me })
      end
      assert_false connection.foreign_key_exists?(:delete_me, column: :parent_id)
      assert_false connection.column_exists?(:delete_me, :parent_id)
    ensure
      connection.drop_table(:delete_me) rescue nil
      connection.drop_table(:delete_me_too) rescue nil
    end
  end

  def test_index_in_bulk_change
    %w(SPATIAL FULLTEXT UNIQUE).each do |type|
      expected = "ALTER TABLE `people` ADD #{type} INDEX `index_people_on_last_name` (`last_name`)"
      assert_queries_match(expected) do
        ActiveRecord::Base.lease_connection.change_table(:people, bulk: true) do |t|
          t.index :last_name, type: type
        end
      end
    end

    expected = "ALTER TABLE `people` ADD INDEX `index_people_on_last_name` USING btree (`last_name`(10)), ALGORITHM = COPY"
    assert_queries_match(expected) do
      ActiveRecord::Base.lease_connection.change_table(:people, bulk: true) do |t|
        t.index :last_name, length: 10, using: :btree, algorithm: :copy
      end
    end

    expected = "ALTER TABLE `people` ADD INDEX `index_people_on_last_name` USING btree (`last_name`(10)), ALGORITHM = INPLACE, LOCK = NONE"
    assert_queries_match(expected) do
      ActiveRecord::Base.lease_connection.change_table(:people, bulk: true) do |t|
        t.index :last_name, length: 10, using: :btree, algorithm: :inplace, lock: :none
      end
    end
  end

  def test_multiple_indexes_in_bulk_change_emit_algorithm_and_lock_once
    expected = "ALTER TABLE `people` ADD INDEX `index_people_on_last_name` (`last_name`), " \
               "ADD INDEX `index_people_on_first_name` (`first_name`), ALGORITHM = INPLACE, LOCK = NONE"
    assert_queries_match(expected) do
      ActiveRecord::Base.lease_connection.change_table(:people, bulk: true) do |t|
        t.index :last_name, algorithm: :inplace, lock: :none
        t.index :first_name, algorithm: :inplace, lock: :none
      end
    end
  end

  def test_algorithm_and_lock_apply_to_bulk_add_column
    expected = "ALTER TABLE `people` ADD `last_name` varchar(255), ADD `first_name` varchar(255), ALGORITHM = INPLACE, LOCK = NONE"
    assert_queries_match(expected) do
      ActiveRecord::Base.lease_connection.change_table(:people, bulk: true) do |t|
        t.column :last_name, :string, algorithm: :inplace, lock: :none
        t.column :first_name, :string
      end
    end
  end

  def test_drop_table
    assert_equal "DROP TABLE `people`", drop_table(:people)
  end

  def test_drop_tables
    assert_equal "DROP TABLE `people`, `sobrinho`", drop_table(:people, :sobrinho)
  end

  def test_create_mysql_database_with_encoding
    assert_equal "CREATE DATABASE `matt` DEFAULT CHARACTER SET `utf8mb4`", create_database(:matt)
    assert_equal "CREATE DATABASE `aimonetti` DEFAULT CHARACTER SET `latin1`", create_database(:aimonetti, charset: "latin1")
    assert_equal "CREATE DATABASE `matt_aimonetti` DEFAULT COLLATE `utf8mb4_bin`", create_database(:matt_aimonetti, collation: "utf8mb4_bin")
  end

  def test_recreate_mysql_database_with_encoding
    create_database(:luca, charset: "latin1")
    assert_equal "CREATE DATABASE `luca` DEFAULT CHARACTER SET `latin1`", recreate_database(:luca, charset: "latin1")
  end

  def test_add_column
    assert_equal "ALTER TABLE `people` ADD `last_name` varchar(255)", add_column(:people, :last_name, :string)
  end

  def test_add_column_with_algorithm_and_lock
    expected = "ALTER TABLE `people` ADD `last_name` varchar(255), ALGORITHM = INPLACE, LOCK = NONE"
    assert_equal expected, add_column(:people, :last_name, :string, algorithm: :inplace, lock: :none)
  end

  def test_add_column_with_limit
    assert_equal "ALTER TABLE `people` ADD `key` varchar(32)", add_column(:people, :key, :string, limit: 32)
  end

  def test_drop_table_with_specific_database
    assert_equal "DROP TABLE `otherdb`.`people`", drop_table("otherdb.people")
  end

  def test_drop_tables_with_specific_database
    assert_equal "DROP TABLE `otherdb`.`people`, `otherdb`.`sobrinho`", drop_table("otherdb.people", "otherdb.sobrinho")
  end

  def test_add_timestamps
    with_real_execute do
      ActiveRecord::Base.lease_connection.create_table :delete_me
      ActiveRecord::Base.lease_connection.add_timestamps :delete_me, null: true
      assert_true column_exists?("delete_me", "updated_at", "datetime")
      assert_true column_exists?("delete_me", "created_at", "datetime")
    ensure
      ActiveRecord::Base.lease_connection.drop_table :delete_me rescue nil
    end
  end

  def test_remove_timestamps
    with_real_execute do
      ActiveRecord::Base.lease_connection.create_table :delete_me do |t|
        t.timestamps null: true
      end
      ActiveRecord::Base.lease_connection.remove_timestamps :delete_me, null: true
      assert_false column_exists?("delete_me", "updated_at", "datetime")
      assert_false column_exists?("delete_me", "created_at", "datetime")
    ensure
      ActiveRecord::Base.lease_connection.drop_table :delete_me rescue nil
    end
  end

  def test_indexes_in_create
    expected = /\ACREATE TEMPORARY TABLE `temp` \(INDEX `index_temp_on_zip` \(`zip`\)\) AS SELECT id, name, zip FROM a_really_complicated_query/
    actual = ActiveRecord::Base.lease_connection.create_table(:temp, temporary: true, as: "SELECT id, name, zip FROM a_really_complicated_query") do |t|
      t.index :zip
    end

    assert_match expected, actual
  end

  private
    def with_real_execute
      ActiveRecord::Base.lease_connection.singleton_class.class_eval do
        alias_method :execute_with_stub, :execute
        remove_method :execute
        alias_method :execute, :execute_without_stub

        alias_method :execute_batch_with_stub, :execute_batch
        remove_method :execute_batch
        alias_method :execute_batch, :execute_batch_without_stub
      end

      yield
    ensure
      ActiveRecord::Base.lease_connection.singleton_class.class_eval do
        remove_method :execute
        alias_method :execute, :execute_with_stub

        remove_method :execute_batch
        alias_method :execute_batch, :execute_batch_with_stub
      end
    end

    def method_missing(...)
      ActiveRecord::Base.lease_connection.public_send(...)
    end
end
