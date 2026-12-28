# frozen_string_literal: true

require_relative "../../abstract_unit"
require "active_support/core_ext/pathname/blank"

class PathnameBlankTest < ActiveSupport::TestCase
  def test_blank
    assert_true Pathname.new("").blank?
    assert_false Pathname.new("test").blank?
    assert_false Pathname.new(" ").blank?
  end
end
