# frozen_string_literal: true

require_relative "../../abstract_unit"
require "active_support/core_ext/class/attribute"

class ClassAttributeTest < ActiveSupport::TestCase
  def setup
    @klass = Class.new do
      class_attribute :setting
      class_attribute :timeout, default: 5
      class_attribute :system # private kernel method
    end

    @sub = Class.new(@klass)
  end

  test "defaults to nil" do
    assert_nil @klass.setting
    assert_nil @sub.setting
  end

  test "custom default" do
    assert_equal 5, @klass.timeout
  end

  test "inheritable" do
    @klass.setting = 1
    assert_equal 1, @sub.setting
  end

  test "overridable" do
    @sub.setting = 1
    assert_nil @klass.setting
    assert_equal 1, @sub.setting

    @klass.setting = 2
    assert_equal 2, @klass.setting
    assert_equal 1, @sub.setting

    assert_equal 1, Class.new(@sub).setting
    assert_equal 2, Class.new(@klass).setting
  end

  test "predicate method" do
    assert_false @klass.setting?
    @klass.setting = 1
    assert_true @klass.setting?
  end

  test "instance reader delegates to class" do
    assert_nil @klass.new.setting

    @klass.setting = 1
    assert_equal 1, @klass.new.setting
  end

  test "instance override" do
    object = @klass.new
    object.setting = 1
    assert_nil @klass.setting
    @klass.setting = 2
    assert_equal 1, object.setting
  end

  test "instance predicate" do
    object = @klass.new
    assert_false object.setting?
    object.setting = 1
    assert_true object.setting?
  end

  test "disabling instance writer" do
    object = Class.new { class_attribute :setting, instance_writer: false }.new
    assert_raise(NoMethodError) { object.setting = "boom" }
    assert_not_respond_to object, :setting=
  end

  test "disabling instance reader" do
    object = Class.new { class_attribute :setting, instance_reader: false }.new
    assert_raise(NoMethodError) { object.setting }
    assert_not_respond_to object, :setting
    assert_raise(NoMethodError) { object.setting? }
    assert_not_respond_to object, :setting?
  end

  test "disabling instance reader is not bypassed by assigning on the singleton class" do
    klass = Class.new { class_attribute :setting, instance_reader: false }
    object = klass.new

    object.singleton_class.setting = "foo"

    assert_raise(NoMethodError) { object.setting }
    assert_not_respond_to object, :setting
  end

  test "disabling both instance writer and reader" do
    object = Class.new { class_attribute :setting, instance_accessor: false }.new
    assert_raise(NoMethodError) { object.setting }
    assert_not_respond_to object, :setting
    assert_raise(NoMethodError) { object.setting? }
    assert_not_respond_to object, :setting?
    assert_raise(NoMethodError) { object.setting = "boom" }
    assert_not_respond_to object, :setting=
  end

  test "disabling instance predicate" do
    object = Class.new { class_attribute :setting, instance_predicate: false }.new
    assert_raise(NoMethodError) { object.setting? }
    assert_not_respond_to object, :setting?
  end

  test "works well with singleton classes" do
    object = @klass.new

    object.singleton_class.setting = "foo"
    assert_equal "foo", object.singleton_class.setting
    assert_equal "foo", object.setting
    assert_nil @klass.setting

    object.singleton_class.setting = "bar"
    assert_equal "bar", object.setting
    assert_nil @klass.setting

    @klass.setting = "plop"
    assert_equal "bar", object.setting
    assert_equal "plop", @klass.setting
  end

  test "when defined in a class's singleton class" do
    @klass = Class.new do
      class << self
        class_attribute :__callbacks, default: 1
      end
    end

    assert_equal 1, @klass.__callbacks
    assert_equal 1, @klass.singleton_class.__callbacks

    # I honestly think this is a bug, but that's how it used to behave
    @klass.__callbacks = 4
    assert_equal 1, @klass.__callbacks
    assert_equal 1, @klass.singleton_class.__callbacks

    @klass.singleton_class.__callbacks = 4
    assert_equal 4, @klass.__callbacks
    assert_equal 4, @klass.singleton_class.__callbacks
  end

  test "when defined on an instance's singleton class" do
    object = @klass.new

    object.singleton_class.class_attribute :external_attr, default: "default_value"
    assert_equal "default_value", object.external_attr
    assert_equal "default_value", object.singleton_class.external_attr

    object.external_attr = "new_value"
    assert_equal "default_value", object.external_attr
    assert_equal "default_value", object.singleton_class.external_attr

    object.singleton_class.external_attr = "another_value"
    assert_equal "another_value", object.external_attr
    assert_equal "another_value", object.singleton_class.external_attr
  end

  test "works well with module singleton classes" do
    @module = Module.new do
      class << self
        class_attribute :settings, default: 42
      end
    end

    assert_equal 42, @module.settings
  end

  test "setter returns set value" do
    val = @klass.public_send(:setting=, 1)
    assert_equal 1, val
  end

  test "works when overriding private methods from an ancestor" do
    assert_nil @klass.system
    @klass.system = 1
    assert_equal 1, @klass.system

    instance = @klass.new
    assert_equal 1, instance.system
    assert_predicate @klass.new, :system?
    instance.system = 2
    assert_equal 2, instance.system
  end

  module Prepending
    @read = 0
    @write = 0

    singleton_class.attr_accessor :read, :write

    def setting
      Prepending.read += 1
      super
    end

    def setting=(value)
      Prepending.write += 1
      super
    end
  end

  test "allow to prepend accessors" do
    @klass.singleton_class.prepend(Prepending)

    @klass.setting
    assert_equal 1, Prepending.read

    @klass.setting = true
    assert_equal 1, Prepending.write
    assert_equal 1, Prepending.read

    @klass.setting
    assert_equal 2, Prepending.read

    @sub.setting = false
    assert_equal 2, Prepending.write
    assert_equal 2, Prepending.read

    @sub.setting = true
    assert_equal 3, Prepending.write
    assert_equal 2, Prepending.read
  end

  test "can check if value is set on a sub class" do
    # Note: this isn't a public API test and it's OK to break it.
    # However if it's broken make sure to update ActiveSupport::Callbacks::ClassMethods#set_callbacks
    assert_false @sub.singleton_class.private_method_defined?(:__class_attr_setting_owner, false)
    @sub.setting = true
    assert_true @sub.singleton_class.private_method_defined?(:__class_attr_setting_owner, false)
  end

  test "same attribute name declared with and without an instance reader" do
    with_reader = Class.new { class_attribute :shared_setting }
    without_reader = Class.new { class_attribute :shared_setting, instance_reader: false }
    with_reader_sub = Class.new(with_reader)
    without_reader_sub = Class.new(without_reader)

    with_reader_sub.shared_setting = 1
    without_reader_sub.shared_setting = 2

    assert_equal 1, with_reader_sub.new.shared_setting
    assert_nil with_reader.shared_setting
    assert_equal 2, without_reader_sub.shared_setting
    assert_nil without_reader.shared_setting
    assert_not_respond_to without_reader_sub.new, :shared_setting
  end

  test "same attribute name declared on a class and on a singleton class" do
    klass = Class.new { class_attribute :shared_setting }
    object = klass.new
    object.singleton_class.class_attribute :shared_setting

    klass.shared_setting = 1
    object.singleton_class.shared_setting = 2

    assert_equal 1, klass.new.shared_setting
    assert_equal 2, object.shared_setting
  end

  test "ClassAttribute.update writes the new value on the class and on descendants holding their own" do
    child = Class.new(@klass) { self.setting = [:child] }
    grandchild = Class.new(child)
    great_grandchild = Class.new(grandchild) { self.setting = [:great_grandchild] }
    @klass.setting = [:parent]

    ActiveSupport::ClassAttribute.update(@klass, :setting) { |setting| setting + [:added] }

    assert_equal [:parent, :added], @klass.setting
    assert_equal [:parent, :added], @sub.setting
    assert_equal [:child, :added], child.setting
    assert_equal [:child, :added], grandchild.setting
    assert_equal [:great_grandchild, :added], great_grandchild.setting
  end

  test "ClassAttribute.update keeps the value the block returns unchanged for a descendant" do
    child = Class.new(@klass) { self.setting = { name: :child } }
    @klass.setting = {}

    ActiveSupport::ClassAttribute.update(@klass, :setting) do |setting, klass|
      next setting if klass != @klass && setting.key?(:name)

      setting.merge(name: :parent)
    end

    assert_equal({ name: :parent }, @klass.setting)
    assert_equal({ name: :parent }, @sub.setting)
    assert_equal({ name: :child }, child.setting)
  end

  test "ClassAttribute.update leaves the ancestors of the class alone" do
    @klass.setting = [:parent]

    ActiveSupport::ClassAttribute.update(@sub, :setting) { |setting| setting + [:added] }

    assert_equal [:parent], @klass.setting
    assert_equal [:parent, :added], @sub.setting
  end
end
