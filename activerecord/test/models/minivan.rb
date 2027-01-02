# frozen_string_literal: true

class Minivan < ActiveRecord::Base
  self.primary_key = :minivan_id

  belongs_to :speedometer
  has_one :dashboard, through: :speedometer
  has_one :named_dashboard, -> { where.not(name: nil) }, through: :speedometer, source: :dashboard

  attr_readonly :color
end
