# frozen_string_literal: true

require "cases/helper"
require "models/mapped_type_vehicle"

class InheritanceTypesTest < ActiveRecord::TestCase
  def stored_type(record)
    MappedTypeVehicle.lease_connection.select_value("SELECT type FROM mapped_type_vehicles WHERE id = #{record.id}")
  end

  test "stores the mapped value for each class, the base class's too" do
    assert_equal 1, stored_type(MappedTypeVehicle.create!(name: "Vehicle"))
    assert_equal 2, stored_type(MappedTypeVehicle::Car.create!(name: "Car"))
    assert_equal 3, stored_type(MappedTypeVehicle::Truck.create!(name: "Truck"))
  end

  test "a new record of the base class names its class" do
    assert_equal "MappedTypeVehicle", MappedTypeVehicle.new.type
  end

  test "loads each row as its class" do
    MappedTypeVehicle.create!(name: "Vehicle")
    MappedTypeVehicle::Car.create!(name: "Car")
    MappedTypeVehicle::Truck.create!(name: "Truck")

    assert_equal [MappedTypeVehicle, MappedTypeVehicle::Car, MappedTypeVehicle::Truck], MappedTypeVehicle.order(:id).map(&:class)
  end

  test "queries a subclass and a class name by the mapped value" do
    MappedTypeVehicle.create!(name: "Vehicle")
    car = MappedTypeVehicle::Car.create!(name: "Car")

    assert_equal [car], MappedTypeVehicle::Car.all.to_a
    assert_equal [car], MappedTypeVehicle.where(type: "MappedTypeVehicle::Car").to_a
  end

  test "builds a subclass from the type given, and becomes another" do
    assert_instance_of MappedTypeVehicle::Truck, MappedTypeVehicle.new(type: "MappedTypeVehicle::Truck")

    car = MappedTypeVehicle::Car.create!(name: "Car")
    car.becomes!(MappedTypeVehicle::Truck).save!
    assert_equal 3, stored_type(car)
    assert_instance_of MappedTypeVehicle::Truck, MappedTypeVehicle.find(car.id)
  end

  test "a record of a class the map leaves out is invalid" do
    bike = MappedTypeVehicle::Bike.new(name: "Bike")

    assert_not_predicate bike, :valid?
    assert_includes bike.errors[:type], "is not included in the list"
  end

  test "defines the mapping without scopes or instance methods" do
    assert_equal({ "MappedTypeVehicle" => 1, "MappedTypeVehicle::Car" => 2, "MappedTypeVehicle::Truck" => 3 }, MappedTypeVehicle.types)
    assert_not_respond_to MappedTypeVehicle.new, :"MappedTypeVehicle::Car?"
  end
end
