# frozen_string_literal: true

require "cases/helper"
require "models/numeric_data"

class NumericalityValidationTest < ActiveRecord::TestCase
  class PriceType < ActiveRecord::Type::Decimal
    def type
      :price
    end
  end

  def setup
    @model_class = NumericData.dup
    @model_class.define_singleton_method(:model_name) { NumericData.model_name }
  end

  attr_reader :model_class

  def test_column_with_precision
    model_class.validates_numericality_of(
      :unscaled_bank_balance, equal_to: 10_000_000.0
    )

    subject = model_class.new(unscaled_bank_balance: 10_000_000.121)

    assert_equal BigDecimal("10_000_000.0"), subject.unscaled_bank_balance
    assert_predicate subject, :valid?
  end

  def test_column_with_precision_higher_than_double_fig
    model_class.validates_numericality_of(
      :decimal_number_big_precision, equal_to: 10_000_000.0
    )

    subject = model_class.new(decimal_number_big_precision: 10_000_000.3)

    assert_equal BigDecimal("10_000_000.0"), subject.decimal_number_big_precision
    assert_predicate subject, :valid?
  end

  def test_column_with_precision_and_non_float_numeric_value
    model_class.validates_numericality_of(
      :unscaled_bank_balance, greater_than: 0
    )

    subject = model_class.new(unscaled_bank_balance: Rational(1, 3))

    assert_equal BigDecimal("0.0"), subject.unscaled_bank_balance
    assert_not_predicate subject, :valid?
  end

  def test_column_with_scale
    model_class.validates_numericality_of(
      :bank_balance, greater_than: 10
    )

    subject = model_class.new(bank_balance: 10.001)

    assert_equal BigDecimal("10.00"), subject.bank_balance
    assert_not_predicate subject, :valid?
  end

  def test_no_column_precision
    model_class.validates_numericality_of(
      :decimal_number, equal_to: 1_000_000_000.123454
    )

    subject = model_class.new(decimal_number: 1_000_000_000.1234545)

    # In MySQL, if the precision is omitted, the default is 10, and the scale
    # is 0, so the value is implicitly truncated to an integer.
    # https://dev.mysql.com/doc/refman/en/precision-math-decimal-characteristics.html
    if current_adapter?(:Mysql2Adapter, :TrilogyAdapter)
      assert_equal BigDecimal("1_000_000_000"), subject.decimal_number
      assert_not_predicate subject, :valid?
    else
      assert_equal BigDecimal("1_000_000_000.123454"), subject.decimal_number
      assert_predicate subject, :valid?
    end
  end

  def test_virtual_attribute
    model_class.attribute(:virtual_decimal_number, :decimal)
    model_class.validates_numericality_of(
      :virtual_decimal_number, equal_to: 1_000_000_000.123454
    )

    subject = model_class.new(virtual_decimal_number: 1_000_000_000.1234545)

    assert_equal BigDecimal("1_000_000_000.123454"), subject.virtual_decimal_number
    assert_predicate subject, :valid?
  end

  def test_on_abstract_class
    abstract_class = Class.new(ActiveRecord::Base) do
      self.abstract_class = true
      validates(:bank_balance, numericality: { equal_to: 10_000_000.12 })
    end

    klass = Class.new(abstract_class) do
      def self.table_name
        "numeric_data"
      end

      def self.name
        "MyClass"
      end
    end
    subject = klass.new(bank_balance: 10_000_000.12)

    assert_equal BigDecimal("10_000_000.12"), subject.bank_balance
    assert_predicate(subject, :valid?)
  end

  def test_virtual_attribute_without_precision
    model_class.attribute(:virtual_decimal_number, :decimal)
    model_class.validates_numericality_of(
      :virtual_decimal_number, equal_to: BigDecimal("65.6")
    )

    subject = model_class.new(virtual_decimal_number: 65.6)

    assert_equal BigDecimal("65.6"), subject.virtual_decimal_number
    assert_predicate subject, :valid?
  end

  def test_virtual_attribute_with_precision_round_down
    model_class.attribute(:virtual_decimal_number, :decimal, precision: 5)
    model_class.validates_numericality_of(
      :virtual_decimal_number, equal_to: 123.45
    )

    subject = model_class.new(virtual_decimal_number: 123.454)

    assert_equal BigDecimal("123.45"), subject.virtual_decimal_number
    assert_predicate subject, :valid?
  end

  def test_virtual_attribute_with_precision_round_half_even
    model_class.attribute(:virtual_decimal_number, :decimal, precision: 5)
    model_class.validates_numericality_of(
      :virtual_decimal_number, equal_to: 123.45
    )

    subject = model_class.new(virtual_decimal_number: 123.455)

    # BigDecimal's to_d behavior changed in BigDecimal 3.1.0, see https://github.com/ruby/bigdecimal/issues/70
    # Since BigDecimal 3.1.4 or higher is installed as an Active Support dependency, we just check the behavior of BigDecimal 3.1.0+.
    assert_equal BigDecimal("123.46"), subject.virtual_decimal_number
    assert_not_predicate subject, :valid?
  end

  def test_virtual_attribute_with_precision_round_up
    model_class.attribute(:virtual_decimal_number, :decimal, precision: 5)
    model_class.validates_numericality_of(
      :virtual_decimal_number, equal_to: 123.45
    )

    subject = model_class.new(virtual_decimal_number: 123.456)

    assert_equal BigDecimal("123.46"), subject.virtual_decimal_number
    assert_not_predicate subject, :valid?
  end

  def test_virtual_attribute_with_scale
    model_class.attribute(:virtual_decimal_number, :decimal, scale: 2)
    model_class.validates_numericality_of(
      :virtual_decimal_number, greater_than: 1
    )

    subject = model_class.new(virtual_decimal_number: 1.001)

    assert_equal BigDecimal("1.00"), subject.virtual_decimal_number
    assert_not_predicate subject, :valid?
  end

  def test_virtual_attribute_with_precision_and_scale
    model_class.attribute(:virtual_decimal_number, :decimal, precision: 4, scale: 2)
    model_class.validates_numericality_of(
      :virtual_decimal_number, less_than_or_equal_to: 99.99
    )

    ["99.994", 99.994, BigDecimal("99.994"), Rational(99_994, 1000)].each do |raw_value|
      subject = model_class.new(virtual_decimal_number: raw_value)
      assert_equal BigDecimal("99.99"), subject.virtual_decimal_number
      assert_predicate subject, :valid?
    end

    ["99.999", 99.999, BigDecimal("99.999"), Rational(99_999, 1000)].each do |raw_value|
      subject = model_class.new(virtual_decimal_number: raw_value)
      assert_equal BigDecimal("100.00"), subject.virtual_decimal_number
      assert_not_predicate subject, :valid?
    end
  end

  def test_virtual_attribute_with_decimal_subclass_type
    model_class.attribute(:virtual_decimal_number, PriceType.new(precision: 4, scale: 2))
    model_class.validates_numericality_of(
      :virtual_decimal_number, less_than_or_equal_to: 99.99
    )

    assert_validated_as_rounded_to_scale
  end

  def test_normalized_virtual_attribute_with_decimal_subclass_type
    model_class.attribute(:virtual_decimal_number, PriceType.new(precision: 4, scale: 2))
    model_class.normalizes(:virtual_decimal_number, with: ->(value) { value })
    model_class.validates_numericality_of(
      :virtual_decimal_number, less_than_or_equal_to: 99.99
    )

    assert_validated_as_rounded_to_scale
  end

  def test_aliased_attribute
    model_class.validates_numericality_of(:new_bank_balance, greater_or_equal_than: 0)

    subject = model_class.new(new_bank_balance: "abcd")

    assert_equal BigDecimal("0.0"), subject.new_bank_balance
    assert_not_predicate subject, :valid?
  end

  def test_allow_nil_works_for_casted_value
    model_class.validates_numericality_of(:bank_balance, greater_than: 0, allow_nil: true)

    subject = model_class.new(bank_balance: "")

    assert_nil subject.bank_balance
    assert_predicate subject, :valid?
  end

  def test_active_record_numericality_validator_constant_is_deprecated
    assert_deprecated(/ActiveRecord::Validations::NumericalityValidator is deprecated/, ActiveRecord.deprecator) do
      assert_equal ActiveModel::Validations::NumericalityValidator, ActiveRecord::Validations::NumericalityValidator
    end
  end

  private
    def assert_validated_as_rounded_to_scale
      ["99.994", 99.994, BigDecimal("99.994"), Rational(99_994, 1000)].each do |raw_value|
        subject = model_class.new(virtual_decimal_number: raw_value)
        assert_equal BigDecimal("99.99"), subject.virtual_decimal_number
        assert_predicate subject, :valid?
      end

      ["99.999", 99.999, BigDecimal("99.999"), Rational(99_999, 1000)].each do |raw_value|
        subject = model_class.new(virtual_decimal_number: raw_value)
        assert_equal BigDecimal("100.00"), subject.virtual_decimal_number
        assert_not_predicate subject, :valid?
      end
    end

  def test_numericality_validation_with_custom_setter_and_invalid_value
    model_class.validates_numericality_of(:temperature, greater_than_or_equal_to: 0, allow_nil: true)

    model_class.define_method(:temperature=) do |value|
      super(value)
      super(temperature.round(6)) unless temperature.nil?
    end

    subject = model_class.new
    subject.temperature = "abc"

    assert_not_predicate subject, :valid?
    assert_includes subject.errors[:temperature], "is not a number"
  end
end
