# frozen_string_literal: true

require "cases/helper"
require "active_support/core_ext/kernel/reporting"

class Account
  include ActiveModel::Attributes
  include ActiveModel::Dirty
  include ActiveModel::Serializers::JSON
  include ActiveModel::SchematizedJson

  attribute :settings
  has_json :settings, restricts_access: true, max_invites: 10, greeting: "Hello!", beta: :boolean

  attribute :flags
  has_delegated_json :flags, premium: false

  attribute :flags_with_defaults, default: { "staff" => false, "early_adopter" => true }
  has_json :flags_with_defaults, staff: true, early_adopter: false

  attribute :mutable_defaults
  has_json :mutable_defaults, greeting: +"Hello!"
end

class SchematizedJsonTest < ActiveModel::TestCase
  setup do
    @account = Account.new
  end

  test "boolean" do
    assert @account.settings.restricts_access?

    @account.settings.restricts_access = false
    assert_not @account.settings.restricts_access?

    @account.settings.restricts_access = "true"
    assert @account.settings.restricts_access?
  end

  test "boolean without default" do
    assert_nil @account.settings.beta
    assert_not @account.settings.beta?
  end

  test "integer" do
    assert_equal 10, @account.settings.max_invites

    @account.settings.max_invites = 15
    assert_equal 15, @account.settings.max_invites

    @account.settings.max_invites = "100"
    assert_equal 100, @account.settings.max_invites
  end

  test "string" do
    assert_equal "Hello!", @account.settings.greeting
    @account.settings.greeting = 100
    assert_equal "100", @account.settings.greeting
  end

  test "delegated accessors" do
    assert_not @account.premium?
    @account.premium = true
    assert @account.premium?
  end

  test "delegated keys stay out of the attributes" do
    @account.premium = true

    assert_equal({ "premium" => true }, @account.attributes["flags"])
    assert_not_includes @account.attributes, "premium"
    assert_not_includes @account.attribute_names, "premium"
  end

  test "mass assignment" do
    @account.settings = { "restricts_access" => "false", "max_invites" => "5", "greeting" => "goodbye" }
    assert_not @account.settings.restricts_access?
    assert_equal 5, @account.settings.max_invites
    assert_equal "goodbye", @account.settings.greeting
  end

  test "assigning nil resets to the schema defaults" do
    @account.settings.max_invites = 5
    @account.settings.beta = true

    @account.settings = nil

    assert_equal 10, @account.settings.max_invites
    assert_nil @account.settings.beta
    assert_equal({ "restricts_access" => true, "max_invites" => 10, "greeting" => "Hello!", "beta" => nil }, @account.attributes["settings"])
  end

  test "assigning nil to a delegated json attribute resets to the schema defaults" do
    @account.premium = true

    @account.flags = nil

    assert_not @account.premium?
  end

  test "schema defaults will not overwrite attribute defaults" do
    assert_not @account.flags_with_defaults.staff?
    assert @account.flags_with_defaults.early_adopter?
  end

  test "defaults are not shared between records" do
    @account.mutable_defaults.greeting << "!"
    assert_equal "Hello!", Account.new.mutable_defaults.greeting
  end

  test "reads are not a change" do
    @account.settings.max_invites
    assert_not_predicate @account, :changed?
  end

  test "reads work on a frozen model" do
    frozen_account = Account.new.freeze
    assert_equal 10, frozen_account.settings.max_invites
    assert_raises(FrozenError) { frozen_account.settings.max_invites = 5 }
  end

  test "writes are a change" do
    @account.settings.max_invites = 5
    assert_predicate @account, :settings_changed?
  end

  test "defaults are stored in the attribute" do
    @account.settings.max_invites
    assert_equal({ "restricts_access" => true, "max_invites" => 10, "greeting" => "Hello!", "beta" => nil }, @account.attributes["settings"])
  end

  test "mass assignment of an unknown key raises" do
    assert_raises(NoMethodError) do
      @account.settings = { "max_invites" => "5", "unknown" => "value" }
    end
  end

  test "invalid schema types are rejected when declared" do
    [{ creation: :datetime }, { nesting: {} }, { time: Time.now }].each do |schema|
      assert_raises(ArgumentError, "expected #{schema} to be rejected") do
        Class.new(Account) { attribute :broken; has_json :broken, **schema }
      end
    end
  end

  class ProtectedParams
    attr_accessor :permitted
    alias :permitted? :permitted

    def initialize(attributes)
      @attributes = attributes
      @permitted = false
    end

    def permit!
      @permitted = true
      self
    end

    def to_h
      @attributes
    end

    def each(&block)
      @attributes.each(&block)
    end
  end

  test "mass assignment rejects unpermitted parameters" do
    assert_raises(ActiveModel::ForbiddenAttributesError) do
      @account.settings = ProtectedParams.new("max_invites" => "5")
    end
    assert_equal 10, @account.settings.max_invites

    @account.settings = ProtectedParams.new("max_invites" => "5").permit!
    assert_equal 5, @account.settings.max_invites
  end

  test "schema keys are not aliased by embedded question marks or equals signs" do
    assert_raises(NoMethodError) { @account.flags = { "premium?" => "true" } }
    assert_raises(NoMethodError) { @account.flags = { "=premium" => "true" } }
    assert_raises(NoMethodError) { @account.flags = { "pre?mium" => "true" } }
  end

  test "serializes as the json data" do
    @account.settings.max_invites = "15"

    expected = { "restricts_access" => true, "max_invites" => 15, "greeting" => "Hello!", "beta" => nil }
    assert_equal expected, @account.settings.as_json
    assert_equal expected, @account.as_json["settings"]
    assert_equal expected, JSON.parse(@account.to_json)["settings"]
  end

  test "to_h returns the underlying hash" do
    assert_equal({ "restricts_access" => true, "max_invites" => 10, "greeting" => "Hello!", "beta" => nil }, @account.settings.to_h)
  end

  test "to_h does not compact nil values" do
    hash = @account.settings.to_h

    assert_includes hash, "beta"
    assert_nil hash["beta"]
  end

  test "to_h reflects changes made to the data" do
    @account.settings.max_invites = 20
    @account.settings.greeting = "Hi there!"

    hash = @account.settings.to_h

    assert_equal 20, hash["max_invites"]
    assert_equal "Hi there!", hash["greeting"]
  end

  test "to_h returns a copy" do
    @account.settings.to_h["max_invites"] = "lots"

    assert_equal 10, @account.settings.max_invites
    assert_not @account.changed?
  end

  test "to_h works with has_delegated_json" do
    assert_equal({ "premium" => false }, @account.flags.to_h)
  end

  test "to_h works with has_delegated_json after direct assignment" do
    @account.flags = { "premium" => "true" }

    assert_equal({ "premium" => true }, @account.flags.to_h)
  end

  test "works with before_create without ActiveModel::Dirty" do
    klass = Class.new do
      include ActiveModel::Attributes
      include ActiveModel::SchematizedJson
      extend ActiveModel::Callbacks
      define_model_callbacks :create

      attribute :settings
      has_json :settings, max_invites: 10

      def create
        run_callbacks(:create) { :created }
      end
    end

    assert_equal :created, klass.new.create
  end

  test "subclass picks up later parent schema default updates" do
    parent = Class.new do
      include ActiveModel::Attributes
      include ActiveModel::SchematizedJson

      attribute :settings
      has_json :settings, max_invites: 10
    end

    child = Class.new(parent) do
      attribute :flags
      has_json :flags, beta: false
    end

    assert_equal({ "max_invites" => 10 }, child.new.settings.to_h)

    silence_warnings do
      parent.has_json :settings, max_invites: 10, greeting: "Hello!"
    end

    assert_equal({ "max_invites" => 10, "greeting" => "Hello!" }, child.new.settings.to_h)
    assert_equal({ "beta" => false }, child.new.flags.to_h)
  end
