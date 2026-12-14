# frozen_string_literal: true

require "isolation/abstract_unit"
require "rack/test"

class GeneratedAuthenticationTest < ActiveSupport::TestCase
  include ActiveSupport::Testing::Isolation
  include Rack::Test::Methods

  setup do
    build_app
    add_to_config "config.secret_key_base = 'secret_key_base_for_the_generated_authentication_test'"

    concern = File.read("#{RAILS_FRAMEWORK_ROOT}/railties/lib/rails/generators/rails/authentication/templates/app/controllers/concerns/authentication.rb.tt")
    app_file "app/controllers/concerns/authentication.rb", concern

    app_file "app/models/current.rb", <<~RUBY
      class Current < ActiveSupport::CurrentAttributes
        attribute :session
      end
    RUBY

    app_file "app/models/session.rb", <<~RUBY
      class Session
        RECORDS = {}

        def self.create!(**)
          record = new(RECORDS.size + 1)
          RECORDS[record.id] = record
        end

        def self.find_by(id:)
          RECORDS[id.to_i]
        end

        attr_reader :id

        def initialize(id)
          @id = id
        end

        def destroy
          RECORDS.delete(id)
        end
      end
    RUBY

    app_file "app/models/user.rb", <<~RUBY
      class User
        def sessions
          Session
        end
      end
    RUBY

    app_file "app/controllers/application_controller.rb", <<~RUBY
      class ApplicationController < ActionController::Base
        include Authentication
      end
    RUBY

    app_file "app/controllers/pages_controller.rb", <<~RUBY
      class PagesController < ApplicationController
        allow_unauthenticated_access only: %i[ home store session_value ]

        def home
          head :ok
        end

        def account
          head :ok
        end

        def store
          session[:sentinel] = params[:value]
          head :ok
        end

        def session_value
          render plain: session[:sentinel].inspect
        end
      end
    RUBY

    app_file "app/controllers/sessions_controller.rb", <<~RUBY
      class SessionsController < ApplicationController
        allow_unauthenticated_access only: %i[ new create ]

        def new
          head :ok
        end

        def create
          start_new_session_for User.new
          redirect_to after_authentication_url
        end

        def destroy
          terminate_session
          head :ok
        end
      end
    RUBY

    app_file "config/routes.rb", <<~RUBY
      Rails.application.routes.draw do
        root to: "pages#home"
        get "/account", to: "pages#account"
        get "/store", to: "pages#store"
        get "/session_value", to: "pages#session_value"
        get "/session/new", to: "sessions#new", as: :new_session
        post "/session", to: "sessions#create"
        delete "/session", to: "sessions#destroy"
      end
    RUBY

    require "#{app_path}/config/environment"
  end

  teardown :teardown_app

  test "signing in resets the pre-login session and keeps the return url" do
    get "/store", value: "pre-login"
    assert_equal 200, last_response.status

    get "/account"
    assert_equal 302, last_response.status
    assert_equal "/session/new", URI(last_response.location).path

    post "/session"
    assert_equal 302, last_response.status
    assert_equal "/account", URI(last_response.location).path

    get "/session_value"
    assert_equal "nil", last_response.body
  end

  test "signing out resets the session" do
    post "/session"
    assert_equal 302, last_response.status

    get "/store", value: "post-login"
    assert_equal 200, last_response.status

    delete "/session"
    assert_equal 200, last_response.status

    get "/session_value"
    assert_equal "nil", last_response.body
  end
end
