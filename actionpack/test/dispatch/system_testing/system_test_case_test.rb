# frozen_string_literal: true

require "abstract_unit"
require "support/system_helper"
require "selenium/webdriver"

class SetDriverToRackTestTest < DrivenByRackTest
  test "uses rack_test" do
    assert_equal :rack_test, Capybara.current_driver
  end
end

class OverrideSeleniumSubclassToRackTestTest < DrivenBySeleniumWithChrome
  driven_by :rack_test

  test "uses rack_test" do
    assert_equal :rack_test, Capybara.current_driver
  end
end

class OverrideDriverWithExplicitName < DrivenBySeleniumWithChrome
  driven_by :selenium, options: { name: :best_driver }

  test "uses specified driver name" do
    assert_equal :best_driver, Capybara.current_driver
  end
end

class SetDriverToSeleniumTest < DrivenBySeleniumWithChrome
  test "uses selenium" do
    assert_equal :selenium, Capybara.current_driver
  end
end

class SetDriverToSeleniumHeadlessChromeTest < DrivenBySeleniumWithHeadlessChrome
  test "uses selenium headless chrome" do
    assert_equal :selenium, Capybara.current_driver
  end
end

class SetDriverToSeleniumHeadlessFirefoxTest < DrivenBySeleniumWithHeadlessFirefox
  test "uses selenium headless firefox" do
    assert_equal :selenium, Capybara.current_driver
  end
end

class ServedByAppTest < DrivenByRackTest
  APP = ->(env) { [200, {}, ["served"]] }

  served_by app: APP

  test "serves the app" do
    visit "/"
    assert_text "served"
  end

  test "counts the responses of the app as pending" do
    _, _, body = Capybara.app.call({})

    assert_predicate ActionDispatch::SystemTesting::PendingResponses, :any?
    body.close
    assert_not_predicate ActionDispatch::SystemTesting::PendingResponses, :any?
  end
end

class ServedByAppInheritedTest < ServedByAppTest
  test "serves the app of the parent class" do
    visit "/"
    assert_text "served"
  end
end

class ServedByDefaultAppTest < DrivenByRackTest
  test "serves the Rails application" do
    assert_same ActionDispatch::SystemTestCase.default_app, Capybara.app
  end

  test "leaves an app set with Capybara.app= alone" do
    app = ->(env) { [200, {}, ["custom"]] }
    Capybara.app = app

    ServedByDefaultAppTest.use_app
    assert_same app, Capybara.app
  ensure
    Capybara.app = ActionDispatch::SystemTestCase.default_app
  end
end
