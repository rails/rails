# frozen_string_literal: true

require "cases/helper"

module ActiveModel
  module Type
    class DateTimeTest < ActiveModel::TestCase
      def test_type_cast_datetime_and_timestamp
        type = Type::DateTime.new
        assert_nil type.cast(nil)
        assert_nil type.cast("")
        assert_nil type.cast("  ")
        assert_nil type.cast("ABC")
        assert_nil type.cast(" " * 129)

        datetime_string = ::Time.now.utc.strftime("%FT%T")
        assert_equal datetime_string, type.cast(datetime_string).strftime("%FT%T")
      end

      def test_string_to_time_with_timezone
        ["UTC", "US/Eastern"].each do |zone|
          with_timezone_config default: zone do
            type = Type::DateTime.new
            assert_equal ::Time.utc(2013, 9, 4, 0, 0, 0), type.cast("Wed, 04 Sep 2013 03:00:00 EAT")
          end
        end
      end

      def test_hash_to_time
        type = Type::DateTime.new
        assert_equal ::Time.utc(2018, 10, 15, 0, 0, 0), type.cast(1 => 2018, 2 => 10, 3 => 15)
      end

      def test_hash_with_wrong_keys
        type = Type::DateTime.new
        error = assert_raises(ArgumentError) { type.cast(a: 1) }
        assert_equal "Provided hash #{{ a: 1 }} doesn't contain necessary keys: [1, 2, 3]", error.message
      end

      test "casting with precision keeps the offset of a time with a zone object in a repeated hour" do
        type = Type::DateTime.new(precision: 3)
        zone = TZInfo::Timezone.get("Europe/Berlin")
        time = ::Time.utc(2026, 10, 25, 1, 30, 0, 123456.789r).getlocal(zone) # 2026-10-25 02:30:00.123456789 +0100

        assert_equal ::Time.utc(2026, 10, 25, 1, 30, 0, 123000), type.cast(time)
      end

      test "casting a string applies the precision" do
        expected = ::Time.utc(2024, 1, 2, 3, 4, 5, 987000)
        type = Type::DateTime.new(precision: 3)

        assert_equal expected, type.cast("2024-01-02 03:04:05.987654")
        assert_equal expected, type.cast("2024-01-02T03:04:05.987654Z")
        assert_equal expected, type.cast("Tue, 02 Jan 2024 03:04:05.987654 UTC")
        assert_equal ::Time.utc(2024, 1, 2, 3, 4, 5), Type::DateTime.new(precision: 0).cast("2024-01-02 03:04:05.987654")
      end

      test "casting a string without precision keeps the fractional seconds" do
        assert_equal ::Time.utc(2024, 1, 2, 3, 4, 5, 987654), Type::DateTime.new.cast("2024-01-02 03:04:05.987654")
      end

      test "serialize_cast_value is equivalent to serialize after cast" do
        type = Type::DateTime.new(precision: 1)
        value = type.cast("1999-12-31 12:34:56.789 -1000")

        assert_equal type.serialize(value), type.serialize_cast_value(value)
      end

      test "type_cast_for_schema includes fractional seconds only when there are any" do
        type = Type::DateTime.new

        assert_equal '"2024-01-02 03:04:05"', type.type_cast_for_schema(::Time.utc(2024, 1, 2, 3, 4, 5))
        assert_equal '"2024-01-02 03:04:05.000060"', type.type_cast_for_schema(::Time.utc(2024, 1, 2, 3, 4, 5, 60))
      end

      private
        def with_timezone_config(default:)
          old_zone_default = ::Time.zone_default
          ::Time.zone_default = ::Time.find_zone(default)
          yield
        ensure
          ::Time.zone_default = old_zone_default
        end
    end
  end
end
