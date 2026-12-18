# frozen_string_literal: true

require "isolation/abstract_unit"
require "active_support/testing/ractors_assertions"

if RUBY_VERSION >= "4.0" && ENV["RACK"] == "head"
  module ApplicationTests
    class RactorsTest < ActiveSupport::TestCase
      include ActiveSupport::Testing::Isolation
      include ActiveSupport::Testing::RactorsAssertions

      def setup
        build_app

        add_to_env_config "production", "ActiveSupport::Ractors.unshareable_proc_action = :warn"

        # Remove defaults that are not compatible
        add_to_env_config "production", "config.logger = ActiveSupport::Ractors::Logger.new"
        add_to_env_config "production", "config.public_file_server.enabled = false" # Requires release of https://github.com/rack/rack/pull/2469
        add_to_env_config "production", "config.cache_store = :null_store"
        add_to_env_config "production", "config.action_cable.mount_path = nil"
        add_to_env_config "production", "config.active_job.queue_adapter = :inline" # the async adapter holds a thread pool
      end

      def teardown
        teardown_app
      end

      test "ractorize! makes the app shareable in production mode" do
        app "production"

        ractorize!

        assert_ractor_shareable Rails.application
        assert_ractor_shareable Rails.event
        assert_ractor_shareable Rails.error
        assert_ractor_shareable Rails.backtrace_cleaner
      end

      test "ractorize! raises unless eager loading is enabled" do
        add_to_env_config "production", "config.eager_load = false"

        app "production"

        error = assert_raises(RuntimeError) { ractorize! }
        assert_match "config.eager_load", error.message
        assert_not_predicate Rails.application, :frozen?
      end

      test "ractorize! runs before_ractorize load hooks with the application" do
        app_file "config/initializers/before_ractorize.rb", <<~RUBY
          $before_ractorize_calls = []
          ActiveSupport.on_load(:before_ractorize) { $before_ractorize_calls << self }
        RUBY

        app "production"

        assert_empty $before_ractorize_calls

        ractorize!

        assert_equal [Rails.application], $before_ractorize_calls
      end

      test "ractorize! makes Rails.env shareable" do
        app "production"

        ractorize!

        assert_ractor_shareable Rails.env
      end

      test "ractorize! makes the controller configs shareable" do
        app "production"

        ractorize!

        assert_ractor_shareable ActionController::Base.config
        assert_ractor_shareable Rails::HealthController.config
      end

      test "ractorize! makes the Active Record configuration shareable" do
        app "production"

        configs = [
          ActiveRecord.query_transformers,
          ActiveRecord.schema_ignored_tables,
          ActiveRecord::Base.time_zone_aware_types,
          ActiveRecord::Base.skip_time_zone_conversion_for_attributes,
        ]

        configs.each { |config| assert_not_ractor_shareable config }

        ractorize!

        configs.each { |config| assert_ractor_shareable config }
      end

      test "ractorize! makes the Action Dispatch configuration shareable" do
        app "production"

        configs = [
          ActionDispatch::ExceptionWrapper.rescue_responses,
          ActionDispatch::ExceptionWrapper.rescue_templates,
          ActionDispatch::ExceptionWrapper.wrapper_exceptions,
          ActionDispatch::ExceptionWrapper.silent_exceptions,
        ]

        configs.each { |config| assert_not_ractor_shareable config }

        ractorize!

        configs.each { |config| assert_ractor_shareable config }
      end

      test "ractorize! makes the params wrapper options shareable" do
        app_file "app/controllers/posts_controller.rb", <<~RUBY
          class PostsController < ApplicationController
          end
        RUBY

        app "production"

        ractorize!

        assert_ractor_shareable ActionController::Base._wrapper_options
        assert_equal "post", on_ractor { PostsController._wrapper_options.name }
      end

      test "ractorize! freezes the parameter parsers registered during boot" do
        app_file "config/initializers/parameter_parsers.rb", <<~RUBY
          ActionDispatch::Request.parameter_parsers[:xml] = Ractor.shareable_lambda { |raw_post| { "xml" => raw_post } }
        RUBY

        app "production"

        assert_not_predicate ActionDispatch::Request.parameter_parsers, :frozen?

        ractorize!

        assert_predicate ActionDispatch::Request.parameter_parsers, :frozen?
        assert_equal [:json, :xml], on_ractor { ActionDispatch::Request.parameter_parsers.keys }
        assert_equal({ "xml" => "<a/>" }, on_ractor { ActionDispatch::Request.parameter_parsers[:xml].call("<a/>") })
      end

      test "ractorize! keeps the parameter parsers frozen when a later before_ractorize hook assigns them" do
        app_file "config/initializers/parameter_parsers.rb", <<~RUBY
          ActiveSupport.on_load(:before_ractorize) do
            xml_parser = Ractor.shareable_lambda { |raw_post| { "xml" => raw_post } }
            ActionDispatch::Request.parameter_parsers = ActionDispatch::Request.parameter_parsers.merge(xml: xml_parser)
          end
        RUBY

        app "production"

        ractorize!

        assert_predicate ActionDispatch::Request.parameter_parsers, :frozen?
        assert_equal({ "xml" => "<a/>" }, on_ractor { ActionDispatch::Request.parameter_parsers[:xml].call("<a/>") })
      end

      test "ractorize! freezes the parameter parsers registered in an action_dispatch_request load hook" do
        app_file "config/initializers/parameter_parsers.rb", <<~RUBY
          ActiveSupport.on_load(:action_dispatch_request) do
            parameter_parsers[:xml] = Ractor.shareable_lambda { |raw_post| { "xml" => raw_post } }
          end
        RUBY

        app "production"

        assert_not ActionDispatch.autoload?(:Request)
        assert_not_predicate ActionDispatch::Request.parameter_parsers, :frozen?

        ractorize!

        assert_predicate ActionDispatch::Request.parameter_parsers, :frozen?
        assert_equal [:json, :xml], on_ractor { ActionDispatch::Request.parameter_parsers.keys }
      end

      test "ractorize! makes Rails.logger shareable" do
        app "production"

        ractorize!

        assert_ractor_shareable Rails.logger
      end

      test "ractorize! eager loads and compiles view templates" do
        app "production"

        ractorize!

        resolvers = ActionView::PathRegistry.all_file_system_resolvers
        assert_not_empty resolvers
        resolvers.each do |resolver|
          assert_predicate resolver, :frozen?
          assert_ractor_shareable resolver
        end
      end

      test "jobs raise unhandled errors from a non-main Ractor" do
        app_file "app/jobs/failing_job.rb", <<~RUBY
          class FailingJob < ApplicationJob
            def perform
              raise ArgumentError, "unhandled"
            end
          end
        RUBY

        app "production"

        ractorize!

        raised = on_ractor do
          FailingJob.perform_now
        rescue => error
          [error.class, error.message]
        end

        assert_equal [ArgumentError, "unhandled"], raised
      end

      test "the application boots with unshareable_proc_action :raise" do
        add_to_env_config "production", "ActiveSupport::Ractors.unshareable_proc_action = :raise"

        app "production"

        assert_predicate Rails.application, :initialized?
      end

      test "a route appended by an engine is usable from a non-main Ractor" do
        add_engine_adding_route_with :append

        app "production"

        ractorize!

        assert_equal "/blog", on_ractor { Rails.application.routes.url_helpers.blog_path }
      end

      test "a route prepended by an engine is usable from a non-main Ractor" do
        add_engine_adding_route_with :prepend

        app "production"

        ractorize!

        assert_equal "/blog", on_ractor { Rails.application.routes.url_helpers.blog_path }
      end

      test "the application boots with an engine appending a route and unshareable_proc_action :raise" do
        add_to_env_config "production", "ActiveSupport::Ractors.unshareable_proc_action = :raise"
        add_engine_adding_route_with :append

        app "production"

        assert_predicate Rails.application, :initialized?
      end

      test "an appended route block reading an unshareable local raises where it is added" do
        add_to_env_config "production", "ActiveSupport::Ractors.unshareable_proc_action = :raise"
        add_engine_adding_route_with :append, path: "path = +'/blog'", to: "path"

        error = assert_raises(Ractor::IsolationError) { app "production" }

        assert_match "vendor/blog/lib/blog.rb", error.backtrace.first(5).join("\n")
      end

      test "deprecation warnings from jobs performed in a non-main Ractor reach the configured behavior" do
        add_to_env_config "production", "config.active_support.report_deprecations = true"
        add_to_env_config "production", "config.active_support.deprecation = :raise"
        app_file "app/jobs/deprecated_job.rb", <<~RUBY
          class DeprecatedJob < ApplicationJob
            def perform
              ActiveJob.deprecator.warn("DeprecatedJob is deprecated")
            rescue ActiveSupport::DeprecationException => error
              error.message
            end
          end
        RUBY

        app "production"

        ractorize!

        assert_match "DeprecatedJob is deprecated", on_ractor { DeprecatedJob.perform_now }
        assert_nil on_ractor { Rails.application.deprecators.silence { DeprecatedJob.perform_now } }
      end

      test "controller view paths are readable from a non-main Ractor" do
        app_file "app/controllers/greetings_controller.rb", <<~RUBY
          class GreetingsController < ApplicationController
          end
        RUBY
        app_file "app/views/greetings/index.html.erb", "Hello from a view"

        app "production"

        ractorize!

        main_size = GreetingsController._view_paths.size
        assert_operator main_size, :>, 0
        assert_equal main_size, on_ractor { GreetingsController._view_paths.size }
      end

      test "controller names are readable from a non-main Ractor" do
        app_file "app/controllers/greetings_controller.rb", <<~RUBY
          class GreetingsController < ApplicationController
          end
        RUBY

        app "production"

        assert_equal "greetings", GreetingsController.instance_variable_get(:@controller_name), "computed on eager load"

        ractorize!

        assert_equal "greetings", on_ractor { GreetingsController.controller_name }
      end

      test "the configured queue name prefix and delimiter are readable from a non-main Ractor" do
        add_to_env_config "production", 'config.active_job.queue_name_prefix = "app_#{Rails.env}"'
        app_file "app/jobs/hello_job.rb", <<~RUBY
          class HelloJob < ApplicationJob
            self.queue_name_delimiter = "."
          end
        RUBY

        app "production"

        ractorize!

        assert_ractor_shareable ActiveJob::Base.queue_name_prefix
        assert_ractor_shareable HelloJob.queue_name_delimiter
        assert_equal "app_production.default", on_ractor { HelloJob.new.queue_name }
      end

      test "jobs are performed from a non-main Ractor" do
        app_file "app/jobs/hello_job.rb", <<~RUBY
          class HelloJob < ApplicationJob
            def perform(name)
              "Hello, \#{name}"
            end
          end
        RUBY

        app "production"

        ractorize!

        assert_ractor_shareable ActiveJob::Base.queue_adapter
        assert_equal "Hello, worker", on_ractor { HelloJob.perform_now("worker") }
      end

      test "silencing a request by path works from a non-main Ractor" do
        app "production"

        ractorize!

        status = on_ractor do
          env = {
            "REQUEST_METHOD" => "GET", "PATH_INFO" => "/up", "SCRIPT_NAME" => "", "QUERY_STRING" => "",
            "SERVER_NAME" => "localhost", "SERVER_PORT" => "80", "HTTP_HOST" => "localhost", "rack.url_scheme" => "http"
          }
          Rails::Rack::SilenceRequest.new(->(_env) { [200, {}, []] }, path: "/up").call(env).first
        end
        assert_equal 200, status
      end

      test "renderers added with ActionController::Renderers.add run from a non-main Ractor" do
        app_file "config/initializers/csv_renderer.rb", <<~RUBY
          ActionController::Renderers.add :csv do |rows, _options|
            self.content_type = Mime[:csv]
            rows.map { |row| row.join(",") }.join("\n")
          end
        RUBY

        app "production"

        ractorize!

        rendered = on_ractor do
          env = Rails.application.env_config.merge(
            "REQUEST_METHOD" => "GET", "PATH_INFO" => "/", "SCRIPT_NAME" => "", "QUERY_STRING" => "",
            "SERVER_NAME" => "localhost", "SERVER_PORT" => "80", "HTTP_HOST" => "localhost", "rack.url_scheme" => "http"
          )
          controller = ActionController::Base.new
          controller.set_response!(ActionController::Base.make_response!(ActionDispatch::Request.new(env)))
          [controller.send(:_render_with_renderer_json, { pong: true }, {}), controller.send(:_render_with_renderer_csv, [[1, 2]], {})]
        end
        assert_equal ['{"pong":true}', "1,2"], rendered
      end

      test "controller renderers are readable from a non-main Ractor" do
        app "production"

        ractorize!

        assert_ractor_shareable ApplicationController.renderer
        assert_equal "ApplicationController", on_ractor { ApplicationController.renderer.controller.name }
      end

      test "controller etaggers are readable from a non-main Ractor" do
        app_file "app/controllers/posts_controller.rb", <<~RUBY
          class PostsController < ApplicationController
            etag { "v1" }
          end
        RUBY

        app "production"

        ractorize!

        assert_ractor_shareable PostsController.etaggers
        assert_equal PostsController.etaggers.size, on_ractor { PostsController.etaggers.size }
      end

      test "the routes' default env is readable from a non-main Ractor" do
        app "production"

        ractorize!

        assert_equal "example.org", on_ractor { Rails.application.routes.default_env["HTTP_HOST"] }
      end

      test "JSON request parameters are parsed from a non-main Ractor" do
        app "production"

        ractorize!

        params = on_ractor do
          body = '{"name":"ractor","tags":["a",null]}'
          env = {
            "REQUEST_METHOD" => "POST", "PATH_INFO" => "/", "SCRIPT_NAME" => "", "QUERY_STRING" => "",
            "SERVER_NAME" => "localhost", "SERVER_PORT" => "80", "HTTP_HOST" => "localhost", "rack.url_scheme" => "http",
            "CONTENT_TYPE" => "application/json", "CONTENT_LENGTH" => body.bytesize.to_s, "rack.input" => StringIO.new(body)
          }
          ActionDispatch::Request.new(env).request_parameters.to_h
        end
        assert_equal({ "name" => "ractor", "tags" => ["a"] }, params)
      end

      test "error reporting works after the application is ractorized" do
        app "production"

        ractorize!

        assert_nothing_raised do
          Rails.error.report(StandardError.new("test"))
        end
      end

      test "job arguments are serialized and deserialized from a non-main Ractor" do
        app_file "config/initializers/money_serializer.rb", <<~RUBY
          Money = Struct.new(:cents)

          class MoneySerializer < ActiveJob::Serializers::ObjectSerializer
            def serialize(money) = super("cents" => money.cents)
            def deserialize(hash) = Money.new(hash["cents"])
            def klass = Money
          end

          Rails.application.config.active_job.custom_serializers << MoneySerializer
        RUBY

        app "production"

        ractorize!

        assert_ractor_shareable ActiveJob::Serializers.serializers
        arguments = [Time.utc(2026, 10, 7), 5.minutes, :ractor, Money.new(100), { retries: 3 }]
        round_tripped = on_ractor(arguments) do |arguments|
          ActiveJob::Arguments.deserialize(ActiveJob::Arguments.serialize(arguments))
        end
        assert_equal arguments, round_tripped
      end

      test "ractorize! makes model reflections Ractor-shareable" do
        app_file "app/models/post.rb", <<~RUBY
          class Post < ActiveRecord::Base
            has_one :comment
          end
        RUBY
        app_file "app/models/comment.rb", <<~RUBY
          class Comment < ActiveRecord::Base
            belongs_to :post
          end
        RUBY
        app_file "config/initializers/active_record.rb", <<~RUBY
          ActiveRecord::Base.establish_connection(adapter: "sqlite3", database: ":memory:")
          ActiveRecord::Migration.verbose = false
          ActiveRecord::Schema.define(version: 1) do
            create_table :posts
            create_table :comments do |t|
              t.belongs_to :post
            end
          end
          ActiveRecord::Base.schema_cache.add("posts")
          ActiveRecord::Base.schema_cache.add("comments")
        RUBY

        app "production"

        ractorize!

        assert Ractor.shareable?(Post._reflections)
        assert_equal "Comment", on_ractor { Post.reflect_on_association(:comment).klass.name }
      end

      private
        def add_engine_adding_route_with(method, path: nil, to: '"/blog"')
          app_file "vendor/blog/lib/blog.rb", <<~RUBY
            module Blog
              class Engine < ::Rails::Engine
                initializer "blog.routes" do |app|
                  #{path}
                  app.routes.#{method} do
                    get #{to} => "posts#index", as: :blog
                  end
                end
              end
            end
          RUBY
          add_to_top_of_config 'require_relative "../vendor/blog/lib/blog"'

          app_file "app/controllers/posts_controller.rb", <<~RUBY
            class PostsController < ApplicationController
            end
          RUBY
        end

        def ractorize!
          @original_experimental_warning = Warning[:experimental]
          Warning[:experimental] = false
          Rails.application.ractorize!
        ensure
          Warning[:experimental] = @original_experimental_warning
        end
    end
  end
end
