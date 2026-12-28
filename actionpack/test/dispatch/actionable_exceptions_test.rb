# frozen_string_literal: true

require "abstract_unit"

class ActionableExceptionsTest < ActionDispatch::IntegrationTest
  Actions = [] # rubocop:disable Style/MutableConstant

  class ActionError < StandardError
    include ActiveSupport::ActionableError

    action "Successful action" do
      Actions << "Action!"
    end

    action "Failed action" do
      raise "Inaction!"
    end
  end

  Noop = -> env { [200, {}, [""]] }

  setup do
    @app = Rack::Lint.new(
      ActionDispatch::ActionableExceptions.new(
        Rack::Lint.new(Noop),
      ),
    )

    Actions.clear
  end

  test "dispatches an actionable error" do
    post ActionDispatch::ActionableExceptions.endpoint, params: {
      error: ActionError.name,
      action: "Successful action",
      location: "/",
    }, headers: { "action_dispatch.show_detailed_exceptions" => true }

    assert_equal ["Action!"], Actions

    assert_equal 302, response.status
    assert_equal "/", response.headers["Location"]
  end

  test "cannot dispatch errors if not allowed" do
    post ActionDispatch::ActionableExceptions.endpoint, params: {
      error: ActionError.name,
      action: "Successful action",
      location: "/",
    }, headers: { "action_dispatch.show_detailed_exceptions" => false }

    assert_empty Actions
  end

  test "dispatches an actionable error for a same-origin request" do
    dispatch_action "Sec-Fetch-Site" => "same-origin"

    assert_equal ["Action!"], Actions
    assert_equal 302, response.status
  end

  test "cannot dispatch errors from a request that isn't same-origin" do
    ["cross-site", "same-site", "none"].each do |sec_fetch_site|
      dispatch_action "Sec-Fetch-Site" => sec_fetch_site

      assert_empty Actions, "Sec-Fetch-Site: #{sec_fetch_site}"
      assert_equal 403, response.status, "Sec-Fetch-Site: #{sec_fetch_site}"
    end
  end

  test "dispatches an actionable error when Sec-Fetch-Site is missing and Origin matches" do
    dispatch_action "Origin" => "http://www.example.com"

    assert_equal ["Action!"], Actions
    assert_equal 302, response.status
  end

  test "cannot dispatch errors when Sec-Fetch-Site is missing and Origin doesn't match" do
    ["http://attacker.example", "https://www.example.com", "http://www.example.com:3000", "null"].each do |origin|
      dispatch_action "Origin" => origin

      assert_empty Actions, "Origin: #{origin}"
      assert_equal 403, response.status, "Origin: #{origin}"
    end
  end

  test "Sec-Fetch-Site takes precedence over Origin" do
    dispatch_action "Sec-Fetch-Site" => "cross-site", "Origin" => "http://www.example.com"

    assert_empty Actions
    assert_equal 403, response.status

    dispatch_action "Sec-Fetch-Site" => "same-origin", "Origin" => "http://proxied.example"

    assert_equal ["Action!"], Actions
    assert_equal 302, response.status
  end

  test "dispatched action can fail" do
    assert_raise RuntimeError do
      post ActionDispatch::ActionableExceptions.endpoint, params: {
        error: ActionError.name,
        action: "Failed action",
        location: "/",
      }, headers: { "action_dispatch.show_detailed_exceptions" => true }
    end
  end

  test "cannot dispatch non-actionable errors" do
    assert_raise ActiveSupport::ActionableError::NonActionable do
      post ActionDispatch::ActionableExceptions.endpoint, params: {
        error: RuntimeError.name,
        action: "Inexistent action",
        location: "/",
      }, headers: { "action_dispatch.show_detailed_exceptions" => true }
    end
  end

  test "cannot dispatch Inexistent errors" do
    assert_raise ActiveSupport::ActionableError::NonActionable do
      post ActionDispatch::ActionableExceptions.endpoint, params: {
        error: "",
        action: "Inexistent action",
        location: "/",
      }, headers: { "action_dispatch.show_detailed_exceptions" => true }
    end
  end

  test "catches invalid redirections" do
    post ActionDispatch::ActionableExceptions.endpoint, params: {
      error: ActionError.name,
      action: "Successful action",
      location: "wss://example.com",
    }, headers: { "action_dispatch.show_detailed_exceptions" => true }

    assert_equal 400, response.status
  end

  test "only redirects to a path on this host" do
    ["https://example.com/", "http://example.com/", "//example.com", "/\\example.com", "javascript:alert(1)", ""].each do |location|
      post ActionDispatch::ActionableExceptions.endpoint, params: {
        error: ActionError.name,
        action: "Successful action",
        location: location,
      }, headers: { "action_dispatch.show_detailed_exceptions" => true }

      assert_equal 400, response.status, "location: #{location.inspect}"
    end
  end

  test "does not redirect to a path relative to the endpoint" do
    post ActionDispatch::ActionableExceptions.endpoint, params: {
      error: ActionError.name,
      action: "Successful action",
      location: "posts/42",
    }, headers: { "action_dispatch.show_detailed_exceptions" => true }

    assert_equal ["Action!"], Actions
    assert_equal 400, response.status
    assert_equal "Invalid redirection URI", response.body
    assert_nil response.headers["location"]
  end

  test "redirects to an encoded path with a query string" do
    post ActionDispatch::ActionableExceptions.endpoint, params: {
      error: ActionError.name,
      action: "Successful action",
      location: "/my-app/posts%20archive?page=2",
    }, headers: { "action_dispatch.show_detailed_exceptions" => true }

    assert_equal 302, response.status
    assert_equal "/my-app/posts%20archive?page=2", response.headers["location"]
  end

  private
    def dispatch_action(headers = {})
      post ActionDispatch::ActionableExceptions.endpoint, params: {
        error: ActionError.name,
        action: "Successful action",
        location: "/",
      }, headers: { "action_dispatch.show_detailed_exceptions" => true }.merge(headers)
    end
end
