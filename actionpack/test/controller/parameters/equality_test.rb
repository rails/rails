# frozen_string_literal: true

require "abstract_unit"
require "action_controller/metal/strong_parameters"

class ParametersAccessorsTest < ActiveSupport::TestCase
  setup do
    ActionController::Parameters.permit_all_parameters = false

    @params = ActionController::Parameters.new(
      person: {
        age: "32",
        name: {
          first: "David",
          last: "Heinemeier Hansson"
        },
        addresses: [{ city: "Chicago", state: "Illinois" }]
      }
    )
  end

  test "parameters are not equal to the hash" do
    @hash = @params.each_pair.to_h
    assert_not_equal @params, @hash
  end

  test "not eql? to equivalent hash" do
    @hash = {}
    @params = ActionController::Parameters.new(@hash)
    assert_false @params.eql?(@hash)
  end

  test "not eql? to equivalent nested hash" do
    @params1 = ActionController::Parameters.new({ foo: {} })
    @params2 = ActionController::Parameters.new({ foo: ActionController::Parameters.new({}) })
    assert_false @params1.eql?(@params2)
  end

  test "not eql? when permitted is different" do
    permitted = @params.permit(:person)
    assert_false @params.eql?(permitted)
  end

  test "eql? when equivalent" do
    permitted = @params.permit(:person)
    assert_true @params.permit(:person).eql?(permitted)
  end

  test "has_value? converts hashes to parameters" do
    params = ActionController::Parameters.new(foo: { bar: "baz" })
    assert_true params.has_value?("bar" => "baz")
    params[:foo] # converts value to AC::Params
    assert_true params.has_value?("bar" => "baz")
  end

  test "has_value? works with parameters" do
    params = ActionController::Parameters.new(foo: { bar: "baz" })
    assert_true params.has_value?(ActionController::Parameters.new("bar" => "baz"))
  end

  test "deconstruct_keys works with parameters" do
    assert_pattern { @params => { person: { age: "32" } } }
    refute_pattern { @params => { person: { addresses: ["does not match"] } } }
  end

  test "deconstruct_keys returns instances of ActionController::Parameters for nested values" do
    @params => { person: }
    person => { addresses: }

    assert_kind_of ActionController::Parameters, person
    assert_kind_of ActionController::Parameters, addresses.first
  end

  test "deconstruct_keys matches a pattern with a rest binding when permitted" do
    @params.permit!

    @params => { person: { age:, **rest } }

    assert_equal "32", age
    assert_equal %i[name addresses].sort, rest.keys.map(&:to_sym).sort
  end

  test "deconstruct_keys raises for a pattern with a rest or no keys when unpermitted" do
    assert_raises ActionController::UnfilteredParameters do
      @params => { person: { age: _, **_rest } }
    end

    assert_raises ActionController::UnfilteredParameters do
      @params => { person: { **_rest } }
    end

    assert_raises ActionController::UnfilteredParameters do
      @params => { person: { **nil } }
    end
  end
end