end

class AccountWithNormalization
  include ActiveModel::Model
  include ActiveModel::Attributes
  include ActiveModel::Attributes::Normalization
  include ActiveModel::SchematizedJson

  attribute :flags
  has_delegated_json :flags, nickname: :string, invites: 0
  normalizes :nickname, with: -> nickname { nickname.strip }
  normalizes :invites, with: -> invites { invites * 2 }
end

class SchematizedJsonNormalizationTest < ActiveModel::TestCase
  setup do
    @account = AccountWithNormalization.new
  end

  test "normalizes delegated keys on assignment" do
    @account.nickname = "  Bob  "
    assert_equal "Bob", @account.nickname
    assert_equal "Bob", @account.flags.nickname
  end

  test "normalizes delegated keys assigned through the json attribute" do
    @account.flags.nickname = "  Bob  "
    assert_equal "Bob", @account.nickname

    @account.flags = { "nickname" => "  Alice  " }
    assert_equal "Alice", @account.nickname
  end

  test "normalizes delegated keys after casting to the schema type" do
    @account.invites = "3"
    assert_equal 6, @account.invites

    @account.nickname = 5
    assert_equal "5", @account.nickname
  end

  test "round trips the attributes" do
    @account.nickname = "Bob"

    assert_equal "Bob", AccountWithNormalization.new(@account.attributes).nickname
  end

  test "normalize_value_for delegated keys" do
    assert_equal "Bob", AccountWithNormalization.normalize_value_for(:nickname, "  Bob  ")
    assert_equal 6, AccountWithNormalization.normalize_value_for(:invites, "3")
  end
end
