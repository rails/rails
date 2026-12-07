# frozen_string_literal: true

module ActionDispatch
  module SystemTesting
    module TestHelpers
      module SetupAndTeardown # :nodoc:
        def before_teardown
          take_failed_screenshot
        ensure
          super
        end

        def after_teardown
          begin
            Capybara.reset_sessions!
          ensure
            PendingResponses.wait
          end
        ensure
          super
        end
      end
    end
  end
end
