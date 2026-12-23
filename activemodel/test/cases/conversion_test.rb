# frozen_string_literal: true

require "cases/helper"
require "active_support/testing/ractors_assertions"
require "models/contact"
require "models/helicopter"

class ConversionTest < ActiveModel::TestCase
  include ActiveSupport::Testing::RactorsAssertions

  test "to_model default implementation returns self" do
    contact = Contact.new
    assert_equal contact, contact.to_model
  end

  test "to_key default implementation returns nil for new records" do
    assert_nil Contact.new.to_key
  end

  test "to_key default implementation returns the id in an array for persisted records" do
    assert_equal [1], Contact.new(id: 1).to_key
  end

  test "to_key doesn't double-wrap composite `id`s" do
    assert_equal ["abc", "xyz"], Contact.new(id: ["abc", "xyz"]).to_key
  end

  test "to_param default implementation returns nil for new records" do
    assert_nil Contact.new.to_param
  end

  test "to_param default implementation returns a string of ids for persisted records" do
    assert_equal "1", Contact.new(id: 1).to_param
  end

  test "to_param returns the string joined by '-'" do
    assert_equal "abc-xyz", Contact.new(id: ["abc", "xyz"]).to_param
  end

  test "to_param returns nil if composite id is incomplete" do
    assert_nil Contact.new(id: [1, nil]).to_param
  end

  test "to_param returns nil if to_key is nil" do
    klass = Class.new(Contact) do
      def persisted?
        true
      end
    end

    assert_nil klass.new.to_param
  end

  test "to_partial_path default implementation returns a string giving a relative path" do
    assert_equal "contacts/contact", Contact.new.to_partial_path
    assert_equal "helicopters/helicopter", Helicopter.new.to_partial_path,
      "ActiveModel::Conversion#to_partial_path caching should be class-specific"
  end

  test "to_partial_path handles namespaced models" do
    assert_equal "helicopter/comanches/comanche", Helicopter::Comanche.new.to_partial_path
  end

  test "to_partial_path handles non-standard model_name" do
    assert_equal "attack_helicopters/ah-64", Helicopter::Apache.new.to_partial_path
  end

  # Prior to 4.1 exiting single ractor mode break breaks require decorators:
  # - https://bugs.ruby-lang.org/issues/22263
  # - https://github.com/fxn/zeitwerk/pull/344
  if RUBY_VERSION >= "4.1"
    test "to_partial_path initializes its cache on the main Ractor" do
      model_class = Class.new do
        include ActiveModel::Conversion

        def self.name
          "RactorModel"
        end
      end

      assert_equal "ractor_models/ractor_model", on_ractor(model_class) { |klass| klass.new.to_partial_path }
    end
  end

  test "to_partial_path on a model implementing .model_name returns a frozen string" do
    helicopter = Helicopter::Apache.new

    assert_respond_to(helicopter.class, :model_name)
    assert_predicate(helicopter.to_partial_path, :frozen?)
  end

  test "to_partial_path on a model not implementing .model_name returns a frozen string" do
    helicopter = Helicopter::Comanche.new

    assert_not_respond_to(helicopter.class, :model_name)
    assert_predicate(helicopter.to_partial_path, :frozen?)
  end

  test "#to_param_delimiter allows redefining the delimiter used in #to_param" do
    old_delimiter = Contact.param_delimiter
    Contact.param_delimiter = "_"
    assert_equal("abc_xyz", Contact.new(id: ["abc", "xyz"]).to_param)
  ensure
    Contact.param_delimiter = old_delimiter
  end

  test "#to_param_delimiter is defined per class" do
    old_contact_delimiter = Contact.param_delimiter
    custom_contract = Class.new(Contact)

    Contact.param_delimiter = "_"
    custom_contract.param_delimiter = ";"

    assert_equal("abc_xyz", Contact.new(id: ["abc", "xyz"]).to_param)
    assert_equal("abc;xyz", custom_contract.new(id: ["abc", "xyz"]).to_param)
  ensure
    Contact.param_delimiter = old_contact_delimiter
  end

  test "param_to_key returns nil for nil param" do
    assert_nil Contact.param_to_key(nil)
  end

  test "key_to_param returns nil for nil key" do
    assert_nil Contact.key_to_param(nil)
  end

  test "key_to_param returns nil for key with nil element" do
    assert_nil Contact.key_to_param([1, nil])
  end

  test "key_to_param returns nil for key with false element" do
    assert_nil Contact.key_to_param([1, false])
  end

  test "key_to_param returns nil for a non-array key" do
    assert_nil Contact.key_to_param("1")
    assert_nil Contact.key_to_param(1)
  end

  test "key_to_param joins an empty array to an empty string" do
    assert_equal "", Contact.key_to_param([])
  end

  test "param_to_key returns an empty array for an empty string" do
    assert_equal [], Contact.param_to_key("")
  end

  test "key_to_param stringifies integer key segments" do
    assert_equal "1", Contact.key_to_param([1])
    assert_equal "1-2", Contact.key_to_param([1, 2])
    assert_equal ["1", "2"], Contact.param_to_key(Contact.key_to_param([1, 2]))
  end

  test "simple id roundtrip: key_to_param and param_to_key" do
    key = ["1"]
    param = Contact.key_to_param(key)
    assert_equal "1", param
    assert_equal key, Contact.param_to_key(param)
  end

  test "composite id roundtrip: key_to_param and param_to_key" do
    key = ["1", "2"]
    param = Contact.key_to_param(key)
    assert_equal "1-2", param
    assert_equal key, Contact.param_to_key(param)
  end

  test "custom param_delimiter roundtrip" do
    old_delimiter = Contact.param_delimiter
    Contact.param_delimiter = "_"
    key = ["1", "2"]
    param = Contact.key_to_param(key)
    assert_equal "1_2", param
    assert_equal key, Contact.param_to_key(param)
  ensure
    Contact.param_delimiter = old_delimiter
  end

  test "param_to_key splits on param_delimiter when a segment contains the delimiter" do
    assert_equal ["a", "b"], Contact.param_to_key("a-b")
    assert_equal ["1", "2", "3"], Contact.param_to_key("1-2-3")
  end
end
