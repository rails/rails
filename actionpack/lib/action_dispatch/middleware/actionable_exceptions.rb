# frozen_string_literal: true

require "uri"
require "active_support/actionable_error"

module ActionDispatch
  class ActionableExceptions # :nodoc:
    cattr_accessor :endpoint, default: "/rails/actions"

    def initialize(app)
      @app = app
    end

    def call(env)
      request = ActionDispatch::Request.new(env)
      return @app.call(env) unless actionable_request?(request)

      unless same_origin_request?(request)
        return [403, { Rack::CONTENT_TYPE => "text/plain; charset=utf-8" }, ["Cross-origin request forbidden"]]
      end

      ActiveSupport::ActionableError.dispatch(request.params[:error].to_s.safe_constantize, request.params[:action])

      redirect_to request.params[:location]
    end

    private
      def actionable_request?(request)
        request.get_header("action_dispatch.show_detailed_exceptions") && request.post? && request.path == endpoint
      end

      # The error page only posts to its own origin.
      def same_origin_request?(request)
        case request.get_header("HTTP_SEC_FETCH_SITE")
        when "same-origin"
          true
        when nil
          # Browsers omit Sec-Fetch-Site on insecure origins; check Origin instead.
          request.origin.nil? || request.origin == request.base_url
        else
          false
        end
      end

      def redirect_to(location)
        if path_on_this_host?(location)
          body = ""
        else
          return [400, { Rack::CONTENT_TYPE => "text/plain; charset=utf-8" }, ["Invalid redirection URI"]]
        end

        [302, {
          Rack::CONTENT_TYPE => "text/html; charset=#{Response.default_charset}",
          Rack::CONTENT_LENGTH => body.bytesize.to_s,
          ActionDispatch::Constants::LOCATION => location,
        }, [body]]
      end

      # The error page posts `request.path`, so only accept a path on this host.
      # Protocol-relative locations such as "//example.com" have a host.
      def path_on_this_host?(location)
        uri = URI.parse(location)
        uri.scheme.nil? && uri.host.nil? && uri.path.start_with?("/")
      rescue URI::Error
        false
      end
  end
end
