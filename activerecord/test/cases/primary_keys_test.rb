# frozen_string_literal: true

require "active_support/testing/ractors_assertions"
require "cases/helper"
require "support/schema_dumping_helper"
require "models/topic"
require "models/reply"
require "models/subscriber"
require "models/movie"
require "models/keyboard"
require "models/mixed_case_monkey"
require "models/dashboard"
require "models/non_primary_key"
require "models/cpk"
require "models/auto_id"

class PrimaryKeysTest < ActiveRecord::TestCase
  include ActiveSupport::Testing::RactorsAssertions

  fixtures :topics, :subscribers, :movies, :mixed_case_monkeys

  def test_query_constraints_list_is_ractor_shareable
    assert_ractor_shareable Topic.query_constraints_list
  end

  def test_cpk_query_constraints_list_is_ractor_shareable
    assert_ractor_shareable Cpk::Order.query_constraints_list
  end

  def test_returning_columns_for_insert_is_ractor_shareable
    columns = Topic._returning_columns_for_insert(ActiveRecord::Base.lease_connection)
    assert_ractor_shareable columns
  end

  def test_returning_columns_for_insert_are_decided_by_the_inserting_connection
    auto_id_only = Object.new
    def auto_id_only.return_value_after_insert?(column) = column.name == "auto_id"
    value_only = Object.new
    def value_only.return_value_after_insert?(column) = column.name == "value"

    assert_equal ["auto_id"], AutoId._returning_columns_for_insert(auto_id_only)
    assert_equal ["value"], AutoId._returning_columns_for_insert(value_only)
  end

  def test_to_key_with_default_primary_key
    topic = Topic.new
    assert_nil topic.to_key
    topic = Topic.find(1)
    assert_equal [1], topic.to_key
  end

  def test_to_key_with_customized_primary_key
    keyboard = Keyboard.new
    assert_nil keyboard.to_key
    keyboard.save
    assert_equal keyboard.to_key, [keyboard.id]
  end

  def test_to_key_with_composite_primary_key
    order = Cpk::Order.new
    assert_equal [nil, nil], order.to_key
    order.id = [1, 2]
    assert_equal [1, 2], order.to_key
  end

  def test_read_attribute_id
    topic = Topic.find(1)
    id = assert_not_deprecated(ActiveRecord.deprecator) do
      topic.read_attribute(:id)
    end

    assert_equal 1, id
  end

  def test_read_attribute_with_custom_primary_key_does_not_return_it_when_reading_the_id_attribute
    keyboard = Keyboard.create!
    id = keyboard.read_attribute(:id)

    assert_nil id
  end

  def test_read_attribute_with_composite_primary_key
    book = Cpk::Book.new(id: [1, 2])
    id = assert_not_deprecated(ActiveRecord.deprecator) do
      book.read_attribute(:id)
    end

    assert_equal 2, id
  end

  def test_write_attribute_id
    topic = Topic.find(1)
    assert_not_deprecated(ActiveRecord.deprecator) do
      topic.write_attribute(:id, 2)
    end

    assert_equal 2, topic.id
  end

  def test_write_attribute_with_custom_primary_key
    keyboard = Keyboard.create!
    msg = "Using write_attribute(:id, value) to write the primary key value is deprecated and will be removed in Rails 8.3. Use #id= instead."
    assert_deprecated(msg, ActiveRecord.deprecator) do
      keyboard.write_attribute(:id, 42)
    end

    assert_equal 42, keyboard.key_number
  end

  def test_write_attribute_with_composite_primary_key
    book = Cpk::Book.new
    assert_not_deprecated(ActiveRecord.deprecator) do
      book.write_attribute(:id, 42)
    end

    assert_equal 42, book.read_attribute(:id)
  end

  def test_to_key_with_primary_key_after_destroy
    topic = Topic.find(1)
    topic.destroy
    assert_equal [1], topic.to_key
  end

  def test_id_was
    topic = Topic.find(1)
    assert_equal 1, topic.id

    topic.id = 3

    assert_equal 1, topic.id_was
    assert_equal 3, topic.id
  end

  def test_id?
    topic = Topic.find(1)

    assert_changes("topic.id?", from: true, to: false) do
      topic.id = nil
    end
  end

  def test_integer_key
    topic = Topic.find(1)
    assert_equal(topics(:first).author_name, topic.author_name)
    topic = Topic.find(2)
    assert_equal(topics(:second).author_name, topic.author_name)

    topic = Topic.new
    topic.title = "New Topic"
    assert_nil topic.id
    topic.save!
    id = topic.id

    topicReloaded = Topic.find(id)
    assert_equal("New Topic", topicReloaded.title)
  end

  def test_customized_primary_key_auto_assigns_on_save
    Keyboard.delete_all
    keyboard = Keyboard.new(name: "HHKB")
    keyboard.save!
    assert_equal keyboard.id, Keyboard.find_by_name("HHKB").id
  end

  def test_customized_primary_key_can_be_get_before_saving
    keyboard = Keyboard.new
    assert_nil keyboard.id
    assert_nil keyboard.key_number
  end

  def test_customized_string_primary_key_settable_before_save
    subscriber = Subscriber.new
    subscriber.id = "webster123"
    assert_equal "webster123", subscriber.id
    assert_equal "webster123", subscriber.nick
  end

  def test_update_with_non_primary_key_id_column
    subscriber = Subscriber.first
    subscriber.update(update_count: 1)
    subscriber.reload
    assert_equal 1, subscriber.update_count
  end

  def test_update_columns_with_non_primary_key_id_column
    subscriber = Subscriber.first
    subscriber.update_columns(id: 1)
    assert_not_equal 1, subscriber.nick
  end

  def test_string_key
    subscriber = Subscriber.find(subscribers(:first).nick)
    assert_equal(subscribers(:first).name, subscriber.name)
    subscriber = Subscriber.find(subscribers(:second).nick)
    assert_equal(subscribers(:second).name, subscriber.name)

    subscriber = Subscriber.new
    subscriber.id = "jdoe"
    assert_equal("jdoe", subscriber.id)
    subscriber.name = "John Doe"
    subscriber.save!
    assert_equal("jdoe", subscriber.id)

    subscriberReloaded = Subscriber.find("jdoe")
    assert_equal("John Doe", subscriberReloaded.name)
  end

  def test_id_column_that_is_not_primary_key
    NonPrimaryKey.create!(id: 100)
    actual = NonPrimaryKey.find_by(id: 100)
    assert_match %r{<NonPrimaryKey id: 100}, actual.inspect
  end

  def test_find_with_more_than_one_string_key
    assert_equal 2, Subscriber.find(subscribers(:first).nick, subscribers(:second).nick).length
  end

  def test_primary_key_prefix
    old_primary_key_prefix_type = ActiveRecord::Base.primary_key_prefix_type
    ActiveRecord::Base.primary_key_prefix_type = :table_name
    Topic.reset_primary_key
    assert_equal "topicid", Topic.primary_key

    ActiveRecord::Base.primary_key_prefix_type = :table_name_with_underscore
    Topic.reset_primary_key
    assert_equal "topic_id", Topic.primary_key

    ActiveRecord::Base.primary_key_prefix_type = nil
    Topic.reset_primary_key
    assert_equal "id", Topic.primary_key
  ensure
    ActiveRecord::Base.primary_key_prefix_type = old_primary_key_prefix_type
  end

  def test_delete_should_quote_pkey
    assert_nothing_raised { MixedCaseMonkey.delete(1) }
  end

  def test_update_counters_should_quote_pkey_and_quote_counter_columns
    assert_nothing_raised { MixedCaseMonkey.update_counters(1, fleaCount: 99) }
  end

  def test_find_with_one_id_should_quote_pkey
    assert_nothing_raised { MixedCaseMonkey.find(1) }
  end

  def test_find_with_multiple_ids_should_quote_pkey
    assert_nothing_raised { MixedCaseMonkey.find([1, 2]) }
  end

  def test_instance_update_should_quote_pkey
    assert_nothing_raised { MixedCaseMonkey.find(1).save }
  end

  def test_instance_destroy_should_quote_pkey
    assert_nothing_raised { MixedCaseMonkey.find(1).destroy }
  end

  def test_primary_key_returns_value_if_it_exists
    klass = Class.new(ActiveRecord::Base) do
      self.table_name = "developers"
    end

    assert_equal "id", klass.primary_key
  end

  def test_primary_key_returns_nil_if_it_does_not_exist
    klass = Class.new(ActiveRecord::Base) do
      self.table_name = "developers_projects"
    end

    assert_nil klass.primary_key
  end

  def test_quoted_primary_key_after_set_primary_key
    k = Class.new(ActiveRecord::Base)
    k.table_name = "bar"
    assert_equal k.lease_connection.quote_column_name("id"), k.quoted_primary_key
    k.primary_key = "foo"
    assert_equal k.lease_connection.quote_column_name("foo"), k.quoted_primary_key
  end

  def test_primary_key_inherited
    k = Class.new(ActiveRecord::Base)
    k.primary_key = "foo"
    subclass = Class.new(k)

    assert_equal "foo", k.primary_key
    assert_equal "foo", subclass.primary_key
  end

  def test_primary_key_inherited_when_assigned_after_subclass_is_defined
    k = Class.new(ActiveRecord::Base) { self.table_name = "topics" }
    subclass = Class.new(k)
    assert_equal "id", subclass.primary_key

    k.primary_key = "title"
    assert_equal "title", subclass.primary_key
  end

  def test_primary_key_assigned_on_subclass_is_not_overridden_by_parent
    k = Class.new(ActiveRecord::Base) { self.table_name = "topics" }
    subclass = Class.new(k) { self.primary_key = "title" }

    k.primary_key = "author_name"
    assert_equal "author_name", k.primary_key
    assert_equal "title", subclass.primary_key
  end

  def test_abstract_class_descendant_infers_primary_key_from_its_own_table
    parent = Class.new(ActiveRecord::Base) do
      self.abstract_class = true
      self.table_name = "topics"
    end
    assert_equal "id", parent.primary_key

    child = Class.new(parent) do
      self.table_name = "movies"
    end
    assert_equal "movieid", child.primary_key
  end

  def test_schema_metadata_honors_primary_key_reader_override
    model = Class.new(ActiveRecord::Base) do
      self.table_name = "topics"

      def self.primary_key
        "title"
      end
    end

    assert_not_includes model.content_columns.map(&:name), "title"
    assert_includes model.content_columns.map(&:name), "id"
    assert_equal ["title"], model.composite_query_constraints_list
    assert_nil model.instantiate("id" => 1).title
  end

  def test_primary_key_reader_override_takes_precedence_over_a_declared_key
    model = Class.new(ActiveRecord::Base) do
      self.table_name = "topics"
      self.primary_key = "id"

      def self.primary_key
        "title"
      end
    end

    assert_equal "title", model.primary_key_definition.name
    assert_not_includes model.content_columns.map(&:name), "title"
  end

  def test_primary_key_reader_override_can_extend_the_default_key
    model = Class.new(ActiveRecord::Base) do
      self.table_name = "topics"

      def self.primary_key
        [super, "title"]
      end
    end

    assert_equal ["id", "title"], model.primary_key
    assert_equal ["id", "title"], model.query_constraints_list
    assert_predicate model, :composite_primary_key?
    assert_equal [1, "Title"], model.instantiate("id" => 1, "title" => "Title").id
  end

  def test_find_through_a_subclass_honors_its_parents_primary_key_reader_override
    parent = Class.new(ActiveRecord::Base) do
      self.table_name = "movies"

      def self.primary_key
        "name"
      end
    end
    child = Class.new(parent)
    movie = movies(:first)

    assert_equal movie.name, child.all.find(movie.name).id
  end

  def test_primary_key_assignment_reloads_schema
    klass = Class.new(ActiveRecord::Base) do
      self.table_name = "topics"
    end
    assert_equal ["id"], klass.composite_query_constraints_list
    context = klass.schema_context

    klass.primary_key = ["title", "id"]

    assert_not_same context, klass.schema_context
    assert_equal ["title", "id"], klass.query_constraints_list
    assert_equal ["title", "id"], klass.composite_query_constraints_list
  end

  def test_record_keeps_its_composite_key_after_the_model_key_becomes_scalar
    model = Class.new(ActiveRecord::Base) do
      self.table_name = "topics"
      self.primary_key = ["title", "id"]
    end
    record = model.instantiate("title" => "Composite", "id" => 42)
    model.primary_key = "title"

    assert_equal ["Composite", 42], record.id
    record.id = ["Changed", 44]
    assert_equal ["Composite", 42], record.id_was
    assert_equal [model, ["Changed", 44]].hash, record.hash
    record.write_attribute(:id, 45)
    assert_equal ["Changed", 45], record.id
    error = assert_raises(TypeError) { record.id = 46 }
    assert_equal 'Expected value matching ["title", "id"], got 46.', error.message
  end

  def test_record_keeps_its_scalar_key_after_the_model_key_becomes_composite
    model = Class.new(ActiveRecord::Base) do
      self.table_name = "topics"
      self.primary_key = "title"
    end
    record = model.instantiate("title" => "Scalar", "id" => 43)
    model.primary_key = ["title", "id"]

    record.id = "Changed"
    assert_equal "Changed", record.id
    assert_equal [model, "Changed"].hash, record.hash
    assert_deprecated(ActiveRecord.deprecator) { record.write_attribute(:id, "Written") }
    assert_equal "Written", record.id
    assert_equal 43, record.read_attribute(:id)
  end

  def test_primary_key_assignment_reloads_descendant_schema
    klass = Class.new(ActiveRecord::Base) do
      self.table_name = "topics"
      self.primary_key = "id"
    end
    child = Class.new(klass)
    assert_equal ["id"], child.composite_query_constraints_list
    context = child.schema_context

    klass.primary_key = ["title", "id"]

    assert_not_same context, child.schema_context
    assert_equal ["title", "id"], child.query_constraints_list
    assert_equal ["title", "id"], child.composite_query_constraints_list
  end

  def test_attributes_builder_is_reused_until_the_schema_is_reloaded
    klass = Class.new(ActiveRecord::Base) do
      self.table_name = "topics"
    end
    builder = klass.attributes_builder

    assert_same builder, klass.attributes_builder
    assert builder.default_keys.include?("id")
    assert_not builder.default_keys.include?("title")

    klass.reset_column_information

    assert_not_same builder, klass.attributes_builder
  end

  def test_primary_key_assignment_rebuilds_the_attributes_builder
    klass = Class.new(ActiveRecord::Base) do
      self.table_name = "topics"
    end
    child = Class.new(klass)
    builder = child.attributes_builder

    klass.primary_key = "title"

    assert_not_same builder, child.attributes_builder
    assert child.attributes_builder.default_keys.include?("title")
    assert_not child.attributes_builder.default_keys.include?("id")
  end

  def test_auto_detect_primary_key_from_schema
    MixedCaseMonkey.reset_primary_key
    assert_equal "monkeyID", MixedCaseMonkey.primary_key
  end

  def test_primary_key_update_with_custom_key_name
    dashboard = Dashboard.create!(dashboard_id: "1")
    dashboard.id = "2"
    dashboard.save!

    dashboard = Dashboard.first
    assert_equal "2", dashboard.id
  end

  def test_create_without_primary_key_no_extra_query
    klass = Class.new(ActiveRecord::Base) do
      self.table_name = "dashboards"
    end
    klass.create! # warmup schema cache
    assert_queries_count(3, include_schema: true) { klass.create! }
  end

  def test_assign_id_raises_error_if_primary_key_doesnt_exist
    klass = Class.new(ActiveRecord::Base) do
      self.table_name = "dashboards"
    end
    dashboard = klass.new
    assert_raises(ActiveModel::MissingAttributeError) { dashboard.id = "1" }
  end

  def test_reconfiguring_primary_key_resets_composite_primary_key
    klass = Class.new(ActiveRecord::Base) do
      self.table_name = "cpk_books"
    end

    assert_predicate klass, :composite_primary_key?

    klass.primary_key = :id
    assert_not_predicate klass, :composite_primary_key?
  end

  def test_composite_primary_key_is_false_for_a_non_cpk_model
    assert_not_predicate Dashboard, :composite_primary_key?
  end

  def test_primary_key_values_present
    assert_predicate Topic.new(id: 1), :primary_key_values_present?

    assert_not_predicate Topic.new, :primary_key_values_present?
    assert_not_predicate Topic.new(title: "Topic A"), :primary_key_values_present?
  end

  if current_adapter?(:PostgreSQLAdapter)
    def test_serial_with_quoted_sequence_name
      connection = ActiveRecord::Base.lease_connection
      connection.create_table :serial_monkeys, primary_key: "monkeyID", id: :bigserial, force: true

      column = connection.columns(:serial_monkeys).find { |c| c.name == "monkeyID" }
      assert_equal "nextval('\"serial_monkeys_monkeyID_seq\"'::regclass)", column.default_function
      assert_predicate column, :serial?
    ensure
      connection.drop_table :serial_monkeys, if_exists: true
    end

    def test_serial_with_unquoted_sequence_name
      connection = ActiveRecord::Base.lease_connection
      connection.create_table :serial_monkeys, id: :bigserial, force: true

      column = connection.columns(:serial_monkeys).find { |c| c.name == "id" }
      assert_equal "nextval('serial_monkeys_id_seq'::regclass)", column.default_function
      assert_predicate column, :serial?
    ensure
      connection.drop_table :serial_monkeys, if_exists: true
    end

    def test_identity_primary_key_has_no_default_function
      column = Topic.columns_hash[Topic.primary_key]
      assert_nil column.default_function
      assert_predicate column, :identity?
    end
  end

  if RUBY_VERSION >= "4.0" && !in_memory_db?
    class PrimaryKeysRactorTest < ActiveRecord::TestCase
      include ActiveSupport::Testing::Isolation
      include ActiveSupport::Testing::RactorsAssertions

      def test_primary_key_can_be_read_from_a_ractor_when_single
        Topic.primary_key
        assert_equal "id", on_ractor { Topic.primary_key }
      end

      def test_primary_key_can_be_read_from_a_ractor_when_composite
        Cpk::Order.primary_key
        assert_equal ["shop_id", "id"], on_ractor { Cpk::Order.primary_key }
      end

      def test_primary_key_can_be_read_from_a_ractor_when_absent
        NonPrimaryKey.primary_key
        assert_nil on_ractor { NonPrimaryKey.primary_key }
      end

      def test_primary_key_can_be_reset_from_a_ractor
        assert_equal "id", on_ractor { Topic.reset_primary_key }
      end
    end
  end
