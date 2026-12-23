# frozen_string_literal: true

require "active_support/core_ext/hash/indifferent_access"
require "active_support/ractors"

module ActionController # :nodoc:
  module AllowBrowser
    extend ActiveSupport::Concern

    module ClassMethods
      DEFAULT_UNSUPPORTED_BROWSER_RESPONSE = ActiveSupport::Ractors.shareable_lambda do
        render file: Rails.root.join("public/406-unsupported-browser.html"), layout: false, status: :not_acceptable
      end
      private_constant :DEFAULT_UNSUPPORTED_BROWSER_RESPONSE

      # Specify the browser versions that will be allowed to access all actions (or
      # some, as limited by `only:` or `except:`). Only browsers matched in the hash
      # or named set passed to `versions:` will be blocked if they're below the
      # versions specified. This means that all other browsers, as well as agents that
      # aren't reporting a user-agent header, will be allowed access.
      #
      # User agents that identify themselves as bots are also allowed access, even when
      # they report a browser version below the minimum.
      #
      # A browser that's blocked will by default be served the file in
      # public/406-unsupported-browser.html with an HTTP status code of "406 Not
      # Acceptable".
      #
      # In addition to specifically named browser versions, you can also pass
      # `:modern` as the set to restrict support to browsers natively supporting webp
      # images, web push, badges, import maps, CSS nesting, and CSS :has. This
      # includes Safari 17.2+, Chrome 120+, Firefox 121+, Opera 106+ (80+ on Android).
      #
      # On Android, Opera has version numbers of its own. When it's below the minimum
      # version of Opera, it's still allowed if the version of Chrome it's based on
      # meets the minimum version of Chrome.
      #
      # You can use https://caniuse.com to check for browser versions supporting the
      # features you use.
      #
      # You can use `ActiveSupport::Notifications` to subscribe to events of browsers
      # being blocked using the `browser_block.action_controller` event name.
      #
      # Examples:
      #
      #     class ApplicationController < ActionController::Base
      #       # Allow only browsers natively supporting webp images, web push, badges, import maps, CSS nesting, and CSS :has
      #       allow_browser versions: :modern
      #     end
      #
      #     class ApplicationController < ActionController::Base
      #       # Allow only browsers natively supporting webp images, web push, badges, import maps, CSS nesting, and CSS :has
      #       allow_browser versions: :modern, block: :handle_outdated_browser
      #
      #       private
      #         def handle_outdated_browser
      #           render file: Rails.root.join("public/custom-error.html"), status: :not_acceptable
      #         end
      #     end
      #
      #     class ApplicationController < ActionController::Base
      #       # All versions of Chrome and Opera will be allowed, but no versions of "internet explorer" (ie). Safari needs to be 16.4+ and Firefox 121+.
      #       allow_browser versions: { safari: 16.4, firefox: 121, ie: false }
      #     end
      #
      #     class MessagesController < ApplicationController
      #       # In addition to the browsers blocked by ApplicationController, also block Opera below 104 and Chrome below 119 for the show action.
      #       allow_browser versions: { opera: 104, chrome: 119 }, only: :show
      #     end
      def allow_browser(versions:, block: nil, **options)
        require "useragent" unless defined?(::UserAgent)

        before_action -> { allow_browser(versions: versions, block: block || DEFAULT_UNSUPPORTED_BROWSER_RESPONSE) }, **options
      end
    end

    private
      def allow_browser(versions:, block:)
        if BrowserBlocker.new(request, versions: versions).blocked?
          ActiveSupport::Notifications.instrument("browser_block.action_controller", request: request, versions: versions) do
            block.is_a?(Symbol) ? send(block) : instance_exec(&block)
          end
        end
      end

      class BrowserBlocker # :nodoc:
        SETS = {
          modern: { safari: 17.2, chrome: 120, firefox: 121, opera: 106, ie: false }.freeze
        }.freeze

        EXPANDED_SETS = SETS.transform_values { |set| set.with_indifferent_access.freeze }.freeze

        attr_reader :request, :versions

        def initialize(request, versions:)
          @request, @versions = request, versions
        end

        def blocked?
          user_agent_version_reported? && unsupported_browser?
        end

        private
          def parsed_user_agent
            @parsed_user_agent ||= UserAgent.parse(request.user_agent)
          end

          # UserAgent works out the version and the browser again each time they're
          # read, so they're read once.
          def user_agent_version
            @user_agent_version ||= parsed_user_agent.version
          end

          def user_agent_version_reported?
            request.user_agent.present? && user_agent_version.to_s.present?
          end

          def unsupported_browser?
            version_guarded_browser? && version_below_minimum_required? && !bot?
          end

          def version_guarded_browser?
            minimum_browser_version_for_browser != nil
          end

          # UserAgent looks for "bot" only in the comments and in one of the products.
          def bot?
            parsed_user_agent.bot? || parsed_user_agent.any? { |agent| agent.product.match?(/bot\z/i) }
          end

          def version_below_minimum_required?
            if minimum_browser_version_for_browser
              user_agent_version < UserAgent::Version.new(minimum_browser_version_for_browser.to_s) &&
                !opera_for_android_on_supported_chrome?
            else
              true
            end
          end

          def minimum_browser_version_for_browser
            return @minimum_browser_version_for_browser if defined?(@minimum_browser_version_for_browser)
            @minimum_browser_version_for_browser = expanded_versions[normalized_browser_name]
          end

          def expanded_versions
            @expanded_versions ||= EXPANDED_SETS[versions] || versions.with_indifferent_access
          end

          def normalized_browser_name
            @normalized_browser_name ||= case name = parsed_user_agent.browser.downcase
            when "internet explorer" then "ie"
            else name
            end
          end

          # Opera for Android has version numbers of its own, lower than the desktop
          # ones for the same version of Chrome.
          def opera_for_android_on_supported_chrome?
            normalized_browser_name == "opera" && request.user_agent.include?("Android") &&
              expanded_versions[:chrome] && parsed_user_agent.respond_to?(:chrome) &&
              parsed_user_agent.chrome.version >= UserAgent::Version.new(expanded_versions[:chrome].to_s)
          end
      end
  end
end
