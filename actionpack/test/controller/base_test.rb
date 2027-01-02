# frozen_string_literal: true

require "abstract_unit"
require "active_support/logger"
require "active_support/testing/ractors_assertions"
require "controller/fake_models"

# Provide some controller to run the tests on.
module Submodule
  class ContainedEmptyController < ActionController::Base
  end
end

class EmptyController < ActionController::Base
end

class CatController < ActionController::Base
end

class DogController < ActionController::Base
end

class FishController < ActionController::Base
end

class SimpleController < ActionController::Base
  def status
    head :ok
  end

  def hello
    self.response_body = "hello"
  end
end

class ChildController < SimpleController
end

class NonEmptyController < ActionController::Base
  def public_action
    head :ok
  end
end

class DefaultUrlOptionsController < ActionController::Base
  def from_view
    render inline: "<%= #{params[:route]} %>"
  end

  def default_url_options
    { host: "www.override.com", action: "new", locale: "en" }
  end
end

class OptionalDefaultUrlOptionsController < ActionController::Base
  def show
    head :ok
  end

  def default_url_options
    { format: "atom", id: "default-id" }
  end
end

class UrlOptionsController < ActionController::Base
  def from_view
    render inline: "<%= #{params[:route]} %>"
  end

  def url_options
    super.merge(host: "www.override.com")
  end
end

class UrlOptionsMemoizationController < ActionController::Base
  def index
    head :ok
  end
end

class RecordIdentifierIncludedController < ActionController::Base
  include ActionView::RecordIdentifier
end

class ActionMissingController < ActionController::Base
  def action_missing(action)
    render plain: "Response for #{action}"
  end
end

class WithoutRouterController < ActionController::Base
  after_action :log_request_details

  def index
    head :ok
  end

  private
    def log_request_details
      request.route_uri_pattern
    end
end

class WithoutRouterTest < ActionController::TestCase
  tests WithoutRouterController

  def test_request_route_uri_pattern_in_after_action_callback
    assert_nothing_raised do
      get :index
    end
  end
end

class ControllerClassTests < ActiveSupport::TestCase
  include ActiveSupport::Testing::RactorsAssertions

  def test_controller_path
    assert_equal "empty", EmptyController.controller_path
    assert_equal EmptyController.controller_path, EmptyController.new.controller_path
    assert_equal "submodule/contained_empty", Submodule::ContainedEmptyController.controller_path
    assert_equal Submodule::ContainedEmptyController.controller_path, Submodule::ContainedEmptyController.new.controller_path
  end

  def test_controller_path_is_eagerly_set_and_accessible_from_a_ractor
    value = on_ractor do
      CatController.controller_path
    end

    assert_equal("cat", value)
  end

  def test_controller_name
    assert_equal "empty", EmptyController.controller_name
    assert_equal "contained_empty", Submodule::ContainedEmptyController.controller_name
  end

  def test_controller_name_set_on_the_main_ractor_is_accessible_from_a_ractor
    assert_equal "dog", DogController.controller_name
    assert_equal "dog", on_ractor { DogController.controller_name }
  end

  def test_controller_name_is_computed_on_eager_load_and_accessible_from_a_ractor
    FishController.eager_load!

    assert_equal "fish", on_ractor { FishController.controller_name }
  end

  def test_no_deprecation_when_action_view_record_identifier_is_included
    record = Comment.new
    record.save

    dom_id = nil
    assert_not_deprecated(ActionController.deprecator) do
      dom_id = RecordIdentifierIncludedController.new.dom_id(record)
    end

    assert_equal "comment_1", dom_id

    dom_class = nil
    assert_not_deprecated(ActionController.deprecator) do
      dom_class = RecordIdentifierIncludedController.new.dom_class(record)
    end
    assert_equal "comment", dom_class
  end
end

