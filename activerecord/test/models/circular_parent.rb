# frozen_string_literal: true

class CircularParent < ActiveRecord::Base
  self.table_name = "circular_parents"

  has_one :child, class_name: "CircularChild", foreign_key: :parent_id, inverse_of: :parent, autosave: true
  belongs_to :grandparent, class_name: "CircularGrandparent", inverse_of: :parent, autosave: true

  @@after_save_foo = 0
  @@after_validation_foo = 0

  after_save -> { @@after_save_foo += 1 }
  after_validation -> { @@after_validation_foo += 1 }
end
