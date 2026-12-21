# frozen_string_literal: true

require "date"

class DateTime # :nodoc:
  # No DateTime is ever blank:
  #
  # ```
  # DateTime.now.blank? # => false
  # ```
  #
  #: () -> false
  def blank?
    false
  end

  def present?
    true
  end
end
