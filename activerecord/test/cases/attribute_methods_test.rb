# frozen_string_literal: true

require "cases/helper"
require "models/minimalistic"
require "models/developer"
require "models/auto_id"
require "models/author"
require "models/boolean"
require "models/computer"
require "models/topic"
require "models/company"
require "models/category"
require "models/reply"
require "models/contact"
require "models/keyboard"
require "models/numeric_data"
require "models/cpk"
require "models/book_identifier"

class AttributeMethodsTest < ActiveRecord::TestCase
  include InTimeZone

  skip_under_ractor_proxy :"test_time_zone-aware_custom_attributes"

  class EpochTimestamp < ActiveRecord::Type::DateTime
    def deserialize(time_or_int)
      Time.at(time_or_int).utc if time_or_int
    end

    def serialize(time)
      time.to_i if time
    end
  end

  ActiveRecord::Type.register(:epoch_timestamp, EpochTimestamp)

  fixtures :topics, :developers, :companies, :computers, :book_identifiers

  def setup
    @old_matchers = ActiveRecord::Base.send(:attribute_method_patterns).dup
    @target = Class.new(ActiveRecord::Base)
    @target.table_name = "topics"
  end

  teardown do
    ActiveRecord::Base.attribute_method_patterns = @old_matchers
  end

  test "#id_value reader and writer are defined without alias resolution if id column exist" do
    new_topic_model = Class.new(ActiveRecord::Base) do
      self.table_name = "topics"
    end

    new_topic_model.define_attribute_methods
    assert_includes new_topic_model.attribute_names, "id"
    assert new_topic_model.method_defined?(:id_value)
    assert new_topic_model.method_defined?(:id_value=)
    assert_equal "id", new_topic_model.attribute_aliases["id_value"]
    assert_not new_topic_model.include?(ActiveRecord::AttributeMethods::AliasResolution)
  end

  test "#id_value alias is defined if id column exist for a CPK model" do
    new_book_model = Class.new(ActiveRecord::Base) do
      self.table_name = "cpk_books"
    end

    new_book_model.define_attribute_methods
    assert_includes new_book_model.attribute_aliases, "id_value"
    assert new_book_model.include?(ActiveRecord::AttributeMethods::AliasResolution)
  end

  test "#id_value alias is defined when the primary key becomes composite" do
    new_topic_model = Class.new(ActiveRecord::Base) do
      self.table_name = "topics"
    end

    new_topic_model.define_attribute_methods
    new_topic_model.primary_key = [:id, :title]

    new_topic_model.define_attribute_methods
    assert_includes new_topic_model.attribute_aliases, "id_value"
    assert_equal 1, new_topic_model.where(id_value: 1).count
  end

  test "#id_value alias does not accumulate duplicates when table_name is reassigned" do
    klass = Class.new(ActiveRecord::Base)

    klass.table_name = "cpk_books"
    klass.define_attribute_methods

    klass.table_name = "cpk_chapters"
    klass.define_attribute_methods

    klass.table_name = "cpk_books"
    klass.define_attribute_methods

    assert_equal ["id_value"], klass.send(:aliases_by_attribute_name)["id"]
  end

  test "#id_value alias is not defined if id_value column exist" do
    new_book_identifier_model = Class.new(ActiveRecord::Base) do
      self.table_name = "book_identifiers"
    end

    new_book_identifier_model.define_attribute_methods
    assert_includes new_book_identifier_model.attribute_names, "id"
    assert_includes new_book_identifier_model.attribute_names, "id_value"
    assert_empty new_book_identifier_model.attribute_aliases
  end

  test "aliasing `id` attribute allows reading the column value" do
    topic = Topic.create(id: 123_456, title: "title").becomes(TitlePrimaryKeyTopic)

    assert_equal(123_456, topic.id_value)
  end

  test "#id_value= writes the id column for a model without a composite primary key" do
    topic = Topic.new(title: "title")
    topic.id_value = 123_456
    topic.save!

    assert_equal 123_456, topic.id
    assert_equal "title", Topic.find(123_456).title
  end

  test "#id_value= writes the id column when the primary key is not id" do
    title_keyed_topic = Class.new(ActiveRecord::Base) do
      self.table_name = "topics"
      self.primary_key = :title
    end
    topic = title_keyed_topic.new(title: "title")
    topic.id_value = 123_456

    assert_equal 123_456, topic.id_value
    assert_equal "title", topic.id
  end

  test "where(id_value:) queries the id column for a model without a composite primary key" do
    assert_equal [topics(:second)], Topic.where(id_value: topics(:second).id).to_a
    assert_equal [topics(:second).id], Topic.where(id_value: topics(:second).id).pluck(:id_value)
  end

  test "aliasing `id` attribute allows reading the column value for a CPK model" do
    order = ::Cpk::Order.create(id: [1, 123_456])

    assert_not_nil(order.id_value)
    assert_equal(123_456, order.id_value)
  end

  test "#id_value alias returns the value in the id column, when id column exists" do
    topic = Topic.new
    assert_nil topic.id_value

    topic = Topic.find(1)
    assert_equal 1, topic.id_value
  end

  test "#id_value returns the value in the id_value column, when id_value column exists" do
    book_identifier = BookIdentifier.new
    assert_nil book_identifier.id_value

    book_identifier = BookIdentifier.find(1)
    assert_equal book_identifiers(:awdr_isbn13).id_value, book_identifier.id_value
  end

  test "#id_value alias is not defined if id column doesn't exist" do
    keyboard = Keyboard.create!

    assert_empty keyboard.attribute_aliases
  end

  test "#id_value alias returns id column only for composite primary key models" do
    order = ::Cpk::Order.create(id: [1, 2])

    assert_equal 2, order.id_value
  end

  test "attribute_for_inspect with a string" do
    t = topics(:first)
    t.title = "The First Topic Now Has A Title With\nNewlines And More Than 50 Characters"

    assert_equal '"The First Topic Now Has A Title With\nNewlines And ..."', t.attribute_for_inspect(:title)
    assert_equal '"The First Topic Now Has A Title With\nNewlines And ..."', t.attribute_for_inspect(:heading)
  end

  test "attribute_for_inspect with a date" do
    t = topics(:first)

    assert_equal %("#{t.written_on.to_fs(:inspect)}"), t.attribute_for_inspect(:written_on)
  end

  test "attribute_for_inspect with an array" do
    t = topics(:first)
    t.content = ["some_value"]
    assert_match %r(\["some_value"\]), t.attribute_for_inspect(:content)
  end

  test "attribute_for_inspect with a long array" do
    t = topics(:first)
    t.content = (1..11).to_a

    assert_equal "[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11]", t.attribute_for_inspect(:content)
  end

  test "attribute_for_inspect with a non-primary key id attribute" do
    t = topics(:first).becomes(TitlePrimaryKeyTopic)
    t.title = "The First Topic Now Has A Title With\nNewlines And More Than 50 Characters"

    assert_equal "1", t.attribute_for_inspect(:id)
  end

  test "attribute_present" do
    t = Topic.new
    t.title = "hello there!"
    t.written_on = Time.now
    t.author_name = ""
    assert t.attribute_present?("title")
    assert t.attribute_present?("heading")
    assert t.attribute_present?("written_on")
    assert_not t.attribute_present?("content")
    assert_not t.attribute_present?("author_name")
  end

  test "query_attribute accepts the attribute name as a string or a symbol" do
    topic = Topic.new(title: "hello there!", author_name: nil)

    assert_true topic.query_attribute(:title)
    assert_true topic.query_attribute("title")
    assert_false topic.query_attribute(:author_name)
    assert_false topic.query_attribute("author_name")
  end

  test "attribute_present with booleans" do
    b1 = Boolean.new
    b1.value = false
    assert b1.attribute_present?(:value)

    b2 = Boolean.new
    b2.value = true
    assert b2.attribute_present?(:value)

    b3 = Boolean.new
    assert_not b3.attribute_present?(:value)

    b4 = Boolean.new
    b4.value = false
    b4.save!
    assert Boolean.find(b4.id).attribute_present?(:value)
  end

  test "caching a nil primary key" do
    klass = Class.new(Minimalistic)
    klass.primary_key # warm once

    assert_not_called(klass, :reset_primary_key) do
      klass.primary_key
    end
  end

  test "attribute keys on a new instance" do
    t = Topic.new
    assert_nil t.title, "The topics table has a title column, so it should be nil"
    assert_raise(NoMethodError) { t.title2 }
  end

  test "boolean attributes" do
    assert_not_predicate Topic.find(1), :approved?
    assert_predicate Topic.find(2), :approved?
  end

  test "set attributes" do
    topic = Topic.find(1)
    topic.attributes = { title: "Budget", author_name: "Jason" }
    topic.save
    assert_equal("Budget", topic.title)
    assert_equal("Jason", topic.author_name)
    assert_equal(topics(:first).author_email_address, Topic.find(1).author_email_address)
  end

  test "set attributes without a hash" do
    topic = Topic.new
    assert_raise(ArgumentError) { topic.attributes = "" }
  end

  test "integers as nil" do
    test = AutoId.create(value: "")
    assert_nil AutoId.find(test.id).value
  end

  test "set attributes with a block" do
    topic = Topic.new do |t|
      t.title       = "Budget"
      t.author_name = "Jason"
    end

    assert_equal("Budget", topic.title)
    assert_equal("Jason", topic.author_name)
  end

  test "respond_to?" do
    topic = Topic.find(1)
    assert_respond_to topic, "title"
    assert_respond_to topic, "title?"
    assert_respond_to topic, "title="
    assert_respond_to topic, :title
    assert_respond_to topic, :title?
    assert_respond_to topic, :title=
    assert_respond_to topic, "author_name"
    assert_respond_to topic, "attribute_names"
    assert_not_respond_to topic, "nothingness"
    assert_not_respond_to topic, :nothingness
  end

  test "respond_to? with a custom primary key" do
    keyboard = Keyboard.create
    assert_not_nil keyboard.key_number
    assert_equal keyboard.key_number, keyboard.id
    assert_respond_to keyboard, "key_number"
    assert_respond_to keyboard, "id"
  end

  test "id_before_type_cast with a custom primary key" do
    keyboard = Keyboard.create
    keyboard.key_number = "10"
    assert_equal "10", keyboard.id_before_type_cast
    assert_nil keyboard.read_attribute_before_type_cast("id")
    assert_equal "10", keyboard.read_attribute_before_type_cast("key_number")
    assert_equal "10", keyboard.read_attribute_before_type_cast(:key_number)
  end

  # IRB inspects the return value of MyModel.allocate.
  test "allocated objects can be inspected" do
    topic = Topic.allocate
    assert_equal "#<Topic not initialized>", topic.inspect
  end

  test "array content" do
    content = %w( one two three )
    topic = Topic.new
    topic.content = content
    topic.save

    assert_equal content, Topic.find(topic.id).content
  end

  test "read attributes_before_type_cast" do
    category = Category.new(name: "Test category", type: nil)
    category_attrs = { "name" => "Test category", "id" => nil, "type" => nil, "categorizations_count" => nil }
    assert_equal category_attrs, category.attributes_before_type_cast
  end

  if current_adapter?(:Mysql2Adapter, :TrilogyAdapter)
    test "read attributes_before_type_cast on a boolean" do
      bool = Boolean.create!("value" => false)
      assert_equal 0, bool.reload.attributes_before_type_cast["value"]
    end
  end

  test "read attributes_before_type_cast on a datetime" do
    in_time_zone "Pacific Time (US & Canada)" do
      record = @target.new

      record.written_on = "345643456"
      assert_equal "345643456", record.written_on_before_type_cast
      assert_nil record.written_on

      record.written_on = "2009-10-11 12:13:14"
      assert_equal "2009-10-11 12:13:14", record.written_on_before_type_cast
      assert_equal Time.zone.parse("2009-10-11 12:13:14"), record.written_on
      assert_equal ActiveSupport::TimeZone["Pacific Time (US & Canada)"], record.written_on.time_zone
    end
  end

  test "read_attribute_for_database" do
    topic = Topic.new(content: ["ok"])
    assert_equal "---\n- ok\n", topic.read_attribute_for_database("content")
  end

  test "read_attribute_for_database with aliased attribute" do
    topic = Topic.new(title: "Hello")
    assert_equal "Hello", topic.read_attribute_for_database(:heading)
  end

  test "attributes_for_database" do
    topic = Topic.new
    topic.content = { "one" => 1, "two" => 2 }

    db_attributes = Topic.instantiate(topic.attributes_for_database).attributes
    assert_equal topic.attributes, db_attributes
  end

  test "attributes_for_database follows column order for attributes assigned on a new record" do
    topic = Topic.new(content: "content", title: "title", author_name: "David")

    assert_equal Topic.column_names, topic.attributes_for_database.keys
    assert_equal Topic.column_names, topic.attributes_before_type_cast.keys
    assert_equal Topic.column_names, Topic.instantiate(topic.attributes_for_database).attributes.keys
  end

  test "attributes_for_database serializes the attributes the record had when it was called" do
    topic = Topic.new(title: "title", author_name: "David")
    title = Object.new
    title.define_singleton_method(:to_s) { topic.author_name = "Mary"; "title" }
    topic.title = title

    assert_equal "David", topic.attributes_for_database["author_name"]
    assert_equal "Mary", topic.author_name
  end

  test "attributes_before_type_cast returns the attributes the record had when it was called" do
    topic = nil
    klass = Class.new(Topic) do
      attribute :title, default: -> { topic.author_name = "Mary"; "title" }
    end
    topic = klass.new(author_name: "David")

    assert_equal "David", topic.attributes_before_type_cast["author_name"]
    assert_equal "Mary", topic.author_name
  end

  test "read attributes after type cast on a date" do
    tz = "Pacific Time (US & Canada)"

    in_time_zone tz do
      record = @target.new

      date_string = "2011-03-24"
      time        = Time.zone.parse date_string

      record.written_on = date_string
      assert_equal date_string, record.written_on_before_type_cast
      assert_equal time, record.written_on
      assert_equal ActiveSupport::TimeZone[tz], record.written_on.time_zone

      record.save
      record.reload

      assert_equal time, record.written_on
    end
  end

  test "hash content" do
    topic = Topic.new
    topic.content = { "one" => 1, "two" => 2 }
    topic.save

    assert_equal 2, Topic.find(topic.id).content["two"]

    topic.content_will_change!
    topic.content["three"] = 3
    topic.save

    assert_equal 3, Topic.find(topic.id).content["three"]
  end

  test "update array content" do
    topic = Topic.new
    topic.content = %w( one two three )

    topic.content.push "four"
    assert_equal(%w( one two three four ), topic.content)

    topic.save

    topic = Topic.find(topic.id)
    topic.content << "five"
    assert_equal(%w( one two three four five ), topic.content)
  end

  test "case-sensitive attributes hash" do
    expected = ["created_at", "developer", "extendedWarranty", "id", "system", "timezone", "updated_at"]
    assert_equal expected, Computer.first.attributes.keys.sort
  end

  test "attributes without primary key" do
    klass = Class.new(ActiveRecord::Base) do
      self.table_name = "developers_projects"
    end

    assert_equal klass.column_names, klass.new.attributes.keys
    assert_not klass.new.has_attribute?("id")
  end

  test "hashes are not mangled" do
    new_topic = { "title" => "New Topic", "content" => { "key" => "First value" } }
    new_topic_values = { "title" => "AnotherTopic", "content" => { "key" => "Second value" } }

    topic = Topic.new(new_topic)
    assert_equal new_topic["title"], topic.title
    assert_equal new_topic["content"], topic.content

    topic.attributes = new_topic_values
    assert_equal new_topic_values["title"], topic.title
    assert_equal new_topic_values["content"], topic.content
  end

  test "create through factory" do
    topic = Topic.create(title: "New Topic")
    topicReloaded = Topic.find(topic.id)
    assert_equal(topic, topicReloaded)
  end

  test "write_attribute" do
    topic = Topic.new
    topic.write_attribute :title, "Still another topic"
    assert_equal "Still another topic", topic.title

    topic[:title] = "Still another topic: part 2"
    assert_equal "Still another topic: part 2", topic.title

    topic.write_attribute "title", "Still another topic: part 3"
    assert_equal "Still another topic: part 3", topic.title

    topic["title"] = "Still another topic: part 4"
    assert_equal "Still another topic: part 4", topic.title
  end

  test "write_attribute can write aliased attributes as well" do
    topic = Topic.new(title: "Don't change the topic")
    topic.write_attribute :heading, "New topic"

    assert_equal "New topic", topic.title
  end

  test "write_attribute raises ActiveModel::MissingAttributeError when the attribute does not exist" do
    topic = Topic.first
    assert_raises(ActiveModel::MissingAttributeError) { topic.update_columns(no_column_exists: "Hello!") }
    assert_raises(ActiveModel::UnknownAttributeError) { topic.update(no_column_exists: "Hello!") }
    assert_raises(ActiveModel::MissingAttributeError) { topic[:no_column_exists] = "Hello!" }
  end

  test "write_attribute does not raise when the attribute isn't selected" do
    topic = Topic.select(:id).first
    assert_nothing_raised { topic[:title] = "Hello!" }
  end

  test "write_attribute allows writing to aliased attributes" do
    topic = Topic.first
    assert_nothing_raised { topic.update_columns(heading: "Hello!") }
    assert_nothing_raised { topic.update(heading: "Hello!") }
  end

  test "read_attribute" do
    topic = Topic.new
    topic.title = "Don't change the topic"
    assert_equal "Don't change the topic", topic.read_attribute("title")
    assert_equal "Don't change the topic", topic["title"]

    assert_equal "Don't change the topic", topic.read_attribute(:title)
    assert_equal "Don't change the topic", topic[:title]
  end

  test "read_attribute can read aliased attributes as well" do
    topic = Topic.new(title: "Don't change the topic")

    assert_equal "Don't change the topic", topic.read_attribute("heading")
    assert_equal "Don't change the topic", topic["heading"]

    assert_equal "Don't change the topic", topic.read_attribute(:heading)
    assert_equal "Don't change the topic", topic[:heading]
  end

  test "read_attribute raises ActiveModel::MissingAttributeError when the attribute isn't selected" do
    computer = Computer.select(:id, :extendedWarranty).first
    assert_raises(ActiveModel::MissingAttributeError, match: /attribute 'developer' for Computer/) do
      computer[:developer]
    end
    assert_raises(ActiveModel::MissingAttributeError, match: /attribute 'system' for Computer/) do
      computer.system
    end
    assert_nothing_raised { computer[:extendedWarranty] }
    assert_nothing_raised { computer[:no_column_exists] }
  end

  test "generated reader raises from the caller when the attribute isn't selected" do
    topic = Topic.select(:id).first

    line = __LINE__ + 2
    error = assert_raises(ActiveModel::MissingAttributeError, match: "missing attribute 'title' for Topic") do
      topic.title
    end

    assert_includes error.backtrace.find { |frame| frame.start_with?(__FILE__) }, "#{__FILE__}:#{line}:in"
  end

  test "generated reader preserves a missing attribute error raised by the type" do
    type = Class.new(ActiveRecord::Type::String) do
      def deserialize(value)
        raise ActiveModel::MissingAttributeError, "raised by the type" unless value.nil?
        super
      end
    end.new

    model = Class.new(ActiveRecord::Base) do
      self.table_name = "topics"
      attribute :title, type
    end

    record = model.instantiate("title" => "Hello")
    error = assert_raises(ActiveModel::MissingAttributeError) { record.title }
    assert_equal "raised by the type", error.message
  end

  test "read_attr reads attributes and aliased attributes by String name" do
    topic = Topic.new(title: "Don't change the topic")

    assert_equal "Don't change the topic", topic.read_attr("title")
    assert_equal "Don't change the topic", topic.read_attr("heading")
    assert_nil topic.read_attr("no_column_exists")
  end

  test "read_attr returns nil when the attribute isn't selected" do
    computer = Computer.select(:id, :extendedWarranty).first

    assert_nil computer.read_attr("developer")
    assert_equal computer.extendedWarranty, computer.read_attr("extendedWarranty")
  end

  test "internal readers preserve a missing attribute error raised by the type" do
    type = Class.new(ActiveRecord::Type::String) do
      def deserialize(value)
        raise ActiveModel::MissingAttributeError, "raised by the type" unless value.nil?
        super
      end
    end.new

    model = Class.new(ActiveRecord::Base) do
      self.table_name = "topics"
      attribute :title, type
      alias_attribute :heading, :title
    end

    record = model.instantiate("title" => "Hello")
    assert_raises(ActiveModel::MissingAttributeError, match: "raised by the type") { record.read_attr("title") }
    assert_raises(ActiveModel::MissingAttributeError, match: "raised by the type") { record.read_attr("heading") }
    assert_raises(ActiveModel::MissingAttributeError, match: "raised by the type") { record._read_attribute("title") }
  end

  test "read_attribute when false" do
    topic = topics(:first)
    topic.approved = false
    assert_not topic.approved?, "approved should be false"
    topic.approved = "false"
    assert_not topic.approved?, "approved should be false"
  end

  test "read_attribute when true" do
    topic = topics(:first)
    topic.approved = true
    assert_predicate topic, :approved?, "approved should be true"
    topic.approved = "true"
    assert_predicate topic, :approved?, "approved should be true"
  end

  test "boolean attributes writing and reading" do
    topic = Topic.new
    topic.approved = "false"
    assert_not topic.approved?, "approved should be false"

    topic.approved = "false"
    assert_not topic.approved?, "approved should be false"

    topic.approved = "true"
    assert_predicate topic, :approved?, "approved should be true"

    topic.approved = "true"
    assert_predicate topic, :approved?, "approved should be true"
  end

  test "overridden write_attribute" do
    topic = Topic.new
    def topic.write_attribute(attr_name, value)
      super(attr_name, value.downcase)
    end

    topic.write_attribute :title, "Yet another topic"
    assert_equal "yet another topic", topic.title

    topic[:title] = "Yet another topic: part 2"
    assert_equal "yet another topic: part 2", topic.title

    topic.write_attribute "title", "Yet another topic: part 3"
    assert_equal "yet another topic: part 3", topic.title

    topic["title"] = "Yet another topic: part 4"
    assert_equal "yet another topic: part 4", topic.title
  end

  test "overridden read_attribute" do
    topic = Topic.new
    topic.title = "Stop changing the topic"
    def topic.read_attribute(attr_name)
      super(attr_name).upcase
    end

    assert_equal "STOP CHANGING THE TOPIC", topic.read_attribute("title")
    assert_equal "STOP CHANGING THE TOPIC", topic["title"]

    assert_equal "STOP CHANGING THE TOPIC", topic.read_attribute(:title)
    assert_equal "STOP CHANGING THE TOPIC", topic[:title]
  end

  test "read overridden attribute" do
    topic = Topic.new(title: "a")
    def topic.title() "b" end
    assert_equal "a", topic[:title]
  end

  test "read overridden attribute with predicate respects override" do
    topic = Topic.new

    topic.approved = true

    def topic.approved; false; end

    assert_not topic.approved?, "overridden approved should be false"
  end

  test "string attribute predicate" do
    [nil, "", " "].each do |value|
      assert_false Topic.new(author_name: value).author_name?
    end

    assert_true Topic.new(author_name: "Name").author_name?

    ActiveModel::Type::Boolean::FALSE_VALUES.each do |value|
      assert_predicate Topic.new(author_name: value), :author_name?
    end
  end

  test "number attribute predicate" do
    [nil, 0, "0"].each do |value|
      assert_false Developer.new(salary: value).salary?
    end

    assert_true Developer.new(salary: 1).salary?
    assert_true Developer.new(salary: "1").salary?
  end

  test "boolean attribute predicate" do
    [nil, "", false, "false", "f", 0].each do |value|
      assert_false Topic.new(approved: value).approved?
    end

    [true, "true", "1", 1].each do |value|
      assert_true Topic.new(approved: value).approved?
    end
  end

  test "user-defined text attribute predicate" do
    klass = Class.new(ActiveRecord::Base) do
      self.table_name = Topic.table_name

      attribute :user_defined_text, :text
    end

    topic = klass.new(user_defined_text: "text")
    assert_predicate topic, :user_defined_text?

    ActiveModel::Type::Boolean::FALSE_VALUES.each do |value|
      topic = klass.new(user_defined_text: value)
      assert_predicate topic, :user_defined_text?
    end
  end

  test "user-defined date attribute predicate" do
    klass = Class.new(ActiveRecord::Base) do
      self.table_name = Topic.table_name

      attribute :user_defined_date, :date
    end

    topic = klass.new(user_defined_date: Date.current)
    assert_predicate topic, :user_defined_date?
  end

  test "user-defined datetime attribute predicate" do
    klass = Class.new(ActiveRecord::Base) do
      self.table_name = Topic.table_name

      attribute :user_defined_datetime, :datetime
    end

    topic = klass.new(user_defined_datetime: Time.current)
    assert_predicate topic, :user_defined_datetime?
  end

  test "user-defined time attribute predicate" do
    klass = Class.new(ActiveRecord::Base) do
      self.table_name = Topic.table_name

      attribute :user_defined_time, :time
    end

    topic = klass.new(user_defined_time: Time.current)
    assert_predicate topic, :user_defined_time?
  end

  test "user-defined JSON attribute predicate" do
    klass = Class.new(ActiveRecord::Base) do
      self.table_name = Topic.table_name

      attribute :user_defined_json, :json
    end

    topic = klass.new(user_defined_json: { key: "value" })
    assert_predicate topic, :user_defined_json?

    topic = klass.new(user_defined_json: {})
    assert_not_predicate topic, :user_defined_json?
  end

  test "custom field attribute predicate" do
    object = Company.find_by_sql(<<~SQL).first
      SELECT c1.*, c2.type as string_value, c2.rating as int_value
        FROM companies c1, companies c2
       WHERE c1.firm_id = c2.id
         AND c1.id = 2
    SQL

    assert_equal "Firm", object.string_value
    assert_predicate object, :string_value?

    object.string_value = "  "
    assert_not_predicate object, :string_value?

    assert_equal 1, object.int_value.to_i
    assert_predicate object, :int_value?

    object.int_value = "0"
    assert_not_predicate object, :int_value?
  end

  test "non-attribute read and write" do
    topic = Topic.new
    assert_not_respond_to topic, "mumbo"
    assert_raise(NoMethodError) { topic.mumbo }
    assert_raise(NoMethodError) { topic.mumbo = 5 }
  end

  test "undeclared attribute method does not affect respond_to? and method_missing" do
    topic = @target.new(title: "Budget")
    assert_respond_to topic, "title"
    assert_equal "Budget", topic.title
    assert_not_respond_to topic, "title_hello_world"
    assert_raise(NoMethodError) { topic.title_hello_world }
  end

  test "declared prefixed attribute method affects respond_to? and method_missing" do
    topic = @target.new(title: "Budget")
    %w(default_ title_).each do |prefix|
      @target.class_eval "def #{prefix}attribute(*args) args end"
      @target.attribute_method_prefix prefix

      meth = "#{prefix}title"
      assert_respond_to topic, meth
      assert_equal ["title"], topic.public_send(meth)
      assert_equal ["title", "a"], topic.public_send(meth, "a")
      assert_equal ["title", 1, 2, 3], topic.public_send(meth, 1, 2, 3)
    end
  end

  test "declared suffixed attribute method affects respond_to? and method_missing" do
    %w(_default _title_default _it! _candidate= able?).each do |suffix|
      @target.class_eval "def attribute#{suffix}(*args) args end"
      @target.attribute_method_suffix suffix
      topic = @target.new(title: "Budget")

      meth = "title#{suffix}"
      assert_respond_to topic, meth
      assert_equal ["title"], topic.public_send(meth)
      assert_equal ["title", "a"], topic.public_send(meth, "a")
      assert_equal ["title", 1, 2, 3], topic.public_send(meth, 1, 2, 3)
    end
  end

  test "declared affixed attribute method affects respond_to? and method_missing" do
    [["mark_", "_for_update"], ["reset_", "!"], ["default_", "_value?"]].each do |prefix, suffix|
      @target.class_eval "def #{prefix}attribute#{suffix}(*args) args end"
      @target.attribute_method_affix(prefix: prefix, suffix: suffix)
      topic = @target.new(title: "Budget")

      meth = "#{prefix}title#{suffix}"
      assert_respond_to topic, meth
      assert_equal ["title"], topic.public_send(meth)
      assert_equal ["title", "a"], topic.public_send(meth, "a")
      assert_equal ["title", 1, 2, 3], topic.public_send(meth, 1, 2, 3)
    end
  end

  test "should unserialize attributes for frozen records" do
    myobj = { "value1" => "value2" }
    topic = Topic.create(content: myobj)
    topic.freeze
    assert_equal myobj, topic.content
  end

  test "typecast attribute from select to false" do
    Topic.create(title: "Budget")
    topic = Topic.all.merge!(select: "topics.*, 1=2 as is_test").first
    assert_not_predicate topic, :is_test?
  end

  test "typecast attribute from select to true" do
    Topic.create(title: "Budget")
    topic = Topic.all.merge!(select: "topics.*, 2=2 as is_test").first
    assert_predicate topic, :is_test?
  end

  test "raises ActiveRecord::DangerousAttributeError when defining an AR method or dangerous Object method in a model" do
    %w(save create_or_update hash dup frozen?).each do |method|
      klass = Class.new(ActiveRecord::Base)
      klass.class_eval "def #{method}() 'defined #{method}' end"
      assert_raise ActiveRecord::DangerousAttributeError do
        klass.instance_method_already_implemented?(method)
      end
    end
  end

  test "converted values are returned after assignment" do
    developer = Developer.new(name: 1337, salary: "50000")

    assert_equal "50000", developer.salary_before_type_cast
    assert_equal 1337, developer.name_before_type_cast

    assert_equal 50000, developer.salary
    assert_equal "1337", developer.name

    developer.save!

    assert_equal 50000, developer.salary
    assert_equal "1337", developer.name
  end

  test "write nil to time attribute" do
    in_time_zone "Pacific Time (US & Canada)" do
      record = @target.new
      record.written_on = nil
      assert_nil record.written_on
    end
  end

  test "write time to date attribute" do
    in_time_zone "Pacific Time (US & Canada)" do
      record = @target.new
      record.last_read = Time.utc(2010, 1, 1, 10)
      assert_equal Date.civil(2010, 1, 1), record.last_read
    end
  end

  test "time attributes are retrieved in the current time zone" do
    in_time_zone "Pacific Time (US & Canada)" do
      utc_time = Time.utc(2008, 1, 1)
      record   = @target.new
      record[:written_on] = utc_time
      assert_equal utc_time, record.written_on # record.written on is equal to (i.e., simultaneous with) utc_time
      assert_kind_of ActiveSupport::TimeWithZone, record.written_on # but is a TimeWithZone
      assert_equal ActiveSupport::TimeZone["Pacific Time (US & Canada)"], record.written_on.time_zone # and is in the current Time.zone
      assert_equal Time.utc(2007, 12, 31, 16), record.written_on.time # and represents time values adjusted accordingly
    end
  end

  test "setting a time zone-aware attribute to UTC" do
    in_time_zone "Pacific Time (US & Canada)" do
      utc_time = Time.utc(2008, 1, 1)
      record   = @target.new
      record.written_on = utc_time
      assert_equal utc_time, record.written_on
      assert_equal ActiveSupport::TimeZone["Pacific Time (US & Canada)"], record.written_on.time_zone
      assert_equal Time.utc(2007, 12, 31, 16), record.written_on.time
    end
  end

  test "setting time zone-aware attribute in other time zone" do
    utc_time = Time.utc(2008, 1, 1)
    cst_time = utc_time.in_time_zone("Central Time (US & Canada)")
    in_time_zone "Pacific Time (US & Canada)" do
      record = @target.new
      record.written_on = cst_time
      assert_equal utc_time, record.written_on
      assert_equal ActiveSupport::TimeZone["Pacific Time (US & Canada)"], record.written_on.time_zone
      assert_equal Time.utc(2007, 12, 31, 16), record.written_on.time
    end
  end

  test "setting time zone-aware read attribute" do
    utc_time = Time.utc(2008, 1, 1)
    cst_time = utc_time.in_time_zone("Central Time (US & Canada)")
    in_time_zone "Pacific Time (US & Canada)" do
      record = @target.create(written_on: cst_time).reload
      assert_equal utc_time, record[:written_on]
      assert_equal ActiveSupport::TimeZone["Pacific Time (US & Canada)"], record[:written_on].time_zone
      assert_equal Time.utc(2007, 12, 31, 16), record[:written_on].time
    end
  end

  test "setting time zone-aware attribute with a string" do
    utc_time = Time.utc(2008, 1, 1)
    (-11..13).each do |timezone_offset|
      time_string = utc_time.in_time_zone(timezone_offset).to_s
      in_time_zone "Pacific Time (US & Canada)" do
        record = @target.new
        record.written_on = time_string
        assert_equal Time.zone.parse(time_string), record.written_on
        assert_equal ActiveSupport::TimeZone["Pacific Time (US & Canada)"], record.written_on.time_zone
        assert_equal Time.utc(2007, 12, 31, 16), record.written_on.time
      end
    end
  end

  test "time zone-aware attribute saved" do
    in_time_zone 1 do
      record = @target.create(written_on: "2012-02-20 10:00")

      record.written_on = "2012-02-20 09:00"
      record.save
      assert_equal Time.zone.local(2012, 02, 20, 9), record.reload.written_on
    end
  end

  test "setting a time zone-aware attribute to a blank string returns nil" do
    in_time_zone "Pacific Time (US & Canada)" do
      record = @target.new
      record.written_on = " "
      assert_nil record.written_on
      assert_nil record[:written_on]
    end
  end

  test "setting a time zone-aware attribute interprets time zone-unaware string in time zone" do
    time_string = "Tue Jan 01 00:00:00 2008"
    (-11..13).each do |timezone_offset|
      in_time_zone timezone_offset do
        record = @target.new
        record.written_on = time_string
        assert_equal Time.zone.parse(time_string), record.written_on
        assert_equal ActiveSupport::TimeZone[timezone_offset], record.written_on.time_zone
        assert_equal Time.utc(2008, 1, 1), record.written_on.time
      end
    end
  end

  test "setting a time zone-aware datetime in the current time zone" do
    utc_time = Time.utc(2008, 1, 1)
    in_time_zone "Pacific Time (US & Canada)" do
      record = @target.new
      record.written_on = utc_time.in_time_zone
      assert_equal utc_time, record.written_on
      assert_equal ActiveSupport::TimeZone["Pacific Time (US & Canada)"], record.written_on.time_zone
      assert_equal Time.utc(2007, 12, 31, 16), record.written_on.time
    end
  end

  test "YAML dumping a record with time zone-aware attribute" do
    in_time_zone "Pacific Time (US & Canada)" do
      record = Topic.new(id: 1)
      record.written_on = "Jan 01 00:00:00 2014"
      payload = YAML.dump(record)
      assert_equal record, YAML.unsafe_load(payload)
    end
  ensure
    # NOTE: Reset column info because global topics
    # don't have tz-aware attributes by default.
    Topic.reset_column_information
  end

  test "setting a time zone-aware time in the current time zone" do
    in_time_zone "Pacific Time (US & Canada)" do
      record = @target.new
      time_string = "10:00:00"
      expected_time = Time.zone.parse("2000-01-01 #{time_string}")

      record.bonus_time = time_string
      assert_equal expected_time, record.bonus_time
      assert_equal ActiveSupport::TimeZone["Pacific Time (US & Canada)"], record.bonus_time.time_zone

      record.bonus_time = ""
      assert_nil record.bonus_time
    end
  end

  test "setting a time zone-aware time with DST" do
    in_time_zone "Pacific Time (US & Canada)" do
      current_time = Time.zone.local(2014, 06, 15, 10)
      record = @target.new(bonus_time: current_time)
      time_before_save = record.bonus_time

      record.save
      record.reload

      assert_equal time_before_save, record.bonus_time
      assert_equal ActiveSupport::TimeZone["Pacific Time (US & Canada)"], record.bonus_time.time_zone
    end
  end

  test "setting invalid string to a zone-aware time attribute" do
    in_time_zone "Pacific Time (US & Canada)" do
      record = @target.new
      time_string = "ABC"

      record.bonus_time = time_string
      assert_nil record.bonus_time
    end
  end

  test "removing time zone-aware types" do
    with_time_zone_aware_types(:datetime) do
      in_time_zone "Pacific Time (US & Canada)" do
        record = @target.new(bonus_time: "10:00:00")
        expected_time = Time.utc(2000, 01, 01, 10)

        assert_equal expected_time, record.bonus_time
        assert_predicate record.bonus_time, :utc?
      end
    end
  end

  test "time zone-aware attributes do not recurse infinitely on invalid values" do
    model = new_topic_like_ar_class { }

    type = model.type_for_attribute(:bonus_time)
    assert_kind_of ActiveRecord::Type::Time, type

    invalid_time = []
    record = model.new(bonus_time: invalid_time)
    assert_equal invalid_time, record.bonus_time

    invalid_time = Time.current.utc.to_i
    record = model.new(bonus_time: invalid_time)
    assert_equal invalid_time, record.bonus_time

    in_time_zone "Pacific Time (US & Canada)" do
      model = new_topic_like_ar_class { }

      type = model.type_for_attribute(:bonus_time)
      assert_kind_of ActiveRecord::AttributeMethods::TimeZoneConversion::TimeZoneConverter, type

      invalid_time = []
      record = model.new(bonus_time: invalid_time)
      assert_equal invalid_time, record.bonus_time

      invalid_time = Time.current.utc.to_i
      record = model.new(bonus_time: invalid_time)
      assert_equal invalid_time, record.bonus_time
    end
  end

  test "time zone-aware custom attributes" do
    timestamp = Time.current.utc.to_i

    model = Class.new(ActiveRecord::Base)
    model.table_name = "minimalistics"

    model.attribute :expires_at, :epoch_timestamp

    type = model.type_for_attribute(:expires_at)
    assert_kind_of EpochTimestamp, type

    record_1 = model.create!(expires_at: timestamp)
    assert_equal timestamp, record_1.expires_at.to_i

    model.insert!({ expires_at: timestamp })
    record_2 = model.last
    assert_not_equal record_1, record_2
    assert_equal timestamp, record_2.expires_at.to_i

    in_time_zone "Pacific Time (US & Canada)" do
      model.attribute :expires_at, :epoch_timestamp

      type = model.type_for_attribute(:expires_at)
      assert_kind_of ActiveRecord::AttributeMethods::TimeZoneConversion::TimeZoneConverter, type

      record_1 = model.create!(expires_at: timestamp)
      assert_equal timestamp, record_1.expires_at.to_i

      model.insert!({ expires_at: timestamp })
      record_2 = model.last
      assert_not_equal record_1, record_2
      assert_equal timestamp, record_2.expires_at.to_i
    end
  end

  test "setting a time_zone_conversion_for_attributes should write the value on a class variable" do
    Topic.skip_time_zone_conversion_for_attributes = [:field_a]
    Minimalistic.skip_time_zone_conversion_for_attributes = [:field_b]

    assert_equal [:field_a], Topic.skip_time_zone_conversion_for_attributes
    assert_equal [:field_b], Minimalistic.skip_time_zone_conversion_for_attributes
  end

  test "attribute readers respect access control" do
    privatize("title")

    topic = @target.new(title: "The pros and cons of programming naked.")
    assert_not_respond_to topic, :title
    exception = assert_raise(NoMethodError) { topic.title }
    assert_includes exception.message, "private method"
    assert_equal "I'm private", topic.send(:title)
  end

  test "attribute writers respect access control" do
    privatize("title=(value)")

    topic = @target.new
    assert_not_respond_to topic, :title=
    exception = assert_raise(NoMethodError) { topic.title = "Pants" }
    assert_includes exception.message, "private method"
    topic.send(:title=, "Very large pants")
  end

  test "attribute predicates respect access control" do
    privatize("title?")

    topic = @target.new(title: "Isaac Newton's pants")
    assert_not_respond_to topic, :title?
    exception = assert_raise(NoMethodError) { topic.title? }
    assert_includes exception.message, "private method"
    assert topic.send(:title?)
  end

  test "bulk updates respect access control" do
    privatize("title=(value)")

    assert_raise(ActiveRecord::UnknownAttributeError) { @target.new(title: "Rants about pants") }
    assert_raise(ActiveRecord::UnknownAttributeError) { @target.new.attributes = { title: "Ants in pants" } }
  end

  test "bulk update raises ActiveRecord::UnknownAttributeError" do
    error = assert_raises(ActiveRecord::UnknownAttributeError) {
      Topic.new(hello: "world")
    }
    assert_instance_of Topic, error.record
    assert_equal "hello", error.attribute
    assert_match "unknown attribute 'hello' for Topic.", error.message
  end

  test "method overrides in multi-level subclasses" do
    klass = Class.new(Developer) do
      def name
        "dev:#{read_attribute(:name)}"
      end
    end

    2.times { klass = Class.new(klass) }
    dev = klass.new(name: "arthurnn")
    dev.save!
    assert_equal "dev:arthurnn", dev.reload.name
  end

  test "global methods are overwritten" do
    klass = Class.new(ActiveRecord::Base) do
      self.table_name = "computers"
    end

    assert_not klass.instance_method_already_implemented?(:system)
    computer = klass.new
    assert_nil computer.system
  end

  test "global methods are overwritten when subclassing" do
    klass = Class.new(ActiveRecord::Base) do
      self.abstract_class = true
    end

    subklass = Class.new(klass) do
      self.table_name = "computers"
    end

    assert_not klass.instance_method_already_implemented?(:system)
    assert_not subklass.instance_method_already_implemented?(:system)
    computer = subklass.new
    assert_nil computer.system
  end

  test "instance methods should be defined on the base class" do
    subklass = Class.new(Topic)

    Topic.define_attribute_methods

    instance = subklass.new
    instance.id = 5
    assert_equal 5, instance.id
    assert subklass.method_defined?(:id), "subklass is missing id method"

    Topic.undefine_attribute_methods

    assert_equal 5, instance.id
    assert subklass.method_defined?(:id), "subklass is missing id method"
  end

  test "#undefine_attribute_methods undefines alias attribute methods" do
    topic_class = Class.new(ActiveRecord::Base) do
      self.table_name = "topics"

      alias_attribute :subject_to_be_undefined, :title
    end

    topic = topic_class.new(title: "New topic")
    assert_equal("New topic", topic.subject_to_be_undefined)
    topic_class.undefine_attribute_methods

    assert_raises(NoMethodError, match: /undefined method [`']subject_to_be_undefined'/) do
      topic.subject_to_be_undefined
    end
  end

  test "#define_attribute_methods brings back undefined aliases" do
    topic_class = Class.new(ActiveRecord::Base) do
      self.table_name = "topics"

      alias_attribute :title_alias_to_be_undefined, :title
    end

    topic = topic_class.new(title: "New topic")
    assert_equal("New topic", topic.title_alias_to_be_undefined)
    topic_class.undefine_attribute_methods

    assert_false topic_class.method_defined?(:title_alias_to_be_undefined)

    topic_class.define_attribute_methods

    assert_true topic_class.method_defined?(:title_alias_to_be_undefined)
    assert_equal "New topic", topic.title_alias_to_be_undefined
  end

  test "#define_attribute_methods doesn't connect to the database when schema cache is present" do
    with_temporary_connection_pool do
      if in_memory_db?
        # Separate connections to an in-memory database create an entirely new database,
        # with an empty schema etc, so we just stub out this schema on the fly.
        ActiveRecord::Base.connection_pool.with_connection do |connection|
          connection.create_table :tasks do |t|
            t.datetime :starting
            t.datetime :ending
          end
        end
      end

      @target.table_name = "tasks"

      @target.connection_pool.schema_cache.load!
      @target.connection_pool.schema_cache.add("tasks")
      @target.connection_pool.disconnect!

      assert_no_queries(include_schema: true) do
        @target.define_attribute_methods
      end
    end
  end

  test "define_attribute_method works with both symbol and string" do
    klass = Class.new(ActiveRecord::Base)
    klass.table_name = "topics"

    assert_nothing_raised { klass.define_attribute_method(:title) }
    assert_nothing_raised { klass.define_attribute_method("content") }

    topic = klass.new(title: "a", content: "b")
    assert_equal "a", topic.title
    assert_equal "b", topic.content
  end

  test "define_attribute_method works when the table doesn't exist" do
    klass = Class.new(ActiveRecord::Base) do
      self.table_name = "nonexistent_topics"
      attribute :title, :string
    end

    klass.define_attribute_method(:title)

    assert klass.method_defined?(:title)
    assert klass.method_defined?(:title=)
    assert klass.method_defined?(:title_changed?)
  end

  test "define_attribute_method works on an abstract class without a table" do
    abstract = Class.new(ActiveRecord::Base) do
      self.abstract_class = true
      define_attribute_method :title

      def title
        super.upcase
      end
    end
    topic = Class.new(abstract) { self.table_name = "topics" }.new(title: "a")
    post = Class.new(abstract) { self.table_name = "posts" }.new(title: "b", body: "c")

    assert_equal "A", topic.title
    assert_equal "B", post.title
    assert_equal [nil, "b"], post.title_change
  end

  test "define_attribute_method raises for a name that isn't an attribute" do
    klass = Class.new(ActiveRecord::Base)
    klass.table_name = "topics"

    error = assert_raises(ArgumentError) { klass.define_attribute_method(:not_an_attribute) }
    assert_match(/no attribute `not_an_attribute`/, error.message)
  end

  test "read_attribute with nil should not asplode" do
    assert_nil Topic.new.read_attribute(nil)
  end

  # If B < A, and A defines an accessor for 'foo', we don't want to override
  # that by defining a 'foo' method in the generated methods module for B.
  # (That module will be inserted between the two, e.g. [B, <GeneratedAttributes>, A].)
  test "inherited custom accessors" do
    klass = new_topic_like_ar_class do
      self.abstract_class = true
      def title; "omg"; end
      def title=(val); self.author_name = val; end
    end
    subklass = Class.new(klass)
    [klass, subklass].each(&:define_attribute_methods)

    topic = subklass.find(1)
    assert_equal "omg", topic.title

    topic.title = "lol"
    assert_equal "lol", topic.author_name
  end

  test "inherited custom accessors with reserved names" do
    klass = Class.new(ActiveRecord::Base) do
      self.table_name = "computers"
      self.abstract_class = true
      def system; "omg"; end
      def system=(val); self.developer = val; end
    end

    subklass = Class.new(klass)
    [klass, subklass].each(&:define_attribute_methods)

    computer = subklass.find(1)
    assert_equal "omg", computer.system

    computer.developer = 99
    assert_equal 99, computer.developer
  end

  test "on_the_fly_super_invokable_generated_attribute_methods_via_method_missing" do
    klass = new_topic_like_ar_class do
      def title
        super + "!"
      end
    end

    real_topic = topics(:first)
    assert_equal real_topic.title + "!", klass.find(real_topic.id).title
  end

  test "on-the-fly super-invokable generated attribute predicates via method_missing" do
    klass = new_topic_like_ar_class do
      def title?
        !super
      end
    end

    real_topic = topics(:first)
    assert_equal !real_topic.title?, klass.find(real_topic.id).title?
  end

  test "calling super when the parent does not define method raises NoMethodError" do
    klass = new_topic_like_ar_class do
      def some_method_that_is_not_on_super
        super
      end
    end

    assert_raise(NoMethodError) do
      klass.new.some_method_that_is_not_on_super
    end
  end

  test "attribute_method?" do
    assert @target.attribute_method?(:title)
    assert @target.attribute_method?(:title=)
    assert_not @target.attribute_method?(:wibble)
  end

  test "attribute_method? returns false if the table does not exist" do
    @target.table_name = "wibble"
    assert_not @target.attribute_method?(:title)
  end

  test "attribute_names on a new record" do
    model = @target.new

    assert_equal @target.column_names, model.attribute_names
  end

  test "attribute_names on a queried record" do
    model = @target.last!

    assert_equal @target.column_names, model.attribute_names
  end

  test "attribute_names with a custom select" do
    model = @target.select("id").last!

    assert_equal ["id"], model.attribute_names
    # Ensure other columns exist.
    assert_not_equal ["id"], @target.column_names
  end

  test "came_from_user?" do
    model = @target.first

    assert_not_predicate model, :id_came_from_user?
    model.id = "omg"
    assert_predicate model, :id_came_from_user?
  end

  test "accessed_fields" do
    model = @target.first

    assert_equal [], model.accessed_fields

    model.title

    assert_equal ["title"], model.accessed_fields
  end

  test "accessed_fields includes attributes read as nil" do
    model = @target.find(@target.create!(title: "Hello").id)

    assert_nil model.author_name

    assert_equal ["author_name"], model.accessed_fields
  end

  test "generated attribute methods ancestors have correct module" do
    mod = Topic.send(:generated_attribute_methods)
    assert_equal "Topic::GeneratedAttributeMethods", mod.inspect
  end

  test "read_attribute_before_type_cast with aliased attribute" do
    model = NumericData.new(new_bank_balance: "abcd")
    assert_equal "abcd", model.read_attribute_before_type_cast("new_bank_balance")
  end

  ToBeLoadedFirst = Class.new(ActiveRecord::Base) do
    self.table_name = "topics"
    alias_attribute :subject, :author_name
  end

  ToBeLoadedSecond = Class.new(ActiveRecord::Base) do
    self.table_name = "topics"
    alias_attribute :subject, :title
  end

  test "#alias_attribute override methods defined in parent models" do
    parent_model = Class.new(ActiveRecord::Base) do
      self.abstract_class = true

      def subject
        "Abstract Subject"
      end
    end

    subclass = Class.new(parent_model) do
      self.table_name = "topics"
      alias_attribute :subject, :title
    end

    obj = subclass.new
    obj.title = "hey"
    assert_equal("hey", obj.subject)
  end

  test "#alias_attribute added to a parent can be queried on a subclass that defined its own alias first" do
    parent = Class.new(ActiveRecord::Base) { self.table_name = "customers" }
    child = Class.new(parent) { alias_attribute :street, :address_street }
    parent.alias_attribute :full_name, :name

    customer = child.create!(name: "Aliased")
    assert_equal [customer], child.where(full_name: "Aliased").to_a
    assert_equal "Aliased", customer.full_name
  end

  test "#alias_attribute added to an abstract class can be queried on a model whose attribute methods were generated first" do
    parent = Class.new(ActiveRecord::Base) { self.abstract_class = true }
    child = Class.new(parent) { self.table_name = "customers" }
    child.define_attribute_methods
    parent.alias_attribute :full_name, :name

    customer = child.create!(name: "Aliased")
    assert_equal [customer], child.where(full_name: "Aliased").to_a
  end

  test "aliases to the same attribute name do not conflict with each other" do
    first_model_object = ToBeLoadedFirst.new(author_name: "author 1")
    assert_equal("author 1", first_model_object.subject)
    assert_equal([nil, "author 1"], first_model_object.subject_change)
    second_model_object = ToBeLoadedSecond.new(title: "foo")
    assert_equal("foo", second_model_object.subject)
    assert_equal([nil, "foo"], second_model_object.subject_change)
  end

  test "#alias_attribute with an overridden original method does not use the overridden original method" do
    class_with_deprecated_alias_attribute_behavior = Class.new(ActiveRecord::Base) do
      self.table_name = "topics"
      alias_attribute :subject, :title

      def title_was
        "overridden_title_was"
      end
    end

    obj = class_with_deprecated_alias_attribute_behavior.new
    obj.title = "hey"
    assert_equal("hey", obj.subject)
    assert_nil(obj.subject_was)
  end

  test "#alias_attribute with an overridden original method from a module does not use the overridden original method" do
    title_was_override = Module.new do
      def title_was
        "overridden_title_was"
      end
    end

    class_with_deprecated_alias_attribute_behavior_from_module = Class.new(ActiveRecord::Base) do
      self.table_name = "topics"
      include title_was_override
      alias_attribute :subject, :title
    end

    obj = class_with_deprecated_alias_attribute_behavior_from_module.new
    obj.title = "hey"
    assert_equal("hey", obj.subject)
    assert_nil(obj.subject_was)
  end

  ClassWithDeprecatedAliasAttributeBehaviorResolved = Class.new(ActiveRecord::Base) do
    self.table_name = "topics"
    alias_attribute :subject, :title

    def title_was
      "overridden_title_was"
    end

    def subject_was
      "overridden_subject_was"
    end
  end

  test "#alias_attribute with an overridden original method along with an overridden alias method uses the overridden alias method" do
    obj = ClassWithDeprecatedAliasAttributeBehaviorResolved.new
    obj.title = "hey"
    assert_equal("hey", obj.subject)
    assert_equal("overridden_subject_was", obj.subject_was)
  end

  test "#alias_attribute with an overridden original method along with an overridden alias method in a parent class uses the overridden alias method" do
    child_with_deprecated_behavior_resolved = Class.new(ClassWithDeprecatedAliasAttributeBehaviorResolved)

    obj = child_with_deprecated_behavior_resolved.new
    obj.title = "hey"
    assert_equal("hey", obj.subject)
    assert_equal("overridden_subject_was", obj.subject_was)
  end

  ParentWithAlias = Class.new(ActiveRecord::Base) do
    self.table_name = "topics"
    alias_attribute :parents_subject, :title
  end

  AbstractClassInBetween = Class.new(ParentWithAlias) do
    self.abstract_class = true
    alias_attribute :parents_subject, :title
  end

  ChildWithAnAliasFromAbstractClass = Class.new(AbstractClassInBetween) do
  end

  test "#alias_attribute with the same alias as parent doesn't issue a deprecation" do
    ParentWithAlias.new # eagerly generate parents alias methods
    obj = assert_not_deprecated(ActiveRecord.deprecator) do
      ChildWithAnAliasFromAbstractClass.new
    end
    obj.title = "hey"
    assert_equal("hey", obj.parents_subject)
  end

  test "#alias_attribute method on an abstract class is available on subclasses" do
    superclass = Class.new(ActiveRecord::Base) do
      self.abstract_class = true
      alias_attribute :id_value, :id
    end
    subclass = Class.new(superclass) { self.table_name = "topics" }

    object = subclass.build(id: 123_456)

    assert_equal 123_456, object.id_value
  end

  test "#alias_attribute on an abstract class reads the right slot in each subclass" do
    superclass = Class.new(ActiveRecord::Base) do
      self.abstract_class = true
      alias_attribute :heading, :title
    end
    topic_class = Class.new(superclass) { self.table_name = "topics" }
    post_class = Class.new(superclass) { self.table_name = "posts" }
    assert_not_equal topic_class.columns_hash["title"].slot, post_class.columns_hash["title"].slot

    assert_equal "a topic", topic_class.new(title: "a topic").heading
    assert_equal "a post", post_class.new(title: "a post", body: "").heading
  end

  test "#alias_attribute on an abstract class after a subclass generated its methods" do
    superclass = Class.new(ActiveRecord::Base) { self.abstract_class = true }
    subclass = Class.new(superclass) { self.table_name = "topics" }
    subclass.new.title

    superclass.alias_attribute :heading, :title

    assert_equal "hey", subclass.new(title: "hey").heading
  end

  test "#alias_attribute on an abstract class skips subclasses without the attribute" do
    superclass = Class.new(ActiveRecord::Base) do
      self.abstract_class = true
      alias_attribute :heading, :title
    end
    subclass = Class.new(superclass) { self.table_name = "authors" }

    assert_nothing_raised { subclass.define_attribute_methods }
    assert_not_respond_to subclass.new, :heading
  end

  test "#alias_attribute with an _in_database method issues raises an error" do
    class_with_generated_attribute_method_target = Class.new(ActiveRecord::Base) do
      def self.name
        "ClassWithGeneratedAttributeMethodTarget"
      end

      self.table_name = "topics"

      alias_attribute :saved_title, :title_in_database
    end

    message = <<~MESSAGE.squish
      ClassWithGeneratedAttributeMethodTarget model aliases
      `title_in_database`, but `title_in_database` is not an attribute.
      Use `alias_method :saved_title, :title_in_database` or define the method manually.
    MESSAGE

    error = assert_raises(ArgumentError) do
      class_with_generated_attribute_method_target.new
    end

    assert_equal message, error.message
  end

  test "#alias_attribute with enum method raises an error" do
    class_with_enum_method_target = Class.new(ActiveRecord::Base) do
      def self.name
        "ClassWithEnumMethodTarget"
      end

      self.table_name = "books"

      attribute :status, :string

      enum :status, {
        pending: "0",
        completed: "1",
      }
      alias_attribute :is_pending?, :pending?
    end

    message = <<~MESSAGE.squish
      ClassWithEnumMethodTarget model aliases `pending?`, but `pending?` is not an attribute. Use `alias_method :is_pending?, :pending?` or define the method manually.
    MESSAGE

    error = assert_raises(ArgumentError) do
      class_with_enum_method_target.new
    end
    assert_equal message, error.message
  end

  test "#alias_attribute with an association method raises an error" do
    class_with_association_target = Class.new(ActiveRecord::Base) do
      def self.name
        "ClassWithAssociationTarget"
      end

      self.table_name = "books"

      belongs_to :author

      alias_attribute :written_by, :author
    end

    message = <<~MESSAGE.squish
      ClassWithAssociationTarget model aliases `author`, but `author` is not an attribute. Use `alias_method :written_by, :author` or define the method manually.
    MESSAGE

    error = assert_raises(ArgumentError) do
      class_with_association_target.new
    end
    assert_equal message, error.message
  end

  test "#alias_attribute method on a STI class is available on subclasses" do
    superclass = Class.new(ActiveRecord::Base) do
      self.table_name = "comments"
      alias_attribute :text, :body
    end

    subclass = Class.new(superclass) do
      self.abstract_class = true
    end

    subsubclass = Class.new(subclass)

    comment = subsubclass.build(body: "Text")
    assert_equal "Text", comment.text
  end

  test "STI subclasses use the attribute methods generated by their superclass" do
    superclass = Class.new(ActiveRecord::Base) do
      self.table_name = "comments"
    end
    subclass = Class.new(superclass) do
      attribute :virtual_body, :string
    end

    comment = subclass.build(body: "Text", virtual_body: "Virtual")
    comment.changes_applied
    comment.body = "Changed"

    assert_equal "Changed", comment.body
    assert_equal "Text", comment.body_was
    assert_equal "Virtual", comment.virtual_body

    generated = subclass.send(:generated_attribute_methods).instance_methods(false)
    assert_not_includes generated, :body
    assert_not_includes generated, :body_was
    assert_includes generated, :virtual_body
  end

  test "STI subclasses regenerate their attribute methods after their superclass undefines its own" do
    superclass = Class.new(ActiveRecord::Base) do
      self.table_name = "comments"
    end
    subclass = Class.new(superclass)
    subclass.define_attribute_methods

    superclass.undefine_attribute_methods
    assert_not_predicate subclass, :attribute_methods_generated?

    assert_equal "Text", subclass.build(body: "Text").body
    assert_predicate subclass, :attribute_methods_generated?
  end

  test "STI subclasses use their superclass's attribute methods once they no longer differ" do
    superclass = Class.new(ActiveRecord::Base) do
      self.table_name = "comments"
    end
    subclass = Class.new(superclass) do
      attr_readonly :body
    end
    subclass.define_attribute_methods
    assert_includes subclass.send(:generated_attribute_methods).instance_methods(false), :body=

    superclass.attr_readonly :body
    comment = subclass.create!(post_id: 1, body: "Text")

    assert_not_includes subclass.send(:generated_attribute_methods).instance_methods(false), :body=
    assert_raises(ActiveRecord::ReadonlyAttributeError) { comment.body = "Changed" }
    assert_equal "Text", comment.body
  end

  test "STI subclasses call the attribute methods their superclass overrides" do
    superclass = Class.new(ActiveRecord::Base) do
      self.table_name = "comments"

      def body
        super.upcase
      end
    end
    subclass = Class.new(superclass) do
      def post_id
        super + 1
      end
    end

    comment = subclass.build(body: "Text", post_id: 1)
    assert_equal "TEXT", comment.body
    assert_equal 2, comment.post_id
    assert_equal 1, superclass.build(post_id: 1).post_id
  end

  test "STI subclasses that add attribute method patterns define their own attribute methods" do
    superclass = Class.new(ActiveRecord::Base) do
      self.table_name = "comments"
    end
    subclass = Class.new(superclass) do
      attribute_method_suffix "_shouted"

      private
        def attribute_shouted(name)
          _read_attribute(name).upcase
        end
    end

    comment = subclass.build(body: "Text")
    assert_equal "TEXT", comment.body_shouted
    assert_equal "Text", comment.body
    assert_not_respond_to superclass.build(body: "Text"), :body_shouted
  end

  test "a superclass keeps reading by slot for subclasses that only add attributes" do
    superclass = Class.new(ActiveRecord::Base) { self.table_name = "comments" }
    subclass = Class.new(superclass) { attribute :extra, :string }

    comment = subclass.new(body: "Text", extra: "More")

    assert_equal "Text", comment.body
    assert_equal "More", comment.extra
    assert_kind_of Hash, superclass.attribute_method_layout
  end

  test "STI subclasses define their own readers when their superclass reads attributes by name" do
    superclass = Class.new(ActiveRecord::Base) do
      self.table_name = "comments"
    end
    superclass.define_attribute_methods
    superclass.attribute :extra, :string
    superclass.define_attribute_methods
    assert_equal false, superclass.attribute_method_layout

    subclass = Class.new(superclass)
    comment = subclass.build(body: "Text", extra: "More")

    assert_equal "Text", comment.body
    assert_equal "More", comment.extra
    assert_includes subclass.send(:generated_attribute_methods).instance_methods(false), :body
  end

  test "attribute methods for different attributes at the same slot share their code" do
    topic_class = Class.new(ActiveRecord::Base) { self.table_name = "topics" }
    post_class = Class.new(ActiveRecord::Base) { self.table_name = "posts" }
    slot = topic_class.columns_hash["title"].slot
    post_name = post_class.columns.find { |column| column.slot == slot }.name
    assert_not_equal "title", post_name

    topic = topic_class.new(title: "a topic")
    post = post_class.new(title: "a post")

    assert_equal [nil, "a topic"], topic.title_change
    assert_equal [nil, "a post"], post.title_change
    assert_nil post.public_send(:"#{post_name}_change")
    assert_equal topic_class.instance_method(:title_change).original_name,
      post_class.instance_method(:"#{post_name}_change").original_name
  end

  test "writers for different attributes at the same slot share their code" do
    topic_class = Class.new(ActiveRecord::Base) { self.table_name = "topics" }
    post_class = Class.new(ActiveRecord::Base) { self.table_name = "posts" }
    slot = topic_class.columns_hash["title"].slot
    post_name = post_class.columns.find { |column| column.slot == slot }.name
    assert_not_equal "title", post_name

    topic = topic_class.new
    topic.title = "a topic"
    post = post_class.new
    post.public_send(:"#{post_name}=", 1)

    assert_equal "a topic", topic.title
    assert_equal 1, post.public_send(post_name)
    assert_predicate post, :"#{post_name}_changed?"
    assert_not_predicate post, :title_changed?
    assert_equal topic_class.instance_method(:title=).original_name,
      post_class.instance_method(:"#{post_name}=").original_name
  end

  test "an alias of a generated writer writes the same attribute" do
    klass = Class.new(ActiveRecord::Base) do
      self.table_name = "topics"
      define_attribute_methods
      alias_method :original_title=, :title=
    end

    topic = klass.new
    topic.original_title = "new"

    assert_equal "new", topic.title
  end

  test "writers write the right attribute after the attribute layout changes" do
    klass = Class.new(ActiveRecord::Base) { self.table_name = "comments" }
    klass.define_attribute_methods
    klass.attribute :extra, :string
    klass.define_attribute_methods
    assert_equal false, klass.attribute_method_layout

    comment = klass.new
    comment.body = "Text"
    comment.extra = "More"

    assert_equal "Text", comment.body
    assert_equal "More", comment.extra
  end

  test "an alias of a generated attribute method reads the same attribute" do
    klass = Class.new(ActiveRecord::Base) do
      self.table_name = "topics"
      define_attribute_methods
      alias_method :original_title_was, :title_was
    end

    topic = klass.new(title: "old")
    topic.changes_applied
    topic.title = "new"

    assert_equal "old", topic.original_title_was
  end

  test "attribute methods with the same pattern and different parameters at the same slot" do
    without_value = Class.new(ActiveRecord::Base) do
      self.table_name = "topics"
      attribute_method_affix prefix: "check_", suffix: "!", parameters: false
      def check_attribute!(name) = [name]
    end
    with_value = Class.new(ActiveRecord::Base) do
      self.table_name = "posts"
      attribute_method_affix prefix: "check_", suffix: "!", parameters: "value"
      def check_attribute!(name, value) = [name, value]
    end

    assert_equal ["title"], without_value.new.check_title!
    assert_equal ["title", 1], with_value.new.check_title!(1)
  end

  test "attribute methods read the right attribute after the attribute layout changes" do
    klass = Class.new(ActiveRecord::Base) { self.table_name = "comments" }
    klass.define_attribute_methods
    klass.attribute :extra, :string
    klass.define_attribute_methods
    assert_equal false, klass.attribute_method_layout

    comment = klass.new(body: "Text", extra: "More")

    assert_equal [nil, "Text"], comment.body_change
    assert_equal [nil, "More"], comment.extra_change
  end

  test "#alias_attribute with a manually defined method raises an error" do
    class_with_aliased_manually_defined_method = Class.new(ActiveRecord::Base) do
      def self.name
        "ClassWithAliasedManuallyDefinedMethod"
      end

      self.table_name = "books"

      alias_attribute :print, :publish

      def publish
        "Publishing!"
      end
    end

    message = <<~MESSAGE.squish
      ClassWithAliasedManuallyDefinedMethod model aliases `publish`, but `publish` is not an attribute.
      Use `alias_method :print, :publish` or define the method manually.
    MESSAGE

    error = assert_raises(ArgumentError) do
      class_with_aliased_manually_defined_method.new
    end
    assert_equal message, error.message
  end

  private
    def new_topic_like_ar_class(&block)
      klass = Class.new(ActiveRecord::Base) do
        self.table_name = "topics"
        class_eval(&block)
      end

      assert_empty klass.send(:generated_attribute_methods).instance_methods(false)
      klass
    end

    def with_time_zone_aware_types(*types)
      old_types = ActiveRecord::Base.time_zone_aware_types
      ActiveRecord::Base.time_zone_aware_types = types
      yield
    ensure
      ActiveRecord::Base.time_zone_aware_types = old_types
    end

    def privatize(method_signature)
      @target.class_eval(<<-private_method, __FILE__, __LINE__ + 1)
        private
        def #{method_signature}
          "I'm private"
        end
      private_method
    end
end

class AttributeMethodsWithDifferentTablesTest < ActiveRecord::TestCase
  # Creates tables, which only the main Ractor can do.
  skip_under_ractor_proxy

  self.use_transactional_tests = false

  setup do
    connection = ActiveRecord::Base.lease_connection
    connection.create_table(:parents, force: true) { |t| t.string :title; t.string :body }
    connection.create_table(:children, force: true) { |t| t.string :extra; t.string :other; t.string :title; t.string :body }
  end

  teardown do
    connection = ActiveRecord::Base.lease_connection
    connection.drop_table(:parents, if_exists: true)
    connection.drop_table(:children, if_exists: true)
  end

  test "a superclass's overridden attribute methods use the right attribute for a subclass with a different layout" do
    superclass = Class.new(ActiveRecord::Base) do
      self.table_name = "parents"
      alias_attribute :headline, :title

      def title
        super
      end

      def title=(value)
        super
      end

      def title_was
        super
      end

      def title_changed?(**)
        super
      end

      def title?
        super
      end

      def title_before_type_cast
        super
      end

      def restore_title!
        super
      end
    end
    subclass = Class.new(superclass) { self.table_name = "children" }

    child = subclass.new(title: "old", extra: "Extra")
    child.changes_applied
    child.title = "new"

    assert_equal "new", child.title
    assert_equal "new", child.headline
    assert_equal "old", child.title_was
    assert_equal "old", child.headline_was
    assert_predicate child, :title_changed?
    assert_predicate child, :headline_changed?
    assert_predicate child, :title?
    assert_equal "new", child.title_before_type_cast
    assert_equal "Extra", child.extra
    assert_equal "Title", superclass.new(title: "Title").title

    child.extra = "Changed"
    child.restore_title!
    assert_equal "old", child.title
    assert_equal "Changed", child.extra
  end

  test "a superclass's writers switch to writing by name in place for a subclass with a different layout" do
    superclass = Class.new(ActiveRecord::Base) { self.table_name = "parents" }
    superclass.define_attribute_methods
    writer = superclass.instance_method(:title=)
    assert_match(/\A_slot_\d+=\z/, writer.original_name.to_s)

    subclass = Class.new(superclass) { self.table_name = "children" }
    subclass.define_attribute_methods
    assert_equal false, superclass.attribute_method_layout

    child = subclass.new
    superclass.instance_method(:title=).bind_call(child, "Title")
    child.extra = "Extra"

    assert_equal "Title", child.title
    assert_equal "Extra", child.extra
    assert_no_match(/\A_slot_\d+=\z/, superclass.instance_method(:title=).original_name.to_s)
  end

  test "a superclass's overridden reader uses the right attribute for a subclass below an abstract class" do
    superclass = Class.new(ActiveRecord::Base) do
      self.table_name = "parents"

      def title
        super
      end
    end
    abstract_class = Class.new(superclass) { self.abstract_class = true }
    subclass = Class.new(abstract_class) { self.table_name = "children" }
    other_subclass = Class.new(abstract_class) { self.table_name = "children" }

    # Generated before its superclass
    subclass.define_attribute_methods
    assert_equal "Title", superclass.new(title: "Title").title
    assert_equal "Title", subclass.new(title: "Title", extra: "Extra").title

    # Generated after its superclass
    assert_equal "Title", other_subclass.new(title: "Title", extra: "Extra").title
  end

  test "a superclass's attribute methods generated one at a time use the right attribute for a subclass below an abstract class" do
    superclass = Class.new(ActiveRecord::Base) do
      self.table_name = "parents"
      define_attribute_method :title

      def title
        super
      end

      def title=(value)
        super
      end
    end
    abstract_class = Class.new(superclass) { self.abstract_class = true }
    subclass = Class.new(abstract_class) { self.table_name = "children" }
    subclass.define_attribute_methods

    child = subclass.new
    child.title = "Title"
    child.extra = "Extra"

    assert_equal "Title", child.title
    assert_equal "Title", child.read_attribute(:title)
    assert_equal "Extra", child.read_attribute(:extra)
  end

  test "a superclass's overridden reader uses the right attribute after the superclass's columns changed" do
    superclass = Class.new(ActiveRecord::Base) do
      self.table_name = "parents"
      alias_attribute :headline, :title

      def title
        super
      end
    end
    superclass.define_attribute_methods
    superclass.ignored_columns = [:body]
    subclass = Class.new(superclass) { self.table_name = "children" }

    child = subclass.new(title: "Title", extra: "Extra")
    assert_equal "Title", child.title
    assert_equal "Title", child.headline
    assert_equal [nil, "Title"], child.headline_change
  end

  test "a superclass's attribute methods generated one by one use the right attribute for a subclass after they were undefined" do
    superclass = Class.new(ActiveRecord::Base) do
      self.table_name = "parents"
      define_attribute_method :title
      undefine_attribute_methods

      def title_was
        super
      end
    end
    subclass = Class.new(superclass) { self.table_name = "children" }

    child = subclass.new(title: "Title", extra: "Extra")
    child.changes_applied
    assert_equal "Title", child.title
    assert_equal "Title", child.title_was
  end

  test "a superclass's attribute methods use the right attribute for a subclass whose columns changed" do
    superclass = Class.new(ActiveRecord::Base) do
      self.table_name = "parents"

      def title_was
        super
      end
    end
    subclass = Class.new(superclass) { self.ignored_columns = [:title] }
    subclass.new
    subclass.ignored_columns = []
    subclass.reset_column_information

    record = subclass.new(title: "old")
    record.changes_applied
    record.title = "new"
    assert_equal "old", record.title_was
  end

  test "a superclass's alias of a column it exposed after generating its methods uses the right attribute for a subclass" do
    superclass = Class.new(ActiveRecord::Base) do
      self.table_name = "parents"
      self.ignored_columns = [:body]
    end
    superclass.define_attribute_methods
    superclass.ignored_columns = []
    superclass.alias_attribute :contents, :body
    subclass = Class.new(superclass) { self.table_name = "children" }

    child = subclass.new(extra: "Extra", other: "Other", title: "Title", body: "Body")
    assert_equal "Body", child.contents
    assert_equal "Body", superclass.new(body: "Body").contents
  end

  test "a subclass with a different layout leaves the methods of its superclass's other subclasses alone" do
    superclass = Class.new(ActiveRecord::Base) do
      self.table_name = "parents"
      alias_attribute :summary, :title
    end
    sibling = Class.new(superclass) { alias_attribute :summary, :body }
    record = sibling.new(title: "Title", body: "Body")
    assert_equal "Body", record.summary

    Class.new(superclass) { self.table_name = "children" }.new

    assert_equal "Body", record.summary
    assert_includes sibling.send(:generated_attribute_methods).instance_methods(false), :summary
  end
end
