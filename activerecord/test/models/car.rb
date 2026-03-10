# frozen_string_literal: true

require_relative "person"

class Car < ActiveRecord::Base
  belongs_to :person, counter_cache: true
  has_many :bulbs
  has_many :all_bulbs, -> { unscope(where: :name) }, class_name: "Bulb"
  has_many :all_bulbs2, -> { unscope(:where) }, class_name: "Bulb"
  has_many :other_bulbs, -> { unscope(where: :name).where(name: "other") }, class_name: "Bulb"
  has_many :old_bulbs, -> { rewhere(name: "old") }, class_name: "Bulb"
  has_many :bulbs_unscoping_car_id, -> { unscope(where: :car_id) }, class_name: "Bulb"
  has_many :funky_bulbs, class_name: "FunkyBulb", dependent: :destroy
  has_many :failed_bulbs, class_name: "FailedBulb", dependent: :destroy
  has_many :foo_bulbs, -> { where(name: "foo") }, class_name: "Bulb"
  has_many :awesome_bulbs, -> { awesome }, class_name: "Bulb"
  has_many :strict_replace_bulbs, class_name: "Bulb", strict_replace: true

  has_one :bulb
  has_one :any_bulb, -> { unscope(:where).order(:car_id) }, class_name: "Bulb"

  has_many :tires, counter_cache: :custom_tires_count
  has_many :engines, dependent: :destroy, inverse_of: :my_car
  has_many :wheels, as: :wheelable, dependent: :destroy

  has_many :price_estimates, as: :estimate_of

  scope :incl_tires, -> { includes(:tires) }
  scope :incl_engines, -> { includes(:engines) }

  scope :order_using_new_style,  -> { order("name asc") }

  attribute :wheels_owned_at, :datetime, default: -> { Time.now }
end

class CoolCar < Car
  default_scope { order("name desc") }
end

class FastCar < Car
  default_scope { order("name desc") }
end

class BrokenCar < Car
  after_save do
    raise ActiveRecord::Rollback
  end
end
