# frozen_string_literal: true

require "cases/helper"

module ActiveRecord
  module Coders
    class IndifferentSubclass < ActiveSupport::HashWithIndifferentAccess # :nodoc:
    end

    class YAMLColumnTest < ActiveRecord::TestCase
      setup do
        @use_yaml_unsafe_load = ActiveRecord.use_yaml_unsafe_load
        ActiveRecord.use_yaml_unsafe_load = true
      end

      teardown do
        ActiveRecord.use_yaml_unsafe_load = @use_yaml_unsafe_load
      end

      def test_initialize_takes_class
        coder = YAMLColumn.new("attr_name", Object)
        assert_equal Object, coder.object_class
      end

      def test_type_mismatch_on_different_classes_on_dump
        coder = YAMLColumn.new("tags", Array)
        error = assert_raises(SerializationTypeMismatch) do
          coder.dump("a")
        end
        assert_equal %{can't dump `tags`: was supposed to be a Array, but was a String. -- "a"}, error.to_s
      end

      def test_type_mismatch_on_different_classes
        coder = YAMLColumn.new("tags", Array)
        error = assert_raises(SerializationTypeMismatch) do
          coder.load "--- foo"
        end
        assert_equal %{can't load `tags`: was supposed to be a Array, but was a String. -- "foo"}, error.to_s
      end

      def test_nil_is_ok
        coder = YAMLColumn.new("attr_name")
        assert_nil coder.load "--- "
      end

      def test_returns_new_with_different_class
        coder = YAMLColumn.new("attr_name", SerializationTypeMismatch)
        assert_equal SerializationTypeMismatch, coder.load("--- ").class
      end

      def test_returns_string_unless_starts_with_dash
        coder = YAMLColumn.new("attr_name")
        assert_equal "foo", coder.load("foo")
      end

      def test_load_raises_on_other_classes
        coder = YAMLColumn.new("attr_name")
        assert_raises TypeError do
          coder.load([])
        end
      end

      def test_load_doesnt_swallow_yaml_exceptions
        coder = YAMLColumn.new("attr_name")
        bad_yaml = "--- {"
        assert_raises(Psych::SyntaxError) do
          coder.load(bad_yaml)
        end
      end

      def test_load_doesnt_handle_undefined_class_or_module
        coder = YAMLColumn.new("attr_name")
        missing_class_yaml = '--- !ruby/object:DoesNotExistAndShouldntEver {}\n'
        assert_raises(ArgumentError) do
          coder.load(missing_class_yaml)
        end
      end

      def test_coder_fallback_defers_to_use_yaml_unsafe_load
        # A pre-+@coder+ Marshal dump has no +@coder+, so #coder rebuilds the SafeCoder from the restored ivars.
        ActiveRecord.with(use_yaml_unsafe_load: false, yaml_column_permitted_classes: []) do
          coder = YAMLColumn.allocate
          coder.instance_variable_set(:@attr_name, "attr_name")
          coder.instance_variable_set(:@object_class, Object)
          coder.instance_variable_set(:@unsafe_load, nil)

          assert_raises(Psych::DisallowedClass) do
            coder.load(YAML.dump(Time.new))
          end
        end
      end

      def test_coder_fallback_without_unsafe_load_defers_to_use_yaml_unsafe_load
        ActiveRecord.with(use_yaml_unsafe_load: true, yaml_column_permitted_classes: []) do
          coder = YAMLColumn.allocate
          coder.instance_variable_set(:@attr_name, "attr_name")
          coder.instance_variable_set(:@object_class, Object)

          assert_instance_of Time, coder.load(YAML.dump(Time.new))
        end
      end
    end

    class YAMLColumnTestWithSafeLoad < YAMLColumnTest
      setup do
        @use_yaml_unsafe_load = ActiveRecord.use_yaml_unsafe_load
        @yaml_column_permitted_classes_default = ActiveRecord.yaml_column_permitted_classes
        ActiveRecord.use_yaml_unsafe_load = false
      end

      teardown do
        ActiveRecord.use_yaml_unsafe_load = @use_yaml_unsafe_load
        ActiveRecord.yaml_column_permitted_classes = @yaml_column_permitted_classes_default
      end

      def test_yaml_column_permitted_classes_are_consumed_by_safe_load
        ActiveRecord.yaml_column_permitted_classes = [Symbol, Time]

        coder = YAMLColumn.new("attr_name")
        time_yaml = YAML.dump(Time.new)
        symbol_yaml = YAML.dump(:somesymbol)

        assert_nothing_raised do
          coder.load(time_yaml)
          coder.load(symbol_yaml)
        end
      end

      def test_yaml_column_permitted_classes_are_consumed_by_safe_dump
        if Gem::Version.new(Psych::VERSION) < Gem::Version.new("5.1")
          skip "YAML.safe_dump is either missing on unavailable on #{Psych::VERSION}"
        end

        coder = YAMLColumn.new("attr_name")
        assert_raises(Psych::DisallowedClass) do
          coder.dump([Time.new])
        end
      end

      def test_yaml_column_permitted_classes_option
        ActiveRecord.yaml_column_permitted_classes = [Symbol]

        coder = YAMLColumn.new("attr_name", permitted_classes: [Time])
        time_yaml = YAML.dump(Time.new)
        symbol_yaml = YAML.dump(:somesymbol)

        assert_nothing_raised do
          coder.load(time_yaml)
          coder.load(symbol_yaml)
        end
      end

      def test_yaml_column_unsafe_load_option
        ActiveRecord.use_yaml_unsafe_load = false
        ActiveRecord.yaml_column_permitted_classes = []

        coder = YAMLColumn.new("attr_name", unsafe_load: true)
        time_yaml = YAML.dump(Time.new)
        symbol_yaml = YAML.dump(:somesymbol)

        assert_nothing_raised do
          coder.load(time_yaml)
          coder.load(symbol_yaml)
        end
      end

      def test_yaml_column_override_unsafe_load_option
        ActiveRecord.use_yaml_unsafe_load = true
        ActiveRecord.yaml_column_permitted_classes = []

        coder = YAMLColumn.new("attr_name", unsafe_load: false)
        time_yaml = YAML.dump(Time.new)

        assert_raises(Psych::DisallowedClass) do
          coder.load(time_yaml)
        end
      end

      def test_load_doesnt_handle_undefined_class_or_module
        coder = YAMLColumn.new("attr_name")
        missing_class_yaml = '--- !ruby/object:DoesNotExistAndShouldntEver {}\n'
        assert_raises(Psych::DisallowedClass) do
          coder.load(missing_class_yaml)
        end
      end

      def test_dump_indifferent_hash
        ActiveRecord.use_yaml_unsafe_load = false

        coder = YAMLColumn.new("attr_name")
        value = { "a" => { "b" => 1 }, "list" => [{ "c" => 2 }] }.with_indifferent_access

        assert_equal({ "a" => { "b" => 1 }, "list" => [{ "c" => 2 }] }, coder.load(coder.dump(value)))
      end

      def test_dump_indifferent_hash_when_object_class_is_hash
        ActiveRecord.use_yaml_unsafe_load = false

        coder = YAMLColumn.new("attr_name", Hash)
        value = { "a" => { "b" => 1 }, "list" => [{ "c" => 2 }] }.with_indifferent_access

        assert_equal({ "a" => { "b" => 1 }, "list" => [{ "c" => 2 }] }, coder.load(coder.dump(value)))
      end

      def test_dump_indifferent_hash_nested_in_a_regular_hash
        ActiveRecord.use_yaml_unsafe_load = false

        coder = YAMLColumn.new("attr_name")
        value = { "a" => { "b" => 1 }.with_indifferent_access, list: [{ "c" => 2 }.with_indifferent_access] }

        assert_equal({ "a" => { "b" => 1 }, list: [{ "c" => 2 }] }, coder.load(coder.dump(value)))
      end

      def test_dump_leaves_a_value_without_an_indifferent_hash_as_it_is
        ActiveRecord.use_yaml_unsafe_load = false

        coder = YAMLColumn.new("attr_name")
        value = { "a" => { b: 1 }, "list" => [{ c: 2 }] }

        assert_equal(value, coder.load(coder.dump(value)))
      end

      def test_dump_keeps_a_permitted_indifferent_hash_subclass
        ActiveRecord.use_yaml_unsafe_load = false

        coder = YAMLColumn.new("attr_name", permitted_classes: [IndifferentSubclass])
        value = { "a" => IndifferentSubclass.new("b" => 1), "list" => [{ "c" => 2 }.with_indifferent_access] }
        loaded = coder.load(coder.dump(value))

        assert_instance_of IndifferentSubclass, loaded["a"]
        assert_instance_of Hash, loaded["list"].first
      end

      def test_dump_converts_an_indifferent_hash_when_hash_and_array_are_permitted
        ActiveRecord.use_yaml_unsafe_load = false

        coder = YAMLColumn.new("attr_name", permitted_classes: [Hash, Array, IndifferentSubclass])
        value = {
          "a" => { "b" => 1 }.with_indifferent_access,
          "list" => [{ "c" => 2 }.with_indifferent_access],
          "kept" => IndifferentSubclass.new("d" => 3),
        }
        loaded = coder.load(coder.dump(value))

        assert_instance_of Hash, loaded["a"]
        assert_instance_of Hash, loaded["list"].first
        assert_instance_of IndifferentSubclass, loaded["kept"]
      end

      def test_dump_a_value_that_contains_itself
        ActiveRecord.use_yaml_unsafe_load = false

        coder = YAMLColumn.new("attr_name")
        value = { "a" => 1 }
        value["self"] = value
        loaded = coder.load(coder.dump(value))

        assert_equal 1, loaded["a"]
        assert_same loaded, loaded["self"]
      end

      def test_dump_keeps_an_indifferent_hash_that_is_permitted
        ActiveRecord.use_yaml_unsafe_load = false

        coder = YAMLColumn.new("attr_name", permitted_classes: [ActiveSupport::HashWithIndifferentAccess])
        value = { "a" => 1 }.with_indifferent_access

        assert_instance_of ActiveSupport::HashWithIndifferentAccess, coder.load(coder.dump(value))
      end
    end
  end
end
