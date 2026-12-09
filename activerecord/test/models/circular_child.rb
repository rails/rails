# frozen_string_literal: true

class CircularChild < ActiveRecord::Base
  self.table_name = "circular_children"

  belongs_to :parent, class_name: "CircularParent", inverse_of: :child, autosave: true
end