end

class PrimaryKeyWithAutoIncrementTest < ActiveRecord::TestCase
  skip_under_ractor_proxy

  self.use_transactional_tests = false

  class AutoIncrement < ActiveRecord::Base
  end

  def setup
    @connection = ActiveRecord::Base.lease_connection
  end

  def teardown
    @connection.drop_table(:auto_increments, if_exists: true)
  end

  def test_primary_key_with_integer
    @connection.create_table(:auto_increments, id: :integer, force: true)
    assert_auto_incremented
  end

  def test_primary_key_with_bigint
    @connection.create_table(:auto_increments, id: :bigint, force: true)
    assert_auto_incremented
  end

  private
    def assert_auto_incremented
      record1 = AutoIncrement.create!
      assert_not_nil record1.id

      record1.destroy

      record2 = AutoIncrement.create!
      assert_not_nil record2.id
      assert_operator record2.id, :>, record1.id
    end
end

class PrimaryKeyAnyTypeTest < ActiveRecord::TestCase
  skip_under_ractor_proxy

  include SchemaDumpingHelper

  class Barcode < ActiveRecord::Base
  end

  setup do
    @connection = ActiveRecord::Base.lease_connection
    @connection.create_table(:barcodes, primary_key: "code", id: :string, limit: 42, force: true)
  end

  teardown do
    @connection.drop_table(:barcodes, if_exists: true)
  end

  def test_any_type_primary_key
    assert_equal "code", Barcode.primary_key

    column = Barcode.column_for_attribute(Barcode.primary_key)
    assert_not column.null
    assert_equal :string, column.type
    assert_equal 42, column.limit
  ensure
    Barcode.reset_column_information
  end

  test "schema dump primary key includes type and options" do
    schema = dump_table_schema "barcodes"
    assert_match %r/create_table "barcodes", primary_key: "code", id: { type: :string, limit: 42 }/, schema
    assert_no_match %r{t\.index \["code"\]}, schema
  end

  if current_adapter?(:Mysql2Adapter, :TrilogyAdapter)
    test "schema typed primary key column" do
      @connection.create_table(:scheduled_logs, id: :timestamp, precision: 6, force: true)
      schema = dump_table_schema("scheduled_logs")
      assert_match %r/create_table "scheduled_logs", id: { type: :timestamp, precision: 6.*/, schema
    end
  end
end

class CompositePrimaryKeyTest < ActiveRecord::TestCase
  skip_under_ractor_proxy

  include SchemaDumpingHelper

  self.use_transactional_tests = false

  fixtures :cpk_books, :cpk_orders

  def setup
    ActiveRecord::Base.schema_cache.clear!
    @connection = ActiveRecord::Base.lease_connection
    @connection.create_table(:uber_barcodes, primary_key: ["region", "code"], force: true) do |t|
      t.string :region
      t.integer :code
    end
    @connection.create_table(:barcodes_reverse, primary_key: ["code", "region"], force: true) do |t|
      t.string :region
      t.integer :code
    end
    @connection.create_table(:travels, primary_key: ["from", "to"], force: true) do |t|
      t.string :from
      t.string :to
    end
  end

  def teardown
    @connection.drop_table :uber_barcodes, if_exists: true
    @connection.drop_table :barcodes_reverse, if_exists: true
    @connection.drop_table :travels, if_exists: true
  end

  def test_composite_primary_key
    assert_equal ["region", "code"], @connection.primary_keys("uber_barcodes")
  end

  def test_composite_primary_key_with_reserved_words
    assert_equal ["from", "to"], @connection.primary_keys("travels")
  end

  def test_composite_primary_key_out_of_order
    assert_equal ["code", "region"], @connection.primary_keys("barcodes_reverse")
  end

  def test_assigning_a_composite_primary_key
    book = Cpk::Book.new
    book.id = [1, 2]
    book.save!

    assert_equal [1, 2], book.id
  ensure
    Cpk::Book.delete_all
  end

  def test_reading_composite_primary_key_after_partial_select_returns_nil
    book = Cpk::Book.select(:title).first

    assert_nil book.author_id
    assert_equal [nil, nil], book.id
  end

  def test_assigning_a_non_array_value_to_model_with_composite_primary_key_raises
    book = Cpk::Book.new

    error = assert_raises(TypeError) do
      book.id = 1
    end

    assert_equal("Expected value matching [\"author_id\", \"id\"], got 1.", error.message)
  end

  def test_id_was_composite
    book = cpk_books(:cpk_great_author_first_book)
    book_id = book.id

    assert_not_equal [42, 42], book_id

    book.id = [42, 42]

    assert_equal book_id, book.id_was
    assert_equal [42, 42], book.id
  end

  def test_id_predicate_composite
    book = cpk_books(:cpk_great_author_first_book)

    valid_id = [42, 42]

    invalid_ids = [
      [42, nil],
      [nil, 42],
      [nil, nil],
    ]

    invalid_ids.each do |invalid_id|
      book.id = valid_id

      assert_changes("book.id?", from: true, to: false) do
        book.id = invalid_id
      end
    end
  end

  def test_derives_composite_primary_key
    model = Class.new(ActiveRecord::Base) do
      def self.table_name
        "uber_barcodes"
      end
    end

    assert_equal ["region", "code"], model.primary_key
  end

  def test_collectly_dump_composite_primary_key
    schema = dump_table_schema "uber_barcodes"
    assert_match %r{create_table "uber_barcodes", primary_key: \["region", "code"\]}, schema
  end

  def test_dumping_composite_primary_key_out_of_order
    schema = dump_table_schema "barcodes_reverse"
    assert_match %r{create_table "barcodes_reverse", primary_key: \["code", "region"\]}, schema
  end

  def test_model_with_a_composite_primary_key
    assert_equal(["author_id", "id"], Cpk::Book.primary_key)
    assert_equal(["shop_id", "id"], Cpk::Order.primary_key)
  end

  def test_composite_primary_key_is_true_for_a_cpk_model
    assert_predicate Cpk::Book, :composite_primary_key?
  end

  def test_primary_key_values_present_for_a_composite_pk_model
    assert_predicate Cpk::Book.new(id: [1, 1]), :primary_key_values_present?

    assert_not_predicate Cpk::Book.new, :primary_key_values_present?
    assert_not_predicate Cpk::Book.new(author_id: 1), :primary_key_values_present?
    assert_not_predicate Cpk::Book.new(id: [nil, 1]), :primary_key_values_present?
    assert_not_predicate Cpk::Book.new(title: "Book A"), :primary_key_values_present?
    assert_not_predicate Cpk::Book.new(author_id: 1, title: "Book A"), :primary_key_values_present?
  end
end

class PrimaryKeyIntegerNilDefaultTest < ActiveRecord::TestCase
  skip_under_ractor_proxy

  include SchemaDumpingHelper

  def setup
    @connection = ActiveRecord::Base.lease_connection
  end

  def teardown
    @connection.drop_table :int_defaults, if_exists: true
  end

  def test_schema_dump_primary_key_integer_with_default_nil
    @connection.create_table(:int_defaults, id: :integer, default: nil, force: true)
    schema = dump_table_schema "int_defaults"
    assert_match %r{create_table "int_defaults", id: :integer, default: nil}, schema
  end

  def test_schema_dump_primary_key_bigint_with_default_nil
    @connection.create_table(:int_defaults, id: :bigint, default: nil, force: true)
    schema = dump_table_schema "int_defaults"
    assert_match %r{create_table "int_defaults", id: :bigint, default: nil}, schema
  end
end

class PrimaryKeyIntegerTest < ActiveRecord::TestCase
  if current_adapter?(:PostgreSQLAdapter, :Mysql2Adapter, :TrilogyAdapter)
    include SchemaDumpingHelper

    self.use_transactional_tests = false

    class Widget < ActiveRecord::Base
    end

    setup do
      @connection = ActiveRecord::Base.lease_connection
      @pk_type = current_adapter?(:PostgreSQLAdapter) ? :serial : :integer
    end

    teardown do
      @connection.drop_table :widgets, if_exists: true
    end

    test "primary key column type with serial/integer" do
      @connection.create_table(:widgets, id: @pk_type, force: true)
      column = @connection.columns(:widgets).find { |c| c.name == "id" }
      assert_equal :integer, column.type
      assert_not_predicate column, :bigint?
    end

    test "primary key with serial/integer are automatically numbered" do
      @connection.create_table(:widgets, id: @pk_type, force: true)
      widget = Widget.create!
      assert_not_nil widget.id
    end

    test "schema dump primary key with serial/integer" do
      @connection.create_table(:widgets, id: @pk_type, force: true)
      schema = dump_table_schema "widgets"
      assert_match %r{create_table "widgets", id: :#{@pk_type}, }, schema
    end

    if current_adapter?(:Mysql2Adapter, :TrilogyAdapter)
      test "primary key column type with options" do
        @connection.create_table(:widgets, id: :primary_key, limit: 4, unsigned: true, force: true)
        column = @connection.columns(:widgets).find { |c| c.name == "id" }
        assert_predicate column, :auto_increment?
        assert_equal :integer, column.type
        assert_not_predicate column, :bigint?
        assert_predicate column, :unsigned?

        schema = dump_table_schema "widgets"
        assert_match %r/create_table "widgets", id: { type: :integer, unsigned: true }/, schema
      end

      test "bigint primary key with unsigned" do
        @connection.create_table(:widgets, id: :bigint, unsigned: true, force: true)
        column = @connection.columns(:widgets).find { |c| c.name == "id" }
        assert_predicate column, :auto_increment?
        assert_equal :integer, column.type
        assert_predicate column, :bigint?
        assert_predicate column, :unsigned?

        schema = dump_table_schema "widgets"
        assert_match %r/create_table "widgets", id: { type: :bigint, unsigned: true }/, schema
      end
    end
  end
end
