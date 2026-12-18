# frozen_string_literal: true

require "cases/helper"
require "models/admin"
require "models/admin/user"
require "models/admin/user_json"
require "models/account"

class StoreTest < ActiveRecord::TestCase
  fixtures :'admin/users'

  setup do
    @john = Admin::User.create!(
      name: "John Doe", color: "black", remember_login: true,
      height: "tall", is_a_good_guy: true,
      parent_name: "Quinn", partner_name: "Dallas",
      partner_birthday: "1997-11-1"
    )
  end

  test "reading store attributes through accessors" do
    assert_equal "black", @john.color
    assert_nil @john.homepage
  end

  test "writing store attributes through accessors" do
    @john.color = "red"
    @john.homepage = "37signals.com"

    assert_equal "red", @john.color
    assert_equal "37signals.com", @john.homepage
  end

  test "reading store attributes with indifferent access" do
    @john.preferences = { "remember_login" => "yes" }
    assert_equal "yes", @john.remember_login

    @john.preferences = { remember_login: "no" }
    assert_equal "no", @john.remember_login
  end

  test "writing store attributes does not update unchanged value" do
    admin_user = Admin::User.new(homepage: nil)
    admin_user.homepage = nil
    assert_equal({}, admin_user.settings)
  end

  test "reading store attributes through accessors with prefix" do
    assert_equal "Quinn", @john.parent_name
    assert_nil @john.parent_birthday
    assert_equal "Dallas", @john.partner_name
    assert_equal "1997-11-1", @john.partner_birthday
  end

  test "writing store attributes through accessors with prefix" do
    @john.partner_name = "River"
    @john.partner_birthday = "1999-2-11"

    assert_equal "River", @john.partner_name
    assert_equal "1999-2-11", @john.partner_birthday
  end

  test "accessing attributes not exposed by accessors" do
    @john.settings[:icecream] = "graeters"
    @john.save

    assert_equal "graeters", @john.reload.settings[:icecream]
  end

  test "overriding a read accessor" do
    @john.settings[:phone_number] = "1234567890"

    assert_equal "(123) 456-7890", @john.phone_number
  end

  test "overriding a read accessor using super" do
    @john.settings[:color] = nil

    assert_equal "red", @john.color
  end

  test "updating the store will mark it as changed" do
    @john.color = "red"
    assert_predicate @john, :settings_changed?
  end

  test "updating the store populates the changed array correctly" do
    @john.color = "red"
    assert_equal "black", @john.settings_change[0]["color"]
    assert_equal "red", @john.settings_change[1]["color"]
  end

  test "updating the store won't mark it as changed if an attribute isn't changed" do
    @john.color = @john.color
    assert_not_predicate @john, :settings_changed?
  end

  test "updating the store will mark accessor as changed" do
    @john.color = "red"
    assert_predicate @john, :color_changed?
  end

  test "new record and no accessors changes" do
    user = Admin::User.new
    assert_not user.color_changed?
    assert_nil user.color_was
    assert_nil user.color_change

    user.color = "red"
    assert_predicate user, :color_changed?
    assert_nil user.color_was
    assert_equal "red", user.color_change[1]
  end

  test "updating the store won't mark accessor as changed if the whole store was updated" do
    @john.settings = { color: @john.color, some: "thing" }
    assert_predicate @john, :settings_changed?
    assert_not @john.color_changed?
  end

  test "updating the store and changing it back won't mark accessor as changed" do
    @john.color = "red"
    assert_equal "black", @john.color_was
    @john.color = "black"
    assert_not_predicate @john, :settings_changed?
    assert_not_predicate @john, :color_changed?
  end

  test "updating the store populates the accessor changed array correctly" do
    @john.color = "red"
    assert_equal "black", @john.color_was
    assert_equal "black", @john.color_change[0]
    assert_equal "red", @john.color_change[1]
  end

  test "updating the store won't mark accessor as changed if the value isn't changed" do
    @john.color = @john.color
    assert_not @john.color_changed?
  end

  test "reading _was for an unchanged accessor returns the current value" do
    assert_not @john.color_changed?
    assert_equal "black", @john.color_was
    assert_equal @john.color, @john.color_was

    @john.color = "red"
    assert_equal "black", @john.color_was
  end

  test "changing one accessor does not report a change for a sibling accessor" do
    @john.homepage = "http://www.example.com"
    @john.save!

    @john.color = "red"
    assert_predicate @john, :color_changed?
    assert_not @john.homepage_changed?
    assert_nil @john.homepage_change

    @john.save!
    assert_predicate @john, :saved_change_to_color?
    assert_nil @john.saved_change_to_homepage
  end

  test "nullifying the store mark accessor as changed" do
    color = @john.color
    @john.settings = nil
    assert_predicate @john, :color_changed?
    assert_equal color, @john.color_was
    assert_equal [color, nil], @john.color_change
  end

  test "dirty methods for suffixed accessors" do
    @john.configs[:two_factor_auth] = true
    assert_predicate @john, :two_factor_auth_configs_changed?
    assert_nil @john.two_factor_auth_configs_was
    assert_equal [nil, true], @john.two_factor_auth_configs_change
  end

  test "dirty methods for prefixed accessors" do
    @john.spouse[:name] = "Lena"
    assert_predicate @john, :partner_name_changed?
    assert_equal "Dallas", @john.partner_name_was
    assert_equal ["Dallas", "Lena"], @john.partner_name_change
  end

  test "saved changes tracking for accessors" do
    @john.spouse[:name] = "Lena"
    assert_predicate @john, :partner_name_changed?

    @john.save!
    assert_not @john.partner_name_change
    assert_predicate @john, :saved_change_to_partner_name?
    assert_equal ["Dallas", "Lena"], @john.saved_change_to_partner_name
    assert_equal "Dallas", @john.partner_name_before_last_save
  end

  test "saved changes tracking for accessors with json column" do
    if current_adapter?(:Mysql2Adapter, :TrilogyAdapter) && ActiveRecord::Base.lease_connection.mariadb?
      skip "MariaDB doesn't support JSON store_accessor"
    end
    @john.enable_friend_requests = true
    assert_predicate @john, :enable_friend_requests_changed?

    @john.save!
    assert_not @john.enable_friend_requests_change
    assert_predicate @john, :saved_change_to_enable_friend_requests?
    assert_equal [nil, true], @john.saved_change_to_enable_friend_requests
    # Make a second change to test key_before_last_save
    @john.enable_friend_requests = false
    @john.save
    assert_true @john.enable_friend_requests_before_last_save
  end

  test "reading a store accessor on a null structured column does not mutate or persist the store" do
    if current_adapter?(:Mysql2Adapter, :TrilogyAdapter) && ActiveRecord::Base.lease_connection.mariadb?
      skip "MariaDB doesn't support JSON store_accessor"
    end

    john = Admin::User.find(@john.id)
    assert_nil john.json_options
    assert_not_predicate john, :changed?

    # A pure read of a store accessor must not mutate the record.
    assert_nil john.enable_friend_requests

    assert_not_predicate john, :changed?
    assert_nil john.json_options

    # Saving an unrelated change must not overwrite the NULL column with {}.
    john.name = "John Roe"
    john.save!
    assert_nil john.reload.json_options
  end

  test "object initialization with not nullable column" do
    assert_true @john.remember_login
  end

  test "writing with not nullable column" do
    @john.remember_login = false
    assert_false @john.remember_login
  end

  test "overriding a write accessor" do
    @john.phone_number = "(123) 456-7890"

    assert_equal "1234567890", @john.settings[:phone_number]
  end

  test "overriding a write accessor using super" do
    @john.color = "yellow"

    assert_equal "blue", @john.color
  end

  test "preserve store attributes data in HashWithIndifferentAccess format without any conversion" do
    @john.json_data = ActiveSupport::HashWithIndifferentAccess.new(:height => "tall", "weight" => "heavy")
    @john.height = "low"
    assert_true @john.json_data.instance_of?(ActiveSupport::HashWithIndifferentAccess)
    assert_equal "low", @john.json_data[:height]
    assert_equal "low", @john.json_data["height"]
    assert_equal "heavy", @john.json_data[:weight]
    assert_equal "heavy", @john.json_data["weight"]
  end

  test "serialize stored nested attributes" do
    user = Admin::User.find_by_name("Jamis")
    user.update(settings: { "color" => { "jenny" => "blue" }, homepage: "rails" })

    assert_true user.settings.instance_of?(ActiveSupport::HashWithIndifferentAccess)
    assert_equal "blue", user.settings[:color][:jenny]
    assert_equal "blue", user.color[:jenny]
  end

  test "store takes precedence when updating store and accessor" do
    user = Admin::User.find_by_name("Jamis")
    user.update(settings: { homepage: "rails" }, homepage: "not rails")

    assert_equal "rails", user.settings[:homepage]
    assert_equal "rails", user.homepage
  end

  def test_convert_store_attributes_from_Hash_to_HashWithIndifferentAccess_saving_the_data_and_access_attributes_indifferently
    user = Admin::User.find_by_name("Jamis")
    assert_equal "symbol",  user.settings[:symbol]
    assert_equal "symbol",  user.settings["symbol"]
    assert_equal "string",  user.settings[:string]
    assert_equal "string",  user.settings["string"]
    assert_true user.settings.instance_of?(ActiveSupport::HashWithIndifferentAccess)

    user.height = "low"
    assert_equal "symbol",  user.settings[:symbol]
    assert_equal "symbol",  user.settings["symbol"]
    assert_equal "string",  user.settings[:string]
    assert_equal "string",  user.settings["string"]
    assert_true user.settings.instance_of?(ActiveSupport::HashWithIndifferentAccess)
  end

  test "convert store attributes from any format other than Hash or HashWithIndifferentAccess losing the data" do
    @john.json_data = "somedata"
    @john.height = "low"
    assert_true @john.json_data.instance_of?(ActiveSupport::HashWithIndifferentAccess)
    assert_equal "low", @john.json_data[:height]
    assert_equal "low", @john.json_data["height"]
    assert_false @john.json_data.delete_if { |k, v| k == "height" }.any?
  end

  test "reading store attributes through accessors encoded with JSON" do
    assert_equal "tall", @john.height
    assert_nil @john.weight
  end

  test "writing store attributes through accessors encoded with JSON" do
    @john.height = "short"
    @john.weight = "heavy"

    assert_equal "short", @john.height
    assert_equal "heavy", @john.weight
  end

  test "accessing attributes not exposed by accessors encoded with JSON" do
    @john.json_data["somestuff"] = "somecoolstuff"
    @john.save

    assert_equal "somecoolstuff", @john.reload.json_data["somestuff"]
  end

  test "updating the store will mark it as changed encoded with JSON" do
    @john.height = "short"
    assert_predicate @john, :json_data_changed?
  end

  test "object initialization with not nullable column encoded with JSON" do
    assert_true @john.is_a_good_guy
  end

  test "writing with not nullable column encoded with JSON" do
    @john.is_a_good_guy = false
    assert_false @john.is_a_good_guy
  end

  test "all stored attributes are returned" do
    assert_equal [:color, :homepage, :favorite_food], Admin::User.stored_attributes[:settings]
  end

  test "stored_attributes are tracked per class" do
    first_model = Class.new(ActiveRecord::Base) do
      store_accessor :data, :color
    end
    second_model = Class.new(ActiveRecord::Base) do
      store_accessor :data, :width, :height
    end

    assert_equal [:color], first_model.stored_attributes[:data]
    assert_equal [:width, :height], second_model.stored_attributes[:data]
  end

  test "stored_attributes are tracked per subclass" do
    first_model = Class.new(ActiveRecord::Base) do
      store_accessor :data, :color
    end
    second_model = Class.new(first_model) do
      store_accessor :data, :width, :height
    end
    third_model = Class.new(first_model) do
      store_accessor :data, :area, :volume
    end

    assert_equal [:color], first_model.stored_attributes[:data]
    assert_equal [:color, :width, :height], second_model.stored_attributes[:data]
    assert_equal [:color, :area, :volume], third_model.stored_attributes[:data]
    assert_equal [:color], first_model.stored_attributes[:data]
  end

  test "YAML coder initializes the store when a Nil value is given" do
    assert_equal({}, @john.params)
  end

  test "dump, load and dump again a model" do
    dumped = YAML.dump(@john)
    loaded = YAML.unsafe_load(dumped)
    assert_equal @john, loaded

    second_dump = YAML.dump(loaded)
    second_loaded = YAML.unsafe_load(second_dump)
    assert_equal @john, second_loaded
  end

  test "read store attributes through accessors with default suffix" do
    @john.configs[:two_factor_auth] = true
    assert_true @john.two_factor_auth_configs
  end

  test "write store attributes through accessors with default suffix" do
    @john.two_factor_auth_configs = false
    assert_false @john.configs[:two_factor_auth]
  end

  test "read store attributes through accessors with custom suffix" do
    @john.configs[:login_retry] = 3
    assert_equal 3, @john.login_retry_config
  end

  test "write store attributes through accessors with custom suffix" do
    @john.login_retry_config = 5
    assert_equal 5, @john.configs[:login_retry]
  end

  test "read accessor without pre/suffix in the same store as other pre/suffixed accessors still works" do
    @john.configs[:secret_question] = "What is your high school?"
    assert_equal "What is your high school?", @john.secret_question
  end

  test "write accessor without pre/suffix in the same store as other pre/suffixed accessors still works" do
    @john.secret_question = "What was the Rails version when you first worked on it?"
    assert_equal "What was the Rails version when you first worked on it?", @john.configs[:secret_question]
  end

  test "prefix/suffix do not affect stored attributes" do
    assert_equal [:secret_question, :two_factor_auth, :login_retry], Admin::User.stored_attributes[:configs]
  end

  test "store_accessor raises an exception if the column is not either serializable or a structured type" do
    user = Class.new(Admin::User) do
      store_accessor :name, :color
    end.new

    assert_raises ActiveRecord::ConfigurationError do
      user.color
    end

    assert_raises ActiveRecord::ConfigurationError do
      user.color = "blue"
    end
  end

  test "reading a store accessor on a frozen record" do
    user = Admin::User.find(@john.id).freeze

    assert_equal "black", user.color
    assert_equal "black", user.color
  end

  test "query predicate for accessors" do
    assert_predicate @john, :color?
    assert_not_predicate @john, :homepage?
  end

  test "before type cast and for database for accessors" do
    assert_equal "black", @john.color_before_type_cast
    assert_equal "black", @john.color_for_database
  end

  test "came_from_user? for accessors" do
    assert_not @john.color_came_from_user?

    # A store write changes the column's hash in place, so it is the column
    # that reports where the value came from, and an accessor follows it.
    @john.color = "red"
    assert_not @john.color_came_from_user?
    assert_not @john.settings_came_from_user?

    @john.settings = { "color" => "blue" }
    assert_predicate @john, :color_came_from_user?
    assert_predicate @john, :settings_came_from_user?
  end

  test "a write changes the stored hash in place" do
    settings = @john.settings

    @john.color = "red"

    assert_same settings, @john.settings
    assert_equal "red", settings["color"]
  end

  test "a write to a store that is nil builds a hash for it" do
    @john.settings = nil

    @john.color = "red"
    @john.save!

    assert_equal({ "color" => "red" }, @john.reload.settings)
  end

  test "reading an accessor raises when its store was not selected" do
    john = Admin::User.select(:id).find(@john.id)

    assert_raises(ActiveModel::MissingAttributeError) { john.color }
  end

  test "writing an accessor raises when its store was not selected" do
    @john.update!(favorite_food: "Pizza")
    john = Admin::User.select(:id).find(@john.id)

    assert_raises(ActiveModel::MissingAttributeError) { john.color = "red" }
    assert_raises(ActiveModel::MissingAttributeError) { john.update!(color: "red") }

    @john.reload
    assert_equal "black", @john.color
    assert_equal "Pizza", @john.favorite_food
  end

  test "writing an accessor on a frozen record raises" do
    @john.freeze

    assert_raises(FrozenError) { @john.color = "red" }
  end

  test "an accessor can be declared on an aliased store name" do
    model = Class.new(Admin::User) do
      alias_attribute :prefs, :settings
      store_accessor :prefs, :shade
    end

    user = model.new(shade: "blue")

    assert_equal "blue", user.shade
    assert_equal({ "shade" => "blue" }, user.settings)
  end

  test "clearing a change names the store column rather than a key" do
    user = Admin::User.create!(color: "black")
    user.color = "blue"

    user.send(:clear_attribute_changes, ["color"])

    assert_predicate user, :color_changed?

    user.send(:clear_attribute_changes, ["settings"])

    assert_not_predicate user, :color_changed?
    assert_not_predicate user, :settings_changed?
  end

  test "an accessor declared after a record was built reaches later records" do
    model = Class.new(Admin::User)
    built_before = model.new
    built_before.color
    model.store_accessor :settings, :late_key

    assert_raises(NoMethodError) { built_before.late_key = "value" }
    assert_equal "value", model.new(late_key: "value").late_key
  end

  test "an accessor can be declared after the columns are reset" do
    model = Class.new(Admin::User)
    model.new.color
    model.reset_column_information
    model.store_accessor :settings, :late_key

    user = model.new(late_key: "value")

    assert_equal "value", user.late_key
    assert_equal({ "late_key" => "value" }, user.settings)
  end

  test "becomes keeps the accessors reading the store" do
    other = Class.new(Admin::User) do
      def self.name
        "StoreTest::Other"
      end
    end

    user = Admin::User.new(favorite_food: "Pizza").becomes(other)

    assert_equal "Pizza", user.favorite_food
    assert_equal({ "favorite_food" => "Pizza" }, user.settings)
  end

  test "becomes keeps the accessors reading the store once the dirty tracker is built" do
    other = Class.new(Admin::User) do
      def self.name
        "StoreTest::Tracked"
      end
    end

    user = Admin::User.new(favorite_food: "Pizza")
    user.changed?

    user = user.becomes(other)

    assert_equal "Pizza", user.favorite_food
    assert_predicate user, :favorite_food_changed?
    assert_equal [nil, "Pizza"], user.favorite_food_change
  end

  test "the query method reports presence for a value that is not a string" do
    model = Class.new(Admin::User) do
      store_accessor :settings, :tags
    end

    assert_predicate model.new(tags: ["a"]), :tags?
    assert_not_predicate model.new(tags: []), :tags?
    assert_predicate model.new(tags: { "a" => 1 }), :tags?
    assert_not_predicate model.new, :tags?
  end

  test "restoring an accessor removes a key the store column was loaded without" do
    user = Admin::User.create!(color: "black")
    user.favorite_food = "Pizza"

    assert_equal({ "color" => "black", "favorite_food" => "Pizza" }, user.settings)

    user.restore_favorite_food!

    assert_nil user.favorite_food
    assert_equal({ "color" => "black" }, user.settings)
    assert_not_predicate user, :settings_changed?
    assert_empty user.changed
  end

  test "restoring an accessor puts back the value the store column was loaded with" do
    user = Admin::User.create!(favorite_food: "Pizza")
    user.favorite_food = "Sushi"
    user.restore_favorite_food!

    assert_equal "Pizza", user.favorite_food
    assert_equal({ "favorite_food" => "Pizza" }, user.settings)
    assert_not_predicate user, :settings_changed?
  end

  test "reads and writes go through the type's accessor" do
    prefixing = Class.new(ActiveRecord::Store::StringKeyedHashAccessor) do
      def self.get(store_object, key)
        super store_object, "x-#{key}"
      end

      def self.set(store_object, key, value)
        super store_object, "x-#{key}", value
      end
    end
    prefixing_type = Class.new(ActiveRecord::Type::Json) do
      define_method(:accessor) { prefixing }
    end

    model = Class.new(Admin::User) do
      def self.name; "AdminUserWithPrefixingAccessor"; end
      attribute :json_options, prefixing_type.new
      store_accessor :json_options, :kind
    end

    record = model.new
    record.kind = "prefixed"

    assert_equal({ "x-kind" => "prefixed" }, record.json_options)
    assert_equal "prefixed", record.kind
  end

  test "a symbol keyed store is written under the key it already has" do
    model = Class.new(ActiveRecord::Base) do
      def self.name; "AdminUserWithSymbolKeyedStore"; end
      self.table_name = "admin_users"
      serialize :settings, type: Hash, coder: YAML
      store_accessor :settings, :color
    end

    record = model.new(settings: { color: "black" })

    assert_equal "black", record.color

    record.color = "red"

    assert_equal({ color: "red" }, record.settings)
  end

  test "changes to be saved for accessors" do
    assert_not @john.will_save_change_to_color?
    assert_nil @john.color_change_to_be_saved
    assert_equal "black", @john.color_in_database

    @john.color = "red"

    assert_predicate @john, :will_save_change_to_color?
    assert_equal ["black", "red"], @john.color_change_to_be_saved
    assert_equal "black", @john.color_in_database
  end

  test "previous changes for accessors" do
    @john.color = "red"
    @john.save!

    assert_predicate @john, :color_previously_changed?
    assert_equal ["black", "red"], @john.color_previous_change
    assert_equal "black", @john.color_previously_was
  end

  test "restoring an accessor" do
    @john.color = "red"
    @john.restore_color!

    assert_equal "black", @john.color
    assert_not_predicate @john, :color_changed?
    assert_not_predicate @john, :settings_changed?
  end

  test "_will_change! on an accessor does not mark the store as changed" do
    # An accessor has no column of its own, so forcing a change on it is not
    # something the store, and therefore the save, can see.
    @john.color_will_change!
    assert_not_predicate @john, :settings_changed?
    assert_empty @john.changed

    @john.settings_will_change!
    assert_predicate @john, :settings_changed?
  end

  test "store accessors are readable through becomes" do
    became = @john.becomes(Class.new(Admin::User))

    assert_equal "black", became.color
    assert_equal "Quinn", became.parent_name
  end

  test "store accessors declared by the class being become are readable" do
    @john.settings["nickname"] = "Johnny"

    became = @john.becomes(Class.new(Admin::User) { store_accessor :settings, :nickname })

    assert_equal "Johnny", became.nickname
  end

  test "writing a store accessor through becomes affects both instances" do
    became = @john.becomes(Class.new(Admin::User))
    became.color = "blue"

    assert_equal "blue", became.color
    assert_equal "blue", @john.color
    assert_equal "blue", @john.settings["color"]
  end

  CAMELIZE_STORE_KEY = ->(key) { key.camelize(:lower) }

  test "key_transform transforms the key the accessors it is declared with read and write" do
    model = Class.new(Admin::User) do
      store_accessor :settings, :favorite_drink, key_transform: CAMELIZE_STORE_KEY
    end

    user = model.new(favorite_drink: "Coffee")

    assert_equal "Coffee", user.favorite_drink
    assert_equal({ "favoriteDrink" => "Coffee" }, user.settings)
  end

  test "key_transform applies to no key the declaration does not name" do
    model = Class.new(Admin::User) do
      store_accessor :settings, :favorite_drink, key_transform: CAMELIZE_STORE_KEY
    end

    # `favorite_food` is declared on the superclass, without a transform, and
    # shares the store: one store can hold keys spelled both ways.
    user = model.new(favorite_drink: "Coffee", favorite_food: "Pizza")

    assert_equal({ "favoriteDrink" => "Coffee", "favorite_food" => "Pizza" }, user.settings)
  end

  test "key_transform is taken by store" do
    model = Class.new(ActiveRecord::Base) do
      def self.name; "AdminUserWithTransformedStore"; end
      self.table_name = "admin_users"
      store :settings, accessors: [:favorite_food], coder: JSON, key_transform: CAMELIZE_STORE_KEY
    end

    user = model.new(favorite_food: "Pizza")

    assert_equal "Pizza", user.favorite_food
    assert_equal({ "favoriteFood" => "Pizza" }, user.settings)
  end

  test "key_transform is taken by a store on a structured column" do
    if current_adapter?(:Mysql2Adapter, :TrilogyAdapter) && ActiveRecord::Base.lease_connection.mariadb?
      skip "MariaDB doesn't support JSON store_accessor"
    end

    model = Class.new(ActiveRecord::Base) do
      def self.name; "AdminUserWithTransformedJsonStore"; end
      self.table_name = "admin_users"
      store_accessor :json_options, :enable_friend_requests, key_transform: CAMELIZE_STORE_KEY
    end

    user = model.new(enable_friend_requests: true)

    assert_equal true, user.enable_friend_requests
    assert_equal({ "enableFriendRequests" => true }, user.json_options)
  end

  test "key_transform is inherited" do
    superclass = Class.new(Admin::User) do
      store_accessor :settings, :favorite_drink, key_transform: CAMELIZE_STORE_KEY
    end
    model = Class.new(superclass)

    assert_equal({ "favoriteDrink" => "Coffee" }, model.new(favorite_drink: "Coffee").settings)
  end

  test "key_transform transforms the key, not the accessor name" do
    model = Class.new(Admin::User) do
      store_accessor :settings, :favorite_drink, prefix: true, key_transform: CAMELIZE_STORE_KEY
    end

    user = model.new(settings_favorite_drink: "Coffee")

    assert_equal "Coffee", user.settings_favorite_drink
    assert_equal({ "favoriteDrink" => "Coffee" }, user.settings)
  end

  test "key_transform tracks changes under the transformed key" do
    model = Class.new(Admin::User) do
      store_accessor :settings, :favorite_drink, key_transform: CAMELIZE_STORE_KEY
    end

    user = model.create!(favorite_drink: "Coffee")
    user.favorite_drink = "Tea"

    assert_predicate user, :favorite_drink_changed?
    assert_equal ["Coffee", "Tea"], user.favorite_drink_change
    assert_equal "Coffee", user.favorite_drink_was
    assert_equal "Tea", user.read_attribute(:favorite_drink)
    assert_not_includes user.attribute_names, "favorite_drink"

    user.save!

    assert_predicate user, :saved_change_to_favorite_drink?
    assert_equal ["Coffee", "Tea"], user.saved_change_to_favorite_drink
    assert_equal "Coffee", user.favorite_drink_before_last_save
  end

  test "a store accessor named after a column reads and writes the store" do
    model = Class.new(Admin::User) do
      store_accessor :settings, :name
    end

    user = model.new(name: "from the store")

    assert_equal "from the store", user.name
    assert_equal({ "name" => "from the store" }, user.settings)
    assert_equal "from the store", user.read_attribute(:name)
  end

  test "a store accessor named after a declared attribute reads and writes the store" do
    model = Class.new(Admin::User) do
      attribute :pin, :string
      store_accessor :settings, :pin
    end

    user = model.create!(pin: "1234")

    assert_equal({ "pin" => "1234" }, user.settings)

    user = model.find(user.id)

    assert_equal "1234", user.pin
    assert_equal({ "pin" => "1234" }, user.settings)
  end
end
