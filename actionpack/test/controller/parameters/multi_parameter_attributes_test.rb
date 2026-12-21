# frozen_string_literal: true

require "abstract_unit"
require "action_controller/metal/strong_parameters"

class MultiParameterAttributesTest < ActiveSupport::TestCase
  test "permitted multi-parameter attribute keys" do
    params = ActionController::Parameters.new(
      book: {
        "shipped_at(1i)"   => "2012",
        "shipped_at(2i)"   => "3",
        "shipped_at(3i)"   => "25",
        "shipped_at(4i)"   => "10",
        "shipped_at(5i)"   => "15",
        "published_at(1i)" => "1999",
        "published_at(2i)" => "2",
        "published_at(3i)" => "5",
        "price(1)"         => "R$",
        "price(2f)"        => "2.02"
      })

    permitted = params.permit book: [ :shipped_at, :price ]

    assert_predicate permitted, :permitted?

    assert_equal "2012", permitted[:book]["shipped_at(1i)"]
    assert_equal "3", permitted[:book]["shipped_at(2i)"]
    assert_equal "25", permitted[:book]["shipped_at(3i)"]
    assert_equal "10", permitted[:book]["shipped_at(4i)"]
    assert_equal "15", permitted[:book]["shipped_at(5i)"]

    assert_equal "R$", permitted[:book]["price(1)"]
    assert_equal "2.02", permitted[:book]["price(2f)"]

    assert_nil permitted[:book]["published_at(1i)"]
    assert_nil permitted[:book]["published_at(2i)"]
    assert_nil permitted[:book]["published_at(3i)"]
  end

  test "permitted multi-parameter attribute keys at the top level, after a hash filter" do
    params = ActionController::Parameters.new(
      "tags" => ["a"],
      "name" => "Jane",
      "birthday(1i)" => "1990",
      "birthday(2i)" => "5",
      "birthday(3i)" => "12",
      "anniversary(1i)" => "2010",
      "birthday(i)" => "invalid"
    )

    permitted = params.permit({ tags: [] }, :name, :birthday)

    assert_equal ["tags", "name", "birthday(1i)", "birthday(2i)", "birthday(3i)"], permitted.keys
  end

  test "permitted multi-parameter attribute keys match the whole attribute name" do
    params = ActionController::Parameters.new(
      "date(1i)" => "2026",
      "update(1i)" => "2026",
      "date_of_birth(1i)" => "2026",
      "Date(1i)" => "2026",
      "date(1x)" => "2026",
      "date(1i)x)" => "2026",
      "date(2i)(3i)" => "2026",
      "café(1i)" => "2026",
      "(1i)" => "2026"
    )

    assert_equal ["date(1i)"], params.permit(:date).keys
    assert_equal ["date(1i)", "date(2i)(3i)"], params.permit(:date, "date(2i)").keys
    assert_equal ["café(1i)"], params.permit(:café).keys
    assert_equal ["(1i)"], params.permit("").keys
  end

  test "permitted multi-parameter attribute keys keep their order and skip non-scalar values" do
    params = ActionController::Parameters.new(
      "date(1i)" => "2026",
      "date" => "plain",
      "date(2i)" => nil,
      "date(3i)" => false,
      "date(4i)" => ["non-scalar"],
      "date(5i)" => { nested: "non-scalar" }
    )

    permitted = params.permit(:date, :other)

    assert_equal ["date", "date(1i)", "date(2i)", "date(3i)"], permitted.keys
    assert_equal({ "date" => "plain", "date(1i)" => "2026", "date(2i)" => nil, "date(3i)" => false }, permitted.to_h)
  end

  test "permitted multi-parameter attribute keys handle symbol keys preserved in @parameters" do
    params = ActionController::Parameters.allocate
    params.instance_variable_set(:@parameters, { "date(1i)": "2026", "date(2i)": "12" })
    params.instance_variable_set(:@permitted, false)

    assert_equal({ "date(1i)" => "2026", "date(2i)" => "12" }, params.permit(:date).to_h)
    assert_equal({ "date(1i)" => "2026", "date(2i)" => "12" }, params.permit(:date, :other).to_h)
  end
end
