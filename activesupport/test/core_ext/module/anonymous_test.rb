# frozen_string_literal: true

require_relative "../../abstract_unit"
require "active_support/core_ext/module/anonymous"

class AnonymousTest < ActiveSupport::TestCase
  test "an anonymous class or module are anonymous" do
    assert_true Module.new.anonymous?
    assert_true Class.new.anonymous?
  end

  test "a named class or module are not anonymous" do
    assert_false Kernel.anonymous?
    assert_false Object.anonymous?
  end
end
