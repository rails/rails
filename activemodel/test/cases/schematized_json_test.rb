# frozen_string_literal: true

require "cases/helper"
require "active_support/core_ext/kernel/reporting"
require "active_support/core_ext/object/with"
require "active_support/testing/ractors_assertions"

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
    assert_not_includes Account.attribute_names, "premium"
    assert_not_respond_to @account, :premium_changed?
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

  test "outermost decorator after has_delegated_json leaves no attribute slot" do
    klass = Class.new do
      include ActiveModel::Model
      include ActiveModel::Attributes
      include ActiveModel::SchematizedJson

      attribute :flags
      has_delegated_json :flags, nickname: :string
      decorate_attributes([:nickname], outermost: true) { |_name, type| type }
    end

    assert_equal ["flags"], klass.attribute_names
    assert_not klass.attribute_types.key?("nickname")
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
  include ActiveSupport::Testing::RactorsAssertions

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

  test "delegated key types are Ractor shareable" do
    ActiveSupport::Ractors.with(unshareable_proc_action: :raise) do
      klass = normalized_model do
        attribute :count, :integer
        has_delegated_json :flags, nickname: :string
        normalizes :nickname, with: -> value { value.strip }
      end

      assert_ractor_shareable klass.attribute_types
      assert_not_nil klass.instance_variable_get(:@delegated_attribute_types)
      assert_ractor_shareable klass.instance_variable_get(:@delegated_attribute_types)
      assert_equal 5, klass.normalize_value_for(:count, "5")
      assert_equal "Bob", klass.normalize_value_for(:nickname, "  Bob  ")

      # Prior to 4.1 exiting single ractor mode breaks require decorators:
      # - https://bugs.ruby-lang.org/issues/22263
      # - https://github.com/fxn/zeitwerk/pull/344
      if RUBY_VERSION >= "4.1"
        assert_equal 5, on_ractor(klass) { |k| k.normalize_value_for(:count, "5") }
        assert_equal "Bob", on_ractor(klass) { |k| k.normalize_value_for(:nickname, "  Bob  ") }
      end
    end
  end

  test "normalizes before has_delegated_json leaves no attribute slot" do
    klass = normalized_model do
      normalizes :nickname, with: -> nickname { nickname.strip }
      has_delegated_json :flags, nickname: :string
    end

    assert_not_includes klass.attribute_names, "nickname"

    record = klass.new
    record.nickname = "  Bob  "
    assert_equal "Bob", record.nickname
    assert_not_includes record.attributes.keys, "nickname"

    copy = klass.new(record.attributes)
    assert_equal "Bob", copy.nickname
    assert_equal record.attributes, copy.attributes
  end

  test "parent normalizes after subclass delegated key reaches subclass" do
    parent = normalized_model do
      has_delegated_json :flags, nickname: :string
    end

    child = Class.new(parent) do
      attribute :extras
      has_delegated_json :extras, motto: :string
    end

    parent.normalizes :nickname, with: -> nickname { nickname.strip }

    record = child.new
    record.nickname = "  Bob  "
    assert_equal "Bob", record.nickname
    assert_equal "Bob", child.normalize_value_for(:nickname, "  Bob  ")
    assert_equal "Bob", parent.normalize_value_for(:nickname, "  Bob  ")
  end

  test "subclass delegated key override survives later parent normalizes" do
    parent = normalized_model do
      has_delegated_json :flags, nickname: :string
    end

    child = Class.new(parent) do
      attribute :extras
      has_delegated_json :extras, nickname: :integer
    end

    parent.normalizes :nickname, with: -> nickname { nickname.to_s.strip }

    assert_equal 5, child.normalize_value_for(:nickname, "5")
    assert_equal "5", parent.normalize_value_for(:nickname, " 5 ")
  end

  test "assignment and normalize_value_for agree when normalizes precedes has_delegated_json" do
    klass = normalized_model do
      normalizes :nickname, with: -> nickname { "#{nickname}!" }
      has_delegated_json :flags, nickname: :string
    end

    record = klass.new
    record.nickname = 5
    assert_equal "5!", record.nickname
    assert_equal record.nickname, klass.normalize_value_for(:nickname, 5)
  end

  test "normalize_value_for prefers delegated key over retained attribute" do
    klass = normalized_model do
      attribute :nickname, :integer
      has_delegated_json :flags, nickname: :string
      normalizes :nickname, with: -> nickname { nickname.strip }
    end

    record = klass.new
    record.nickname = 5
    assert_equal "5", record.nickname
    assert_equal "5", klass.normalize_value_for(:nickname, 5)
  end

  test "parent normalizes after subclass normalizes inherited delegated key" do
    parent = normalized_model do
      has_delegated_json :flags, nickname: :string
    end

    child = Class.new(parent) do
      normalizes :nickname, with: -> nickname { nickname.downcase }
    end

    parent.normalizes :nickname, with: -> nickname { nickname.strip }

    record = child.new
    record.nickname = "  BOB  "
    assert_equal "bob", record.nickname
    assert_equal "bob", child.normalize_value_for(:nickname, "  BOB  ")
    assert_equal "BOB", parent.normalize_value_for(:nickname, "  BOB  ")
  end

  test "has_delegated_json skips normalizations replaced by typed attribute" do
    klass = normalized_model do
      attribute :nickname, :string
      normalizes :nickname, with: -> nickname { nickname.strip }
      attribute :nickname, :integer
      has_delegated_json :flags, nickname: :integer
    end

    record = klass.new
    record.nickname = 5
    assert_equal 5, record.nickname
    assert_equal 5, klass.normalize_value_for(:nickname, 5)
  end

  private
    def normalized_model(&block)
      Class.new do
        include ActiveModel::Model
        include ActiveModel::Attributes
        include ActiveModel::Attributes::Normalization
        include ActiveModel::SchematizedJson

        attribute :flags
        class_eval(&block)
      end
    end
end
