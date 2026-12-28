# frozen_string_literal: true

require "cases/helper"

class QuotingTest < ActiveRecord::AbstractMysqlTestCase
  def setup
    super
    @conn = ActiveRecord::Base.lease_connection
  end

  def test_cast_bound_integer
    assert_equal "42", @conn.cast_bound_value(42)
  end

  def test_cast_bound_big_decimal
    assert_equal "4.2", @conn.cast_bound_value(BigDecimal("4.2"))
  end

  def test_cast_bound_rational
    assert_equal "0.75", @conn.cast_bound_value(Rational(3, 4))
  end

  def test_cast_bound_true
    assert_equal "1", @conn.cast_bound_value(true)
  end

  def test_cast_bound_false
    assert_equal "0", @conn.cast_bound_value(false)
  end

  def test_type_cast_converts_times_to_the_default_timezone
    with_env_tz "America/New_York" do
      utc = Time.utc(2024, 1, 1, 9, 30, 15.5r)
      values = [
        utc,
        utc.getlocal,
        utc.getlocal("+03:00"),
        utc.getlocal("+03:00").to_datetime,
        utc.in_time_zone("Tokyo"),
      ]

      { utc: 9, local: 4 }.each do |default_timezone, hour|
        with_timezone_config default: default_timezone do
          values.each do |value|
            cast = @conn.type_cast(value)

            assert_instance_of Time, cast
            assert_equal [1, hour, 30, 15.5r], [cast.day, cast.hour, cast.min, cast.sec + cast.subsec], "#{value.class} #{value.inspect} with #{default_timezone}"
          end
        end
      end
    end
  end

  def test_type_cast_keeps_dates
    date = Date.new(2024, 1, 1)
    assert_same date, @conn.type_cast(date)
  end

  def test_quote_string
    assert_equal "\\'", @conn.quote_string("'")
  end

  def test_quote_column_name
    [@conn, @conn.class].each do |adapter|
      assert_equal "`foo`", adapter.quote_column_name("foo")
      assert_equal '`hel"lo`', adapter.quote_column_name(%{hel"lo})
    end
  end

  def test_quote_table_name
    [@conn, @conn.class].each do |adapter|
      assert_equal "`foo`", adapter.quote_table_name("foo")
      assert_equal "`foo`.`bar`", adapter.quote_table_name("foo.bar")
      assert_equal '`hel"lo.wol\\d`', adapter.quote_column_name('hel"lo.wol\\d')
    end
  end
end
