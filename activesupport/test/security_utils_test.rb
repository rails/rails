# frozen_string_literal: true

require_relative "abstract_unit"
require "active_support/security_utils"

class SecurityUtilsTest < ActiveSupport::TestCase
  def test_secure_compare_should_perform_string_comparison
    assert_true ActiveSupport::SecurityUtils.secure_compare("a", "a")
    assert_false ActiveSupport::SecurityUtils.secure_compare("a", "b")
  end

  def test_secure_compare_return_false_on_bytesize_mismatch
    assert_false ActiveSupport::SecurityUtils.secure_compare("a", "\u{ff41}")
  end

  def test_fixed_length_secure_compare_should_perform_string_comparison
    assert_true ActiveSupport::SecurityUtils.fixed_length_secure_compare("a", "a")
    assert_false ActiveSupport::SecurityUtils.fixed_length_secure_compare("a", "b")
  end

  def test_fixed_length_secure_compare_raise_on_length_mismatch
    assert_raises(ArgumentError) do
      ActiveSupport::SecurityUtils.fixed_length_secure_compare("a", "ab")
    end
  end
end
