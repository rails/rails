# frozen_string_literal: true

require "abstract_unit"
require "active_support/testing/ractors_assertions"

module ActionDispatch
  module Routing
    class RouteSetTest < ActiveSupport::TestCase
      include ActiveSupport::Testing::RactorsAssertions

      class SimpleApp
        def initialize(response)
          @response = response
        end

        def call(env)
          [ 200, { "Content-Type" => "text/plain" }, [response] ]
        end
      end

      setup do
        @set = RouteSet.new
      end

      test "not being empty when route is added" do
        assert_empty @set

        draw do
          get "foo", to: SimpleApp.new("foo#index")
        end

        assert_not_empty @set
      end

      test "routes share their empty hashes, optional format and dispatcher" do
        draw do
          get "foo/:id", to: "foo#show"
          get "bar/:id", to: "bar#show"
        end
        @set.eager_load!

        foo, bar = @set.routes.to_a
        assert_same foo.app, bar.app
        assert_same foo.constraints, bar.constraints
        assert_same foo.scope_options, bar.scope_options
        assert_same foo.path.requirements, bar.path.requirements
        assert_same foo.path.requirements_for_missing_keys_check, bar.path.requirements_for_missing_keys_check
        assert_same foo.required_defaults, foo.defaults

        assert_equal "/foo/1", @set.path_for(controller: "foo", action: "show", id: 1)
        assert_equal "/bar/2.json", @set.path_for(controller: "bar", action: "show", id: 2, format: :json)
      end

      test "routes that match the same options are tried by score and then in order" do
        draw do
          get "first", to: "foo#show"
          get "second", to: "foo#show"
          get "third/:id", to: "foo#show"
          get "fourth/:id/:kind", to: "foo#show"
          get "fifth", to: "foo#show", kind: "x"
          get "sixth/:id", to: "foo#show", constraints: { id: /[a-z]+/ }
          get "old", to: redirect("/"), controller: "foo", action: "show"
        end

        assert_equal "/first", @set.path_for(controller: "foo", action: "show")
        assert_equal "/first?kind=y", @set.path_for(controller: "foo", action: "show", kind: "y")
        assert_equal "/third/1", @set.path_for(controller: "foo", action: "show", id: 1)
        assert_equal "/third/1", @set.path_for(controller: "foo", action: "show", _recall: { controller: "foo", action: "show", id: 1 })
        assert_equal "/fourth/1/y", @set.path_for(controller: "foo", action: "show", id: 1, kind: "y")
        assert_equal "/fifth", @set.path_for(controller: "foo", action: "show", kind: "x")
        assert_raises(ActionController::UrlGenerationError) { @set.path_for(controller: "foo", action: "index") }
      end

      test "query parameters of a named route" do
        draw do
          resources :posts
          get "with/:id", to: "posts#show", as: :with, defaults: { user: "u", password: "p" }
        end

        assert_equal "/posts?a%5B%5D=1&a%5B%5D=2&b%5Bc%5D=x+y&page=2", url_helpers.posts_path(page: 2, a: [1, 2], b: { c: "x y" }, d: nil, e: [])
        assert_equal "/posts/1", url_helpers.post_path(1, q: nil)
        assert_equal "/posts/1?q=", url_helpers.post_path(1, q: "")
        assert_equal "/posts/1?q=x#top", url_helpers.post_path(1, q: "x", anchor: "top")

        @set.default_url_options = { host: "example.com" }
        assert_equal "http://example.com/posts?page=2", url_helpers.posts_url(page: 2)
        assert_equal "http://u:p@example.com/with/1", url_helpers.with_url(1)
        assert_equal "http://u:p@example.com/with/1?page=2", url_helpers.with_url(1, page: 2)
      end

      class FooController < ActionController::Base
      end

      test "recognize_path does not recognize routes removed by a redraw" do
        controller = "action_dispatch/routing/route_set_test/foo"

        draw do
          get "foo", to: "action_dispatch/routing/route_set_test/foo#index"
        end

        assert_equal({ controller: controller, action: "index" }, @set.recognize_path("/foo"))

        draw { }

        assert_raises ActionController::RoutingError do
          @set.recognize_path("/foo")
        end
      end

      test "URL helpers are added when route is added" do
        draw do
          get "foo", to: SimpleApp.new("foo#index")
        end

        assert_equal "/foo", url_helpers.foo_path
        assert_raises NoMethodError do
          url_helpers.bar_path
        end

        draw do
          get "foo", to: SimpleApp.new("foo#index")
          get "bar", to: SimpleApp.new("bar#index")
        end

        assert_equal "/foo", url_helpers.foo_path
        assert_equal "/bar", url_helpers.bar_path
      end

      test "URL helpers are updated when route is updated" do
        draw do
          get "bar", to: SimpleApp.new("bar#index"), as: :bar
        end

        assert_equal "/bar", url_helpers.bar_path

        draw do
          get "baz", to: SimpleApp.new("baz#index"), as: :bar
        end

        assert_equal "/baz", url_helpers.bar_path
      end

      test "URL helpers are removed when route is removed" do
        draw do
          get "foo", to: SimpleApp.new("foo#index")
          get "bar", to: SimpleApp.new("bar#index")
        end

        assert_equal "/foo", url_helpers.foo_path
        assert_equal "/bar", url_helpers.bar_path

        draw do
          get "foo", to: SimpleApp.new("foo#index")
        end

        assert_equal "/foo", url_helpers.foo_path
        assert_raises NoMethodError do
          url_helpers.bar_path
        end
      end

      test "only_path: true with *_url and no :host option" do
        draw do
          get "foo", to: SimpleApp.new("foo#index")
        end

        assert_equal "/foo", url_helpers.foo_url(only_path: true)
      end

      test "only_path: false with *_url and no :host option" do
        draw do
          get "foo", to: SimpleApp.new("foo#index")
        end

        assert_raises ArgumentError do
          url_helpers.foo_url(only_path: false)
        end
      end

      test "only_path: false with *_url and local :host option" do
        draw do
          get "foo", to: SimpleApp.new("foo#index")
        end

        assert_equal "http://example.com/foo", url_helpers.foo_url(only_path: false, host: "example.com")
      end

      test "only_path: false with *_url and global :host option" do
        @set.default_url_options = { host: "example.com" }

        draw do
          get "foo", to: SimpleApp.new("foo#index")
        end

        assert_equal "http://example.com/foo", url_helpers.foo_url(only_path: false)
      end

      test "explicit keys win over implicit keys" do
        draw do
          resources :foo do
            resources :bar, to: SimpleApp.new("foo#show")
          end
        end

        assert_equal "/foo/1/bar/2", url_helpers.foo_bar_path(1, 2)
        assert_equal "/foo/1/bar/2", url_helpers.foo_bar_path(2, foo_id: 1)
      end

      test "having an optional scope with resources" do
        draw do
          scope "(/:foo)" do
            resources :users
          end
        end

        assert_equal "/users/1", url_helpers.user_path(1)
        assert_equal "/users/1", url_helpers.user_path(1, foo: nil)
        assert_equal "/a/users/1", url_helpers.user_path(1, foo: "a")
      end

      test "implicit path components consistently return the same result" do
        draw do
          resources :users, to: SimpleApp.new("foo#index")
        end
        assert_equal "/users/1.json", url_helpers.user_path(1, :json)
        assert_equal "/users/1.json", url_helpers.user_path(1, format: :json)
        assert_equal "/users/1.json", url_helpers.user_path(1, :json)
      end

      test "escape new line for dynamic params" do
        draw do
          get "/dynamic/:dynamic_segment", to: SimpleApp.new("foo#index"), as: :dynamic
        end

        assert_equal "/dynamic/a%0Anewline", url_helpers.dynamic_path(dynamic_segment: "a\nnewline")
      end

      test "escape new line for wildcard params" do
        draw do
          get "/wildcard/*wildcard_segment", to: SimpleApp.new("foo#index"), as: :wildcard
        end

        assert_equal "/wildcard/a%0Anewline", url_helpers.wildcard_path(wildcard_segment: "a\nnewline")
      end

      test "find a route for the given requirements" do
        draw do
          resources :foo
          resources :bar
        end

        route = @set.from_requirements(controller: "bar", action: "index")

        assert_equal "bar_index", route.name
      end

      test "find a route for the given requirements returns nil for no match" do
        draw do
          resources :foo
          resources :bar
        end

        route = @set.from_requirements(controller: "baz", action: "index")

        assert_nil route
      end

      if RUBY_VERSION >= "4.0"
        test "#resolve raises an error when a proc is not shareable and unshareable_proc_action is :raise" do
          assert_raise(Ractor::IsolationError) do
            ActiveSupport::Ractors.with(unshareable_proc_action: :raise) do
              draw do
                to_resolve = [:basket, anchor: "items"]

                resolve("Cart") { to_resolve }
              end
            end
          end
        end

        test "#resolve trigger a deprecation when a proc is not shareable and unshareable_proc_action is :warn" do
          assert_deprecated(/Rails attempted to make a Proc .* Ractor shareable/, ActiveSupport.deprecator) do
            ActiveSupport::Ractors.with(unshareable_proc_action: :warn) do
              draw do
                to_resolve = [:basket, anchor: "items"]

                resolve("Cart") { to_resolve }
              end
            end
          end
        end

        test "#resolve does not attempt to make a proc shareable when unshareable_proc_action is nil" do
          assert_nothing_raised do
            ActiveSupport::Ractors.with(unshareable_proc_action: nil) do
              draw do
                to_resolve = [:basket, anchor: "items"]

                resolve("Cart") { to_resolve }
              end
            end
          end
        end

        test "generated url_helpers are ractor shareable" do
          assert_nothing_raised do
            ActiveSupport::Ractors.with(unshareable_proc_action: :raise) do
              draw { resources :posts }
            end
          end

          assert_ractor_shareable(@set.named_routes.get(:post))
          assert_ractor_shareable(@set.named_routes.get(:posts))
        end

        test "url helpers can be called inside a ractor" do
          results = ActiveSupport::Ractors.with(unshareable_proc_action: :raise) do
            draw { resources :posts }

            on_ractor(@set.url_helpers) do |helpers|
              [helpers.posts_path, helpers.post_path(7), helpers.post_path(7, page: 2)]
            end
          end

          assert_equal(["/posts", "/posts/7", "/posts/7?page=2"], results)
        end

        test "route paths can be formatted inside a ractor" do
          ActiveSupport::Ractors.with(unshareable_proc_action: :raise) do
            draw { resources :posts }
          end

          paths = on_ractor(@set.routes.to_a) do |routes|
            routes.map { |route| route.path.spec.to_s }
          end

          assert_includes paths, "/posts/:id(.:format)"
        end
      end

      private
        def draw(&block)
          @set.draw(&block)
        end

        def url_helpers
          @set.url_helpers
        end

        def empty?
          @set.empty?
        end
    end
  end
end
