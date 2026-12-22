# frozen_string_literal: true

require_relative "../abstract_unit"
require "active_support/core_ext/regexp"

class RegexpExtAccessTests < ActiveSupport::TestCase
  def test_multiline
    assert_true(//m.multiline?)
    assert_false(//.multiline?)
    assert_false(/(?m:)/.multiline?)
  end
end
