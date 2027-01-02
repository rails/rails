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

  def test_with_fake_engine_does_not_call_invalid_method
    get "/fakeengine"
    assert_equal "OK", response.body
  end

  def test_mounting_closes_the_response_body_on_cascade_pass
    closed = []
    passing = passing_app("mounted", closed)
    routes = draw_routes { mount passing, at: "/mounted" }

    status, headers, body = routes.call(Rack::MockRequest.env_for("/mounted/missing"))

    assert_equal 404, status
    assert_equal "pass", headers[ActionDispatch::Constants::X_CASCADE]
    assert_empty closed

    body.close
    assert_equal ["mounted"], closed
  end

  def test_closes_the_static_route_response_body_on_cascade_pass
    closed = []
    passing = passing_app("static", closed)
    routes = draw_routes do
      get "/declined", to: passing
      get "/declined", to: ->(_env) { [200, {}, ["fallback"]] }
    end

    status, _, body = routes.call(Rack::MockRequest.env_for("/declined"))

    assert_equal 200, status
    assert_empty closed

    body.close
    assert_equal ["static"], closed
  end

  def test_closes_passed_response_bodies_after_the_returned_one
    closed = []
    first = passing_app("first", closed)
    second = passing_app("second", closed) { raise "failed to close" }
    returned = closable_body("returned", closed)
    routes = draw_routes do
      mount first, at: "/", as: :first
      mount second, at: "/", as: :second
      get "/page", to: ->(_env) { [200, {}, returned] }
    end

    _, _, body = routes.call(Rack::MockRequest.env_for("/page"))

    assert_raises(RuntimeError, match: "failed to close") { body.close }
    assert_equal ["returned", "second", "first"], closed
  end

  def test_closes_passed_response_bodies_when_a_later_route_does_not_return
    closed = []
    passing = passing_app("mounted", closed)
    routes = draw_routes do
      mount passing, at: "/"
      get "/raise", to: ->(_env) { raise "failed" }
      get "/throw", to: ->(_env) { throw :halted }
    end

    assert_raises(RuntimeError, match: "failed") { routes.call(Rack::MockRequest.env_for("/raise")) }
    assert_equal ["mounted"], closed

    catch(:halted) { routes.call(Rack::MockRequest.env_for("/throw")) }
    assert_equal ["mounted", "mounted"], closed
  end

  def test_closes_passed_response_bodies_before_returning_a_hijacked_response
    closed = []
    passing = passing_app("mounted", closed)
    routes = draw_routes do
      mount passing, at: "/"
      get "/upgrade", to: ->(_env) { [101, {}, []] }
      get "/hijack", to: ->(env) { env["rack.hijack_io"] = StringIO.new; [-1, {}, []] }
      get "/partial_hijack", to: ->(_env) { [200, { "rack.hijack" => ->(stream) { } }, []] }
    end

    routes.call(Rack::MockRequest.env_for("/upgrade"))
    assert_equal ["mounted"], closed

    routes.call(Rack::MockRequest.env_for("/hijack"))
    assert_equal ["mounted", "mounted"], closed

    routes.call(Rack::MockRequest.env_for("/partial_hijack"))
    assert_equal ["mounted", "mounted", "mounted"], closed
  end

  def test_returns_a_streaming_body_after_a_mounted_app_passes
    closed = []
    passing = passing_app("mounted", closed)
    routes = draw_routes do
      mount passing, at: "/"
      get "/stream", to: ->(_env) { [200, {}, ->(stream) { stream << "streamed" }] }
    end

    _, _, body = routes.call(Rack::MockRequest.env_for("/stream"))

    assert_not_respond_to body, :each
    body.call(stream = StringIO.new)
    assert_equal "streamed", stream.string
    assert_empty closed

    body.close
    assert_equal ["mounted"], closed
  end

  def test_upload_is_readable_after_a_mounted_app_passes
    passing = Rack::TempfileReaper.new(->(env) do
      ActionDispatch::Request.new(env).request_parameters
      [404, { ActionDispatch::Constants::X_CASCADE => "pass" }, []]
    end)
    upload = nil
    routes = draw_routes do
      mount passing, at: "/"
      post "/upload", to: ->(env) do
        upload = ActionDispatch::Request.new(env).request_parameters.fetch("file")
        [200, {}, [upload.read]]
      end
    end
    data = "--AaB03x\r\nContent-Disposition: form-data; name=\"file\"; filename=\"test.txt\"\r\n\r\nhello\r\n--AaB03x--\r\n"

    _, _, body = routes.call(Rack::MockRequest.env_for("/upload", method: "POST", input: data, "CONTENT_TYPE" => "multipart/form-data; boundary=AaB03x"))

    assert_equal ["hello"], body.to_enum.to_a
    assert_not_nil upload.tempfile.path

    body.close
    assert_nil upload.tempfile.path
  end

  def test_shared_executor_stays_active_after_a_mounted_app_passes
    executor = Class.new(ActiveSupport::Executor)
    passing = ActionDispatch::Executor.new(passing_app("mounted", []), executor)
    active = nil
    routes = draw_routes do
      mount passing, at: "/"
      get "/page", to: ->(_env) { active = executor.active?; [200, {}, []] }
    end

    _, _, body = ActionDispatch::Executor.new(routes, executor).call(Rack::MockRequest.env_for("/page"))

    assert active
    assert_predicate executor, :active?

    body.close
    assert_not_predicate executor, :active?
  end

  private
    def draw_routes(&block)
      ActionDispatch::Routing::RouteSet.new.tap { |routes| routes.draw(&block) }
    end

    def passing_app(name, closed, &on_close)
      ->(_env) { [404, { ActionDispatch::Constants::X_CASCADE => "pass" }, closable_body(name, closed, &on_close)] }
    end

    def closable_body(name, closed)
      Rack::BodyProxy.new([name]) do
        closed << name
        yield if block_given?
      end
    end
end
