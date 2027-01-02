# frozen_string_literal: true

require "isolation/abstract_unit"
require "active_support/log_subscriber/test_helper"
require "rack/test"

module ApplicationTests
  module RackTests
    class LoggerTest < ActiveSupport::TestCase
      include ActiveSupport::Testing::Isolation
      include ActiveSupport::LogSubscriber::TestHelper
      include Rack::Test::Methods

      def setup
        build_app
        add_to_config <<-RUBY
          config.logger = ActiveSupport::LogSubscriber::TestHelper::MockLogger.new
        RUBY

        app_file "app/controllers/test_controller.rb", <<-RUBY
          class TestController < ApplicationController
            class SpecialException < Exception
            end

            rescue_from SpecialException do
              head 406
            end

            def with_rescued_exception
              raise SpecialException, "Oops"
            end
          end
        RUBY

        app_file "config/routes.rb", <<-RUBY
          Rails.application.routes.draw do
            get "/test/with_rescued_exception", to: "test#with_rescued_exception"
          end
        RUBY

        require "#{app_path}/config/environment"
        super
      end

      def teardown
        super
        teardown_app
      end

      def logs
        @logs ||= Rails.logger.logged(:info).join("\n")
      end

      test "logger logs proper HTTP GET verb and path" do
        get "/blah"
        wait
        assert_match 'Started GET "/blah"', logs
      end

      test "logger logs proper HTTP HEAD verb and path" do
        head "/blah"
        wait
        assert_match 'Started HEAD "/blah"', logs
      end

      test "logger logs HTTP verb override" do
        post "/", _method: "put"
        wait
        assert_match 'Started PUT "/"', logs
      end

      test "logger logs HEAD requests" do
        post "/", _method: "head"
        wait
        assert_match 'Started HEAD "/"', logs
      end

      test "logger logs correct remote IP address" do
        get "/", {}, { "REMOTE_ADDR" => "127.0.0.1", "HTTP_X_FORWARDED_FOR" => "1.2.3.4" }
        wait
        assert_match 'Started GET "/" for 1.2.3.4', logs
      end

      test "logger logs rescued exceptions" do
        get "/test/with_rescued_exception"
        wait
        assert_match(/rescue_from handled TestController::SpecialException \(Oops\) - (?!#{app_path}\/)app\/controllers\/test_controller.rb.*with_rescued_exception/, logs)
      end
    end

    class LoggerShardTest < ActiveSupport::TestCase
      include ActiveSupport::Testing::Isolation
      include Rack::Test::Methods

      def setup
        build_app
        add_to_config <<-RUBY
          config.active_record.shard_resolver = ->(request) { :dogs }
          config.log_tags = [->(request) { ActiveRecord::Base.current_shard }]
        RUBY
        app_file "app/controllers/test_controller.rb", <<-RUBY
          class TestController < ApplicationController
            def index
              head :ok
            end
          end
        RUBY
        app_file "config/routes.rb", <<-RUBY
          Rails.application.routes.draw do
            get "/test", to: "test#index"
          end
        RUBY
        require "#{app_path}/config/environment"
      end

      def teardown
        teardown_app
      end

      test "logger tags see the shard chosen by the shard resolver" do
        get "/test"
        assert_equal 200, last_response.status
        Rails.logger.flush if Rails.logger.respond_to?(:flush)
        assert_match "[dogs] Started GET", File.read("#{app_path}/log/development.log")
      end
    end
  end
end
