# frozen_string_literal: true

require "cases/helper"
require "support/schema_dumping_helper"

if ActiveRecord::Base.lease_connection.supports_virtual_columns?
  class PostgresqlVirtualColumnTest < ActiveRecord::PostgreSQLTestCase
    include SchemaDumpingHelper

    class VirtualColumn < ActiveRecord::Base
    end

    def setup
      @connection = ActiveRecord::Base.lease_connection
      @connection.create_table :virtual_columns, force: true do |t|
        t.string  :name
        t.virtual :upper_name,  type: :string,  as: "UPPER(name)", stored: true
        t.virtual :name_length, type: :integer, as: "LENGTH(name)", stored: true
        t.virtual :name_octet_length, type: :integer, as: "OCTET_LENGTH(name)", stored: true
        t.integer :column1
        t.virtual :column2, type: :integer, as: "column1 + 1", stored: true
        if @connection.database_version >= 18_00_00
          t.virtual :column3, type: :integer, as: "column1 + 2", stored: false
          t.virtual :column4, type: :integer, as: "column1 + 3"
        end
      end

      VirtualColumn.create(name: "Rails")
    end

    def test_virtual_column_with_full_inserts
      partial_inserts_was = VirtualColumn.partial_inserts
      VirtualColumn.partial_inserts = false
      assert_nothing_raised do
        VirtualColumn.create!(name: "Rails")
      end
    ensure
      VirtualColumn.partial_inserts = partial_inserts_was
    end

    def teardown
      @connection.drop_table :virtual_columns, if_exists: true
      VirtualColumn.reset_column_information
    end

    def test_virtual_column
      column = VirtualColumn.columns_hash["upper_name"]
      assert_predicate column, :virtual?
      assert_equal "RAILS", VirtualColumn.take.upper_name
    end

    def test_stored_column
      column = VirtualColumn.columns_hash["name_length"]
      assert_predicate column, :virtual?
      assert_predicate column, :virtual_stored? if @connection.database_version >= 18_00_00
      assert_equal 5, VirtualColumn.take.name_length
    end

    def test_change_table
      @connection.change_table :virtual_columns do |t|
        t.virtual :lower_name, type: :string, as: "LOWER(name)", stored: true
      end
      VirtualColumn.reset_column_information
      column = VirtualColumn.columns_hash["lower_name"]
      assert_predicate column, :virtual?
      assert_predicate column, :virtual_stored? if @connection.database_version >= 18_00_00
      assert_equal "rails", VirtualColumn.take.lower_name
    end

    if ActiveRecord::Base.lease_connection.database_version >= 18_00_00
      def test_change_table_as_stored_false
        @connection.change_table :virtual_columns do |t|
          t.virtual :reversed_name, type: :string, as: "REVERSE(name)", stored: false
        end
        VirtualColumn.reset_column_information
        column = VirtualColumn.columns_hash["reversed_name"]
        assert_predicate column, :virtual?
        assert_not_predicate column, :virtual_stored?
        assert_equal "sliaR", VirtualColumn.take.reversed_name
      end

      def test_change_table_without_stored_option
        @connection.change_table :virtual_columns do |t|
          t.virtual :ascii_name, type: :string, as: "ASCII(name)"
        end
        VirtualColumn.reset_column_information
        column = VirtualColumn.columns_hash["ascii_name"]
        assert_predicate column, :virtual?
        assert_not_predicate column, :virtual_stored?
        assert_equal "82", VirtualColumn.take.ascii_name
      end

    else
      def test_non_persisted_column
        message = <<~MSG
          PostgreSQL versions before 18 do not support VIRTUAL (not persisted) generated columns.
          Specify 'stored: true' option for 'invalid_definition'
        MSG

        assert_raise ArgumentError, match: message do
          @connection.change_table :virtual_columns do |t|
            t.virtual :invalid_definition, type: :string, as: "LOWER(name)"
          end
        end
      end
    end

    def test_restore_virtual_column_after_rollback
      column = VirtualColumn.create!(name: "Rails")
      VirtualColumn.transaction do
        column.update!(name: "Ruby")
        assert_equal "RUBY", column.upper_name
        raise ActiveRecord::Rollback
      end

      assert_equal "RAILS", column.attribute_in_database(:upper_name)
      assert_equal ["Rails", "Ruby"], column.name_change_to_be_saved
    end

    def test_schema_dumping
      output = dump_table_schema("virtual_columns")
      assert_match(/t\.virtual\s+"upper_name",\s+type: :string,\s+as: "upper\(\(name\)::text\)", stored: true$/i, output)
      assert_match(/t\.virtual\s+"name_length",\s+type: :integer,\s+as: "length\(\(name\)::text\)", stored: true$/i, output)
      assert_match(/t\.virtual\s+"name_octet_length",\s+type: :integer,\s+as: "octet_length\(\(name\)::text\)", stored: true$/i, output)
      assert_match(/t\.virtual\s+"column2",\s+type: :integer,\s+as: "\(column1 \+ 1\)", stored: true$/i, output)
      if @connection.database_version >= 18_00_00
        assert_match(/t\.virtual\s+"column3",\s+type: :integer,\s+as: "\(column1 \+ 2\)"$/i, output)
        assert_match(/t\.virtual\s+"column4",\s+type: :integer,\s+as: "\(column1 \+ 3\)"$/i, output)
      end
    end

    def test_build_fixture_sql
      fixtures = ActiveRecord::FixtureSet.create_fixtures(FIXTURES_ROOT, :virtual_columns).first
      assert_equal 2, fixtures.size
    end

    def test_readonly_stored_column_is_refreshed_on_update
      model = Class.new(VirtualColumn) { attr_readonly :upper_name }
      record = model.create!(name: "Rails")
      record.update!(name: "Ruby")

      assert_equal "RUBY", record.upper_name
      assert_equal ["RAILS", "RUBY"], record.saved_change_to_upper_name
    end

    def test_touch_with_a_changed_readonly_stored_column
      @connection.add_column :virtual_columns, :updated_at, :datetime
      VirtualColumn.reset_column_information
      model = Class.new(VirtualColumn) { attr_readonly :upper_name }
      record = model.create!(name: "Rails")
      record.update_columns(name: "Ruby")

      assert record.touch
      assert_equal "RUBY", record.upper_name
      assert_not_predicate record, :changed?
    end

    def test_stored_column_is_refreshed_on_touch
      @connection.change_table :virtual_columns do |t|
        t.datetime :updated_at
        t.virtual :updated_year, type: :integer, as: "EXTRACT(YEAR FROM updated_at)", stored: true
      end
      VirtualColumn.reset_column_information

      record = VirtualColumn.create!(name: "Rails", updated_at: Time.utc(2004, 7, 24))
      record.name = "Ruby"
      record.touch(time: Time.utc(2005, 12, 13))

      assert_equal 2005, record.updated_year
      assert_equal [2004, 2005], record.saved_change_to_updated_year
      assert_equal({ "name" => ["Rails", "Ruby"] }, record.changes)
    end

    def test_stored_columns_are_deserialized_on_update
      @connection.change_table :virtual_columns do |t|
        t.jsonb :data
        t.virtual :metadata, type: :jsonb, as: "data - 'hex'", stored: true
        t.virtual :payload, type: :binary, as: "decode(data->>'hex', 'hex')", stored: true
      end
      VirtualColumn.reset_column_information

      record = VirtualColumn.create!(data: { "version" => 1, "hex" => "01" })
      record.update!(data: { "version" => 2, "hex" => "ff" })

      assert_equal({ "version" => 2 }, record.metadata)
      assert_equal "\xFF".b, record.payload
      assert_not_predicate record, :changed?
    end

    def test_stored_column_is_refreshed_on_update_with_optimistic_locking
      with_locked_virtual_columns do |model|
        record = model.create!(amount: 1)
        assert_equal 2, record.doubled_amount

        record.update!(amount: 5)
        assert_equal 10, record.doubled_amount
        assert_equal 1, record.lock_version
      end
    end

    def test_stored_column_is_not_refreshed_on_stale_update_with_optimistic_locking
      with_locked_virtual_columns do |model|
        record = model.create!(amount: 1)
        stale = model.find(record.id)
        record.update!(amount: 5)

        assert_raises(ActiveRecord::StaleObjectError) { stale.update!(amount: 10) }
        assert_equal 0, stale.lock_version
        assert_equal 2, stale.doubled_amount
        assert_equal 10, model.find(record.id).doubled_amount
      end
    end

    def test_virtual_column_does_not_deduplicate_with_regular_column
      @connection.create_table :regular_columns, force: true do |t|
        t.string :name
      end

      regular_model = Class.new(ActiveRecord::Base) { self.table_name = "regular_columns" }

      # Ensure deduplication has seen the virtual column first
      VirtualColumn.columns_hash

      regular_col = regular_model.columns_hash["name"]
      virtual_col = VirtualColumn.columns_hash["upper_name"]

      assert_predicate virtual_col, :virtual?
      assert_not_predicate regular_col, :virtual?
      assert_not_equal regular_col, virtual_col

      # The regular column must not be excluded from inserts
      record = regular_model.create!(name: "hello")
      record.reload
      assert_equal "hello", record.name
    ensure
      @connection.drop_table :regular_columns, if_exists: true
    end

    private
      def with_locked_virtual_columns
        @connection.create_table :locked_virtual_columns, force: true do |t|
          t.integer :amount
          t.virtual :doubled_amount, type: :integer, as: "amount * 2", stored: true
          t.integer :lock_version, default: 0, null: false
        end

        yield Class.new(ActiveRecord::Base) { self.table_name = "locked_virtual_columns" }
      ensure
        @connection.drop_table :locked_virtual_columns, if_exists: true
      end
  end
end
