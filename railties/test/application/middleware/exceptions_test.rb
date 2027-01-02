# frozen_string_literal: true

require "isolation/abstract_unit"
require "rack/test"

module ApplicationTests
  class MiddlewareExceptionsTest < ActiveSupport::TestCase
    include ActiveSupport::Testing::Isolation
    include Rack::Test::Methods

    def setup
      build_app
    end

    def teardown
      teardown_app
    end

    test "show exceptions middleware filter backtrace before logging" do
      routes <<~'RUBY'
        get "/foo" => "foo#index"
      RUBY
      controller :foo, <<~'RUBY'
        class FooController < ActionController::Base
          def index
            raise 'oops'
          end
        end
      RUBY

      log = capture(:stdout) do
        get("/foo", {}, "HTTPS" => "on")
        assert_equal 500, last_response.status
      end

      assert_no_match(/action_dispatch/, log, log)
      assert_match(/oops/, log, log)
    end

    test "renders active record exceptions as 404" do
      routes <<~'RUBY'
        get "/foo" => "foo#index"
      RUBY
      controller :foo, <<~'RUBY'
        class FooController < ActionController::Base
          def index
            raise ActiveRecord::RecordNotFound
          end
        end
      RUBY

      quietly do
        get "/foo", {}, { "HTTPS" => "on" }
        assert_equal 404, last_response.status
      end
    end

    test "renders deadline exceeded errors as 503" do
      routes <<~'RUBY'
        get "/foo" => "foo#index"
      RUBY
      controller :foo, <<~'RUBY'
        class FooController < ActionController::Base
          def index
            raise ActiveRecord::DeadlineExceededError
          end
        end
      RUBY

      quietly do
        get "/foo", {}, { "HTTPS" => "on" }
        assert_equal 503, last_response.status
      end
    end

    test "renders IP spoofing errors raised by the logger as 400" do
      add_to_env_config :production, "config.log_level = :info"

      quietly { get "/", {}, spoofed_ip_headers }
      assert_equal 400, last_response.status
      assert_predicate last_response.headers["X-Request-Id"], :present?
      assert_equal File.read("#{app_path}/public/400.html"), last_response.body
    end

    test "renders IP spoofing errors raised by a log tag as 400" do
      add_to_env_config :production, "config.log_level = :fatal"
      add_to_env_config :production, "config.log_tags = [ :remote_ip ]"

      quietly { get "/", {}, spoofed_ip_headers }
      assert_equal 400, last_response.status
    end

    test "renders IP spoofing errors raised by the application as 400" do
      add_to_env_config :production, "config.log_level = :fatal"
      routes <<~'RUBY'
        get "/foo" => "foo#index"
      RUBY
      controller :foo, <<~'RUBY'
        class FooController < ActionController::Base
          def index
            render plain: request.remote_ip
          end
        end
      RUBY

      quietly { get "/foo", {}, spoofed_ip_headers }
      assert_equal 400, last_response.status
    end

    test "renders errors raised by the logger with the configured exceptions app" do
      add_to_env_config :production, "config.log_level = :info"
      add_to_config "config.exceptions_app = routes"
      add_to_config 'config.action_dispatch.rescue_responses["ActionDispatch::RemoteIp::IpSpoofAttackError"] = :forbidden'
      routes <<~'RUBY'
        get "/403" => "errors#show"
      RUBY
      controller :errors, <<~'RUBY'
        class ErrorsController < ActionController::Base
          protect_from_forgery with: :exception

          def show
            render inline: <<~ERB, status: :forbidden
              <%= csrf_meta_tags %><%= flash[:notice] %><%= session[:user_id] %><%= cookies[:theme] %>
              <%= request.env["action_dispatch.original_path"] %> refused
            ERB
          end
        end
      RUBY

      quietly { get "/foo", {}, spoofed_ip_headers }
      assert_equal 403, last_response.status
      assert_match "/foo refused", last_response.body
    end

    test "raises IP spoofing errors when not showing exceptions" do
      add_to_env_config :production, "config.log_level = :info"
      add_to_config "config.action_dispatch.show_exceptions = :none"

      quietly do
        assert_raises(ActionDispatch::RemoteIp::IpSpoofAttackError) { get "/", {}, spoofed_ip_headers }
      end
    end

    test "renders unknown http methods as 405" do
      quietly do
        request("/", { "REQUEST_METHOD" => "NOT_AN_HTTP_METHOD", "HTTPS" => "on" })
        assert_equal 405, last_response.status
      end
    end

    test "renders unknown http methods as 405 when routes are used as the custom exceptions app" do
      routes ""

      add_to_config "config.exceptions_app = self.routes"

      app.config.action_dispatch.show_exceptions = :all

      quietly do
        request "/", { "REQUEST_METHOD" => "NOT_AN_HTTP_METHOD", "HTTPS" => "on" }
        assert_equal 405, last_response.status
      end
    end

    test "renders unknown http formats as 406 when routes are used as the custom exceptions app" do
      controller :foo, <<~'RUBY'
        class FooController < ActionController::Base
          def index
            render plain: "rendering index!"
          end

          def not_acceptable
            render json: { error: "some error message" }, status: :not_acceptable
          end
        end
      RUBY

      routes <<~'RUBY'
        get "/foo", to: "foo#index"
        post "/foo", to: "foo#index"
        match "/406", to: "foo#not_acceptable", via: :all
      RUBY

      add_to_config "config.exceptions_app = self.routes"
      add_to_config "config.action_dispatch.show_exceptions = :all"
      add_to_config "config.consider_all_requests_local = false"

      quietly do
        get "/foo", {}, { "HTTP_ACCEPT" => "invalid", "HTTPS" => "on" }
        assert_equal 406, last_response.status
        assert_not_equal "rendering index!", last_response.body

        get "/foo", {}, { "CONTENT_TYPE" => "invalid", "HTTPS" => "on" }
        assert_equal 406, last_response.status
        assert_not_equal "rendering index!", last_response.body

        get "/foo", {}, { "HTTP_ACCEPT" => "invalid", "CONTENT_TYPE" => "invalid", "HTTPS" => "on" }
        assert_equal 406, last_response.status
        assert_not_equal "rendering index!", last_response.body

        post "/foo", {}, { "HTTP_ACCEPT" => "invalid", "CONTENT_TYPE" => "invalid", "HTTPS" => "on" }
        assert_equal 406, last_response.status
        assert_not_equal "rendering index!", last_response.body
      end
    end

    test "renders when a multipart form is invalid and routes are used as the custom exceptions app" do
      controller :foo, <<~'RUBY'
        class FooController < ActionController::Base
          def index
            render plain: "rendering index!"
          end

          def bad_request
            render plain: "Oh no!", status: :bad_request
          end
        end
      RUBY

      routes <<~'RUBY'
        post "/foo", to: "foo#index"
        match "/400", to: "foo#bad_request", via: :all
      RUBY

      add_to_config "config.exceptions_app = self.routes"
      add_to_config "config.action_dispatch.show_exceptions = :all"
      add_to_config "config.consider_all_requests_local = false"

      quietly do
        post "/foo", {}, { "HTTPS" => "on", "CONTENT_TYPE" => "multipart/form-data; boundary=----WebKitFormBoundaryxQm6bAVJJEu1FxWw", input: "---invalid" }
      end

      assert_equal 400, last_response.status
      assert_equal "Oh no!", last_response.body
    end

    test "renders when multipart form fields conflict and routes are used as the exceptions app" do
      controller :foo, <<~RUBY
        class FooController < ActionController::Base
          def index
            render plain: "rendering index!"
          end

          def bad_request
            render plain: "Oh no!", status: :bad_request
          end
        end
      RUBY

      routes <<~RUBY
        post "/foo", to: "foo#index"
        match "/400", to: "foo#bad_request", via: :all
      RUBY

      add_to_config "config.exceptions_app = self.routes"
      add_to_config "config.action_dispatch.show_exceptions = :all"
      add_to_config "config.consider_all_requests_local = false"

      body = "--boundary\r\nContent-Disposition: form-data; name=\"a\"\r\n\r\n1\r\n--boundary\r\nContent-Disposition: form-data; name=\"a[b]\"\r\n\r\n2\r\n--boundary--\r\n"
      quietly do
        post "/foo", {}, { "HTTPS" => "on", "CONTENT_TYPE" => "multipart/form-data; boundary=boundary", input: body }
      end

      assert_equal 400, last_response.status
      assert_equal "Oh no!", last_response.body
    end

    test "uses custom exceptions app" do
      add_to_config <<~'RUBY'
        config.exceptions_app = lambda do |env|
          [404, { "Content-Type" => "text/plain" }, ["YOU FAILED"]]
        end
      RUBY

      app.config.action_dispatch.show_exceptions = :all

      quietly do
        get("/foo", {}, "HTTPS" => "on")
        assert_equal 404, last_response.status
        assert_equal "YOU FAILED", last_response.body
      end
    end

    test "reports the exceptions app failure with the original error as its cause" do
      routes <<~'RUBY'
        get "/boom" => ->(_) { raise "application failed" }
      RUBY
      add_to_config <<~'RUBY'
        config.exceptions_app = ->(_) { raise "exceptions_app failed" }
        config.enable_reloading = false
        config.consider_all_requests_local = false
        config.action_dispatch.show_exceptions = :all
      RUBY

      quietly do
        app
        { "/boom" => RuntimeError, "/does-not-exist" => ActionController::RoutingError }.each do |path, cause_class|
          reports = capture_error_reports do
            get path, {}, "HTTPS" => "on"
          end

          assert_equal 500, last_response.status
          assert_includes last_response.body, "500 Internal Server Error"
          assert_equal 1, reports.size
          assert_equal "exceptions_app failed", reports.first.error.message
          assert_instance_of cause_class, reports.first.error.cause
        end
      end
    end

    test "URL generation error when action_dispatch.show_exceptions is set raises an exception" do
      routes <<~'RUBY'
        get "/foo" => "foo#index"
      RUBY
      controller :foo, <<~'RUBY'
        class FooController < ActionController::Base
          def index
            raise ActionController::UrlGenerationError
          end
        end
      RUBY

      app.config.action_dispatch.show_exceptions = :all

      quietly do
        get("/foo", {}, "HTTPS" => "on")
        assert_equal 500, last_response.status
      end
    end

    test "unspecified route when action_dispatch.show_exceptions is not set raises an exception" do
      app.config.action_dispatch.show_exceptions = :none

      assert_raise(ActionController::RoutingError) do
        get("/does-not-exist", {}, "HTTPS" => "on")
      end
    end

    test "unspecified route when action_dispatch.show_exceptions is set shows 404" do
      app.config.action_dispatch.show_exceptions = :all

      quietly do
        assert_nothing_raised do
          get("/foo", {}, "HTTPS" => "on")
          assert_match "The page you were looking for doesn't exist.", last_response.body
        end
      end
    end

    test "unspecified route when action_dispatch.show_exceptions and consider_all_requests_local are set shows diagnostics" do
      app.config.action_dispatch.show_exceptions = :all
      app.config.consider_all_requests_local = true

      quietly do
        assert_nothing_raised do
          get("/foo", {}, "HTTPS" => "on")
          assert_match "No route matches", last_response.body
        end
      end
    end

    test "routing to a nonexistent controller when action_dispatch.show_exceptions and consider_all_requests_local are set shows diagnostics" do
      routes <<~'RUBY'
        resources :articles
      RUBY

      app.config.action_dispatch.show_exceptions = :all
      app.config.consider_all_requests_local = true

      quietly do
        get("/articles", {}, "HTTPS" => "on")
        assert_match "<title>Action Controller: Exception caught</title>", last_response.body
      end
    end

    test "displays diagnostics message when exception raised in template that contains UTF-8" do
      routes <<~'RUBY'
        get "/foo" => "foo#index"
      RUBY
      controller :foo, <<~'RUBY'
        class FooController < ActionController::Base
          def index
          end
        end
      RUBY

      app.config.action_dispatch.show_exceptions = :all
      app.config.consider_all_requests_local = true

      app_file "app/views/foo/index.html.erb", <<-ERB
        <% raise 'boooom' %>
        ✓測試テスト시험
      ERB

      quietly do
        get("/foo", { utf8: "✓" }, { "HTTPS" => "on" })
        assert_match(/boooom/, last_response.body)
        assert_match(/測試テスト시험/, last_response.body)
      end
    end

    test "displays diagnostics message when malformed query parameters are provided" do
      routes <<~'RUBY'
        get "/foo" => "foo#index"
      RUBY

      controller :foo, <<~'RUBY'
        class FooController < ActionController::Base
          def index
          end
        end
      RUBY

      app.config.action_dispatch.show_exceptions = :all
      app.config.consider_all_requests_local = true

      quietly do
        get "/foo?x[y]=1&x[y][][w]=2", {}, "HTTPS" => "on"
        assert_equal 400, last_response.status
        assert_match "Invalid query parameters", last_response.body
      end
    end

    test "displays diagnostics message when too deep query parameters are provided" do
      routes <<~'RUBY'
        get "/foo" => "foo#index"
      RUBY
      controller :foo, <<~'RUBY'
        class FooController < ActionController::Base
          def index
          end
        end
      RUBY

      app.config.action_dispatch.show_exceptions = :all
      app.config.consider_all_requests_local = true

      limit = ActionDispatch::ParamBuilder.default.param_depth_limit + 1
      malicious_url = "/foo?#{'[test]' * limit}=test"

      quietly do
        get(malicious_url, {}, "HTTPS" => "on")
        assert_equal 400, last_response.status
        assert_match "Invalid query parameters", last_response.body
      end
    end

    test "displays statement invalid template correctly" do
      routes <<~'RUBY'
        get "/foo" => "foo#index"
      RUBY
      controller :foo, <<~'RUBY'
        class FooController < ActionController::Base
          def index
            raise ActiveRecord::StatementInvalid
          end
        end
      RUBY
      app.config.action_dispatch.show_exceptions = :all
      app.config.consider_all_requests_local = true
      app.config.action_dispatch.ignore_accept_header = false

      quietly do
        get("/foo", {}, "HTTPS" => "on")
        assert_equal 500, last_response.status
        assert_match "<title>Action Controller: Exception caught</title>", last_response.body
        assert_match "ActiveRecord::StatementInvalid", last_response.body

        get "/foo", {}, { "HTTP_ACCEPT" => "text/plain", "HTTP_X_REQUESTED_WITH" => "XMLHttpRequest", "HTTPS" => "on" }
        assert_equal 500, last_response.status
        assert_equal "text/plain", last_response.media_type
        assert_match "ActiveRecord::StatementInvalid", last_response.body
      end
    end

    test "show_exceptions :rescuable with a rescuable error" do
      routes <<~'RUBY'
        get "/foo" => "foo#index"
      RUBY
      controller :foo, <<~'RUBY'
        class FooController < ActionController::Base
          def index
            raise AbstractController::ActionNotFound
          end
        end
      RUBY

      app.config.action_dispatch.show_exceptions = :rescuable

      quietly do
        get "/foo", {}, { "HTTPS" => "on" }
        assert_equal 404, last_response.status
      end
    end

    test "show_exceptions :rescuable with a non-rescuable error" do
      routes <<~'RUBY'
        get "/foo" => "foo#index"
      RUBY
      controller :foo, <<~'RUBY'
        class FooController < ActionController::Base
          def index
            raise 'oops'
          end
        end
      RUBY

      app.config.action_dispatch.show_exceptions = :rescuable

      error = assert_raises(RuntimeError) { get("/foo", {}, { "HTTPS" => "on" }) }
      assert_equal "oops", error.message
    end

    private
      def spoofed_ip_headers
        { "HTTPS" => "on", "HTTP_CLIENT_IP" => "5.6.7.8", "HTTP_X_FORWARDED_FOR" => "1.2.3.4" }
      end
  end
end
