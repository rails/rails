# frozen_string_literal: true

require_relative "../../abstract_unit"
require "active_support/core_ext/date/acts_like"
require "active_support/core_ext/string/behavior"
require "active_support/core_ext/time/acts_like"
require "active_support/core_ext/date_time/acts_like"
require "active_support/core_ext/object/acts_like"

class ObjectTests < ActiveSupport::TestCase
  class DuckTime
    def acts_like_time?
      true
    end
  end

  class Stringish < String
  end

  class DuckString
    def acts_like_string?
      true
    end
  end

  def test_duck_typing
    object = Object.new
    time   = Time.now
    date   = Date.today
    dt     = DateTime.new
    duck   = DuckTime.new

    assert_false object.acts_like?(:time)
    assert_false object.acts_like?(:date)

    assert_true time.acts_like?(:time)
    assert_false time.acts_like?(:date)

    assert_false date.acts_like?(:time)
    assert_true date.acts_like?(:date)

    assert_true dt.acts_like?(:time)
    assert_true dt.acts_like?(:date)

    assert_true duck.acts_like?(:time)
    assert_false duck.acts_like?(:date)
  end

  def test_acts_like_string
    string = Stringish.new
    duck_string = DuckString.new

    assert_true string.acts_like?(:string)
    assert_false string.acts_like?(:invalid)

    assert_true duck_string.acts_like?(:string)
    assert_false duck_string.acts_like?(:invalid)
  end
end
