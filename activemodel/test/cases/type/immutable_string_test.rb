# frozen_string_literal: true

require "cases/helper"

module ActiveModel
  module Type
    class ImmutableStringTest < ActiveModel::TestCase
      test "cast strings are frozen" do
        s = "foo"
        type = Type::ImmutableString.new
        assert_true type.cast(s).frozen?
      end

      test "immutable strings are not duped coming out" do
        s = "foo"
        type = Type::ImmutableString.new
        assert_same s, type.cast(s)
        assert_same s, type.deserialize(s)
      end

      test "casting does not freeze the given string" do
        type = Type::ImmutableString.new

        s = +"foo"
        cast = type.cast(s)

        assert_equal "foo", cast
        assert_predicate cast, :frozen?
        assert_not_predicate s, :frozen?

        s << "bar"
        assert_equal "foo", cast
      end

      test "casting does not freeze a string returned from to_s" do
        name = +"foo"
        object = Object.new
        object.define_singleton_method(:to_s) { name }

        cast = Type::ImmutableString.new.cast(object)

        assert_equal "foo", cast
        assert_predicate cast, :frozen?
        assert_not_predicate name, :frozen?
      end

      test "deserializing freezes the given string without copying it" do
        s = +"foo"

        assert_same s, Type::ImmutableString.new.deserialize(s)
        assert_predicate s, :frozen?
      end

      test "custom true and false strings" do
        type = Type::ImmutableString.new(true: "aye", false: "nay")
        assert_equal "aye", type.cast(true)
        assert_equal "nay", type.cast(false)
        assert_equal "aye", type.serialize(true)
        assert_equal "nay", type.serialize(false)
      end

      test "booleans cast to their default string representations" do
        type = Type::ImmutableString.new
        assert_equal "t", type.cast(true)
        assert_equal "f", type.cast(false)
      end

      test "immutable strings are a specialization of mutable ones" do
        type = Type::ImmutableString.new

        assert_kind_of Type::String, type
        assert_not_predicate type, :mutable?
        assert_false type.changed_in_place?("foo", "bar")
      end

      test "#to_immutable_string returns self" do
        type = Type::ImmutableString.new

        assert_same type, type.to_immutable_string
      end

      test "serialize coerces numerics and symbols to strings" do
        type = Type::ImmutableString.new
        assert_equal "123", type.serialize(123)
        assert_equal "sym", type.serialize(:sym)
      end
    end
  end
end
