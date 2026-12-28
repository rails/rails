# frozen_string_literal: true

require "cases/helper"
require "support/schema_dumping_helper"

if ActiveRecord::Base.lease_connection.supports_check_constraints?
  module ActiveRecord
    class Migration
      class CheckConstraintTest < ActiveRecord::TestCase
        skip_under_ractor_proxy

        include SchemaDumpingHelper

        self.use_transactional_tests = false

        class Trade < ActiveRecord::Base
        end

        setup do
          @connection = ActiveRecord::Base.lease_connection
          @connection.create_table "trades", force: true do |t|
            t.integer :price
            t.integer :quantity
          end

          @connection.create_table "purchases", force: true do |t|
            t.integer :price
            t.integer :quantity
          end

          if current_adapter?(:Mysql2Adapter, :TrilogyAdapter)
            @connection.create_table "constraint_test", force: true do |t|
              t.json :options, default: nil
            end
          end
        end

        teardown do
          @connection.drop_table "trades", if_exists: true rescue nil
          @connection.drop_table "purchases", if_exists: true rescue nil

          if current_adapter?(:Mysql2Adapter, :TrilogyAdapter)
            @connection.drop_table "constraint_test", if_exists: true rescue nil
          end
        end

        def test_check_constraints
          check_constraints = @connection.check_constraints("products")
          assert_equal 1, check_constraints.size

          constraint = check_constraints.first
          assert_equal "products", constraint.table_name
          assert_equal "products_price_check", constraint.name

          if current_adapter?(:Mysql2Adapter, :TrilogyAdapter)
            assert_equal "`price` > `discounted_price`", constraint.expression
          else
            assert_equal "price > discounted_price", constraint.expression
          end

          if current_adapter?(:Mysql2Adapter, :TrilogyAdapter) && supports_json_schema_valid?
            begin
              @connection.add_check_constraint(:constraint_test, <<~SQL,
                json_schema_valid(_utf8mb4'\n        {\n          "oneOf": [\n            {\n              "type": "null"\n            },\n            {\n              "type": "array",\n              "minItems": 1,\n              "items": {\n                "type": "integer",\n                "minimum": 0\n              }\n            }\n          ]\n        }',`options`)
              SQL
              name: "non_empty_test_array")

              constraint = @connection.check_constraints("constraint_test").find { |c| c.name == "non_empty_test_array" }
              assert_includes constraint.expression, "json_schema_valid"
              assert_equal(%q[json_schema_valid(_utf8mb4' { "oneOf": [ { "type": "null" }, { "type": "array", "minItems": 1, "items": { "type": "integer", "minimum": 0 } } ] }',`options`)], constraint.expression)
            ensure
              @connection.remove_check_constraint(:constraint_test, name: "non_empty_test_array", if_exists: true)
            end
          end

          if current_adapter?(:PostgreSQLAdapter)
            begin
              # Test that complex expression is correctly parsed from the database
              @connection.add_check_constraint(:trades,
                "CASE WHEN price IS NOT NULL THEN true ELSE false END", name: "price_is_required")

              constraint = @connection.check_constraints("trades").find { |c| c.name == "price_is_required" }
              assert_includes constraint.expression, "WHEN price IS NOT NULL"
            ensure
              @connection.remove_check_constraint(:trades, name: "price_is_required")
            end
          end
        end

        if current_adapter?(:PostgreSQLAdapter)
          def test_check_constraints_scoped_to_schemas
            @connection.add_check_constraint :trades, "quantity > 0"

            assert_no_changes -> { @connection.check_constraints("trades").size } do
              @connection.create_schema "test_schema"
              @connection.create_table "test_schema.trades" do |t|
                t.integer :quantity
              end
              @connection.add_check_constraint "test_schema.trades", "quantity > 0"
            end
          ensure
            @connection.drop_schema "test_schema"
          end
        end

        def test_add_check_constraint
          @connection.add_check_constraint :trades, "quantity > 0"

          check_constraints = @connection.check_constraints("trades")
          assert_equal 1, check_constraints.size

          constraint = check_constraints.first
          assert_equal "trades", constraint.table_name
          assert_equal "chk_rails_2189e9f96c", constraint.name

          if current_adapter?(:Mysql2Adapter, :TrilogyAdapter)
            assert_equal "`quantity` > 0", constraint.expression
          else
            assert_equal "quantity > 0", constraint.expression
          end
        end

        def test_add_check_constraint_with_if_not_exists_options
          @connection.add_check_constraint :trades, "quantity > 0"
          assert_equal 1, @connection.check_constraints("trades").size

          assert_nothing_raised do
            @connection.add_check_constraint :trades, "quantity > 0", if_not_exists: true
          end

          assert_equal 1, @connection.check_constraints("trades").size
        end

        if supports_non_unique_constraint_name?
          def test_check_constraints_with_same_name_on_different_tables
            @connection.add_check_constraint :trades, "quantity > 0", name: "quantity_check"
            @connection.add_check_constraint :purchases, "price < 100", name: "quantity_check"

            check_constraints = @connection.check_constraints(["trades", "purchases"])

            assert_equal [["quantity_check", "`quantity` > 0"]], check_constraints["trades"].map { |check| [check.name, check.expression] }
            assert_equal [["quantity_check", "`price` < 100"]], check_constraints["purchases"].map { |check| [check.name, check.expression] }
          end

          def test_add_constraint_with_same_name_to_different_table
            @connection.add_check_constraint :trades, "quantity > 0", name: "greater_than_zero"
            @connection.add_check_constraint :purchases, "quantity > 0", name: "greater_than_zero"

            trades_check_constraints = @connection.check_constraints("trades")
            assert_equal 1, trades_check_constraints.size
            trade_constraint = trades_check_constraints.first
            assert_equal "trades", trade_constraint.table_name
            assert_equal "greater_than_zero", trade_constraint.name

            purchases_check_constraints = @connection.check_constraints("purchases")
            assert_equal 1, purchases_check_constraints.size
            purchase_constraint = purchases_check_constraints.first
            assert_equal "purchases", purchase_constraint.table_name
            assert_equal "greater_than_zero", purchase_constraint.name
          end
        end

        def test_add_check_constraint_with_non_existent_table_raises
          e = assert_raises(ActiveRecord::StatementInvalid) do
            @connection.add_check_constraint :refunds, "quantity > 0", name: "quantity_check"
          end
          assert_match(/refunds/, e.message)
        end

        def test_added_check_constraint_ensures_valid_values
          @connection.add_check_constraint :trades, "quantity > 0", name: "quantity_check"

          assert_raises(ActiveRecord::CheckViolation) do
            Trade.create(quantity: -1)
          end
        end

        if ActiveRecord::Base.lease_connection.supports_validate_constraints?
          def test_not_valid_check_constraint
            Trade.create(quantity: -1)

            @connection.add_check_constraint :trades, "quantity > 0", name: "quantity_check", validate: false

            assert_raises(ActiveRecord::CheckViolation) do
              Trade.create(quantity: -1)
            end
          end

          def test_validate_check_constraint_by_name
            @connection.add_check_constraint :trades, "quantity > 0", name: "quantity_check", validate: false
            assert_not_predicate @connection.check_constraints("trades").first, :validated?

            @connection.validate_check_constraint :trades, name: "quantity_check"
            assert_predicate @connection.check_constraints("trades").first, :validated?
          end

          def test_validated_check_constraint_exists
            @connection.add_check_constraint :trades, "quantity > 0", name: "quantity_check", validate: false
            assert_false @connection.check_constraint_exists?(:trades, name: "quantity_check", validate: true)

            @connection.validate_check_constraint :trades, name: "quantity_check"
            assert_true @connection.check_constraint_exists?(:trades, name: "quantity_check", validate: true)
          end

          def test_add_check_constraint_with_if_not_exists_ignores_validate_of_existing_constraint
            @connection.add_check_constraint :trades, "quantity > 0", name: "quantity_check", validate: false

            assert_nothing_raised do
              @connection.add_check_constraint :trades, "quantity > 0", name: "quantity_check", validate: true, if_not_exists: true
            end
            assert_not_predicate @connection.check_constraints("trades").first, :validated?

            @connection.validate_check_constraint :trades, name: "quantity_check"

            assert_nothing_raised do
              @connection.add_check_constraint :trades, "quantity > 0", name: "quantity_check", validate: false, if_not_exists: true
            end
            assert_predicate @connection.check_constraints("trades").first, :validated?
          end

          def test_remove_check_constraint_ignores_validate_of_existing_constraint
            @connection.add_check_constraint :trades, "quantity > 0", name: "quantity_check", validate: false
            @connection.validate_check_constraint :trades, name: "quantity_check"

            @connection.remove_check_constraint :trades, "quantity > 0", name: "quantity_check", validate: false

            assert_empty @connection.check_constraints("trades")
          end

          def test_remove_check_constraint_with_if_exists_ignores_validate_of_existing_constraint
            @connection.add_check_constraint :trades, "quantity > 0", name: "quantity_check", validate: false
            @connection.validate_check_constraint :trades, name: "quantity_check"

            @connection.remove_check_constraint :trades, "quantity > 0", name: "quantity_check", validate: false, if_exists: true

            assert_empty @connection.check_constraints("trades")
          end

          def test_validate_non_existing_check_constraint_raises
            assert_raises ArgumentError do
              @connection.validate_check_constraint :trades, name: "quantity_check"
            end
          end

          def test_schema_dumping_with_validate_false
            @connection.add_check_constraint :trades, "quantity > 0", name: "quantity_check", validate: false

            output = dump_table_schema "trades"

            assert_match %r{\s+add_check_constraint "trades", "quantity > 0", name: "quantity_check", validate: false$}, output
          end

          def test_schema_dumping_with_validate_true
            @connection.add_check_constraint :trades, "quantity > 0", name: "quantity_check", validate: true

            output = dump_table_schema "trades"

            assert_match %r{\s+t.check_constraint "quantity > 0", name: "quantity_check"$}, output
          end
        else
          # Check constraint should still be created, but should not be invalid
          def test_add_invalid_check_constraint
            @connection.add_check_constraint :trades, "quantity > 0", name: "quantity_check", validate: false

            check_constraints = @connection.check_constraints("trades")
            assert_equal 1, check_constraints.size

            cc = check_constraints.first
            assert_predicate cc, :validated?
          end
        end

        if ActiveRecord::Base.lease_connection.supports_enforced_check_constraints?
          def test_enforced_check_constraint_default
            @connection.add_check_constraint :trades, "quantity > 0", name: "quantity_check"

            assert_predicate @connection.check_constraints("trades").first, :enforced?
          end

          def test_not_enforced_check_constraint
            assert_queries_match(/CHECK \(quantity > 0\) NOT ENFORCED\z/) do
              @connection.add_check_constraint :trades, "quantity > 0", name: "quantity_check", enforced: false
            end

            check_constraints = @connection.check_constraints("trades")
            assert_equal 1, check_constraints.size

            cc = check_constraints.first
            if current_adapter?(:Mysql2Adapter, :TrilogyAdapter)
              assert_equal "`quantity` > 0", cc.expression
            elsif current_adapter?(:PostgreSQLAdapter)
              assert_equal "quantity > 0", cc.expression
            end
            assert_not_predicate cc, :enforced?
            assert_not_predicate cc, :validate? if current_adapter?(:PostgreSQLAdapter)
            assert_true @connection.check_constraint_exists?(:trades, name: "quantity_check", enforced: false)
            assert_false @connection.check_constraint_exists?(:trades, name: "quantity_check", enforced: true)
          end

          def test_not_enforced_check_constraint_allows_invalid_values
            @connection.add_check_constraint :trades, "quantity > 0", name: "quantity_check", enforced: false

            assert_nothing_raised do
              Trade.create!(quantity: -1)
            end
          end

          def test_not_enforced_check_constraint_with_validate_false
            skip unless current_adapter?(:PostgreSQLAdapter)

            assert_queries_match(/CHECK \(quantity > 0\) NOT ENFORCED NOT VALID\z/) do
              @connection.add_check_constraint :trades, "quantity > 0", name: "quantity_check", enforced: false, validate: false
            end

            cc = @connection.check_constraints("trades").first
            assert_not_predicate cc, :enforced?
            assert_not_predicate cc, :validate?
          end

          # PostgreSQL marks NOT ENFORCED constraints as NOT VALID internally, overriding `validate: true`.
          def test_not_enforced_check_constraint_with_validate_true
            skip unless current_adapter?(:PostgreSQLAdapter)

            assert_queries_match(/CHECK \(quantity > 0\) NOT ENFORCED\z/) do
              @connection.add_check_constraint :trades, "quantity > 0", name: "quantity_check", enforced: false, validate: true
            end

            cc = @connection.check_constraints("trades").first
            assert_not_predicate cc, :enforced?
            assert_not_predicate cc, :validate?
          end

          def test_not_enforced_check_constraint_with_validate_true_and_if_not_exists
            @connection.add_check_constraint :trades, "quantity > 0", name: "quantity_check", enforced: false, validate: true

            assert_nothing_raised do
              @connection.add_check_constraint :trades, "quantity > 0", name: "quantity_check", enforced: false, validate: true, if_not_exists: true
            end
            assert_equal 1, @connection.check_constraints("trades").size
          end

          def test_create_table_with_not_enforced_check_constraint
            @connection.create_table :test_check_constraints, force: true do |t|
              t.integer :quantity
              t.check_constraint "quantity > 0", name: "quantity_check", enforced: false
            end

            cc = @connection.check_constraints("test_check_constraints").first
            assert_not_predicate cc, :enforced?
          ensure
            @connection.drop_table :test_check_constraints, if_exists: true
          end

          # PostgreSQL marks NOT ENFORCED constraints as NOT VALID, so they are dumped after the table.
          def test_schema_dumping_with_enforced_false
            @connection.add_check_constraint :trades, "quantity > 0", name: "quantity_check", enforced: false

            output = dump_table_schema "trades"

            if current_adapter?(:PostgreSQLAdapter)
              assert_match %r{\s+add_check_constraint "trades", "quantity > 0", name: "quantity_check", validate: false, enforced: false$}, output
            elsif current_adapter?(:Mysql2Adapter, :TrilogyAdapter)
              assert_match %r{\s+t\.check_constraint "`quantity` > 0", name: "quantity_check", enforced: false$}, output
            end
          end
        end

        if ActiveRecord::Base.lease_connection.supports_altering_enforced_check_constraints?
          def test_change_check_constraint_enforced_to_not_enforced
            @connection.add_check_constraint :trades, "quantity > 0", name: "quantity_check"

            assert_queries_match(/ALTER CONSTRAINT "quantity_check" NOT ENFORCED\z/) do
              @connection.change_check_constraint :trades, name: "quantity_check", enforced: false
            end

            cc = @connection.check_constraints("trades").first
            assert_not_predicate cc, :enforced?
            assert_not_predicate cc, :validate?
          end

          def test_change_check_constraint_not_enforced_to_enforced
            @connection.add_check_constraint :trades, "quantity > 0", name: "quantity_check", enforced: false

            assert_queries_match(/ALTER CONSTRAINT "quantity_check" ENFORCED\z/) do
              @connection.change_check_constraint :trades, name: "quantity_check", enforced: true
            end

            cc = @connection.check_constraints("trades").first
            assert_predicate cc, :enforced?
            assert_predicate cc, :validate?
          end

          def test_change_check_constraint_to_enforced_checks_existing_rows
            @connection.add_check_constraint :trades, "quantity > 0", name: "quantity_check", enforced: false
            @connection.execute("INSERT INTO trades (quantity) VALUES (-1)")

            assert_raises(ActiveRecord::CheckViolation) do
              @connection.transaction(requires_new: true) do
                @connection.change_check_constraint :trades, name: "quantity_check", enforced: true
              end
            end

            assert_not_predicate @connection.check_constraints("trades").first, :enforced?
          end

          def test_change_check_constraint_by_expression
            @connection.add_check_constraint :trades, "quantity > 0"

            @connection.change_check_constraint :trades, expression: "quantity > 0", enforced: false

            assert_not_predicate @connection.check_constraints("trades").first, :enforced?
          end

          def test_change_check_constraint_raises_without_enforced
            @connection.add_check_constraint :trades, "quantity > 0", name: "quantity_check"

            error = assert_raises(ArgumentError) do
              @connection.change_check_constraint :trades, name: "quantity_check"
            end
            assert_match(/enforced/, error.message)
          end

          def test_remove_check_constraint_after_change_check_constraint
            @connection.add_check_constraint :trades, "quantity > 0", name: "quantity_check", enforced: false
            @connection.change_check_constraint :trades, name: "quantity_check", enforced: true

            @connection.remove_check_constraint :trades, "quantity > 0", name: "quantity_check", enforced: false

            assert_empty @connection.check_constraints("trades")
          end
        end

        if current_adapter?(:PostgreSQLAdapter)
          def test_change_check_constraint_raises_when_unsupported
            @connection.add_check_constraint :trades, "quantity > 0", name: "quantity_check"

            @connection.stub(:supports_altering_enforced_check_constraints?, false) do
              error = assert_raises(ArgumentError) do
                @connection.change_check_constraint :trades, name: "quantity_check", enforced: false
              end
              assert_match(/change_check_constraint requires PostgreSQL 19\+/, error.message)
            end
          end
        end

        if current_adapter?(:PostgreSQLAdapter) || ActiveRecord::Base.lease_connection.try(:mariadb?)
          def test_not_enforced_check_constraint_raises_when_unsupported
            @connection.stub(:supports_enforced_check_constraints?, false) do
              error = assert_raises(ArgumentError) do
                @connection.add_check_constraint :trades, "quantity > 0", name: "quantity_check", enforced: false
              end
              if current_adapter?(:PostgreSQLAdapter)
                assert_match(/NOT ENFORCED check constraints require PostgreSQL 18\+/, error.message)
              else
                assert_match(/NOT ENFORCED check constraints are not supported by MariaDB/, error.message)
              end

              assert_raises(ArgumentError) do
                @connection.create_table :test_check_constraints, force: true do |t|
                  t.integer :quantity
                  t.check_constraint "quantity > 0", enforced: false
                end
              end
            end
          ensure
            @connection.drop_table :test_check_constraints, if_exists: true
          end
        end

        if current_adapter?(:Mysql2Adapter, :TrilogyAdapter) && !ActiveRecord::Base.lease_connection.mariadb?
          # MySQL versions before 8.0.16 support neither check constraints nor +NOT ENFORCED+.
          def test_not_enforced_check_constraint_before_mysql_8_0_16
            version = ActiveRecord::ConnectionAdapters::AbstractAdapter::Version.new("8.0.15", "8.0.15")

            @connection.stub(:database_version, version) do
              assert_false @connection.supports_check_constraints?
              assert_false @connection.supports_enforced_check_constraints?

              assert_no_queries do
                @connection.add_check_constraint :trades, "quantity > 0", name: "quantity_check", enforced: false
              end

              error = assert_raises(ArgumentError) do
                @connection.create_table :test_check_constraints, force: true do |t|
                  t.integer :quantity
                  t.check_constraint "quantity > 0", enforced: false
                end
              end
              assert_match(/NOT ENFORCED check constraints require MySQL 8\.0\.16\+ \(got 8\.0\.15\)/, error.message)
            end

            assert_empty @connection.check_constraints("trades")
          ensure
            @connection.drop_table :test_check_constraints, if_exists: true
          end

          # MySQL allows a check constraint and a unique constraint of the same name on a table.
          def test_not_enforced_check_constraint_with_unique_index_of_the_same_name
            @connection.add_index :trades, :quantity, unique: true, name: "quantity_check"
            @connection.add_check_constraint :trades, "quantity > 0", name: "quantity_check", enforced: false

            check_constraints = @connection.check_constraints("trades")
            assert_equal 1, check_constraints.size
            assert_not_predicate check_constraints.first, :enforced?
          end
        end

        def test_check_constraint_exists
          @connection.add_check_constraint :trades, "quantity > 0", name: "quantity_check"

          assert_true @connection.check_constraint_exists?(:trades, name: "quantity_check")
          assert_false @connection.check_constraint_exists?(:non_trades, name: "quantity_check")
          assert_false @connection.check_constraint_exists?(:trades, name: "other_check")
        end

        def test_check_constraint_exists_accepts_a_string_table_name
          @connection.add_check_constraint :trades, "quantity > 0", name: "quantity_check"

          assert_true @connection.check_constraint_exists?("trades", name: "quantity_check")
          assert_false @connection.check_constraint_exists?("non_trades", name: "quantity_check")
        end

        def test_check_constraint_exists_ensures_required_options
          @connection.add_check_constraint :trades, "quantity > 0", name: "quantity_check"
          error = assert_raises(ArgumentError) do
            @connection.check_constraint_exists?(:trades, something: true)
          end
          assert_equal "At least one of :name or :expression must be supplied", error.message
        end

        if supports_sql_standard_drop_constraint?
          def test_remove_constraint
            @connection.add_check_constraint :trades, "quantity > 0", name: "quantity_check"

            assert_equal 1, @connection.check_constraints("trades").size
            @connection.remove_constraint :trades, "quantity_check"
            assert_equal 0, @connection.check_constraints("trades").size
          end
        end

        def test_remove_check_constraint
          @connection.add_check_constraint :trades, "price > 0", name: "price_check"
          @connection.add_check_constraint :trades, "quantity > 0", name: "quantity_check"

          assert_equal 2, @connection.check_constraints("trades").size
          @connection.remove_check_constraint :trades, name: "quantity_check"
          assert_equal 1, @connection.check_constraints("trades").size

          constraint = @connection.check_constraints("trades").first
          assert_equal "trades", constraint.table_name
          assert_equal "price_check", constraint.name

          if current_adapter?(:Mysql2Adapter, :TrilogyAdapter)
            assert_equal "`price` > 0", constraint.expression
          else
            assert_equal "price > 0", constraint.expression
          end

          @connection.remove_check_constraint :trades, name: :price_check # name as a symbol
          assert_empty @connection.check_constraints("trades")
        end

        def test_remove_check_constraint_by_name_that_needs_quoting
          skip if current_adapter?(:SQLite3Adapter)

          ["price-check", "order"].each do |name|
            # add_check_constraint does not quote the name.
            @connection.execute("ALTER TABLE trades ADD CONSTRAINT #{@connection.quote_column_name(name)} CHECK (price > 0)")
            assert_equal [name], @connection.check_constraints("trades").map(&:name)

            @connection.remove_check_constraint :trades, name: name
            assert_empty @connection.check_constraints("trades")
          end
        end

        def test_removing_check_constraint_with_if_exists_option
          @connection.add_check_constraint :trades, "quantity > 0", name: "quantity_check"

          assert_nothing_raised do
            @connection.remove_check_constraint :trades, name: "quantity_check", if_exists: true
          end

          assert_nothing_raised do
            @connection.remove_check_constraint :trades, "quantity > 0", if_exists: true
          end

          error = assert_raises ArgumentError do
            @connection.remove_check_constraint :trades, name: "quantity_check"
          end

          assert_equal "Table 'trades' has no check constraint for #{{ name: "quantity_check" }}", error.message

          assert_nothing_raised do
            @connection.remove_check_constraint :trades, name: "quantity_check", if_exists: true
          end
        end

        def test_remove_non_existing_check_constraint
          assert_raises(ArgumentError) do
            @connection.remove_check_constraint :trades, name: "nonexistent"
          end
        end

        def test_add_constraint_from_change_table_with_options
          @connection.change_table :trades do |t|
            t.check_constraint "price > 0", name: "price_check"
          end

          constraint = @connection.check_constraints("trades").first
          assert_equal "trades", constraint.table_name
          assert_equal "price_check", constraint.name
        end

        def test_remove_constraint_from_change_table_with_options
          @connection.add_check_constraint :trades, "price > 0", name: "price_check"

          @connection.change_table :trades do |t|
            t.remove_check_constraint "price > 0", name: "price_check"
          end

          assert_equal 0, @connection.check_constraints("trades").size
        end

        private
          def supports_json_schema_valid?
            if @connection.mariadb?
              @connection.database_version >= "11.1.0"
            else
              @connection.database_version >= "8.0.17"
            end
          end
      end
    end
  end

  class CheckConstraintViolationTest < ActiveRecord::TestCase
    skip_under_ractor_proxy

    self.use_transactional_tests = false

    class Trade < ActiveRecord::Base
    end

    setup do
      @connection = ActiveRecord::Base.lease_connection
      @connection.create_table "trades", force: true do |t|
        t.integer :price
        t.integer :quantity
        t.check_constraint "price > 0", name: "price_check"
      end
    end

    teardown do
      @connection.drop_table "trades", if_exists: true
    end

    def test_check_constraint_violation_on_insert
      assert_raises(ActiveRecord::CheckViolation) do
        Trade.create(price: -10, quantity: 5)
      end
    end

    def test_check_constraint_violation_on_update
      trade = Trade.create(price: 100, quantity: 5)

      assert_raises(ActiveRecord::CheckViolation) do
        trade.update(price: -10)
      end
    end
  end
else
  module ActiveRecord
    class Migration
      class NoCheckConstraintSupportTest < ActiveRecord::TestCase
        setup do
          @connection = ActiveRecord::Base.lease_connection
        end

        def test_add_check_constraint_should_be_noop
          assert_nothing_raised do
            @connection.add_check_constraint :products, "discounted_price > 0", name: "discounted_price_check"
          end
        end

        def test_remove_check_constraint_should_be_noop
          assert_nothing_raised do
            @connection.remove_check_constraint :products, name: "price_check"
          end
        end

        def test_check_constraints_should_raise_not_implemented
          assert_raises(NotImplementedError) do
            @connection.check_constraints("products")
          end
        end
      end
    end
  end
end
