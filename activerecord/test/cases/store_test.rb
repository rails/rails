# frozen_string_literal: true

require "cases/helper"
require "models/admin"
require "models/admin/user"
require "models/admin/user_json"
require "models/account"
require "models/keyboard"

# Stands in for a coder that hands out a value the accessor must not mutate.
class FrozenHashCoder # :nodoc:
  def self.dump(object)
    YAML.dump(object)
  end

  def self.load(payload)
    (payload ? YAML.unsafe_load(payload) : {}).freeze
  end
end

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

    user.save!

    assert_predicate user, :saved_change_to_favorite_drink?
    assert_equal ["Coffee", "Tea"], user.saved_change_to_favorite_drink
    assert_equal "Coffee", user.favorite_drink_before_last_save
  end

  test "normalizes applies to a store accessor" do
    model = Class.new(Admin::User) do
      normalizes :homepage, with: ->(homepage) { homepage.strip.downcase }
    end

    user = model.new(homepage: "  37SIGNALS.COM \n")

    assert_equal "37signals.com", user.homepage
    assert_equal({ "homepage" => "37signals.com" }, user.settings)
  end

  test "normalizes is not applied to a store accessor read from the database" do
    model = Class.new(Admin::User) do
      normalizes :homepage, with: ->(homepage) { homepage.strip.downcase }
    end

    @john.update!(homepage: "  37SIGNALS.COM \n")

    assert_equal "  37SIGNALS.COM \n", model.find(@john.id).homepage
  end

  test "normalizing a store accessor does not give it an attribute" do
    model = Class.new(Admin::User) do
      normalizes :homepage, with: ->(homepage) { homepage.strip.downcase }
    end

    assert_not_includes model.attribute_names, "homepage"
    assert_not model.has_attribute?(:homepage)
    assert_not_includes model.new.as_json.keys, "homepage"
  end

  test "an accessor added to a loaded model keeps the attribute methods of existing records" do
    model = Class.new(ActiveRecord::Base) do
      self.table_name = "admin_users"
      store :settings
      def name = super.upcase
    end
    user = model.find(@john.id)
    model.store_accessor :settings, :scratch

    assert_equal "JOHN DOE", user.name
  end

  test "an accessor added to a loaded model can't share its name with an encrypted attribute" do
    model = Class.new(Admin::User) { encrypts :name }
    model.new
    model.store_accessor :settings, :name

    assert_raises(ActiveRecord::Encryption::Errors::Configuration) { model.new }
  end

  test "an accessor on a singleton class" do
    user = Admin::User.new
    user.singleton_class.store_accessor :settings, :scratch
    user.scratch = "value"

    assert_equal "value", user.scratch
    assert_equal [nil, "value"], user.scratch_change_to_be_saved
  end

  test "normalizing an accessor named after a column raises" do
    error = assert_raises ActiveRecord::ConfigurationError do
      Class.new(Admin::User) do
        store_accessor :settings, :name
        normalizes :name, with: ->(name) { name.strip }
      end.new
    end

    assert_match(/`normalizes :name`/, error.message)
  end

  test "an accessor named after a method Active Record defines raises" do
    assert_raises ActiveRecord::DangerousAttributeError do
      Class.new(Admin::User) { store_accessor :settings, :save }
    end
  end

  test "normalize_value_for returns the normalized value of a store accessor" do
    model = Class.new(Admin::User) do
      normalizes :homepage, with: ->(homepage) { homepage.strip.downcase }
    end

    assert_equal "37signals.com", model.normalize_value_for(:homepage, "  37SIGNALS.COM \n")
  end

  test "normalizes declared before the accessor it names raises" do
    error = assert_raises ArgumentError do
      Class.new(Admin::User) do
        normalizes :favorite_drink, with: ->(drink) { drink.strip.downcase }
        store_accessor :settings, :favorite_drink
      end
    end

    assert_match(/Declare `normalizes :favorite_drink`/, error.message)
  end

  test "normalizes composes and takes apply_to_nil for a store accessor" do
    model = Class.new(Admin::User) do
      normalizes :homepage, with: ->(homepage) { homepage.to_s.strip }
      normalizes :homepage, with: ->(homepage) { homepage.upcase }
      normalizes :favorite_food, with: ->(food) { food || "anything" }, apply_to_nil: true
    end

    user = model.new(homepage: "  37signals.com ", favorite_food: nil)

    assert_equal "37SIGNALS.COM", user.homepage
    assert_equal "anything", user.favorite_food
  end

  test "normalizes applies to a store accessor renamed by prefix" do
    model = Class.new(Admin::User) do
      normalizes :parent_name, with: ->(name) { name.strip.downcase }
    end

    assert_equal "quinn", model.new(parent_name: "  QUINN \n").parent_name
  end

  test "normalizing a store accessor leaves a column of the same model alone" do
    model = Class.new(Admin::User) do
      normalizes :name, with: ->(name) { name.strip.upcase }
      normalizes :homepage, with: ->(homepage) { homepage.strip.downcase }
    end

    user = model.new(name: "  john doe ", homepage: "  37SIGNALS.COM \n")

    assert_equal "JOHN DOE", user.name
    assert_equal "37signals.com", user.homepage
    assert_includes model.attribute_names, "name"
    assert_not_includes model.attribute_names, "homepage"
  end

  test "dirty tracking of a normalized store accessor" do
    model = Class.new(Admin::User) do
      normalizes :homepage, with: ->(homepage) { homepage.strip.downcase }
    end

    @john.update!(homepage: "37signals.com")
    user = model.find(@john.id)
    user.homepage = "  BASECAMP.COM \n"

    assert_predicate user, :homepage_changed?
    assert_equal ["37signals.com", "basecamp.com"], user.homepage_change
    assert_equal "37signals.com", user.homepage_was
  end

  test "accessors have every dirty tracking method an attribute has" do
    not_generated = %w[ color_will_change! clear_color_change ]
    dirty_patterns = Admin::User.attribute_method_patterns.select do |pattern|
      ActiveRecord::AttributeMethods::Dirty.method_defined?(pattern.proxy_target) ||
        ActiveRecord::AttributeMethods::Dirty.private_method_defined?(pattern.proxy_target)
    end

    methods = dirty_patterns.map { |pattern| pattern.method_name("color") } - not_generated

    assert_includes methods, "color_in_database"
    assert_empty methods.reject { |name| @john.respond_to?(name) }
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

  test "from and to options for accessor changes" do
    @john.color = "red"

    assert @john.color_changed?(from: "black", to: "red")
    assert_not @john.color_changed?(from: "blue")
    assert_not @john.will_save_change_to_color?(to: "blue")

    @john.save!

    assert @john.saved_change_to_color?(from: "black", to: "red")
    assert_not @john.color_previously_changed?(to: "blue")
  end

  test "restoring an accessor puts back the stored value" do
    @john.color = "red"
    @john.restore_color!

    assert_equal "black", @john.color
    assert_not_predicate @john, :settings_changed?
  end

  test "restoring an accessor removes a key the store didn't have" do
    @john.favorite_food = "Pizza"
    @john.restore_favorite_food!

    assert_not @john.settings.key?(:favorite_food)
    assert_not_predicate @john, :settings_changed?
  end

  test "an accessor named after a column leaves the column alone" do
    model = Class.new(Admin::User) { store_accessor :settings, :name }
    user = model.find(@john.id)
    user.name = "from the store"

    assert_equal ["settings"], user.changed

    user.save!

    assert_equal "John Doe", Admin::User.where(id: @john.id).pick(:name)
    assert_equal "from the store", user.reload.name
  end

  test "incrementing a column that shares its name with an accessor" do
    model = Class.new(Admin::User) do
      store_accessor :settings, :account_id
      def account_id
        self[:account_id]
      end
    end
    Admin::User.where(id: @john.id).update_all(account_id: 5)
    @john.reload.update!(settings: { account_id: 100 })

    model.find(@john.id).increment!(:account_id)

    assert_equal 6, Admin::User.where(id: @john.id).pick(:account_id)
  end

  test "an accessor does not replace a column named like its _in_database method" do
    model = Class.new(Admin::User) { attribute :color_in_database, :boolean, default: false }

    assert_equal false, model.new(color: "red").color_in_database
  end

  test "_in_database of an accessor that shares its name with an attribute of a subclass" do
    model = Class.new(Admin::User) { attribute :color, :string, default: "from the attribute" }

    assert_equal "from the attribute", model.new.color_in_database
  end

  test "an accessor named id does not change which row is saved" do
    model = Class.new(Admin::User) { store_accessor :settings, :id }
    other = Admin::User.create!(name: "Other")
    @john.update!(settings: { id: other.id })

    model.find(@john.id).update!(color: "green")

    assert_equal "green", @john.reload.color
    assert_equal({}, other.reload.settings)
  end

  test "an accessor named id does not replace the primary key of another name" do
    model = Class.new(Keyboard) { store :name, accessors: [:id], coder: JSON }
    keyboard = model.create!(name: { id: "from the store" })

    assert_equal keyboard.key_number, keyboard.id_in_database
  end

  test "restoring a normalized accessor puts back the value as it was stored" do
    model = Class.new(Admin::User) do
      normalizes :homepage, with: ->(homepage) { homepage.strip.downcase }
    end
    @john.update!(homepage: "  37SIGNALS.COM \n")
    user = model.find(@john.id)
    user.homepage = "basecamp.com"
    user.restore_homepage!

    assert_equal "  37SIGNALS.COM \n", user.homepage
    assert_not_predicate user, :settings_changed?
  end

  test "from and to options of a normalized accessor are normalized" do
    model = Class.new(Admin::User) do
      normalizes :homepage, with: ->(homepage) { homepage.strip.downcase }
    end
    @john.update!(homepage: "37signals.com")
    user = model.find(@john.id)
    user.homepage = "basecamp.com"

    assert user.homepage_changed?(from: " 37SIGNALS.COM ", to: " BASECAMP.COM ")
    assert_not user.homepage_changed?(to: "37signals.com")

    user.save!

    assert user.saved_change_to_homepage?(from: " 37SIGNALS.COM ", to: " BASECAMP.COM ")
  end

  test "restoring an accessor on a null serialized column leaves it null" do
    model = Class.new(Admin::User) do
      serialize :settings, coder: JSON
    end
    user = model.find(model.create!(settings: nil).id)
    user.color = "red"
    user.restore_color!

    assert_nil user.settings
    assert_not_predicate user, :changed?
  end

  test "restoring an accessor on a null structured column leaves it null" do
    if current_adapter?(:Mysql2Adapter, :TrilogyAdapter) && ActiveRecord::Base.lease_connection.mariadb?
      skip "MariaDB doesn't support JSON store_accessor"
    end

    user = Admin::User.find(Admin::User.create!.id)
    user.enable_friend_requests = true
    user.restore_enable_friend_requests!

    assert_nil user.json_options
    assert_not_predicate user, :changed?
  end

  test "reading _previously_was after saving another attribute returns the value" do
    @john.update!(name: "Johnny")

    assert_not_predicate @john, :color_previously_changed?
    assert_equal "black", @john.color_previously_was
  end

  test "writing through an accessor keeps the symbol keys of a serialized Hash" do
    model = serialized_hash_model

    user = model.new(params: { color: "black" })
    user.color = "red"

    assert_equal({ color: "red" }, user.params)

    user.save!

    assert_equal({ color: "red" }, model.find(user.id).params)
    assert_equal "red", model.find(user.id).color
  end

  test "writing through an accessor keeps the string keys of a serialized Hash" do
    model = serialized_hash_model

    user = model.new(params: { "color" => "black" })
    user.color = "red"

    assert_equal({ "color" => "red" }, user.params)
  end

  test "writing through an accessor of an empty serialized Hash uses a string key" do
    model = serialized_hash_model(type: Hash)

    user = model.new
    user.color = "red"

    assert_equal({ "color" => "red" }, user.params)

    user.save!

    assert_equal({ "color" => "red" }, model.find(user.id).params)
  end

  test "writing a key a serialized Hash does not hold yet follows the keys it has" do
    model = serialized_hash_model

    user = model.new(params: { "color" => "black" })
    user.size = "large"

    assert_equal({ "color" => "black", "size" => "large" }, user.params)

    user = model.new(params: { color: "black" })
    user.size = "large"

    assert_equal({ color: "black", size: "large" }, user.params)
  end

  test "writing to a serialized Hash that already mixes key forms keeps the key it has" do
    model = serialized_hash_model

    user = model.new(params: { "color" => "black", size: "large" })
    user.size = "small"

    assert_equal({ "color" => "black", size: "small" }, user.params)
  end

  test "writing to a serialized Hash that holds both forms of a key reads the value back" do
    model = serialized_hash_model

    user = model.create!(params: { "color" => "black", color: "red" })
    user.color = "green"

    assert_equal "green", user.color
    assert_equal({ "color" => "green", color: "red" }, user.params)
    assert user.color_changed?
  end

  test "writing through an accessor of a null serialized column uses a string key" do
    model = serialized_hash_model

    user = model.new

    assert_nil user.params

    user.color = "red"

    assert_equal({ "color" => "red" }, user.params)

    user.save!

    assert_equal({ "color" => "red" }, model.find(user.id).params)
  end

  test "restoring an accessor of a serialized Hash follows the keys it has" do
    model = serialized_hash_model

    user = model.create!(params: { "color" => "black" })
    user.size = "large"
    user.restore_size!

    assert_equal({ "color" => "black" }, user.params)

    user.color = "red"
    user.restore_color!

    assert_equal({ "color" => "black" }, user.params)
  end

  test "writing through an accessor of a serialized JSON column uses a string key" do
    model = serialized_hash_model(coder: JSON)

    user = model.new
    user.color = "red"

    assert_equal({ "color" => "red" }, user.params)
    assert_equal "red", user.params["color"]

    user.save!

    assert_equal({ "color" => "red" }, model.find(user.id).params)
  end

  test "reading through an accessor of a serialized Hash gives back the stored value" do
    model = serialized_hash_model

    user = model.create!(params: { "nested" => { "x" => 1 } })
    user.reload

    assert_same user.params["nested"], user.nested
    assert_nil user.nested[:x]
    assert_equal 1, user.nested["x"]
  end

  test "mutating a value read through an accessor of a serialized Hash is saved" do
    model = serialized_hash_model

    user = model.create!(params: { tags: ["a"] })
    user.reload
    user.tags << "x"

    assert user.changed?

    user.save!

    assert_equal({ tags: ["a", "x"] }, model.find(user.id).params)
  end

  test "writing back a merged value read through an accessor of a serialized Hash" do
    model = serialized_hash_model

    user = model.create!(params: { nested: { x: 1 } })
    user.reload
    user.nested = user.nested.merge(y: 2)
    user.save!

    assert_equal({ nested: { x: 1, y: 2 } }, model.find(user.id).params)
  end

  test "reading through an accessor of a serialized column that holds no Hash gives nil" do
    model = serialized_hash_model

    user = model.create!(params: [1])
    user.reload

    assert_nil user.color
  end

  test "writing through an accessor of a serialized column that holds no Hash replaces it" do
    model = serialized_hash_model

    user = model.create!(params: [1])
    user.reload
    user.color = "red"

    assert_equal({ "color" => "red" }, user.params)

    user.save!

    assert_equal({ "color" => "red" }, model.find(user.id).params)
  end

  test "writing through an accessor of a serialized column that holds a String" do
    model = serialized_hash_model

    user = model.create!
    model.where(id: user.id).update_all(params: "")
    user = model.find(user.id)

    assert_equal "", user.params

    user.color = "red"

    assert_equal({ "color" => "red" }, user.params)
  end

  test "restoring an accessor of a serialized column that holds no Hash" do
    model = serialized_hash_model

    user = model.create!(params: [1])
    user.reload
    user.color = "red"
    user.restore_color!

    assert_equal({}, user.params)
  end

  test "writing an indifferent Hash through an accessor of a serialized Hash" do
    model = serialized_hash_model(type: Hash)

    user = model.new
    user.nested = ActiveSupport::HashWithIndifferentAccess.new(x: 1)
    user.save!

    assert_equal({ "nested" => { "x" => 1 } }, model.find(user.id).params)
  end

  test "writing through an accessor does not mutate the serialized Hash" do
    model = serialized_hash_model(coder: FrozenHashCoder)

    user = model.create!(params: { "color" => "black" })
    user.reload
    user.color = "red"

    assert_equal({ "color" => "red" }, user.params)
  end

  private
    def serialized_hash_model(coder: YAML, **options)
      Class.new(ActiveRecord::Base) do
        def self.name; "AdminUserWithSerializedHash"; end
        self.table_name = "admin_users"
        serialize :params, coder: coder, **options
        store_accessor :params, :color, :size, :nested, :tags
      end
    end
end
