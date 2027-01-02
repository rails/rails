# frozen_string_literal: true

require "cases/helper"
require "cases/json_shared_test_cases"

class JsonAttributeTest < ActiveRecord::TestCase
  include JSONSharedTestCases
  self.use_transactional_tests = false

  class JsonDataTypeOnText < ActiveRecord::Base
    self.table_name = "json_data_type"

    attribute :payload,  :json
    attribute :settings, :json

    store_accessor :settings, :resolution
  end

  class JsonDataTypeWithSchema < ActiveRecord::Base
    self.table_name = "json_data_type"

    attribute :settings, :json

    has_json :settings, max_invites: 10, beta: :boolean
  end

  class JsonDataTypeWithDelegatedSchema < ActiveRecord::Base
    self.table_name = "json_data_type"

    attribute :settings, :json

    has_delegated_json :settings, nickname: :string
    normalizes :nickname, with: -> nickname { nickname.strip }
  end

  def setup
    super
    @connection.drop_table("json_data_type", if_exists: true)
    main_ractor_connection(@connection).create_table("json_data_type") do |t|
      t.string "payload"
      t.string "settings"
    end
  end

  def test_invalid_json_can_be_updated
    model = klass.create!
    @connection.execute("UPDATE #{klass.table_name} SET payload = '---'")

    model.reload
    assert_equal "---", model.payload_before_type_cast
    assert_error_reported(JSON::ParserError) do
      assert_nil model.payload
    end

    model.update(payload: "no longer invalid")
    assert_equal("no longer invalid", model.payload)
  end

  def test_has_json_read_of_null_column_is_not_a_change
    model = JsonDataTypeWithSchema.create!
    @connection.execute("UPDATE #{JsonDataTypeWithSchema.table_name} SET settings = NULL WHERE id = #{model.id}")
    model.reload

    assert_equal 10, model.settings.max_invites
    assert_not model.settings.beta?
    assert_not_predicate model, :changed?
  end

  def test_has_json_read_of_empty_object_is_not_a_change
    model = JsonDataTypeWithSchema.create!
    @connection.execute("UPDATE #{JsonDataTypeWithSchema.table_name} SET settings = '{}' WHERE id = #{model.id}")
    model.reload

    assert_equal 10, model.settings.max_invites
    assert_not_predicate model, :changed?
  end

  def test_has_json_read_on_new_record_is_not_a_change
    model = JsonDataTypeWithSchema.new
    model.settings.max_invites

    assert_not_predicate model, :changed?
  end

  def test_has_json_writes_mark_record_as_changed
    model = JsonDataTypeWithSchema.create!
    model.settings.beta = "1"

    assert_predicate model, :settings_changed?
    assert_equal true, model.settings.beta
  end

  def test_has_json_persists_defaults_on_insert
    [true, false].each do |partial_inserts|
      JsonDataTypeWithSchema.with(partial_inserts: partial_inserts) do
        model = JsonDataTypeWithSchema.create!
        stored = @connection.select_value("SELECT settings FROM #{JsonDataTypeWithSchema.table_name} WHERE id = #{model.id}")

        assert_equal({ "max_invites" => 10, "beta" => nil }, JSON.parse(stored || "null"), "with partial_inserts = #{partial_inserts}")
        assert_not model.saved_change_to_settings?, "with partial_inserts = #{partial_inserts}"
      end
    end
  end

  def test_has_json_persists_normalized_data
    klass = Class.new(ActiveRecord::Base) do
      def self.name
        "JsonDataType"
      end

      self.table_name = "json_data_type"
      attribute :settings, :json
      has_json :settings, nickname: "Al", max_invites: 10
      normalizes :settings, with: -> settings { settings.transform_values { |value| value.try(:strip) || value } }
    end

    model = klass.create!(settings: { nickname: "  Bob  " })
    assert_equal({ "nickname" => "Bob", "max_invites" => 10 }, model.reload.settings.to_h)

    model.settings = { nickname: "  Bob  " }
    assert_not_predicate model, :changed?

    model.settings.nickname = "  Alice  "
    model.save!
    assert_equal({ "nickname" => "Alice", "max_invites" => 10 }, model.reload.settings.to_h)
  end

  def test_has_json_normalizes_data_with_a_key_the_schema_no_longer_has
    klass = Class.new(JsonDataTypeWithSchema) do
      normalizes :settings, with: -> settings { settings.merge("max_invites" => settings["max_invites"].clamp(0, 50)) }
    end

    model = klass.create!
    @connection.execute("UPDATE #{klass.table_name} SET settings = '{\"legacy\":1}' WHERE id = #{model.id}")
    model.reload

    model.settings.max_invites = 99
    model.save!
    assert_equal({ "legacy" => 1, "max_invites" => 50, "beta" => nil }, model.reload.settings.to_h)
  end

  def test_has_json_declared_with_an_alias
    klass = Class.new(ActiveRecord::Base) do
      self.table_name = "json_data_type"
      attribute :settings, :json
      alias_attribute :options, :settings
      has_json :options, max_invites: 10
    end

    model = klass.create!
    stored = @connection.select_value("SELECT settings FROM #{klass.table_name} WHERE id = #{model.id}")
    assert_equal({ "max_invites" => 10 }, JSON.parse(stored || "null"))

    model.update!(options: { max_invites: 5 })
    assert_equal 5, model.reload.options.max_invites

    model.update!(options: nil)
    assert_equal 10, model.reload.options.max_invites
  end

  def test_has_delegated_json_persists_normalized_values
    model = JsonDataTypeWithDelegatedSchema.create!(nickname: "  Bob  ")
    stored = @connection.select_value("SELECT settings FROM #{JsonDataTypeWithDelegatedSchema.table_name} WHERE id = #{model.id}")

    assert_equal({ "nickname" => "Bob" }, JSON.parse(stored))
    assert_equal "Bob", model.reload.nickname
  end

  def test_has_delegated_json_normalized_assignment_of_same_value_is_not_a_change
    model = JsonDataTypeWithDelegatedSchema.create!(nickname: "Bob")

    model.nickname = "  Bob  "
    assert_not_predicate model, :changed?

    model.nickname = "  Alice  "
    assert_equal({ "settings" => [{ "nickname" => "Bob" }, { "nickname" => "Alice" }] }, model.changes)
  end

  def test_has_delegated_json_keys_stay_out_of_the_attributes
    model = JsonDataTypeWithDelegatedSchema.create!(nickname: "Bob")

    assert_not_includes model.attributes, "nickname"
    assert_not_includes model.attributes_before_type_cast, "nickname"
    assert_not_includes JsonDataTypeWithDelegatedSchema.attribute_names, "nickname"
    assert_not JsonDataTypeWithDelegatedSchema.has_attribute?(:nickname)
    assert_not model.has_attribute?(:nickname)
    assert_not_respond_to model, :nickname_changed?
    assert_not_includes JsonDataTypeWithDelegatedSchema.inspect, "nickname:"
    assert_not_includes model.inspect, "nickname: nil"
    assert_equal "Bob", JsonDataTypeWithDelegatedSchema.new(model.attributes.except("id")).nickname
  end

  def test_has_delegated_json_type_key_does_not_activate_sti
    klass = Class.new(ActiveRecord::Base) do
      self.table_name = "json_data_type"
      attribute :settings, :json
      has_delegated_json :settings, type: :string
    end

    model = klass.create!(type: "custom")
    assert_equal "custom", model.reload.type
  end

  def test_has_delegated_json_updated_at_key_does_not_break_cache_version
    klass = Class.new(ActiveRecord::Base) do
      def self.name
        "JsonDataType"
      end

      self.table_name = "json_data_type"
      self.cache_versioning = true
      attribute :settings, :json
      has_delegated_json :settings, updated_at: :string
    end

    model = klass.create!(updated_at: "2026-01-01")
    assert_nil model.cache_version
    assert_equal "json_data_types/#{model.id}", model.cache_key_with_version
  end

  def test_has_json_leaves_non_object_json_alone
    model = JsonDataTypeWithSchema.create!
    @connection.execute("UPDATE #{JsonDataTypeWithSchema.table_name} SET settings = '[1, 2]' WHERE id = #{model.id}")
    model.reload

    assert_equal [1, 2], model[:settings]
    assert_not_predicate model, :changed?
  end

  def test_has_json_before_serialize
    klass = Class.new(ActiveRecord::Base) do
      self.table_name = "json_data_type"

      has_json :settings, max_invites: 10, greeting: "Hello"
      serialize :settings, coder: JSON
    end

    assert_equal 10, klass.new.settings.max_invites
    assert_equal "Hello", klass.new.settings.greeting

    model = klass.create!
    @connection.execute("UPDATE #{klass.table_name} SET settings = '{\"max_invites\":5}' WHERE id = #{model.id}")
    model.reload

    assert_equal 5, model.settings.max_invites
    assert_equal "Hello", model.settings.greeting
    assert_not_predicate model, :changed?
  end

  def test_has_json_before_serialize_in_parent_and_redeclared_in_subclass
    parent = Class.new(ActiveRecord::Base) do
      self.table_name = "json_data_type"

      has_json :settings, max_invites: 10, greeting: "Hello"
      serialize :settings, coder: JSON
    end

    child = Class.new(parent) do
      serialize :settings, coder: JSON
    end

    model = child.create!(settings: { max_invites: 5 })
    stored = @connection.select_value("SELECT settings FROM #{child.table_name} WHERE id = #{model.id}")

    assert_equal({ "max_invites" => 5, "greeting" => "Hello" }, JSON.parse(stored))
    assert_equal 5, model.reload.settings.max_invites
    assert_equal "Hello", model.settings.greeting
  end

  def test_has_json_before_attribute_declaration
    klass = Class.new(ActiveRecord::Base) do
      self.table_name = "json_data_type"

      has_json :settings, max_invites: 10, greeting: "Hello"
      attribute :settings, :json
    end

    assert_equal 10, klass.new.settings.max_invites
    assert_equal "Hello", klass.new.settings.greeting
  end

  def test_has_json_with_encrypts_in_either_order
    has_json_first = Class.new(ActiveRecord::Base) do
      self.table_name = "json_data_type"

      attribute :settings, :json
      has_json :settings, max_invites: 10, greeting: "Hello"
      encrypts :settings
    end

    encrypts_first = Class.new(ActiveRecord::Base) do
      self.table_name = "json_data_type"

      attribute :settings, :json
      encrypts :settings
      has_json :settings, max_invites: 10, greeting: "Hello"
    end

    [has_json_first, encrypts_first].each do |klass|
      new_record = klass.new
      assert_equal 10, new_record.settings.max_invites
      assert_not_predicate new_record, :changed?

      model = klass.create!
      stored = @connection.select_value("SELECT settings FROM #{klass.table_name} WHERE id = #{model.id}")
      assert_not_includes stored, "max_invites"

      @connection.execute("UPDATE #{klass.table_name} SET settings = NULL WHERE id = #{model.id}")
      model.reload
      assert_equal 10, model.settings.max_invites
      assert_equal "Hello", model.settings.greeting
      assert_not_predicate model, :changed?

      model.settings.max_invites = 5
      assert_predicate model, :settings_changed?
      model.save!

      model.reload
      assert_equal 5, model.settings.max_invites
      assert_equal "Hello", model.settings.greeting
      assert_not_predicate model, :changed?
    end
  end

  def test_has_json_before_double_encrypts_is_not_dirty_on_read
    parent = Class.new(ActiveRecord::Base) do
      self.table_name = "json_data_type"

      attribute :settings, :json
      has_json :settings, max_invites: 10
      encrypts :settings
    end

    child = Class.new(parent) do
      encrypts :settings
    end

    record = child.new
    assert_equal 10, record.settings.max_invites
    assert_not_predicate record, :changed?
  end

  def test_has_json_before_encrypts_redeclared_in_subclass_replaces_parent_defaults
    parent = Class.new(ActiveRecord::Base) do
      self.table_name = "json_data_type"

      attribute :settings, :json
      has_json :settings, max_invites: 10, legacy: true
      encrypts :settings
    end

    child = Class.new(parent) do
      has_json :settings, max_invites: 20
    end

    record = child.new
    assert_equal({ "max_invites" => 20 }, record.settings.to_h)
    assert_not_predicate record, :changed?

    record.save!
    stored = @connection.select_value("SELECT settings FROM #{child.table_name} WHERE id = #{record.id}")
    assert_not_includes stored, "max_invites"
    assert_equal({ "max_invites" => 20 }, record.reload.settings.to_h)

    record.settings.max_invites = "7"
    assert_predicate record, :settings_changed?
    record.save!
    assert_equal 7, record.reload.settings.max_invites
    assert_not_predicate record, :changed?
  end

  def test_has_json_on_partially_selected_record_raises_missing_attribute_error
    model = JsonDataTypeWithSchema.create!(settings: { max_invites: 99, beta: true })
    partial = JsonDataTypeWithSchema.select(:id).find(model.id)

    assert_raises(ActiveModel::MissingAttributeError) do
      partial.settings
    end
  end

  def test_has_delegated_json_keeps_a_column_that_shares_its_name
    klass = Class.new(ActiveRecord::Base) do
      self.table_name = "json_data_type"
      attribute :settings, :json
      has_delegated_json :settings, payload: :integer
    end

    model = klass.create!(payload: "5")
    model.write_attribute(:payload, "from_column")
    model.save!

    model = klass.find(model.id)
    assert_equal 5, model.payload
    assert_equal "from_column", model.read_attribute(:payload)
  end

  def test_has_delegated_json_rejects_keys_that_replace_active_record_methods
    assert_raises(ActiveRecord::DangerousAttributeError) do
      Class.new(ActiveRecord::Base) do
        self.table_name = "json_data_type"
        attribute :settings, :json
        has_delegated_json :settings, save: true
      end
    end
  end

  def test_encrypts_rejects_delegated_keys_in_any_order
    key     = -> { has_delegated_json(:settings, payload: :string) }
    encrypt = -> { encrypts(:payload) }
    encrypt_alias = -> { alias_attribute(:handle, :payload); encrypts(:handle) }
    alias_later = -> { encrypts(:payload); alias_attribute(:payload, :id) }

    [encrypt, encrypt_alias, alias_later].each do |encryption|
      [[key, encryption], [encryption, key]].each do |first, second|
        assert_encryption_rejected { |parent, _child| parent.class_exec(&first); parent.class_exec(&second); parent }
        assert_encryption_rejected { |parent, child| parent.class_exec(&first); child.class_exec(&second); child }
        assert_encryption_rejected { |parent, child| child.class_exec(&first); parent.class_exec(&second); child }
      end
    end
  end

  def test_encrypts_rejects_delegated_keys_through_an_alias_a_parent_declares_later
    [true, false].each do |parent_first|
      assert_raises(ActiveRecord::Encryption::Errors::Configuration) do
        parent = Class.new(ActiveRecord::Base) do
          self.abstract_class = true
          self.table_name = "json_data_type"
          attribute :settings, :json
        end
        encrypt_alias = -> { parent.encrypts :handle; parent.alias_attribute :handle, :pin }

        encrypt_alias.call if parent_first
        model = Class.new(parent) do
          has_delegated_json :settings, pin: :string
          encrypts :payload
        end
        encrypt_alias.call unless parent_first

        model.new(pin: "1234")
      end
    end
  end

  def test_encrypts_accepts_a_delegated_key_named_like_another_alias_of_the_encrypted_column
    model = Class.new(ActiveRecord::Base) do
      self.table_name = "json_data_type"
      attribute :settings, :json
      encrypts :handle
      alias_attribute :handle, :payload
      alias_attribute :pin, :payload
      has_delegated_json :settings, pin: :string
    end

    assert_equal "1234", model.new(pin: "1234").pin
  end

  def test_has_delegated_json_does_not_load_the_schema
    assert_no_queries(include_schema: true) do
      Class.new(ActiveRecord::Base) do
        self.table_name = "json_data_type"
        attribute :settings, :json
        has_delegated_json :settings, nickname: :string
      end
    end
  end

  def test_normalize_value_for_with_database_backed_enum_and_delegated_json
    klass = Class.new(ActiveRecord::Base) do
      self.table_name = "json_data_type"
      attribute :settings, :json
      enum :payload, { draft: "draft", published: "published" }
      has_delegated_json :settings, nickname: :string
      normalizes :nickname, with: -> nickname { nickname.strip }
    end

    assert_equal "Bob", klass.normalize_value_for(:nickname, "  Bob  ")
    assert_equal "draft", klass.normalize_value_for(:payload, :draft)
  end

  def test_has_delegated_json_does_not_replay_column_serializer_onto_json_key
    klass = Class.new(ActiveRecord::Base) do
      self.table_name = "json_data_type"
      attribute :settings, :json
      serialize :payload, coder: JSON, type: Array
      has_delegated_json :settings, payload: :string
    end

    model = klass.create!(settings: { payload: "value" })
    assert_equal "value", model.settings.payload
    assert_equal "value", model.payload

    model.write_attribute(:payload, [1, 2])
    model.save!
    assert_equal [1, 2], klass.find(model.id).read_attribute(:payload)
  end

  # The other order is rejected as it is declared, by the check that a normalization names an
  # accessor the model already has.
  def test_normalizes_rejects_a_delegated_key_that_shadows_a_column
    error = assert_raises(ActiveRecord::ConfigurationError) do
      Class.new(ActiveRecord::Base) do
        self.table_name = "json_data_type"
        attribute :settings, :json

        has_delegated_json :settings, payload: :string
        normalizes :payload, with: -> payload { payload.strip }
      end.new
    end

    assert_match(/`normalizes :payload`/, error.message)
  end

  def test_normalizes_allows_a_delegated_key_that_shadows_an_attribute_the_model_declares
    model = Class.new(ActiveRecord::Base) do
      self.table_name = "json_data_type"
      attribute :settings, :json
      attribute :nickname, :integer

      has_delegated_json :settings, nickname: :string
      normalizes :nickname, with: -> nickname { nickname.strip }
    end

    record = model.new
    record.nickname = 5

    assert_equal "5", record.nickname
    assert_equal "5", model.normalize_value_for(:nickname, 5)
  end

  private
    def assert_encryption_rejected
      parent = Class.new(ActiveRecord::Base) do
        self.table_name = "json_data_type"
        attribute :settings, :json
      end
      child = Class.new(parent)

      assert_raises(ActiveRecord::Encryption::Errors::Configuration) do
        model = yield parent, child
        model.create!(payload: "secret")
      end
    end

    def column_type
      :string
    end

    def klass
      JsonDataTypeOnText
    end
end
