# frozen_string_literal: true

gem "capybara", ">= 3.26"

require "capybara/dsl"
require "capybara/minitest"
require "action_controller"
require "rack/builder"
require "action_dispatch/system_testing/driver"
require "action_dispatch/system_testing/browser"
require "action_dispatch/system_testing/server"
require "action_dispatch/system_testing/url_helpers_proxy"
require "action_dispatch/system_testing/test_helpers/screenshot_helper"
require "action_dispatch/system_testing/pending_responses"
require "action_dispatch/system_testing/test_helpers/setup_and_teardown"

module ActionDispatch
  # # System Testing
  #
  # System tests let you test applications in the browser. Because system tests
  # use a real browser experience, you can test all of your JavaScript easily from
  # your test suite.
  #
  # To create a system test in your application, extend your test class from
  # `ApplicationSystemTestCase`. System tests use Capybara as a base and allow you
  # to configure the settings through the `application_system_test_case.rb` file,
  # which is created when you generate your first system test.
  #
  # Here is an example system test:
  #
  #     require "application_system_test_case"
  #
  #     class Users::CreateTest < ApplicationSystemTestCase
  #       test "adding a new user" do
  #         visit users_path
  #         click_on 'New User'
  #
  #         fill_in 'Name', with: 'Arya'
  #         click_on 'Create User'
  #
  #         assert_text 'Arya'
  #       end
  #     end
  #
  # When generating system tests, an
  # `application_system_test_case.rb` file will also be generated containing the
  # base class for system testing. This is where you can change the driver, add
  # Capybara settings, and other configuration for your system tests.
  #
  #     require "test_helper"
  #
  #     class ApplicationSystemTestCase < ActionDispatch::SystemTestCase
  #       driven_by :selenium, using: :chrome, screen_size: [1400, 1400]
  #     end
  #
  # By default, `ActionDispatch::SystemTestCase` is driven by the Selenium driver,
  # with the Chrome browser, and a browser size of 1400x1400.
  #
  # Changing the driver configuration options is easy. Let's say you want to use
  # the Firefox browser instead of Chrome. In your
  # `application_system_test_case.rb` file add the following:
  #
  #     require "test_helper"
  #
  #     class ApplicationSystemTestCase < ActionDispatch::SystemTestCase
  #       driven_by :selenium, using: :firefox
  #     end
  #
  # `driven_by` has a required argument for the driver name. The keyword arguments
  # are `:using` for the browser and `:screen_size` to change the size of the
  # browser screen. These two options are not applicable for headless drivers and
  # will be silently ignored if passed.
  #
  # Headless browsers such as headless Chrome and headless Firefox are also
  # supported. You can use these browsers by setting the `:using` argument to
  # `:headless_chrome` or `:headless_firefox`.
  #
  # To use a headless driver, like Cuprite, update your Gemfile to use Cuprite
  # instead of Selenium and then declare the driver name in the
  # `application_system_test_case.rb` file. In this case, you would leave out the
  # `:using` option because the driver is headless, but you can still use
  # `:screen_size` to change the size of the browser screen, also you can use
  # `:options` to pass options supported by the driver. Please refer to your
  # driver documentation to learn about supported options.
  #
  #     require "test_helper"
  #     require "capybara/cuprite"
  #
  #     class ApplicationSystemTestCase < ActionDispatch::SystemTestCase
  #       driven_by :cuprite, screen_size: [1400, 1400], options:
  #         { js_errors: true }
  #     end
  #
  # Some drivers require browser capabilities to be passed as a block instead of
  # through the `options` hash.
  #
  # As an example, if you want to add mobile emulation on chrome, you'll have to
  # create an instance of selenium's `Chrome::Options` object and add capabilities
  # with a block.
  #
  # The block will be passed an instance of `<Driver>::Options` where you can
  # define the capabilities you want. Please refer to your driver documentation to
  # learn about supported options.
  #
  #     class ApplicationSystemTestCase < ActionDispatch::SystemTestCase
  #       driven_by :selenium, using: :chrome, screen_size: [1024, 768] do |driver_option|
  #         driver_option.add_emulation(device_name: 'iPhone 6')
  #         driver_option.add_extension('path/to/chrome_extension.crx')
  #       end
  #     end
  #
  # Because `ActionDispatch::SystemTestCase` is a shim between Capybara and Rails,
  # any driver that is supported by Capybara is supported by system tests as long
  # as you include the required gems and files.
  #
  # `ActionDispatch::SystemTestCase` is the Capybara-based system testing class.
  # `ActionDispatch::ServerSystemTestCase` provides a Capybara-agnostic
  # alternative for browser automation tools that want Rails to boot a test
  # server directly.
  class SystemTestCase < ActiveSupport::TestCase
    include Capybara::DSL
    include Capybara::Minitest::Assertions
    include SystemTesting::UrlHelpersProxy
    include SystemTesting::TestHelpers::SetupAndTeardown
    include SystemTesting::TestHelpers::ScreenshotHelper

    DEFAULT_HOST = "http://127.0.0.1"

    def initialize(*) # :nodoc:
      super
      self.class.driven_by(:selenium) unless self.class.driver?
      self.class.driver.use
      self.class.use_app
    end

    def self.start_application # :nodoc:
      @default_app = Capybara.app = SystemTesting::PendingResponses.new(
        Rack::Builder.new do
          map "/" do
            run Rails.application
          end
        end
      )

      SystemTesting::Server.new.run
    end

    # Serves the app given to `served_by`, or else the Rails application. An app
    # set with `Capybara.app=` is left as it is.
    def self.use_app # :nodoc:
      if app
        Capybara.app = app
      elsif Capybara.app.is_a?(SystemTesting::PendingResponses)
        Capybara.app = SystemTestCase.default_app
      end
    end

    singleton_class.attr_reader :default_app # :nodoc:

    class_attribute :driver, instance_accessor: false
    class_attribute :app, instance_accessor: false # :nodoc:

    # System Test configuration options
    #
    # The default settings are Selenium, using Chrome, with a screen size of
    # 1400x1400.
    #
    # Examples:
    #
    #     driven_by :cuprite
    #
    #     driven_by :selenium, screen_size: [800, 800]
    #
    #     driven_by :selenium, using: :chrome
    #
    #     driven_by :selenium, using: :headless_chrome
    #
    #     driven_by :selenium, using: :firefox
    #
    #     driven_by :selenium, using: :headless_firefox
    def self.driven_by(driver, using: :chrome, screen_size: [1400, 1400], options: {}, &capabilities)
      driver_options = { using: using, screen_size: screen_size, options: options }

      self.driver = SystemTesting::Driver.new(driver, **driver_options, &capabilities)
    end

    # Configuration for the System Test application server.
    #
    # By default the server listens on localhost, on a random port, and serves
    # the Rails application. `:host` and `:port` set where it listens:
    #
    #     served_by host: "0.0.0.0", port: 3001
    #
    # `:app` sets the Rack application it serves, for example to serve files
    # next to the Rails application:
    #
    #     served_by app: Rack::Builder.new {
    #       map("/fixtures") { run Rack::Files.new(Rails.root.join("test/fixtures/files")) }
    #       run Rails.application
    #     }
    #
    # Like the Rails application, the app's responses, streamed ones included,
    # finish before a test is torn down.
    def self.served_by(host: nil, port: nil, app: nil)
      Capybara.server_host = host if host
      Capybara.server_port = port if port
      self.app = SystemTesting::PendingResponses.new(app) if app
    end

    private
      def url_helpers
        @url_helpers ||=
          if ActionDispatch.test_app
            Class.new do
              include ActionDispatch.test_app.routes.url_helpers
              include ActionDispatch.test_app.routes.mounted_helpers

              def url_options
                default_url_options.reverse_merge(host: app_host)
              end

              def app_host
                Capybara.app_host || Capybara.current_session.server_url || DEFAULT_HOST
              end
            end.new
          end
      end
  end
end

ActiveSupport.run_load_hooks :action_dispatch_system_test_case, ActionDispatch::SystemTestCase
ActionDispatch::SystemTestCase.start_application
