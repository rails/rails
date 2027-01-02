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

  test "assigning the accessor of another model copies its data" do
    other = Account.new
    other.settings.max_invites = 5

    @account.settings = other.settings
    assert_equal other.settings.to_h, @account.settings.to_h

    @account.settings.max_invites = 7
    assert_equal 5, other.settings.max_invites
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
    assert_equal 10, @account.settings.max_invites
  end

  test "mass assignment of an array raises" do
    assert_raises(ArgumentError) do
      @account.settings = [["max_invites", "5"]]
    end
    assert_equal 10, @account.settings.max_invites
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

    def each_pair(&block)
      @attributes.each_pair(&block)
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

  test "redeclaring a schema replaces the inherited keys and defaults" do
    parent = Class.new(Account)
    child = Class.new(parent) { has_json :settings, data: 20 }
    grandchild = Class.new(child) do
      attribute :extras
      has_json :extras, beta: false
    end

    assert_equal({ "data" => 20 }, child.new.settings.to_h)
    assert_not_respond_to child.new.settings, :max_invites

    parent.has_json :settings, greeting: "Hi!"

    assert_equal "Hi!", parent.new.settings.greeting
    record = grandchild.new
    assert_equal 20, record.settings.data
    assert_not_predicate record, :changed?
    record.settings.data = "7"
    assert_predicate record, :settings_changed?
    assert_equal({ "data" => 7 }, record.attributes["settings"])
  end

  test "redeclaring the attribute as well as its schema keeps the typed reader and writer" do
    child = Class.new(Account) do
      attribute :settings
      has_json :settings, quota: 20
    end

    record = child.new
    assert_equal 20, record.settings.quota
    record.settings = { "quota" => "7" }
    assert_equal({ "quota" => 7 }, record.attributes["settings"])
    record.settings = nil
    assert_equal 20, record.settings.quota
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
      assert_ractor_shareable klass.registered_accessor_types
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

  test "normalizes the json attribute as a hash in either order" do
    json = -> { has_json :flags, nickname: "Al", invites: 0 }
    normalization = -> { normalizes :flags, with: -> flags { flags.merge("nickname" => flags["nickname"].strip) } }

    [[json, normalization], [normalization, json]].each do |declarations|
      klass = normalized_model { declarations.each { |declaration| class_exec(&declaration) } }
      klass.define_singleton_method(:name) { "Account" }

      record = klass.new(flags: { nickname: "  Bob  ", invites: "3" })
      assert_equal({ "nickname" => "Bob", "invites" => 3 }, record.flags.to_h)

      record.flags.nickname = "  Alice  "
      assert_predicate record, :valid?
      assert_equal({ "nickname" => "Alice", "invites" => 3 }, record.flags.to_h)
    end
  end

  test "normalizes before has_delegated_json raises" do
    error = assert_raises(ArgumentError) do
      normalized_model do
        normalizes :nickname, with: -> nickname { nickname.strip }
        has_delegated_json :flags, nickname: :string
      end
    end
    assert_match(/Declare `normalizes :nickname` in .* after the accessor/, error.message)
  end

  test "normalizes before has_delegated_json raises when Normalization is included first" do
    assert_raises(ArgumentError) do
      Class.new do
        include ActiveModel::Attributes::Normalization
        include ActiveModel::Attributes
        include ActiveModel::SchematizedJson

        attribute :flags
        normalizes :nickname, with: -> nickname { nickname.strip }
        has_delegated_json :flags, nickname: :string
      end
    end
  end

  test "subclass normalizes before the parent's has_delegated_json raises" do
    parent = normalized_model { }
    children = [
      Class.new(parent) { normalizes :nickname, with: -> nickname { nickname.strip } },
      Class.new(parent) { alias_attribute :handle, :nickname; normalizes :handle, with: -> nickname { nickname.strip } }
    ]

    children.each { |child| assert_raises(ArgumentError) { child.has_delegated_json :flags, nickname: :string } }
    assert_raises(ArgumentError) { parent.has_delegated_json :flags, nickname: :string }
    assert_empty parent.registered_accessor_types
  end

  test "subclass redeclaring a normalized key replaces its type and normalization" do
    parent = normalized_model do
      has_delegated_json :flags, nickname: :string
      normalizes :nickname, with: -> nickname { nickname.strip }
    end

    child = Class.new(parent) do
      attribute :extras
      has_delegated_json :extras, nickname: :integer
    end

    assert_equal 5, child.new(nickname: "5").nickname
    assert_equal "Bob", parent.new(nickname: " Bob ").nickname
  end

  test "a later parent schema does not replace a delegated key in a subclass" do
    parent = normalized_model { }
    child = Class.new(parent) do
      has_delegated_json :flags, nickname: :string
      normalizes :nickname, with: -> nickname { nickname.strip }
    end
    parent.has_json :flags, beta: true

    record = child.new(nickname: "  Bob  ")
    assert_equal "Bob", record.nickname
    assert_equal({ "nickname" => "Bob" }, record.attributes["flags"])
  end

  test "normalize_value_for resolves an alias of a delegated key" do
    klass = normalized_model do
      has_delegated_json :flags, nickname: :string
      normalizes :nickname, with: -> nickname { nickname.strip }
      alias_attribute :handle, :nickname
    end

    assert_equal "Bob", klass.normalize_value_for(:handle, "  Bob  ")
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
