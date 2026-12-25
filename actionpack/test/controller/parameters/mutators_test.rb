# frozen_string_literal: true

require "abstract_unit"
require "action_controller/metal/strong_parameters"

class ParametersMutatorsTest < ActiveSupport::TestCase
  setup do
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

  test "delete retains permitted status" do
    @params.permit!
    assert_predicate @params.delete(:person), :permitted?
  end

  test "delete retains unpermitted status" do
    assert_not_predicate @params.delete(:person), :permitted?
  end

  test "delete returns the value when the key is present" do
    assert_equal "32", @params[:person].delete(:age)
  end

  test "delete removes the entry when the key present" do
    @params[:person].delete(:age)
    assert_not @params[:person].key?(:age)
  end

  test "delete returns nil when the key is not present" do
    assert_nil @params[:person].delete(:first_name)
  end

  test "delete returns the value of the given block when the key is not present" do
    assert_equal "David", @params[:person].delete(:first_name) { "David" }
  end

  test "delete yields the key to the given block when the key is not present" do
    assert_equal "first_name: David", @params[:person].delete(:first_name) { |k| "#{k}: David" }
  end

  test "delete_if retains permitted status" do
    @params.permit!
    assert_predicate @params.delete_if { |k| k == "person" }, :permitted?
  end

  test "delete_if retains unpermitted status" do
    assert_not_predicate @params.delete_if { |k| k == "person" }, :permitted?
  end

  test "extract! retains permitted status" do
    @params.permit!
    assert_predicate @params.extract!(:person), :permitted?
  end

  test "extract! retains unpermitted status" do
    assert_not_predicate @params.extract!(:person), :permitted?
  end

  test "keep_if retains permitted status" do
    @params.permit!
    assert_predicate @params.keep_if { |k, v| k == "person" }, :permitted?
  end

  test "keep_if retains unpermitted status" do
    assert_not_predicate @params.keep_if { |k, v| k == "person" }, :permitted?
  end

  test "reject! retains permitted status" do
    @params.permit!
    assert_predicate @params.reject! { |k| k == "person" }, :permitted?
  end

  test "reject! retains unpermitted status" do
    assert_not_predicate @params.reject! { |k| k == "person" }, :permitted?
  end

  test "select! retains permitted status" do
    @params.permit!
    assert_predicate @params.select! { |k| k != "person" }, :permitted?
  end

  test "select! retains unpermitted status" do
    assert_not_predicate @params.select! { |k| k != "person" }, :permitted?
  end

  test "slice! retains permitted status" do
    @params.permit!
    assert_predicate @params.slice!(:person), :permitted?
  end

  test "slice! retains unpermitted status" do
    assert_not_predicate @params.slice!(:person), :permitted?
  end

  test "transform_keys! retains permitted status" do
    @params.permit!
    assert_predicate @params.transform_keys! { |k| k }, :permitted?
  end

  test "transform_keys! retains unpermitted status" do
    assert_not_predicate @params.transform_keys! { |k| k }, :permitted?
  end

  test "transform_values! retains permitted status" do
    @params.permit!
    assert_predicate @params.transform_values! { |v| v }, :permitted?
  end

  test "transform_values! retains unpermitted status" do
    assert_not_predicate @params.transform_values! { |v| v }, :permitted?
  end

  test "deep_transform_keys! retains permitted status" do
    @params.permit!
    assert_predicate @params.deep_transform_keys! { |k| k }, :permitted?
  end

  test "deep_transform_keys! transforms nested keys" do
    @params.permit!
    @params.deep_transform_keys!(&:upcase)

    expected_hash = { "PERSON" => { "AGE" => "32", "NAME" => { "FIRST" => "David", "LAST" => "Heinemeier Hansson" }, "ADDRESSES" => [{ "CITY" => "Chicago", "STATE" => "Illinois" }] } }
    assert_equal @params.to_hash, expected_hash
  end

  test "deep_transform_keys! keeps all values when a new key matches a key that is not transformed yet" do
    swap = { "a" => "b", "b" => "a" }
    params = ActionController::Parameters.new(a: 1, b: 2, nested: { a: 3, b: 4 }, list: [{ a: 5, b: 6 }])
    params.deep_transform_keys! { |key| swap.fetch(key, key) }

    expected_hash = { "b" => 1, "a" => 2, "nested" => { "b" => 3, "a" => 4 }, "list" => [{ "b" => 5, "a" => 6 }] }
    assert_equal expected_hash, params.to_unsafe_h
  end

  test "deep_transform_keys! keeps all values of nested parameters that were already accessed" do
    swap = { "a" => "b", "b" => "a" }
    params = ActionController::Parameters.new(nested: { a: 1, b: 2 }, list: [{ a: 3, b: 4 }])
    params[:nested]
    params[:list]
    params.deep_transform_keys! { |key| swap.fetch(key, key) }

    expected_hash = { "nested" => { "b" => 1, "a" => 2 }, "list" => [{ "b" => 3, "a" => 4 }] }
    assert_equal expected_hash, params.to_unsafe_h
  end

  test "deep_transform_keys! keeps the last value when several keys become the same key" do
    params = ActionController::Parameters.new(userRole: "member", user_role: "admin", nested: { userRole: "member", user_role: "admin" })
    expected_hash = { "user_role" => "admin", "nested" => { "user_role" => "admin" } }

    assert_equal expected_hash, params.deep_transform_keys(&:underscore).to_unsafe_h
    assert_equal expected_hash, params.deep_transform_keys!(&:underscore).to_unsafe_h
  end

  test "deep_transform_keys! doesn't change the hash the parameters were created from" do
    request_parameters = { fooBar: { innerKey: 1 }, itemList: [{ itemName: "x" }] }.with_indifferent_access
    params = ActionController::Parameters.new(request_parameters)
    params.deep_transform_keys!(&:underscore)

    assert_equal({ "foo_bar" => { "inner_key" => 1 }, "item_list" => [{ "item_name" => "x" }] }, params.to_unsafe_h)
    assert_equal({ "fooBar" => { "innerKey" => 1 }, "itemList" => [{ "itemName" => "x" }] }, request_parameters)
  end

  test "deep_transform_keys! doesn't change a copy of the parameters" do
    params = ActionController::Parameters.new(fooBar: { innerKey: 1 }, itemList: [{ itemName: "x" }])
    copy = params.dup
    params.deep_transform_keys!(&:underscore)

    assert_equal({ "foo_bar" => { "inner_key" => 1 }, "item_list" => [{ "item_name" => "x" }] }, params.to_unsafe_h)
    assert_equal({ "fooBar" => { "innerKey" => 1 }, "itemList" => [{ "itemName" => "x" }] }, copy.to_unsafe_h)
  end

  test "deep_transform_keys transforms nested keys" do
    original_hash = @params.to_unsafe_h
    @params.permit!
    new_params = @params.deep_transform_keys(&:upcase)

    assert_equal @params.to_hash, original_hash

    expected_hash = { "PERSON" => { "AGE" => "32", "NAME" => { "FIRST" => "David", "LAST" => "Heinemeier Hansson" }, "ADDRESSES" => [{ "CITY" => "Chicago", "STATE" => "Illinois" }] } }
    assert_equal new_params.to_hash, expected_hash
  end

  test "deep_transform_keys! retains unpermitted status" do
    assert_not_predicate @params.deep_transform_keys! { |k| k }, :permitted?
  end

  test "deep_transform_values! retains permitted status" do
    @params.permit!
    assert_predicate @params.deep_transform_values! { |v| v }, :permitted?
  end

  test "deep_transform_values! retains unpermitted status" do
    assert_not_predicate @params.deep_transform_values! { |v| v }, :permitted?
  end

  test "deep_transform_values! transforms nested values" do
    @params.permit!
    @params.deep_transform_values! { |v| v.is_a?(String) ? v.upcase : v }

    expected_hash = { "person" => { "age" => "32", "name" => { "first" => "DAVID", "last" => "HEINEMEIER HANSSON" }, "addresses" => [{ "city" => "CHICAGO", "state" => "ILLINOIS" }] } }
    assert_equal expected_hash, @params.to_hash
  end

  test "deep_transform_values! doesn't change the hash the parameters were created from" do
    request_parameters = { person: { name: "david" }, list: [{ name: "x" }] }.with_indifferent_access
    params = ActionController::Parameters.new(request_parameters)
    params.deep_transform_values!(&:upcase)

    assert_equal({ "person" => { "name" => "DAVID" }, "list" => [{ "name" => "X" }] }, params.to_unsafe_h)
    assert_equal({ "person" => { "name" => "david" }, "list" => [{ "name" => "x" }] }, request_parameters)
  end

  test "deep_transform_values! doesn't change a copy of the parameters" do
    params = ActionController::Parameters.new(person: { name: "david" }, list: [{ name: "x" }])
    copy = params.dup
    params.deep_transform_values!(&:upcase)

    assert_equal({ "person" => { "name" => "DAVID" }, "list" => [{ "name" => "X" }] }, params.to_unsafe_h)
    assert_equal({ "person" => { "name" => "david" }, "list" => [{ "name" => "x" }] }, copy.to_unsafe_h)
  end

  test "deep_transform_values transforms nested values" do
    original_hash = @params.to_unsafe_h
    @params.permit!
    new_params = @params.deep_transform_values { |v| v.is_a?(String) ? v.upcase : v }

    assert_equal original_hash, @params.to_hash

    expected_hash = { "person" => { "age" => "32", "name" => { "first" => "DAVID", "last" => "HEINEMEIER HANSSON" }, "addresses" => [{ "city" => "CHICAGO", "state" => "ILLINOIS" }] } }
    assert_equal expected_hash, new_params.to_hash
  end

  test "deep_transform_values does not yield Hash, Array, or Parameters branches" do
    @params.deep_transform_values do |v|
      assert_not_kind_of Hash, v
      assert_not_kind_of Array, v
      assert_not_kind_of ActionController::Parameters, v
      v
    end
  end

  test "compact retains permitted status" do
    @params.permit!
    assert_predicate @params.compact, :permitted?
  end

  test "compact retains unpermitted status" do
    assert_not_predicate @params.compact, :permitted?
  end

  test "compact! returns nil when no values are nil" do
    assert_nil @params.compact!
  end

  test "compact! retains permitted status" do
    @params[:person] = nil
    @params.permit!
    assert_predicate @params.compact!, :permitted?
  end

  test "compact! retains unpermitted status" do
    @params[:person] = nil
    assert_not_predicate @params.compact!, :permitted?
  end

  test "compact_blank retains permitted status" do
    @params.permit!
    assert_predicate @params.compact_blank, :permitted?
  end

  test "compact_blank retains unpermitted status" do
    assert_not_predicate @params.compact_blank, :permitted?
  end

  test "compact_blank! retains permitted status" do
    @params.permit!
    assert_predicate @params.compact_blank!, :permitted?
  end

  test "compact_blank! retains unpermitted status" do
    assert_not_predicate @params.compact_blank!, :permitted?
  end

  test "to_h returns an ActiveSupport::HashWithIndifferentAccess" do
    @params.permit!
    params_hash = @params.to_h
    assert_instance_of ActiveSupport::HashWithIndifferentAccess, params_hash
  end

  test "to_h receives a block and transforms keys" do
    params = ActionController::Parameters.new(name: "Alex", age: "40", location: "Beijing")
    params.permit!
    params_hash = params.to_h { |key, value| [:"#{key}_modified", value] }
    assert_equal %w(name_modified age_modified location_modified), params_hash.keys
  end

  test "to_h receives a block and transforms values" do
    params = ActionController::Parameters.new(name: "Alex", age: "40", location: "Beijing")
    params.permit!
    params_hash = params.to_h { |key, value| [key, value.is_a?(String) ? "#{value}_modified" : value] }
    assert_equal %w(Alex_modified 40_modified Beijing_modified), params_hash.values
  end

  test "to_h does not include unpermitted params" do
    params = ActionController::Parameters.new(name: "Alex", age: "40", location: "Beijing")
    assert_raises(ActionController::UnfilteredParameters) { params.to_h { |key, value| [key, value] } }
  end

  test "[]= converts hashes to parameters" do
    params = ActionController::Parameters.new(name: "Bruce")
    guitar = { "make" => "Fender", "model" => "Telecaster" }
    params[:guitar] = guitar
    assert_equal(
      ActionController::Parameters.new(guitar),
      params.instance_variable_get(:@parameters)[:guitar], # bypass #Parameters#[], which also converts hashes to parameters
    )
  end
end
