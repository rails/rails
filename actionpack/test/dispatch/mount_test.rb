# frozen_string_literal: true

require "abstract_unit"
require "rails/engine"

class TestRoutingMount < ActionDispatch::IntegrationTest
  Router = ActionDispatch::Routing::RouteSet.new

  class AppWithRoutes < Rails::Engine
    def self.routes
      @routes ||= ActionDispatch::Routing::RouteSet.new
    end
  end

  # Test for mounting apps that respond to routes, but aren't Rails-like apps.
  class SinatraLikeApp
    def self.routes; Object.new; end

    def self.call(env)
      [200, { "Content-Type" => "text/html" }, ["OK"]]
    end
  end

  Router.draw do
    SprocketsApp = lambda { |env|
      [200, { "Content-Type" => "text/html" }, ["#{env["SCRIPT_NAME"]} -- #{env["PATH_INFO"]}"]]
    }

    mount SprocketsApp, at: "/sprockets"
    mount SprocketsApp, at: "/star*"
    mount SprocketsApp => "/shorthand"

    mount SinatraLikeApp, at: "/fakeengine", as: :fake
    mount SinatraLikeApp, at: "/getfake", via: :get

    scope "/its_a" do
      mount SprocketsApp, at: "/sprocket"
    end

    resources :users do
      mount AppWithRoutes, at: "/fakeengine", as: :fake_mounted_at_resource
    end

    mount SprocketsApp, at: "/", via: :get
  end

  APP = RoutedRackApp.new Router
  def app
    APP
  end

  def test_app_name_is_properly_generated_when_engine_is_mounted_in_resources
    assert Router.mounted_helpers.method_defined?(:user_fake_mounted_at_resource),
          "A mounted helper should be defined with a parent's prefix"
    assert Router.named_routes.key?(:user_fake_mounted_at_resource),
          "A named route should be defined with a parent's prefix"
  end

  def test_mounting_at_root_path
    get "/omg"
    assert_equal " -- /omg", response.body

    get "/~omg"
    assert_equal " -- /~omg", response.body
  end

  def test_mounting_at_path_with_non_word_character
    get "/star*/omg"
    assert_equal "/star* -- /omg", response.body
  end

  def test_mounting_sets_script_name
    get "/sprockets/omg"
    assert_equal "/sprockets -- /omg", response.body
  end

  def test_mounting_works_with_nested_script_name
    get "/foo/sprockets/omg", headers: { "SCRIPT_NAME" => "/foo", "PATH_INFO" => "/sprockets/omg" }
    assert_equal "/foo/sprockets -- /omg", response.body
  end

  def test_mounting_works_with_scope
    get "/its_a/sprocket/omg"
    assert_equal "/its_a/sprocket -- /omg", response.body
  end

  def test_mounting_with_shorthand
    get "/shorthand/omg"
    assert_equal "/shorthand -- /omg", response.body
  end

  def test_mounting_does_not_match_similar_paths
    get "/shorthandomg"
    assert_not_equal "/shorthand -- /omg", response.body
    assert_equal " -- /shorthandomg", response.body
  end

  def test_mounting_works_with_via
    get "/getfake"
    assert_equal "OK", response.body

    post "/getfake"
    assert_response :not_found
  end

  def test_upload_is_readable_after_a_mounted_app_passes
    passing = Rack::TempfileReaper.new(->(env) do
      ActionDispatch::Request.new(env).request_parameters
      [404, { ActionDispatch::Constants::X_CASCADE => "pass" }, []]
    end)
    receiving = ->(env) do
      upload = ActionDispatch::Request.new(env).request_parameters.fetch("file")
      [200, {}, [upload.read]]
    end
    routes = ActionDispatch::Routing::RouteSet.new
    routes.draw do
      mount passing, at: "/", as: :passing
      post "/upload", to: receiving
    end
    data = "--boundary\r\nContent-Disposition: form-data; name=\"file\"; filename=\"test.txt\"\r\n\r\nhello\r\n--boundary--\r\n"
    env = Rack::MockRequest.env_for("/upload", method: "POST", input: data, "CONTENT_TYPE" => "multipart/form-data; boundary=boundary")

    status, _, body = routes.call(env)

    assert_equal 200, status
    assert_equal ["hello"], body
  ensure
    env&.fetch(Rack::RACK_TEMPFILES, [])&.each(&:close!)
  end

  def test_with_fake_engine_does_not_call_invalid_method
    get "/fakeengine"
    assert_equal "OK", response.body
  end
end
