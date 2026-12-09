# frozen_string_literal: true

class CircularGrandparent < ActiveRecord::Base
  self.table_name = "circular_grandparents"

  has_one :parent, class_name: "CircularParent", foreign_key: :grandparent_id, inverse_of: :grandparent, autosave: true
end