class ControllerInstanceTests < ActiveSupport::TestCase
  include ActiveSupport::Testing::RactorsAssertions

  def setup
    @empty = EmptyController.new
    @empty.set_request!(ActionDispatch::Request.empty)
    @empty.set_response!(EmptyController.make_response!(@empty.request))
    @contained = Submodule::ContainedEmptyController.new
    @empty_controllers = [@empty, @contained]
  end

  def test_performed?
    assert_not_predicate @empty, :performed?
    @empty.response_body = ["sweet"]
    assert_predicate @empty, :performed?
  end

  def test_empty_controller_action_methods
    @empty_controllers.each do |c|
      assert_equal Set.new, c.class.action_methods, "#{c.controller_path} should be empty!"
    end
  end

  def test_action_methods_with_inherited_shadowed_internal_method
    assert_includes ActionController::Base.instance_methods, :status
    assert_equal Set.new(["status", "hello"]), SimpleController.action_methods
    assert_equal Set.new(["status", "hello"]), ChildController.action_methods
  end

  def test_action_methods_is_ractor_safe_by_default
    SimpleController.action_methods

    value = on_ractor do
      SimpleController.action_methods
    end

    assert_equal Set.new(["status", "hello"]), value
  end

  def test_temporary_anonymous_controllers
    name = "ExamplesController"
    klass = Class.new(ActionController::Base)
    Object.const_set(name, klass)

    controller = klass.new
    assert_equal "examples", controller.controller_path
  end

  def test_response_has_default_headers
    original_default_headers = ActionDispatch::Response.default_headers

    ActionDispatch::Response.default_headers = {
      "X-Frame-Options" => "DENY",
      "X-Content-Type-Options" => "nosniff",
      "X-XSS-Protection" => "0"
    }

    response_headers = SimpleController.action("hello").call(
      "REQUEST_METHOD" => "GET",
      "rack.input" => -> { }
    )[1]

    assert response_headers.key?("X-Frame-Options")
    assert response_headers.key?("X-Content-Type-Options")
    assert response_headers.key?("X-XSS-Protection")
  ensure
    ActionDispatch::Response.default_headers = original_default_headers
  end

  def test_inspect
    assert_match(/\A#<EmptyController:0x[0-9a-f]+>\z/, @empty.inspect)
  end
end

class PerformActionTest < ActionController::TestCase
  def use_controller(controller_class)
    @controller = controller_class.new

    # enable a logger so that (e.g.) the benchmarking stuff runs, so we can get
    # a more accurate simulation of what happens in "real life".
    @controller.logger = ActiveSupport::Logger.new(nil)

    @request.host = "www.nextangle.com"
  end

  def test_process_should_be_precise
    use_controller EmptyController
    exception = assert_raise AbstractController::ActionNotFound do
      get :non_existent
    end
    assert_equal "The action 'non_existent' could not be found for EmptyController", exception.message
  end

  def test_exceptions_have_suggestions_for_fix
    use_controller SimpleController
    exception = assert_raise AbstractController::ActionNotFound do
      get :ello
    end
    assert_match "Did you mean?", exception.detailed_message
  end

  def test_action_missing_should_work
    use_controller ActionMissingController
    get :arbitrary_action
    assert_equal "Response for arbitrary_action", @response.body
  end
end

class UrlOptionsTest < ActionController::TestCase
  tests UrlOptionsController

  def setup
    super
    @request.host = "www.example.com"
  end

  def test_url_for_query_params_included
    rs = ActionDispatch::Routing::RouteSet.new
    rs.draw do
      get "home" => "pages#home"
    end

    options = {
      action: "home",
      controller: "pages",
      only_path: true,
      params: { "token" => "secret" }
    }

    assert_equal "/home?token=secret", rs.url_for(options)
  end

  def test_url_options_override
    with_routing do |set|
      set.draw do
        get "from_view", to: "url_options#from_view", as: :from_view
        get "default_url_options/index", to: "default_url_options#index"
      end

      get :from_view, params: { route: "from_view_url" }

      assert_equal "http://www.override.com/from_view", @response.body
      assert_equal "http://www.override.com/from_view", @controller.from_view_url
      assert_equal "http://www.override.com/default_url_options/index", @controller.url_for(controller: "default_url_options")
    end
  end

  def test_url_helpers_does_not_become_actions
    with_routing do |set|
      set.draw do
        get "account/overview"
      end

      assert_not_includes @controller.class.action_methods, "account_overview_path"
    end
  end

  def test_action_methods_of_controllers_including_url_helpers
    routes = ActionDispatch::Routing::RouteSet.new
    routes.draw do
      resources :posts
      direct(:homepage) { "https://rubyonrails.org" }
    end
    concern = Module.new do
      def from_concern; end
      def url_options; super; end
    end

    base = Class.new(AbstractController::Base) do
      abstract!
      include AbstractController::Callbacks
      include AbstractController::UrlFor
      extend AbstractController::Railties::RoutesHelpers.with(routes)
    end
    parent = Class.new(base) do
      include concern
      before_action :noop

      def index; end
      def hidden_in_child; end
      def posts_path; end
      def controller_path; super; end

      private def noop; end
    end
    child = Class.new(parent) do
      def show; end
      private :hidden_in_child
    end

    assert_equal Set.new(["index", "hidden_in_child", "from_concern", "controller_path"]), parent.action_methods
    assert_equal Set.new(["index", "show", "from_concern", "controller_path"]), child.action_methods
  end
end

class UrlOptionsMemoizationTest < ActionController::TestCase
  tests UrlOptionsMemoizationController

  def test_url_options_with_script_name_are_memoized_until_the_script_name_changes
    with_routing do |set|
      set.draw { get "index", to: "url_options_memoization#index" }
      @request.env["action_dispatch.routes"] = set
      @request.script_name = "/first"

      get :index
      options = @controller.url_options

      assert_equal "/first", options[:script_name]
      assert_same options, @controller.url_options

      @controller.request.script_name = "/second"
      assert_equal "/second", @controller.url_options[:script_name]
    end
  end

  def test_url_options_follow_the_request_when_the_controller_is_recycled
    with_routing do |set|
      set.draw { get "index", to: "url_options_memoization#index" }

      @request.env["action_dispatch.routes"] = set
      @request.host = "first.example.com"
      get :index
      assert_equal "first.example.com", @controller.url_options[:host]

      @request.env["action_dispatch.routes"] = set
      @request.host = "second.example.com"
      get :index
      assert_equal "second.example.com", @controller.url_options[:host]
    end
  end
end

class DefaultUrlOptionsTest < ActionController::TestCase
  tests DefaultUrlOptionsController

  def setup
    super
    @request.host = "www.example.com"
  end

  def test_default_url_options_override
    with_routing do |set|
      set.draw do
        get "from_view", to: "default_url_options#from_view", as: :from_view
        get "default_url_options/new", to: "default_url_options#new"
      end

      get :from_view, params: { route: "from_view_url" }

      assert_equal "http://www.override.com/from_view?locale=en", @response.body
      assert_equal "http://www.override.com/from_view?locale=en", @controller.from_view_url
      assert_equal "http://www.override.com/default_url_options/new?locale=en", @controller.url_for(controller: "default_url_options")
    end
  end

  def test_default_url_options_are_used_in_non_positional_parameters
    with_routing do |set|
      set.draw do
        scope("/:locale") do
          resources :descriptions
        end
      end

      get :from_view, params: { route: "description_path(1)" }

      assert_equal "/en/descriptions/1", @response.body
      assert_equal "/en/descriptions", @controller.descriptions_path
      assert_equal "/pl/descriptions", @controller.descriptions_path("pl")
      assert_equal "/pl/descriptions", @controller.descriptions_path(locale: "pl")
      assert_equal "/pl/descriptions.xml", @controller.descriptions_path("pl", "xml")
      assert_equal "/en/descriptions.xml", @controller.descriptions_path(format: "xml")
      assert_equal "/en/descriptions/1", @controller.description_path(1)
      assert_equal "/pl/descriptions/1", @controller.description_path("pl", 1)
      assert_equal "/pl/descriptions/1", @controller.description_path(1, locale: "pl")
      assert_equal "/pl/descriptions/1.xml", @controller.description_path("pl", 1, "xml")
      assert_equal "/en/descriptions/1.xml", @controller.description_path(1, format: "xml")
    end
  end
end

class OptionalDefaultUrlOptionsControllerTest < ActionController::TestCase
  def test_default_url_options_override_missing_positional_arguments
    with_routing do |set|
      set.draw do
        get "/things/:id(.:format)" => "things#show", :as => :thing
      end
      assert_equal "/things/1.atom", thing_path("1")
      assert_equal "/things/default-id.atom", thing_path
    end
  end
end

class EmptyUrlOptionsTest < ActionController::TestCase
  tests NonEmptyController

  def setup
    super
    @request.host = "www.example.com"
  end

  def test_ensure_url_for_works_as_expected_when_called_with_no_options_if_default_url_options_is_not_set
    get :public_action
    assert_equal "http://www.example.com/non_empty/public_action", @controller.url_for
  end

  def test_named_routes_with_path_without_doing_a_request_first
    @controller = EmptyController.new
    @controller.request = @request

    with_routing do |set|
      set.draw do
        resources :things
      end

      assert_equal "/things", @controller.things_path
    end
  end
end

class BaseTest < ActiveSupport::TestCase
  def test_included_modules_are_tracked
    base_content = File.read("#{__dir__}/../../lib/action_controller/base.rb")
    included_modules = base_content.scan(/(?<=include )[A-Z].*/)

    assert_equal(
      ActionController::Base::MODULES.map { |m| m.to_s.delete_prefix("ActionController::") },
      included_modules
    )
  end
end
