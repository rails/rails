# frozen_string_literal: true

require "active_support/testing/ractors_assertions"
require "cases/helper"

module ActiveModel
  class AttributeRegistrationTest < ActiveModel::TestCase
    include ActiveSupport::Testing::RactorsAssertions

    MyType = Class.new(Type::Value)
    Type.register(MyType.name.to_sym, MyType)

    TYPE_1 = MyType.new(precision: 1)
    TYPE_2 = MyType.new(precision: 2)

    MyDecorator = ActiveSupport::Delegation::DelegateClass(Type::Value) do
      attr_reader :name
      alias :cast_type :__getobj__

      def initialize(name, cast_type)
        super(cast_type)
        @name = name
      end
    end

    test "attributes can be registered" do
      attributes = default_attributes_for { attribute :foo, TYPE_1 }
      assert_same TYPE_1, attributes["foo"].type
    end

    test "the default type is used when type is omitted" do
      attributes = default_attributes_for { attribute :foo }
      assert_equal Type::Value.new, attributes["foo"].type
    end

    test "type is resolved when specified by name" do
      attributes = default_attributes_for { attribute :foo, MyType.name.to_sym }
      assert_instance_of MyType, attributes["foo"].type
    end

    test "type options are forwarded when type is specified by name" do
      attributes = default_attributes_for { attribute :foo, MyType.name.to_sym, precision: 123 }
      assert_equal 123, attributes["foo"].type.precision
    end

    test "default value can be specified" do
      attributes = default_attributes_for do
        attribute :foo, TYPE_1, default: 123
        attribute :bar, TYPE_2
        attribute :bar, default: 456
      end

      assert_same TYPE_1, attributes["foo"].type
      assert_equal 123, attributes["foo"].value
      assert_same TYPE_2, attributes["bar"].type
      assert_equal 456, attributes["bar"].value
    end

    test "default value can be nil" do
      attributes = default_attributes_for do
        attribute :foo, default: nil
        attribute :bar
      end

      assert_predicate attributes["foo"], :came_from_user?
      assert_not_predicate attributes["bar"], :came_from_user?
    end

    test ".attribute_types reflects registered attribute types" do
      klass = class_with { attribute :foo, TYPE_1 }
      assert_same TYPE_1, klass.attribute_types["foo"]
    end

    test ".attribute_types returns the default type when key is missing" do
      klass = class_with { attribute :foo, TYPE_1 }
      assert_equal Type::Value.new, klass.attribute_types["bar"]
    end

    test ".type_for_attribute returns the registered attribute type" do
      klass = class_with { attribute :foo, TYPE_1 }
      assert_same TYPE_1, klass.type_for_attribute("foo")
      assert_same TYPE_1, klass.type_for_attribute(:foo)
    end

    test ".type_for_attribute returns the default type when an unregistered attribute is specified" do
      klass = class_with { attribute :foo, TYPE_1 }
      assert_equal Type::Value.new, klass.type_for_attribute("bar")
    end

    test "new attributes can be registered at any time" do
      klass = class_with { attribute :foo, TYPE_1 }
      assert_includes klass._default_attributes, "foo"
      assert_not_includes klass._default_attributes, "bar"
      assert_same TYPE_1, klass.attribute_types["foo"]

      klass.attribute :bar, TYPE_2
      assert_includes klass._default_attributes, "foo"
      assert_includes klass._default_attributes, "bar"
      assert_same TYPE_1, klass.attribute_types["foo"]
      assert_same TYPE_2, klass.attribute_types["bar"]
    end

    # Prior to 4.1 exiting single ractor mode break breaks require decorators:
    # - https://bugs.ruby-lang.org/issues/22263
    # - https://github.com/fxn/zeitwerk/pull/344
    if RUBY_VERSION >= "4.1"
      test "attribute_types can be accessed in a Ractor" do
        previous = ActiveSupport::Ractors.unshareable_proc_action
        ActiveSupport::Ractors.unshareable_proc_action = :raise

        klass = class_with do
          attribute :foo, TYPE_1
          attribute :bar, TYPE_2
        end

        klass.attribute_types["foo"]

        foo_type, bar_type = on_ractor do
          [klass.attribute_types["foo"], klass.attribute_types["bar"]]
        end

        assert_same TYPE_1, foo_type
        assert_same TYPE_2, bar_type
      ensure
        ActiveSupport::Ractors.unshareable_proc_action = previous
      end
    end

    test "attributes are inherited" do
      parent = class_with do
        attribute :foo, TYPE_1, default: 123
      end

      child = Class.new(parent)

      assert_same parent._default_attributes["foo"].type, child._default_attributes["foo"].type
      assert_same parent._default_attributes["foo"].value, child._default_attributes["foo"].value
    end

    test "subclass attributes do not affect superclass" do
      parent = class_with { attribute :foo }
      child = class_with(parent) { attribute :bar }

      assert_not_includes parent._default_attributes, "bar"
      assert_includes child._default_attributes, "bar"
    end

    test "new superclass attributes are inherited even after subclass attributes are registered" do
      parent = class_with { attribute :foo }
      child = class_with(parent) { attribute :bar }
      parent.attribute :qux

      assert_includes child._default_attributes, "qux"
    end

    test "new superclass attributes do not override subclass attributes" do
      parent = class_with { attribute :bar }
      child = class_with(parent) { attribute :foo, TYPE_1 }
      parent.attribute :foo, TYPE_2

      assert_same TYPE_1, child._default_attributes["foo"].type
    end

    test "superclass attributes can be overridden" do
      parent = class_with { attribute :foo, TYPE_1 }
      child = class_with(parent) { attribute :foo, TYPE_2 }

      assert_same TYPE_2, child._default_attributes["foo"].type
      assert_same TYPE_1, parent._default_attributes["foo"].type
    end

    test "superclass default values can be overridden" do
      parent = class_with do
        attribute :foo, TYPE_1, default: 123
        attribute :bar, TYPE_2
      end

      child = class_with(parent) do
        attribute :foo, default: 456
        attribute :bar, default: 789
      end

      assert_same TYPE_1, child._default_attributes["foo"].type
      assert_same TYPE_2, child._default_attributes["bar"].type
      assert_equal 456, child._default_attributes["foo"].value
      assert_equal 789, child._default_attributes["bar"].value
      assert_equal 123, parent._default_attributes["foo"].value
      assert_nil parent._default_attributes["bar"].value
    end

    test ".decorate_attributes decorates specified attributes" do
      attributes = default_attributes_for do
        attribute :foo, TYPE_1
        attribute :bar, TYPE_2
        attribute :qux, TYPE_2
        decorate_attributes([:foo, :bar]) { |name, type| MyDecorator.new(name, type) }
      end

      assert_instance_of MyDecorator, attributes["foo"].type
      assert_equal "foo", attributes["foo"].type.name
      assert_same TYPE_1, attributes["foo"].type.cast_type

      assert_instance_of MyDecorator, attributes["bar"].type
      assert_equal "bar", attributes["bar"].type.name
      assert_same TYPE_2, attributes["bar"].type.cast_type

      assert_same TYPE_2, attributes["qux"].type
    end

    test ".decorate_attributes decorates all attributes when none are specified" do
      attributes = default_attributes_for do
        attribute :foo, TYPE_1
        attribute :bar, TYPE_2
        decorate_attributes { |name, type| MyDecorator.new(name, type) }
      end

      assert_same TYPE_1, attributes["foo"].type.cast_type
      assert_same TYPE_2, attributes["bar"].type.cast_type
    end

    test ".decorate_attributes supports conditional decoration" do
      attributes = default_attributes_for do
        attribute :foo, TYPE_1
        attribute :bar, TYPE_2
        decorate_attributes { |name, type| MyDecorator.new(name, type) if name.match?(/oo/) }
      end

      assert_same TYPE_1, attributes["foo"].type.cast_type
      assert_same TYPE_2, attributes["bar"].type
    end

    test ".decorate_attributes stacks decorators" do
      attributes = default_attributes_for do
        attribute :foo, TYPE_1
        decorate_attributes { |name, type| MyDecorator.new("#{name}1", type) }
        decorate_attributes { |name, type| MyDecorator.new("#{name}2", type) }
      end

      assert_instance_of MyDecorator, attributes["foo"].type
      assert_equal "foo2", attributes["foo"].type.name

      assert_instance_of MyDecorator, attributes["foo"].type.cast_type
      assert_equal "foo1", attributes["foo"].type.cast_type.name

      assert_same TYPE_1, attributes["foo"].type.cast_type.cast_type
    end

    test "superclass attribute types can be decorated" do
      parent = class_with do
        attribute :foo, TYPE_1
      end

      child = class_with(parent) do
        decorate_attributes { |name, type| MyDecorator.new(name, type) }
      end

      assert_instance_of MyDecorator, child._default_attributes["foo"].type
      assert_same TYPE_1, child._default_attributes["foo"].type.cast_type
      assert_same TYPE_1, parent._default_attributes["foo"].type
    end

    test "re-registering an attribute overrides previous decorators" do
      parent = class_with do
        attribute :foo, TYPE_1
        decorate_attributes { |name, type| MyDecorator.new(name, type) }
      end

      child = class_with(parent) do
        attribute :foo, TYPE_1
      end

      assert_same TYPE_1, child._default_attributes["foo"].type
    end

    test "accessor types stay out of the attributes" do
      klass = class_with { register_accessor_types(foo: TYPE_1) }

      assert_same TYPE_1, klass.type_for_accessor(:foo)
      assert_not_includes klass.attribute_types, "foo"
      assert_empty klass._default_attributes.keys
    end

    test "decorate_accessors decorates accessor types and attributes" do
      klass = class_with do
        attribute :foo, TYPE_1
        attribute :bar, TYPE_1
        register_accessor_types(foo: TYPE_2)
        decorate_accessors([:foo, :bar]) { |name, type| MyDecorator.new(name, type) }
      end

      assert_same TYPE_2, klass.type_for_accessor(:foo).cast_type
      assert_same TYPE_1, klass.type_for_accessor(:bar).cast_type
      assert_same TYPE_1, klass.type_for_attribute(:foo)
      assert_equal "bar", klass.type_for_attribute(:bar).name
    end

    test "accessor types are replayed from the superclass down" do
      parent = class_with { register_accessor_types(foo: TYPE_1, bar: TYPE_1, baz: TYPE_1) }
      child = class_with(parent) do
        register_accessor_types(foo: TYPE_2)
        decorate_accessors([:bar]) { |_name, type| MyDecorator.new("child", type) }
      end

      parent.decorate_accessors([:foo, :bar]) { |_name, type| MyDecorator.new("parent", type) }
      parent.register_accessor_types(baz: TYPE_2)

      assert_same TYPE_2, child.type_for_accessor(:foo)
      assert_equal "child", child.type_for_accessor(:bar).name
      assert_equal "parent", child.type_for_accessor(:bar).cast_type.name
      assert_same TYPE_2, child.type_for_accessor(:baz)
    end

    test "decorating an accessor type reaches subclasses but not the superclass" do
      grandparent = class_with { register_accessor_types(foo: TYPE_1) }
      parent = class_with(grandparent) { register_accessor_types(bar: TYPE_1) }
      child = class_with(parent) { register_accessor_types(baz: TYPE_1) }

      parent.decorate_accessors([:foo]) { |name, type| MyDecorator.new(name, type) }

      assert_same TYPE_1, grandparent.type_for_accessor(:foo)
      assert_instance_of MyDecorator, parent.type_for_accessor(:foo)
      assert_instance_of MyDecorator, child.type_for_accessor(:foo)
    end

    private
      def class_with(base_class = nil, &block)
        Class.new(*base_class) do
          include AttributeRegistration
          instance_eval(&block)
        end
      end

      def default_attributes_for(&block)
        class_with(&block)._default_attributes
      end
  end
end
