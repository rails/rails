# frozen_string_literal: true

require "cases/helper"
require "active_support/testing/ractors_assertions"
require "models/post"

class OverloadedType < ActiveRecord::Base
  attribute :overloaded_float, :integer
  attribute :overloaded_boolean, :integer
  attribute :overloaded_boolean_with_truthy_default, :integer
  attribute :overloaded_string_with_limit, :string, limit: 50
  attribute :non_existent_decimal, :decimal
  attribute :string_with_default, :string, default: "the overloaded default"
end

class ChildOfOverloadedType < OverloadedType
end

class GrandchildOfOverloadedType < ChildOfOverloadedType
  attribute :overloaded_float, :float
end

class UnoverloadedType < ActiveRecord::Base
  self.table_name = "overloaded_types"
end

module ActiveRecord
  class CustomPropertiesTest < ActiveRecord::TestCase
    test "overloading types" do
      data = OverloadedType.new

      assert_equal 500, data.overloaded_float
      assert_nil data.unoverloaded_float

      data.overloaded_float = "1.1"
      data.unoverloaded_float = "1.1"

      assert_equal 1, data.overloaded_float
      assert_equal 1.1, data.unoverloaded_float
    end

    if current_adapter?(:Mysql2Adapter, :TrilogyAdapter, :SQLite3Adapter)
      test "overloading boolean types" do
        # On MySQL-like databases `tinyint(1)` can easily be confused with a boolean,
        # and SQLite has no native boolean type either, so both store booleans as
        # integers and allow the column to be overridden with an :integer attribute.
        data = OverloadedType.new

        assert_equal 0, data.overloaded_boolean
        data.overloaded_boolean = "2"
        data.save!
        assert_equal 2, data.overloaded_boolean
      end

      test "a boolean column's truthy schema default is cast through an overridden integer type" do
        data = OverloadedType.new

        assert_equal 1, data.overloaded_boolean_with_truthy_default
        data.overloaded_boolean_with_truthy_default = 2
        data.save!
        assert_equal 2, data.reload.overloaded_boolean_with_truthy_default
      end
    end

    test "overloaded properties save" do
      data = OverloadedType.new

      data.overloaded_float = "2.2"
      data.save!
      data.reload

      assert_equal 2, data.overloaded_float
      assert_kind_of Integer, OverloadedType.last.overloaded_float
      assert_equal 2.0, UnoverloadedType.last.overloaded_float
      assert_kind_of Float, UnoverloadedType.last.overloaded_float
    end

    test "properties assigned in constructor" do
      data = OverloadedType.new(overloaded_float: "3.3")

      assert_equal 3, data.overloaded_float
    end

    test ".type_for_attribute supports attribute aliases" do
      with_alias = Class.new(OverloadedType) do
        alias_attribute :overloaded_float, :x
      end

      assert_equal with_alias.type_for_attribute(:overloaded_float), with_alias.type_for_attribute(:x)
    end

    test "overloaded properties with limit" do
      assert_equal 50, OverloadedType.type_for_attribute("overloaded_string_with_limit").limit
      assert_equal 255, UnoverloadedType.type_for_attribute("overloaded_string_with_limit").limit
    end

    test "overloaded default but keeping its own type" do
      klass = Class.new(UnoverloadedType) do
        attribute :overloaded_string_with_limit, default: "the overloaded default"
      end

      assert_equal 255, UnoverloadedType.type_for_attribute("overloaded_string_with_limit").limit
      assert_equal 255, klass.type_for_attribute("overloaded_string_with_limit").limit

      assert_nil UnoverloadedType.new.overloaded_string_with_limit
      assert_equal "the overloaded default", klass.new.overloaded_string_with_limit
    end

    test "attributes with overridden types keep their type when a default value is configured separately" do
      child = Class.new(OverloadedType) do
        attribute :overloaded_float, default: "123"
      end

      assert_equal OverloadedType.type_for_attribute("overloaded_float"), child.type_for_attribute("overloaded_float")
      assert_equal 123, child.new.overloaded_float
    end

    test "extra options are forwarded to the type caster constructor" do
      klass = Class.new(OverloadedType) do
        attribute :starts_at, :datetime, precision: 3, limit: 2, scale: 1, default: -> { Time.now.utc }
      end

      starts_at_type = klass.type_for_attribute(:starts_at)

      assert_equal 3, starts_at_type.precision
      assert_equal 2, starts_at_type.limit
      assert_equal 1, starts_at_type.scale

      assert_kind_of Type::DateTime, starts_at_type
      assert_instance_of Time, klass.new.starts_at
    end

    test "time zone aware attribute" do
      with_timezone_config aware_attributes: true, zone: "Pacific Time (US & Canada)" do
        klass = Class.new(OverloadedType) do
          attribute :starts_at, :datetime, precision: 3, default: -> { Time.now.utc }
          attribute :ends_at, default: -> { Time.now.utc }
        end

        starts_at_type = klass.type_for_attribute(:starts_at)
        ends_at_type   = klass.type_for_attribute(:ends_at)

        assert_instance_of AttributeMethods::TimeZoneConversion::TimeZoneConverter, starts_at_type
        assert_instance_of AttributeMethods::TimeZoneConversion::TimeZoneConverter, ends_at_type
        assert_kind_of Type::DateTime, starts_at_type.__getobj__
        assert_kind_of Type::DateTime, ends_at_type.__getobj__
        assert_instance_of ActiveSupport::TimeWithZone, klass.new.starts_at
        assert_instance_of ActiveSupport::TimeWithZone, klass.new.ends_at
      end
    end

    test "nonexistent attribute" do
      data = OverloadedType.new(non_existent_decimal: 1)

      assert_equal BigDecimal(1), data.non_existent_decimal
      assert_raise ActiveRecord::UnknownAttributeError do
        UnoverloadedType.new(non_existent_decimal: 1)
      end
    end

    test "model with nonexistent attribute with default value can be saved" do
      klass = Class.new(OverloadedType) do
        attribute :non_existent_string_with_default, :string, default: "nonexistent"
      end

      model = klass.new
      assert model.save
    end

    test "changing defaults" do
      data = OverloadedType.new
      unoverloaded_data = UnoverloadedType.new

      assert_equal "the overloaded default", data.string_with_default
      assert_equal "the original default", unoverloaded_data.string_with_default
    end

    test "defaults are not touched on the columns" do
      assert_equal "the original default", OverloadedType.columns_hash["string_with_default"].default
    end

    test "children inherit custom properties" do
      data = ChildOfOverloadedType.new(overloaded_float: "4.4")

      assert_equal 4, data.overloaded_float
    end

    test "children can override parents" do
      data = GrandchildOfOverloadedType.new(overloaded_float: "4.4")

      assert_equal 4.4, data.overloaded_float
    end

    test "overloading properties does not attribute method order" do
      attribute_names = OverloadedType.attribute_names
      expected = OverloadedType.column_names + ["non_existent_decimal"]
      assert_equal expected, attribute_names
    end

    test "caches are cleared" do
      klass = Class.new(OverloadedType)
      column_count = klass.columns.length

      assert_equal column_count + 1, klass.attribute_types.length
      assert_equal column_count + 1, klass.column_defaults.length
      assert_equal column_count + 1, klass.attribute_names.length
      assert_not klass.attribute_types.include?("wibble")

      klass.attribute :wibble, Type::Value.new

      assert_equal column_count + 2, klass.attribute_types.length
      assert_equal column_count + 2, klass.column_defaults.length
      assert_equal column_count + 2, klass.attribute_names.length
      assert_includes klass.attribute_types, "wibble"
    end

    test "the given default value is cast from user" do
      custom_type = Class.new(Type::Value) do
        def cast(*)
          "from user"
        end

        def deserialize(*)
          "from database"
        end
      end

      klass = Class.new(OverloadedType) do
        attribute :wibble, custom_type.new, default: "default"
      end
      model = klass.new

      assert_equal "from user", model.wibble
    end

    test "procs for default values" do
      klass = Class.new(OverloadedType) do
        @@counter = 0
        attribute :counter, :integer, default: -> { @@counter += 1 }
      end

      assert_equal 1, klass.new.counter
      assert_equal 2, klass.new.counter
    end

    test "procs for default values are evaluated even after column_defaults is called" do
      klass = Class.new(OverloadedType) do
        @@counter = 0
        attribute :counter, :integer, default: -> { @@counter += 1 }
      end

      assert_equal 1, klass.new.counter

      # column_defaults will increment the counter since the proc is called
      klass.column_defaults

      assert_equal 3, klass.new.counter
    end

    test "procs are memoized before type casting" do
      klass = Class.new(OverloadedType) do
        @@counter = 0
        attribute :counter, :integer, default: -> { @@counter += 1 }
      end

      model = klass.new
      assert_equal 1, model.counter_before_type_cast
      assert_equal 1, model.counter_before_type_cast
    end

    test "user provided defaults are persisted even if unchanged" do
      model = OverloadedType.create!

      assert_equal "the overloaded default", model.reload.string_with_default
    end

    if current_adapter?(:PostgreSQLAdapter)
      test "array types can be specified" do
        klass = Class.new(OverloadedType) do
          attribute :my_array, :string, limit: 50, array: true
          attribute :my_int_array, :integer, array: true
        end

        string_array = ConnectionAdapters::PostgreSQL::OID::Array.new(
          Type::String.new(limit: 50))
        int_array = ConnectionAdapters::PostgreSQL::OID::Array.new(
          Type::Integer.new)
        assert_not_equal string_array, int_array
        assert_equal string_array, klass.type_for_attribute("my_array")
        assert_equal int_array, klass.type_for_attribute("my_int_array")
      end

      test "range types can be specified" do
        klass = Class.new(OverloadedType) do
          attribute :my_range, :string, limit: 50, range: true
          attribute :my_int_range, :integer, range: true
        end

        string_range = ConnectionAdapters::PostgreSQL::OID::Range.new(
          Type::String.new(limit: 50))
        int_range = ConnectionAdapters::PostgreSQL::OID::Range.new(
          Type::Integer.new)
        assert_not_equal string_range, int_range
        assert_equal string_range, klass.type_for_attribute("my_range")
        assert_equal int_range, klass.type_for_attribute("my_int_range")
      end
    end

    test "attributes added after subclasses load are inherited" do
      parent = Class.new(ActiveRecord::Base) do
        self.table_name = "topics"
      end

      child = Class.new(parent)
      child.new # => force a schema load

      parent.attribute(:foo, Type::Value.new)

      assert_equal(:bar, child.new(foo: :bar).foo)
    end

    test "attributes added after attribute methods are generated still define methods" do
      klass = Class.new(ActiveRecord::Base) do
        self.table_name = "topics"
      end
      klass.new
      assert_predicate klass, :attribute_methods_generated?

      klass.attribute(:foo, Type::Value.new)
      klass.define_attribute_methods

      assert klass.method_defined?(:foo)
      assert klass.method_defined?(:foo=)
      assert klass.method_defined?(:foo_changed?)
    end

    test "attributes added after attribute methods are generated keep the methods of existing records" do
      klass = Class.new(ActiveRecord::Base) do
        self.table_name = "topics"
        alias_attribute :heading, :title
        def title = super.upcase
      end
      topic = klass.new(title: "a", author_name: "b")

      klass.attribute(:foo, Type::Value.new)
      assert_equal "A", topic.title
      assert_equal "a", topic.heading

      assert_equal "bar", klass.new(foo: "bar").foo
      assert_equal "A", topic.title
      assert_equal "b", topic.author_name
    end

    test "existing records keep their attribute methods after reset_column_information" do
      klass = Class.new(ActiveRecord::Base) do
        self.table_name = "topics"
        def title = super.upcase
      end
      topic = klass.new(title: "a")

      klass.reset_column_information

      assert_equal "A", topic.title
    end

    test "existing records keep their attribute methods after attribute_method_suffix" do
      klass = Class.new(ActiveRecord::Base) do
        self.table_name = "topics"
        def title = super.upcase
        def attribute_test(name) = "test #{name}"
      end
      topic = klass.new(title: "a")

      klass.attribute_method_suffix("_test")

      assert_equal "A", topic.title
      assert_equal "test title", topic.title_test
    end

    test "existing records keep their attribute methods after a composite primary key is set" do
      klass = Class.new(ActiveRecord::Base) do
        self.table_name = "topics"
        def title = super.upcase
      end
      topic = klass.new(title: "a")

      klass.primary_key = [:id, :title]

      assert_equal "A", topic.title
    end

    test "existing records keep their attribute methods after attr_readonly and can't write the attribute" do
      klass = Class.new(ActiveRecord::Base) do
        self.table_name = "topics"
        def title = super.upcase
      end
      topic = klass.create!(title: "a")

      klass.attr_readonly :title

      assert_equal "A", topic.title
      assert_raises(ActiveRecord::ReadonlyAttributeError) { topic.title = "b" }
    end

    test "attr_readonly doesn't need the table of a model that generated its attribute methods" do
      klass = Class.new(ActiveRecord::Base) do
        self.table_name = "topics"
        def title = super.upcase
      end
      topic = klass.create!(title: "a")

      klass.table_name = "nonexistent_topics"
      klass.reset_column_information
      klass.attr_readonly :title
      assert_equal "A", topic.title

      klass.table_name = "topics"
      klass.new
      assert_equal "A", topic.title
      assert_raises(ActiveRecord::ReadonlyAttributeError) { topic.title = "b" }
    end

    test "existing records keep their attribute methods when generating them again fails" do
      klass = Class.new(ActiveRecord::Base) do
        self.table_name = "topics"
        def title = super.upcase
      end
      topic = klass.new(title: "a")

      klass.attribute(:save, Type::Value.new)
      assert_raises(DangerousAttributeError) { klass.new }

      assert_equal "A", topic.title
    end

    test "attributes added after subclasses load define methods on the subclass" do
      parent = Class.new(ActiveRecord::Base) do
        self.table_name = "topics"
      end

      child = Class.new(parent)
      child.new
      assert_predicate child, :attribute_methods_generated?

      parent.attribute(:foo, Type::Value.new)
      child.define_attribute_methods

      assert child.method_defined?(:foo)
      assert child.method_defined?(:foo=)
    end

    test "attributes not backed by database columns are not dirty when unchanged" do
      assert_not_predicate OverloadedType.new, :non_existent_decimal_changed?
    end

    test "attributes not backed by database columns are always initialized" do
      OverloadedType.create!
      model = OverloadedType.last

      assert_nil model.non_existent_decimal
      model.non_existent_decimal = "123"
      assert_equal 123, model.non_existent_decimal
    end

    test "attributes not backed by database columns return the default on models loaded from database" do
      child = Class.new(OverloadedType) do
        attribute :non_existent_decimal, :decimal, default: 123
      end
      child.create!
      model = child.last

      assert_equal 123, model.non_existent_decimal
    end

    test "attributes not backed by database columns keep their type when a default value is configured separately" do
      child = Class.new(OverloadedType) do
        attribute :non_existent_decimal, default: "123"
      end

      assert_equal OverloadedType.type_for_attribute("non_existent_decimal"), child.type_for_attribute("non_existent_decimal")
      assert_equal 123, child.new.non_existent_decimal
    end

    test "attributes not backed by database columns properly interact with mutation and dirty" do
      child = Class.new(ActiveRecord::Base) do
        self.table_name = "topics"
        attribute :foo, :string, default: "lol"
      end
      child.create!
      model = child.last

      assert_equal "lol", model.foo

      model.foo << "asdf"
      assert_equal "lolasdf", model.foo
      assert_predicate model, :foo_changed?

      model.reload
      assert_equal "lol", model.foo

      model.foo = "lol"
      assert_not_predicate model, :changed?
    end

    test "attributes not backed by database columns appear in inspect" do
      inspection = OverloadedType.new.full_inspect

      assert_includes inspection, "non_existent_decimal"
    end

    test "attributes do not require a type" do
      klass = Class.new(OverloadedType) do
        attribute :no_type
      end
      assert_equal 1, klass.new(no_type: 1).no_type
      assert_equal "foo", klass.new(no_type: "foo").no_type
    end

    test "attributes do not require a connection is established" do
      assert_not_called(ActiveRecord::Base, :lease_connection) do
        Class.new(OverloadedType) do
          attribute :foo, :string
        end
      end
    end

    test "unknown type error is raised" do
      assert_raise(ArgumentError) do
        OverloadedType.attribute :foo, :unknown
      end
    end

    test "immutable_strings_by_default changes schema inference for string columns" do
      with_immutable_strings do
        OverloadedType.reset_column_information
        immutable_string_type = Type.lookup(:immutable_string).class
        assert_instance_of immutable_string_type, OverloadedType.type_for_attribute("inferred_string")
      end
    end

    test "immutable_strings_by_default does not freeze assigned strings" do
      with_immutable_strings do
        OverloadedType.reset_column_information
        string = +"foo"
        model = OverloadedType.create!(inferred_string: string)

        assert_predicate model.inferred_string, :frozen?
        assert_not_predicate string, :frozen?

        string << "bar"
        assert_equal "foo", model.inferred_string
        assert_not_predicate model, :changed?
        assert_equal "foo", model.reload.inferred_string
      end
    end

    test "immutable_strings_by_default retains limit information" do
      with_immutable_strings do
        OverloadedType.reset_column_information
        assert_equal 255, OverloadedType.type_for_attribute("inferred_string").limit
      end
    end

    test "immutable_strings_by_default only affects string columns" do
      model = Class.new(Post) do
        self.immutable_strings_by_default = true
      end

      assert_not_predicate model.type_for_attribute("title"), :mutable?

      body = model.type_for_attribute("body")
      assert_equal :text, body.type
      assert_predicate body, :mutable?
    end

    test "immutable_strings_by_default leaves types that merely look like strings alone" do
      # PostgreSQL's `xml`, `citext`, `macaddr` and friends subclass
      # ActiveModel::Type::String, but carry their own #type along with their
      # own serialization and comparison behavior.
      type = Class.new(ActiveModel::Type::String) do
        def type
          :special_string
        end
      end.new
      column = ActiveRecord::ConnectionAdapters::Column.new("special", type, nil)

      model = Class.new(ActiveRecord::Base) do
        self.immutable_strings_by_default = true
      end

      assert_same type, model.send(:type_for_column, column)
    end

    test "immutable_strings_by_default leaves types without an immutable counterpart alone" do
      # PostgreSQL's `OID::Array` delegates #type to its subtype, so a
      # `varchar[]` column reports `:string` without being a string type.
      type = Class.new(ActiveModel::Type::Value) do
        def type
          :string
        end
      end.new
      column = ActiveRecord::ConnectionAdapters::Column.new("tags", type, nil)

      model = Class.new(ActiveRecord::Base) do
        self.immutable_strings_by_default = true
      end

      assert_same type, model.send(:type_for_column, column)
    end

    test "immutable_strings_by_default does not affect `attribute :foo, :string`" do
      with_immutable_strings do
        OverloadedType.reset_column_information
        default_string_type = Type.lookup(:string).class
        assert_instance_of default_string_type, OverloadedType.type_for_attribute("string_with_default")
      end
    end

    test "define_attribute works after the schema is loaded with read only defaults" do
      klass = Class.new(ActiveRecord::Base) do
        self.table_name = "overloaded_types"
      end
      klass.load_schema
      assert_predicate klass._default_attributes, :read_only?

      klass.define_attribute("unoverloaded_float", Type::Integer.new)
      klass.define_attribute("overloaded_float", Type::Integer.new, default: "3.3")
      klass.define_attribute("non_existent_decimal", Type::Decimal.new, default: "1.5", user_provided_default: false)

      assert_instance_of Type::Integer, klass.type_for_attribute("unoverloaded_float")
      data = klass.new
      assert_equal 3, data.overloaded_float
      assert_equal BigDecimal("1.5"), data.non_existent_decimal

      data.unoverloaded_float = "1.1"
      assert_equal 1, data.unoverloaded_float
    end

    test "define_attribute accepts a default whose == only handles its own kind" do
      default = Struct.new(:value) { def ==(other) = value == other.value }.new(1)
      klass = Class.new(ActiveRecord::Base) do
        self.table_name = "overloaded_types"
      end

      klass.define_attribute("non_existent_value", Type::Value.new, default: default)

      assert_equal default, klass.new.non_existent_value
    end

    test "serialize boolean for both string types" do
      default_string_type = Type.lookup(:string)
      immutable_string_type = Type.lookup(:immutable_string)
      assert_equal default_string_type.serialize(true), immutable_string_type.serialize(true)
      assert_equal default_string_type.serialize(false), immutable_string_type.serialize(false)
    end

    if RUBY_VERSION >= "4.0" && !in_memory_db?

      class RactorTest < ActiveRecord::TestCase
        include ActiveSupport::Testing::RactorsAssertions
        include ActiveSupport::Testing::Isolation


        test "attribute type is available in a Ractor" do
          OverloadedType.reset_column_information
          ActiveSupport::Ractors.with(unshareable_proc_action: :raise) do
            OverloadedType.load_schema
          end

          type = on_ractor do
            OverloadedType.type_for_attribute("overloaded_float")
          end

          assert_equal :integer, type.type
        end
      end
    end

    class RactorSchemaContextDeadlockTest < ActiveRecord::TestCase
      include ActiveSupport::Testing::Isolation unless in_memory_db?

      test "SchemaContext#attributes avoids recursive locking deadlocks when initializing modifiers" do
        base_model = Class.new(ActiveRecord::Base) do
          self.table_name = "topics"
          encrypts :title # We use the encrypts modifier to demonstrate
        end

        child_model = Class.new(base_model)

        assert_nothing_raised do
          child_model.schema_context.attributes
        end
      end
    end

    private
      def with_immutable_strings
        old_value = ActiveRecord::Base.immutable_strings_by_default
        ActiveRecord::Base.immutable_strings_by_default = true
        yield
      ensure
        ActiveRecord::Base.immutable_strings_by_default = old_value
      end
  end
end
