# frozen_string_literal: true

require "rails"
require "action_controller"
require "action_dispatch/railtie"
require "abstract_controller/railties/routes_helpers"
require "action_controller/railties/helpers"
require "action_view/railtie"

module ActionController
  class Railtie < Rails::Railtie # :nodoc:
    config.action_controller = ActiveSupport::OrderedOptions.new
    config.action_controller.action_on_open_redirect = :log
    config.action_controller.action_on_path_relative_redirect = :log
    config.action_controller.log_query_tags_around_actions = true
    config.action_controller.wrap_parameters_by_default = false
    config.action_controller.allowed_redirect_hosts = []
    config.action_controller.dom_testing_assertions = :rails_dom_testing

    config.eager_load_namespaces << AbstractController
    config.eager_load_namespaces << ActionController

    guard_load_hooks(:action_controller, :action_controller_base, :action_controller_api, :action_controller_test_case)

    initializer "action_controller.deprecator", before: :load_environment_config do |app|
      app.deprecators[:action_controller] = ActionController.deprecator
    end

    initializer "action_controller.assets_config", group: :all do |app|
      app.config.action_controller.assets_dir ||= app.config.paths["public"].first
    end

    initializer "action_controller.set_helpers_path" do |app|
      ActionController::Helpers.helpers_path = app.helpers_paths
    end

    initializer "action_controller.live_streaming_excluded_keys" do |app|
      ActiveSupport.on_load(:action_controller_live) do
        ActionController::Live.live_streaming_excluded_keys = app.config.action_controller.live_streaming_excluded_keys
      end
    end

    initializer "action_controller.parameters_config" do |app|
      options = app.config.action_controller

      ActiveSupport.on_load(:action_controller, run_once: true) do
        ActionController::Parameters.permit_all_parameters = options.permit_all_parameters || false
        if app.config.action_controller[:always_permitted_parameters]
          ActionController::Parameters.always_permitted_parameters =
            app.config.action_controller.always_permitted_parameters
        end

        action_on_unpermitted_parameters = options.action_on_unpermitted_parameters

        if action_on_unpermitted_parameters.nil?
          action_on_unpermitted_parameters = Rails.env.local? ? :log : false
        end

        ActionController::Parameters.action_on_unpermitted_parameters = action_on_unpermitted_parameters
      end
    end

    initializer "action_controller.set_configs" do |app|
      paths   = app.config.paths
      options = app.config.action_controller

      options.logger = options.fetch(:logger, Rails.logger)

      options.cache_store ||= Rails.cache

      options.javascripts_dir ||= paths["public/javascripts"].first
      options.stylesheets_dir ||= paths["public/stylesheets"].first

      # Ensure readers methods get compiled.
      options.asset_host        ||= app.config.asset_host
      options.relative_url_root ||= app.config.relative_url_root

      ActiveSupport.on_load(:action_controller) do
        include app.routes.mounted_helpers
        extend ::AbstractController::Railties::RoutesHelpers.with(app.routes)
        extend ::ActionController::Railties::Helpers

        wrap_parameters format: [:json] if options.wrap_parameters_by_default && respond_to?(:wrap_parameters)

        # Configs used in other initializers
        filtered_options = options.except(
          :dom_testing_assertions,
          :default_protect_from_forgery,
          :log_query_tags_around_actions,
          :permit_all_parameters,
          :action_on_unpermitted_parameters,
          :always_permitted_parameters,
          :wrap_parameters_by_default,
          :live_streaming_excluded_keys,
          :rescue_from_event_backtrace
        )

        filtered_options.each do |k, v|
          k = "#{k}="
          if respond_to?(k)
            send(k, v)
          elsif !Base.respond_to?(k)
            raise "Invalid option key: #{k}"
          end
        end
      end
    end

    initializer "action_controller.request_forgery_protection" do |app|
      ActiveSupport.on_load(:action_controller_base) do
        if app.config.action_controller.default_protect_from_forgery
          protect_from_forgery with: :exception
        end
      end
    end

    initializer "action_controller.open_redirects" do |app|
      ActiveSupport.on_load(:action_controller, run_once: true) do
        if app.config.action_controller.has_key?(:raise_on_open_redirects)
          ActiveSupport.deprecator.warn(<<~MSG.squish)
            `raise_on_open_redirects` is deprecated and will be removed in a future Rails version.
            Use `config.action_controller.action_on_open_redirect = :raise` instead.
          MSG

          # Fallback to the default behavior in case of `load_default` set `action_on_open_redirect`, but apps set `raise_on_open_redirects`.
          if app.config.action_controller.raise_on_open_redirects == false && app.config.action_controller.action_on_open_redirect == :raise
            self.action_on_open_redirect = :log
          end
        end
      end
    end

    initializer "action_controller.query_log_tags" do |app|
      query_logs_tags_enabled = app.config.respond_to?(:active_record) &&
        app.config.active_record.query_log_tags_enabled &&
        app.config.action_controller.log_query_tags_around_actions

      if query_logs_tags_enabled
        app.config.active_record.query_log_tags |= [:controller] unless app.config.active_record.query_log_tags.include?(:namespaced_controller)
        app.config.active_record.query_log_tags |= [:action]

        ActiveSupport.on_load(:active_record) do
          ActiveRecord::QueryLogs.taggings = ActiveRecord::QueryLogs.taggings.merge(
            controller:            ->(context) { context[:controller]&.controller_name },
            action:                ->(context) { context[:controller]&.action_name },
            namespaced_controller: ->(context) { context[:controller]&.controller_path }
          )
        end
      end
    end

    initializer "action_controller.test_case" do |app|
      dom_testing_assertions = app.config.action_controller.delete(:dom_testing_assertions)

      ActiveSupport.on_load(:action_controller_test_case) do
        ActionController::TestCase.executor_around_each_request = app.config.active_support.executor_around_test_case

        case dom_testing_assertions
        when :capybara
          include ActionView::CapybaraAssertions
        when :rails_dom_testing
          include ActionView::RailsDomTestingAssertions
        when :none
          # do nothing
        else
          raise ArgumentError.new("unrecognized value #{assertions.inspect} for config.action_controller.dom_testing_assertions")
        end
      end
    end

    initializer "action_controller.backtrace_cleaner" do
      ActiveSupport.on_load(:action_controller) do
        ActionController::LogSubscriber.backtrace_cleaner = Rails.backtrace_cleaner
      end
    end

    initializer "action_controller.structured_event_subscriber" do |app|
      ActiveSupport.on_load(:action_controller) do
        ActionController::StructuredEventSubscriber._rescue_from_event_backtrace = app.config.action_controller.rescue_from_event_backtrace
      end
    end

    initializer "action_controller.ractorize" do
      ActiveSupport.on_load(:before_ractorize) do
        [AbstractController::Base, *AbstractController::Base.descendants].each do |controller|
          Ractor.make_shareable(controller.config)
          Ractor.make_shareable(controller._wrapper_options) if controller.include?(ActionController::ParamsWrapper)
          Ractor.make_shareable(controller.etaggers) if controller.include?(ActionController::ConditionalGet)
          Ractor.make_shareable(controller.renderer) if controller.respond_to?(:renderer)
        end
      end
    end
  end
end
