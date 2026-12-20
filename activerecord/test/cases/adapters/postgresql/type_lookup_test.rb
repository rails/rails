# frozen_string_literal: true

require "cases/helper"

class PostgresqlTypeLookupTest < ActiveRecord::PostgreSQLTestCase
  setup do
    @connection = ActiveRecord::Base.lease_connection
  end

  test "array delimiters are looked up correctly" do
    box_array = @connection.send(:type_map).lookup(1020)
    int_array = @connection.send(:type_map).lookup(1007)

    assert_equal ";", box_array.delimiter
    assert_equal ",", int_array.delimiter
  end

  test "array types correctly respect registration of subtypes" do
    int_array = @connection.send(:type_map).lookup(1007, -1, "integer[]")
    bigint_array = @connection.send(:type_map).lookup(1016, -1, "bigint[]")
    big_array = [123456789123456789]

    assert_raises(ActiveModel::RangeError) { int_array.serialize(big_array) }
    assert_equal "{123456789123456789}", @connection.type_cast(bigint_array.serialize(big_array))
  end

  test "range types correctly respect registration of subtypes" do
    int_range = @connection.send(:type_map).lookup(3904, -1, "int4range")
    bigint_range = @connection.send(:type_map).lookup(3926, -1, "int8range")
    big_range = 0..123456789123456789

    assert_raises(ActiveModel::RangeError) { int_range.serialize(big_range) }
    assert_equal "[0,123456789123456789]", @connection.type_cast(bigint_range.serialize(big_range))
  end

  test "result type lookup returns identical types on cold and warm queries" do
    @connection.reload_type_map
    map = @connection.send(:type_map)
    assert_nil map.cached_result_type(23, -1)
    assert_nil map.cached_result_type(1700, 655366)

    cold = @connection.select_all("SELECT 1::int4 AS i, 12.34::numeric(10,2) AS n, 'hello'::varchar(50) AS s")
    assert_not_nil map.cached_result_type(23, -1)
    assert_not_nil map.cached_result_type(1700, 655366)

    warm = @connection.select_all("SELECT 2::int4 AS i, 56.78::numeric(10,2) AS n, 'world'::varchar(50) AS s")

    assert_equal cold.column_types, warm.column_types
    assert_equal [{ "i" => 1, "n" => BigDecimal("12.34"), "s" => "hello" }], cold.to_a
    assert_equal [{ "i" => 2, "n" => BigDecimal("56.78"), "s" => "world" }], warm.to_a
  end

  test "prefilled fallback does not skip PostgreSQL enum OID discovery" do
    @connection.execute("DROP TYPE IF EXISTS result_type_lookup_status")
    @connection.execute("CREATE TYPE result_type_lookup_status AS ENUM ('draft', 'published')")
    @connection.reload_type_map

    oid = @connection.select_value("SELECT 'result_type_lookup_status'::regtype::oid").to_i
    map = @connection.send(:type_map)
    assert_not map.key?(oid)

    assert_equal ActiveRecord::Type.default_value, map.lookup(oid, -1, "")
    assert_nil map.cached_result_type(oid, -1)

    cold = @connection.select_all("SELECT 'draft'::result_type_lookup_status AS status")
    assert map.key?(oid)
    assert_kind_of ActiveRecord::ConnectionAdapters::PostgreSQL::OID::Enum, cold.column_types["status"]
    assert_same cold.column_types["status"], map.cached_result_type(oid, -1)

    warm = @connection.select_all("SELECT 'published'::result_type_lookup_status AS status")
    assert_same cold.column_types["status"], warm.column_types["status"]
    assert_equal [{ "status" => "published" }], warm.to_a
  ensure
    @connection.execute("DROP TYPE IF EXISTS result_type_lookup_status")
    @connection.reload_type_map
  end
end
