# frozen_string_literal: true

require "cases/helper"
require "bigdecimal"
require "securerandom"

class SQLite3QuotingTest < ActiveRecord::SQLite3TestCase
  skip_under_ractor_proxy :test_insert_all_with_nul_byte,
    :test_string_column_default_with_nul_byte,
    :test_binary_column_default_with_nul_byte

  def setup
    super
    @conn = ActiveRecord::Base.lease_connection
  end

  def test_quote_string
    assert_equal "''", @conn.quote_string("'")
  end

  def test_quote_string_with_nul_byte
    value = "a\0b"

    assert_equal value, @conn.select_value("SELECT #{@conn.quote(value)}")
  end

  def test_quote_string_with_many_nul_bytes
    value = "a\0" * 5000

    assert_equal value, @conn.select_value("SELECT #{@conn.quote(value)}")
  end

  def test_quote_string_with_nul_byte_in_another_encoding
    value = "é\0".encode(Encoding::ISO_8859_1)

    assert_equal "é\0", @conn.select_value("SELECT #{@conn.quote(value)}")
  end

  def test_quote_string_with_nul_byte_and_invalid_utf8
    value = "\xff\0"

    assert_equal value.b, @conn.select_value("SELECT #{@conn.quote(value)}").b
  end

  def test_quote_symbol_with_nul_byte
    assert_equal "a\0b", @conn.select_value("SELECT #{@conn.quote(:"a\0b")}")
  end

  def test_quote_class_with_nul_byte
    klass = Class.new.tap { |k| k.set_temporary_name("a'\0b") }

    assert_equal "a'\0b", @conn.select_value("SELECT #{@conn.quote(klass)}")
  end

  def test_sanitize_sql_array_with_nul_byte
    value = "a\0" * 3000
    sql = ActiveRecord::Base.sanitize_sql_array(["SELECT '%s'", value])

    assert_equal value, @conn.select_value(sql)
  end

  def test_quote_column_name_with_nul_byte_raises
    error = assert_raises(ArgumentError) { @conn.quote_column_name("a\0b") }
    assert_equal %(SQLite identifiers can't contain a NUL byte: "a\\u0000b"), error.message
  end

  def test_quote_string_with_nul_byte_in_utf16_database
    conn = ActiveRecord::ConnectionAdapters::SQLite3Adapter.new(database: ":memory:", pragmas: { encoding: "UTF-16le" })
    conn.execute("CREATE TABLE nul_bytes (title TEXT)")

    conn.execute("INSERT INTO nul_bytes (title) VALUES (#{conn.quote("a\0b")})")

    assert_equal "a\0b", conn.select_value("SELECT title FROM nul_bytes")
  ensure
    conn&.disconnect!
  end

  def test_insert_all_with_nul_byte
    @conn.create_table :nul_bytes, force: true do |t|
      t.string :title
    end
    klass = Class.new(ActiveRecord::Base) { self.table_name = "nul_bytes" }

    klass.insert_all([{ title: "a\0b" }])

    assert_equal "a\0b", klass.pick(:title)
  ensure
    @conn.drop_table :nul_bytes, if_exists: true
  end

  def test_string_column_default_with_nul_byte
    value = "a'|\0" * 150
    @conn.create_table(:nul_byte_defaults, force: true) { |t| t.string :title, default: value }
    @conn.change_column :nul_byte_defaults, :title, :string, null: true
    klass = Class.new(ActiveRecord::Base) { self.table_name = "nul_byte_defaults" }

    assert_equal value, klass.new.title
    assert_equal value, klass.create!.reload.title
  ensure
    @conn.drop_table :nul_byte_defaults, if_exists: true
  end

  def test_binary_column_default_with_nul_byte
    @conn.create_table(:nul_bytes, force: true) { |t| t.binary :data, default: "a\0b" }
    @conn.change_column :nul_bytes, :data, :binary, null: true
    klass = Class.new(ActiveRecord::Base) { self.table_name = "nul_bytes" }

    assert_equal "a\0b", klass.create!.reload.data
  ensure
    @conn.drop_table :nul_bytes, if_exists: true
  end

  def test_quote_column_name
    [@conn, main_ractor_connection(@conn).class].each do |adapter|
      assert_equal '"foo"', adapter.quote_column_name("foo")
      assert_equal '"hel""lo"', adapter.quote_column_name(%{hel"lo})
    end
  end

  def test_quote_table_name
    [@conn, main_ractor_connection(@conn).class].each do |adapter|
      assert_equal '"foo"', adapter.quote_table_name("foo")
      assert_equal '"foo"."bar"', adapter.quote_table_name("foo.bar")
      assert_equal '"hel""lo.wol\\d"', adapter.quote_column_name('hel"lo.wol\\d')
    end
  end

  def test_type_cast_binary_encoding_without_logger
    @conn.extend(Module.new { def logger; end })
    binary = SecureRandom.hex
    expected = binary.dup.encode!(Encoding::UTF_8)
    assert_equal expected, @conn.type_cast(binary)
  end

  def test_type_cast_true
    assert_equal 1, @conn.type_cast(true)
  end

  def test_type_cast_false
    assert_equal 0, @conn.type_cast(false)
  end

  def test_type_cast_bigdecimal
    bd = BigDecimal "10.0"
    assert_equal bd.to_f, @conn.type_cast(bd)
  end

  def test_quoting_binary_strings
    value = "hello".encode("ascii-8bit")
    type = ActiveRecord::Type::String.new

    assert_equal "'hello'", @conn.quote(type.serialize(value))
  end

  def test_quoted_time_returns_date_qualified_time
    value = ::Time.utc(2000, 1, 1, 12, 30, 0, 999999)
    type = ActiveRecord::Type::Time.new

    assert_equal "'2000-01-01 12:30:00.999999'", @conn.quote(type.serialize(value))
  end

  def test_quoted_time_normalizes_date_qualified_time
    value = ::Time.utc(2018, 3, 11, 12, 30, 0, 999999)
    type = ActiveRecord::Type::Time.new

    assert_equal "'2000-01-01 12:30:00.999999'", @conn.quote(type.serialize(value))
  end

  def test_quoted_time_dst_utc
    with_env_tz "America/New_York" do
      with_timezone_config default: :utc do
        t = Time.new(2000, 7, 1, 0, 0, 0, "+04:30")

        expected = t.change(year: 2000, month: 1, day: 1)
        expected = expected.getutc.to_fs(:db).sub(/\A\d\d\d\d-\d\d-\d\d /, "2000-01-01 ")

        assert_equal expected, @conn.quoted_time(t)
      end
    end
  end

  def test_quoted_time_dst_local
    with_env_tz "America/New_York" do
      with_timezone_config default: :local do
        t = Time.new(2000, 7, 1, 0, 0, 0, "+04:30")

        expected = t.change(year: 2000, month: 1, day: 1)
        expected = expected.getlocal.to_fs(:db).sub(/\A\d\d\d\d-\d\d-\d\d /, "2000-01-01 ")

        assert_equal expected, @conn.quoted_time(t)
      end
    end
  end

  def test_quote_numeric_infinity
    assert_equal "'Infinity'", @conn.quote(Float::INFINITY)
    assert_equal "'-Infinity'", @conn.quote(-Float::INFINITY)
    assert_equal "'Infinity'", @conn.quote(BigDecimal(Float::INFINITY))
    assert_equal "'-Infinity'", @conn.quote(BigDecimal(-Float::INFINITY))
  end

  def test_quote_float_nan
    assert_equal "'NaN'", @conn.quote(Float::NAN)
    assert_equal "'NaN'", @conn.quote(BigDecimal(Float::NAN))
  end
end
