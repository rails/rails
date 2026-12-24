# frozen_string_literal: true

require "json"
require "bigdecimal"
require "helper"
require "models/person"
require "active_support/core_ext/hash/indifferent_access"
require "active_support/core_ext/integer/time"
require "active_support/duration"
require "jobs/kwargs_job"
require "jobs/mixed_arguments_job"
require "jobs/arguments_round_trip_job"
require "active_support/core_ext/string/output_safety"
require "active_support/testing/ractors_assertions"

class ArgumentSerializationTest < ActiveSupport::TestCase
  module ModuleArgument
    class ClassArgument; end
  end

  class ClassArgument; end

  class MyString < String
  end

  class MyStringSerializer < ActiveJob::Serializers::ObjectSerializer
    def serialize(argument)
      super({ "value" => argument.to_s })
    end

    def deserialize(hash)
      MyString.new(hash["value"])
    end

    def klass
      MyString
    end
  end

  class StringWithoutSerializer < String
  end

  setup do
    @person = Person.find("5")
    @original_serializers = ActiveJob::Serializers.serializers
  end

  teardown do
    ActiveJob::Serializers.serializers = @original_serializers
  end

  [ nil, 1, 1.0, 1_000_000_000_000_000_000_000,
    "a", true, false, BigDecimal(5),
    :a,
    1.day,
    Date.new(2001, 2, 3),
    Time.new(2002, 10, 31, 2, 2, 2.123456789r, "+02:00"),
    DateTime.new(2001, 2, 3, 4, 5, 6.123456r, "+03:00"),
    ActiveSupport::TimeWithZone.new(Time.utc(1999, 12, 31, 23, 59, "59.123456789".to_r), ActiveSupport::TimeZone["UTC"]),
    [ 1, "a" ],
    { "a" => 1 },
    ModuleArgument,
    ModuleArgument::ClassArgument,
    ClassArgument,
    1..,
    1...,
    1..5,
    1...5,
    "a".."z",
    "A".."Z",
    Date.new(2001, 2, 3)..,
    10.days.ago..Date.today,
    Time.new(2002, 10, 31, 2, 2, 2.123456789r, "+02:00")..,
    10.hours.ago..Time.current,
    DateTime.new(2001, 2, 3, 4, 5, 6.123456r, "+03:00")..,
    (DateTime.current - 4.weeks)..DateTime.current,
    ActiveSupport::TimeWithZone.new(Time.utc(1999, 12, 31, 23, 59, "59.123456789".to_r), ActiveSupport::TimeZone["UTC"])..,
  ].each do |arg|
    test "serializes #{arg.class} - #{arg.inspect} verbatim" do
      assert_arguments_unchanged arg
    end
  end

  [ Object.new, Person.find("5").to_gid, Class.new ].each do |arg|
    test "does not serialize #{arg.class}" do
      assert_raises ActiveJob::SerializationError do
        ActiveJob::Arguments.serialize [ arg ]
      end

      assert_raises ActiveJob::DeserializationError do
        ActiveJob::Arguments.deserialize [ arg ]
      end
    end
  end

  test "should convert records to Global IDs" do
    assert_arguments_roundtrip [@person]
  end

  test "should keep Global IDs strings as they are" do
    assert_arguments_roundtrip [@person.to_gid.to_s]
  end

  test "should dive deep into arrays and hashes" do
    assert_arguments_roundtrip [3, [@person]]
    assert_arguments_roundtrip [{ "a" => @person }]
  end

  test "should maintain string and symbol keys" do
    assert_arguments_roundtrip([a: 1, "b" => 2])
  end

  test "serialize a String subclass object" do
    original_serializers = ActiveJob::Serializers.serializers
    ActiveJob::Serializers.add_serializers(MyStringSerializer)

    my_string = MyString.new("foo")
    serialized = ActiveJob::Arguments.serialize([my_string])
    deserialized = ActiveJob::Arguments.deserialize(JSON.load(JSON.dump(serialized))).first
    assert_instance_of MyString, deserialized
    assert_equal my_string, deserialized
  ensure
    ActiveJob::Serializers.serializers = original_serializers
  end

  test "serialize a String subclass object without a serializer" do
    string_without_serializer = StringWithoutSerializer.new("foo")
    serialized = ActiveJob::Arguments.serialize([string_without_serializer])
    deserialized = ActiveJob::Arguments.deserialize(JSON.load(JSON.dump(serialized))).first
    assert_instance_of String, deserialized
    assert_equal string_without_serializer, deserialized
  end

  test "serialize a hash" do
    symbol_key = { a: 1 }
    string_key = { "a" => 1 }
    indifferent_access = { a: 1 }.with_indifferent_access

    assert_equal(
      { "a" => 1, "_aj_symbol_keys" => ["a"] },
      ActiveJob::Arguments.serialize([symbol_key]).first
    )
    assert_equal(
      { "a" => 1, "_aj_symbol_keys" => [] },
      ActiveJob::Arguments.serialize([string_key]).first
    )
    assert_equal(
      { "a" => 1, "_aj_hash_with_indifferent_access" => true },
      ActiveJob::Arguments.serialize([indifferent_access]).first
    )
  end

  test "deserialize a hash" do
    symbol_key = { "a" => 1, "_aj_symbol_keys" => ["a"] }
    string_key = { "a" => 1, "_aj_symbol_keys" => [] }
    another_string_key = { "a" => 1 }
    indifferent_access = { "a" => 1, "_aj_hash_with_indifferent_access" => true }
    indifferent_access_symbol_key = symbol_key.with_indifferent_access

    assert_equal(
      { a: 1 },
      ActiveJob::Arguments.deserialize([symbol_key]).first
    )
    assert_equal(
      { "a" => 1 },
      ActiveJob::Arguments.deserialize([string_key]).first
    )
    assert_equal(
      { "a" => 1 },
      ActiveJob::Arguments.deserialize([another_string_key]).first
    )
    assert_equal(
      { "a" => 1 },
      ActiveJob::Arguments.deserialize([indifferent_access]).first
    )
    assert_equal(
      { a: 1 },
      ActiveJob::Arguments.deserialize([indifferent_access_symbol_key]).first
    )
  end

  test "restores the order of symbol keys when the queue does not preserve it" do
    hash = { "a" => 1, "b" => { "c" => 2, "d" => 3, "_aj_symbol_keys" => ["d", "c"] }, "_aj_symbol_keys" => ["b", "a"] }
    keywords = { "a" => 1, "b" => 2, "_aj_ruby2_keywords" => ["b", "a"] }

    hash, keywords = ActiveJob::Arguments.deserialize([hash, keywords])

    assert_equal [:b, :a], hash.keys
    assert_equal [:d, :c], hash[:b].keys
    assert_equal [:b, :a], keywords.keys
  end

  test "keeps the order of a hash mixing string and symbol keys" do
    hash = { "a" => 1, b: 2, "c" => 3, d: 4 }

    deserialized = ActiveJob::Arguments.deserialize(ActiveJob::Arguments.serialize([hash])).first

    assert_equal ["a", :b, "c", :d], deserialized.keys
  end

  test "deserializes a hash with duplicate or extra entries in _aj_symbol_keys" do
    duplicate = { "a" => 1, "b" => 2, "_aj_symbol_keys" => ["a", "a"] }
    extra = { "a" => 1, "b" => 2, "_aj_symbol_keys" => ["b", "a", "c"] }
    empty = { "_aj_symbol_keys" => [] }
    indifferent_input = ActiveSupport::HashWithIndifferentAccess.new("a" => 1, "_aj_symbol_keys" => ["a"])
    kw_with_falsy_sym_keys = { "a" => 1, "_aj_symbol_keys" => false, "_aj_ruby2_keywords" => ["a"] }

    assert_equal({ a: 1, "b" => 2 }, ActiveJob::Arguments.deserialize([duplicate]).first)
    deserialized_extra = ActiveJob::Arguments.deserialize([extra]).first
    assert_equal({ b: 2, a: 1 }, deserialized_extra)
    assert_equal [:b, :a], deserialized_extra.keys
    assert_equal({}, ActiveJob::Arguments.deserialize([empty]).first)
    deserialized_indifferent = ActiveJob::Arguments.deserialize([indifferent_input]).first
    assert_instance_of Hash, deserialized_indifferent
    assert_equal({ a: 1 }, deserialized_indifferent)
    deserialized_kw = ActiveJob::Arguments.deserialize([kw_with_falsy_sym_keys]).first
    assert_instance_of ActiveJob::Arguments::KeywordArguments, deserialized_kw
    assert_equal({ a: 1 }, deserialized_kw)
  end

  test "should maintain hash with indifferent access" do
    symbol_key = { a: 1 }
    string_key = { "a" => 1 }
    indifferent_access = { a: 1 }.with_indifferent_access

    assert_not_instance_of ActiveSupport::HashWithIndifferentAccess, perform_round_trip([symbol_key]).first
    assert_not_instance_of ActiveSupport::HashWithIndifferentAccess, perform_round_trip([string_key]).first
    assert_instance_of ActiveSupport::HashWithIndifferentAccess, perform_round_trip([indifferent_access]).first
  end

  test "should maintain time with zone" do
    Time.use_zone "Alaska" do
      time_with_zone = Time.new(2002, 10, 31, 2, 2, 2).in_time_zone
      assert_instance_of ActiveSupport::TimeWithZone, perform_round_trip([time_with_zone]).first
      assert_arguments_unchanged time_with_zone
    end
  end

  test "should maintain a functional duration" do
    duration = perform_round_trip([1.year]).first
    assert_kind_of Hash, duration.parts
    assert_equal 2.years, duration + 1.year
  end

  test "should maintain a functional duration with a BigDecimal value through JSON" do
    [BigDecimal("1.5").seconds, BigDecimal("2").days, 1.day * BigDecimal("1.5") + 1.month].each do |duration|
      serialized = ActiveJob::Arguments.serialize([duration])
      deserialized = ActiveJob::Arguments.deserialize(JSON.load(JSON.dump(serialized))).first

      assert_equal duration, deserialized
      assert_instance_of BigDecimal, deserialized.value
      assert_equal duration.parts, deserialized.parts
      assert_equal duration + 1.second, deserialized + 1.second
    end
  end

  test "should serialize the value of durations the way older versions read it" do
    assert_equal 86400, ActiveJob::Arguments.serialize([1.day]).first["value"]
    assert_equal 1.5, ActiveJob::Arguments.serialize([1.5.seconds]).first["value"]
    assert_equal BigDecimal("129600").to_s, ActiveJob::Arguments.serialize([BigDecimal("1.5").days]).first["value"]
  end

  test "should deserialize a duration with a BigDecimal value enqueued by older versions" do
    serialized = ActiveJob::Arguments.serialize([BigDecimal("1.5").days]).first

    [BigDecimal("129600"), "129600.0", "0.1296e6"].each do |value|
      duration = ActiveJob::Arguments.deserialize([serialized.merge("value" => value)]).first

      assert_equal BigDecimal("129600"), duration.value
      assert_equal 1.5.days + 1.hour, duration + 1.hour
    end
  end

  test "should disallow non-string/symbol hash keys" do
    assert_raises ActiveJob::SerializationError do
      ActiveJob::Arguments.serialize [ { 1 => 2 } ]
    end

    assert_raises ActiveJob::SerializationError do
      ActiveJob::Arguments.serialize [ { a: [{ 2 => 3 }] } ]
    end
  end

  test "should not allow reserved hash keys" do
    ["_aj_globalid", :_aj_globalid,
     "_aj_symbol_keys", :_aj_symbol_keys,
     "_aj_hash_with_indifferent_access", :_aj_hash_with_indifferent_access,
     "_aj_serialized", :_aj_serialized].each do |key|
      assert_raises ActiveJob::SerializationError do
        ActiveJob::Arguments.serialize [key => 1]
      end
    end
  end

  test "should not allow non-primitive objects" do
    assert_raises ActiveJob::SerializationError do
      ActiveJob::Arguments.serialize [Object.new]
    end

    assert_raises ActiveJob::SerializationError do
      ActiveJob::Arguments.serialize [1, [Object.new]]
    end
  end

  test "allows for keyword arguments" do
    KwargsJob.perform_now(argument: 2)

    assert_equal "Job with argument: 2", JobBuffer.last_value
  end

  test "serializes keyword arguments as the last argument, marked apart from a positional Hash" do
    assert_equal(
      [1, { "keyword" => 2, "_aj_ruby2_keywords" => ["keyword"] }],
      MixedArgumentsJob.new(1, keyword: 2).serialize["arguments"]
    )
    assert_equal(
      [{ "keyword" => 2, "_aj_symbol_keys" => ["keyword"] }],
      MixedArgumentsJob.new({ keyword: 2 }).serialize["arguments"]
    )
  end

  test "keeps keyword arguments as the last of arguments" do
    assert_equal [1, { keyword: 2 }], MixedArgumentsJob.new(1, keyword: 2).arguments
    assert_equal [1, { keyword: 2 }], ActiveJob::Arguments.deserialize(MixedArgumentsJob.new(1, keyword: 2).serialize["arguments"])
  end

  test "performs a deserialized job with its keyword arguments as keywords" do
    ActiveJob::Base.deserialize(MixedArgumentsJob.new(1, keyword: 2).serialize).perform_now
    assert_equal [1, 2], JobBuffer.last_value

    ActiveJob::Base.deserialize(KwargsJob.new(argument: 2).serialize).perform_now
    assert_equal "Job with argument: 2", JobBuffer.last_value
  end

  test "performs a deserialized job with a positional Hash as a positional argument" do
    ActiveJob::Base.deserialize(MixedArgumentsJob.new({ keyword: 2 }).serialize).perform_now
    assert_equal [{ keyword: 2 }, nil], JobBuffer.last_value
  end

  test "deserializes the keyword arguments of a job enqueued by an older release as keywords" do
    arguments = ActiveJob::Arguments.deserialize([1, { "keyword" => 2, "_aj_ruby2_keywords" => ["keyword"] }])

    assert_equal [1, { keyword: 2 }], arguments
    assert_kind_of ActiveJob::Arguments::KeywordArguments, arguments.last
    assert_equal [{ keyword: 2 }, [1]], [arguments.extract_options!, arguments]
    assert_not_kind_of ActiveJob::Arguments::KeywordArguments, ActiveJob::Arguments.deserialize([{ "keyword" => 2, "_aj_symbol_keys" => ["keyword"] }]).last
  end

  test "raises a friendly SerializationError for records without ids" do
    err = assert_raises ActiveJob::SerializationError do
      ActiveJob::Arguments.serialize [Person.new(nil)]
    end
    assert_match "Unable to serialize Person without an id.", err.message
  end

  test "wraps a missing record referenced by a Global ID in a DeserializationError::RecordNotFound" do
    serialized = ActiveJob::Arguments.serialize [Person.new(404)]

    error = assert_raises ActiveJob::DeserializationError::RecordNotFound do
      ActiveJob::Arguments.deserialize serialized
    end
    assert_kind_of ActiveJob::DeserializationError, error
    assert_instance_of GlobalID::Locator::RecordNotFound, error.cause
  end

  test "wraps other errors raised during deserialization in a plain DeserializationError" do
    serialized = ActiveJob::Arguments.serialize [Person.new(500)]

    error = assert_raises ActiveJob::DeserializationError do
      ActiveJob::Arguments.deserialize serialized
    end
    assert_instance_of ActiveJob::DeserializationError, error
    assert_instance_of GlobalID::Locator::RecordUnavailable, error.cause
  end

  test "preserves a missing record error raised by a nested serializer" do
    serialized = ActiveJob::Arguments.serialize([Person.new(404)..])

    error = assert_raises ActiveJob::DeserializationError::RecordNotFound do
      ActiveJob::Arguments.deserialize(serialized)
    end
    assert_instance_of GlobalID::Locator::RecordNotFound, error.cause
  end

  test "preserves the original cause of a nested serializer failure" do
    serialized = ActiveJob::Arguments.serialize([Person.new(500)..])

    error = assert_raises ActiveJob::DeserializationError do
      ActiveJob::Arguments.deserialize(serialized)
    end
    assert_instance_of ActiveJob::DeserializationError, error
    assert_instance_of GlobalID::Locator::RecordUnavailable, error.cause
  end

  test "locates an Array of records referenced by Global IDs together" do
    people = [Person.new(1), Person.new(2), Person.new(1)]
    deserialized = ActiveJob::Arguments.deserialize(ActiveJob::Arguments.serialize([people])).first

    assert_equal people, deserialized
    assert_same deserialized.first, deserialized.last
  end

  test "deserializes an Array mixing records and other values" do
    assert_arguments_unchanged [Person.new(1), 2, Person.new(3)]
  end

  test "wraps a missing record in an Array of records in a DeserializationError::RecordNotFound" do
    serialized = ActiveJob::Arguments.serialize [[Person.new(1), Person.new(404)]]

    error = assert_raises ActiveJob::DeserializationError::RecordNotFound do
      ActiveJob::Arguments.deserialize serialized
    end
    assert_instance_of GlobalID::Locator::RecordNotFound, error.cause
  end

  test "wraps other errors raised while locating an Array of records in a plain DeserializationError" do
    serialized = ActiveJob::Arguments.serialize [[Person.new(1), Person.new(500)]]

    error = assert_raises ActiveJob::DeserializationError do
      ActiveJob::Arguments.deserialize serialized
    end
    assert_instance_of ActiveJob::DeserializationError, error
    assert_instance_of GlobalID::Locator::RecordUnavailable, error.cause
    assert_instance_of RuntimeError, error.cause.cause
    assert_equal "Connection error", error.cause.cause.message
  end

  class RactorTest < ActiveSupport::TestCase
    include ActiveSupport::Testing::Isolation
    include ActiveSupport::Testing::RactorsAssertions

    test "arguments are serialized and deserialized from a non-main Ractor" do
      ActiveSupport::Ractors.with(unshareable_proc_action: :raise) { ActiveJob::Serializers.make_shareable! }

      arguments = [
        :a, 1.day, BigDecimal(5), Date.new(2001, 2, 3), Time.utc(2002, 10, 31, 2, 2, 2), DateTime.new(2001, 2, 3, 4, 5, 6), 1..5,
        ClassArgument, { a: 1, "b" => 2 }, { "c" => 3 }.with_indifferent_access, "d".html_safe,
      ]
      round_tripped = on_ractor(arguments) do |arguments|
        ActiveJob::Arguments.deserialize(ActiveJob::Arguments.serialize(arguments))
      end
      assert_equal arguments, round_tripped
    end
  end

  private
    def assert_arguments_unchanged(*args)
      assert_arguments_roundtrip args
    end

    def assert_arguments_roundtrip(args)
      assert_equal args, perform_round_trip(args)
    end

    def perform_round_trip(args)
      ArgumentsRoundTripJob.perform_later(*args) # Actually performed inline

      JobBuffer.last_value
    end
end
