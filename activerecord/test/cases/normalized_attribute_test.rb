# frozen_string_literal: true

require "cases/helper"
require "models/aircraft"
require "active_support/core_ext/string/inflections"

class NormalizedAttributeTest < ActiveRecord::TestCase
  class NormalizedAdminUser < ActiveRecord::Base
    self.table_name = "admin_users"

    # MariaDB has no native JSON type (json columns are LONGTEXT), so declare
    # the attribute type explicitly to get json semantics on all adapters.
    attribute :json_options, :json

    normalizes :json_options, with: -> options { options.transform_keys(&:downcase) }
  end

  class NormalizedAircraft < Aircraft
    normalizes :name, with: -> name { name.presence&.titlecase }
    normalizes :manufactured_at, with: -> time { time.noon }

    attr_accessor :validated_name
    validate { self.validated_name = name.dup }
  end

  class NormalizedEnumAircraft < Aircraft
    enum :name, { pending: "pending", confirmed: "confirmed" }
    normalizes :name, with: -> value { value.strip.downcase }
  end

  class ClampedWheelsAircraft < Aircraft
    normalizes :wheels_count, with: -> count { count.clamp(0, 100) }
  end

  class ScaledWheelsAircraft < Aircraft
    normalizes :wheels_count, with: -> count { count * 2**40 }
  end

  class StringifiedNameAircraft < Aircraft
    normalizes :name, with: -> name { name.to_s }, apply_to_nil: true
  end

  class DefaultedWheelsAircraft < Aircraft
    normalizes :wheels_count, with: -> count { count || 4 }, apply_to_nil: true
  end

  setup do
    @time = Time.utc(1999, 12, 31, 12, 34, 56)
    @aircraft = NormalizedAircraft.create!(name: "fly HIGH", manufactured_at: @time)
  end

  test "normalizes value from create" do
    assert_equal "Fly High", @aircraft.name
  end

  test "normalizes value from update" do
    @aircraft.update!(name: "fly HIGHER")
    assert_equal "Fly Higher", @aircraft.name
  end

  test "does not automatically normalize value from database" do
    from_database = NormalizedAircraft.find(Aircraft.create(name: "NOT titlecase").id)
    assert_equal "NOT titlecase", from_database.name
  end

  test "finds record by normalized value" do
    assert_equal @time.noon, @aircraft.manufactured_at
    assert_equal @aircraft, NormalizedAircraft.find_by(manufactured_at: @time.to_s)
  end

  test "finds record by out of range value that is normalized into range" do
    aircraft = ClampedWheelsAircraft.create!(wheels_count: 2**64)
    assert_equal 100, aircraft.wheels_count

    assert_equal aircraft, ClampedWheelsAircraft.find_by(wheels_count: 2**64)
    assert_equal [aircraft], ClampedWheelsAircraft.where(wheels_count: 2**64).to_a
    assert ClampedWheelsAircraft.exists?(wheels_count: 2**64)
  end

  test "matches no records when an in range value is normalized out of range" do
    relation = ScaledWheelsAircraft.where(wheels_count: 2**24)

    assert_includes relation.to_sql, "1=0"
    assert_empty relation.to_a
    assert_not ScaledWheelsAircraft.exists?(wheels_count: 2**24)
  end

  test "uses the same query when finding record by nil and normalized nil values" do
    assert_equal NormalizedAircraft.where(name: nil).to_sql, NormalizedAircraft.where(name: "").to_sql
  end

  test "uses the normalized value when querying nil with apply_to_nil" do
    aircraft = StringifiedNameAircraft.create!(name: nil)
    other = StringifiedNameAircraft.create!(name: "other")
    assert_equal "", aircraft.name

    assert_equal StringifiedNameAircraft.where(name: "").to_sql, StringifiedNameAircraft.where(name: nil).to_sql
    assert_equal aircraft, StringifiedNameAircraft.find_by(name: nil)
    assert StringifiedNameAircraft.exists?(name: nil)
    assert_equal StringifiedNameAircraft.where.not(name: "").to_sql, StringifiedNameAircraft.where.not(name: nil).to_sql
    assert_includes StringifiedNameAircraft.where.not(name: nil), other
    assert_not_includes StringifiedNameAircraft.where.not(name: nil), aircraft
  end

  test "uses the normalized value when querying nil in an array with apply_to_nil" do
    aircraft = StringifiedNameAircraft.create!(name: nil)
    other = StringifiedNameAircraft.create!(name: "other")
    StringifiedNameAircraft.create!(name: "another")

    assert_equal StringifiedNameAircraft.where(name: "").to_sql, StringifiedNameAircraft.where(name: [nil]).to_sql
    assert_equal "", StringifiedNameAircraft.where(name: [nil, nil]).new.name
    assert_equal [aircraft, other], StringifiedNameAircraft.where(name: [nil, "other"]).order(:id).to_a
  end

  test "preserves open-ended ranges with apply_to_nil" do
    two = DefaultedWheelsAircraft.create!(wheels_count: 2)
    four = DefaultedWheelsAircraft.create!(wheels_count: 4)
    six = DefaultedWheelsAircraft.create!(wheels_count: 6)
    relation = DefaultedWheelsAircraft.where(id: [two, four, six]).order(:id)

    assert_equal [two, four], relation.where(wheels_count: ..4).to_a
    assert_equal [two], relation.where(wheels_count: ...4).to_a
    assert_equal [four, six], relation.where(wheels_count: 4..).to_a
    assert_equal [six], relation.where.not(wheels_count: ..4).to_a
  end

  test "queries nil in an array with IS NULL for normalized nil values" do
    assert_includes NormalizedAircraft.where(name: [nil, "fly"]).to_sql, "IS NULL"
  end

  test "queries array values normalized to nil with IS NULL" do
    nameless = NormalizedAircraft.create!(name: "")
    NormalizedAircraft.create!(name: "fly high")
    aircraft = NormalizedAircraft.where(id: [@aircraft, nameless]).order(:id)

    assert_equal [@aircraft, nameless], aircraft.where(name: ["", "fly high"]).to_a
    assert_equal [nameless], aircraft.where(name: ["", " "]).to_a
    assert_equal [@aircraft], aircraft.where.not(name: ["", " "]).to_a
    assert_empty aircraft.where.not(name: ["", "fly high"]).to_a
  end

  test "combines nil and values normalized to nil into a single IS NULL" do
    assert_equal NormalizedAircraft.where(name: nil).to_sql, NormalizedAircraft.where(name: [nil, ""]).to_sql
    assert_equal NormalizedAircraft.where.not(name: nil).to_sql, NormalizedAircraft.where.not(name: [nil, ""]).to_sql
    assert_equal 1, NormalizedAircraft.where(name: [nil, "", "fly high"]).to_sql.scan("IS NULL").size
  end

  test "preserves a subquery alongside nil on a normalized attribute" do
    nameless = NormalizedAircraft.create!(name: nil)
    names = Aircraft.where(id: @aircraft).select(:name)
    aircraft = NormalizedAircraft.where(id: [@aircraft, nameless])

    assert_equal [@aircraft, nameless], aircraft.where(name: [nil, names]).order(:id).to_a
  end

  test "preserves a bound value alongside nil on a normalized attribute" do
    name = +"fly high"
    relation = NormalizedAircraft.where(name: [nil, name])
    name.clear

    assert_empty relation.where_values_hash
    assert_equal [@aircraft], relation.to_a
  end

  test "does not treat values normalized out of range in an array as nil" do
    relation = ScaledWheelsAircraft.where(wheels_count: [2**24, 2**25])

    assert_not_includes relation.to_sql, "IS NULL"
    assert_empty relation.to_a
  end

  test "normalizes json attribute changed in place after loading from database" do
    admin_user = NormalizedAdminUser.find(NormalizedAdminUser.create!(json_options: { "FOO" => "bar" }).id)
    admin_user.json_options["BAZ"] = "qux" # change the attribute in place

    admin_user.validate

    assert_equal({ "foo" => "bar", "baz" => "qux" }, admin_user.json_options)
  end

  test "normalizes value before enum casting" do
    aircraft = NormalizedEnumAircraft.new(name: "  Pending  ")
    assert_equal "pending", aircraft.name
    assert_predicate aircraft, :pending?
    assert aircraft.valid?
  end

  test "still raises for an invalid enum value after normalization" do
    assert_raises(ArgumentError) do
      NormalizedEnumAircraft.new(name: "  bogus  ")
    end
  end

  test "minimizes number of times normalization is applied" do
    count_applied = Class.new(Aircraft) do
      normalizes :name, with: -> name { name.succ }
    end

    aircraft = count_applied.create!(name: "0")
    assert_equal "1", aircraft.name

    aircraft.name = "0"
    assert_equal "1", aircraft.name
    aircraft.save
    assert_equal "1", aircraft.name

    aircraft.name.replace("0")
    assert_equal "0", aircraft.name
    aircraft.save
    assert_equal "1", aircraft.name
  end
end
