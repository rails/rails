# frozen_string_literal: true

require "cases/helper"
require "active_support/testing/ractors_assertions"

class NormalizedAttributeTest < ActiveModel::TestCase
  include ActiveSupport::Testing::RactorsAssertions

  class Aircraft
    include ActiveModel::API
    include ActiveModel::Attributes
    include ActiveModel::Attributes::Normalization

    attribute :manufactured_at, :datetime, default: -> { Time.current }
    attribute :name, :string
    attribute :wheels_count, :integer, default: 0
    attribute :wheels_owned_at, :datetime
  end

  class NormalizedAircraft < Aircraft
    normalizes :name, with: -> name { name.presence&.titlecase }
    normalizes :manufactured_at, with: -> time { time.noon }

    attr_accessor :validated_name
    validate { self.validated_name = name.dup }
  end

  setup do
    @time = Time.utc(1999, 12, 31, 12, 34, 56)
    @aircraft = NormalizedAircraft.new(name: "fly HIGH", manufactured_at: @time)
  end

  test "normalizes value from validation" do
    @aircraft.validate!

    assert_equal "Fly High", @aircraft.name
  end

  test "normalizes a value changed in place before the validation callbacks declared earlier" do
    names = []
    aircraft = Class.new(Aircraft) do
      before_validation { names << name.dup }
      normalizes :name, with: -> name { name.titlecase }
      normalizes :manufactured_at, with: -> time { time.noon }
    end.new(name: "fly high")

    aircraft.name << "ER"
    aircraft.validate
    assert_equal ["Fly High Er"], names
  end

  test "normalizes value from assignment" do
    @aircraft.name = "fly HIGHER"
    assert_equal "Fly Higher", @aircraft.name
  end

  test "normalizes changed-in-place value before validation" do
    @aircraft.name.downcase!
    assert_equal "fly high", @aircraft.name

    @aircraft.valid?
    assert_equal "Fly High", @aircraft.validated_name
  end

  test "normalizes value on demand" do
    @aircraft.name.downcase!
    assert_equal "fly high", @aircraft.name

    @aircraft.normalize_attribute(:name)
    assert_equal "Fly High", @aircraft.name
  end

  test "normalizes value without model" do
    assert_equal "Titlecase Me", NormalizedAircraft.normalize_value_for(:name, "titlecase ME")
  end

  test "casts value when no normalization is declared" do
    assert_equal 6, NormalizedAircraft.normalize_value_for(:wheels_count, "6")
  end

  test "casts value before applying normalization" do
    @aircraft.manufactured_at = @time.to_s
    assert_equal @time.noon, @aircraft.manufactured_at
  end

  test "ignores nil by default" do
    assert_nil NormalizedAircraft.normalize_value_for(:name, nil)
  end

  test "normalizes nil if apply_to_nil" do
    including_nil = Class.new(Aircraft) do
      normalizes :name, with: -> name { name&.titlecase || "Untitled" }, apply_to_nil: true
    end

    assert_equal "Untitled", including_nil.normalize_value_for(:name, nil)
  end

  test "can stack normalizations" do
    titlecase_then_reverse = Class.new(NormalizedAircraft) do
      normalizes :name, with: -> name { name.reverse }
    end

    assert_equal "esreveR nehT esaceltiT", titlecase_then_reverse.normalize_value_for(:name, "titlecase THEN reverse")
    assert_equal "Only Titlecase", NormalizedAircraft.normalize_value_for(:name, "ONLY titlecase")
  end

  test "does not re-apply normalization on repeated validation" do
    succ = Class.new(Aircraft) do
      normalizes :name, with: -> name { name.succ }
    end

    aircraft = succ.new(name: "a")
    assert_equal "b", aircraft.name

    aircraft.valid?
    aircraft.valid?
    assert_equal "b", aircraft.name
  end

  test "minimizes number of times normalization is applied" do
    count_applied = Class.new(Aircraft) do
      normalizes :name, with: -> name { name.succ }
    end

    aircraft = count_applied.new(name: "0")
    assert_equal "1", aircraft.name

    aircraft.name = "0"
    assert_equal "1", aircraft.name

    aircraft.name.replace("0")
    assert_equal "0", aircraft.name
  end

  test "normalizations added to a parent are re-applied in place in subclasses that declared their own first" do
    parent = Class.new(Aircraft)
    child = Class.new(parent) { normalizes :wheels_owned_at, with: -> time { time.noon } }
    parent.normalizes :name, with: -> name { name.titlecase }

    aircraft = child.new(name: "fly high")
    aircraft.name.replace("fly low")
    aircraft.validate

    assert_equal "Fly Low", aircraft.name
    assert_equal [:wheels_owned_at, :name], child.normalized_attributes.to_a
  end

  test "checks serializability of the normalized value" do
    clamped = Class.new(Aircraft) do
      normalizes :wheels_count, with: -> count { count.clamp(0, 100) }
    end

    assert clamped.attribute_types["wheels_count"].serializable?(2**64)
  end

  test "yields the out of range normalized value when it is not serializable" do
    scaled = Class.new(Aircraft) do
      normalizes :wheels_count, with: -> count { count * 2**40 }
    end

    yielded = nil
    assert_not scaled.attribute_types["wheels_count"].serializable?(2**24) { |value| yielded = value }
    assert_equal 2**64, yielded
  end

  test ".normalized_attributes is ractor safe" do
    assert_ractor_shareable NormalizedAircraft.normalized_attributes
  end
end
