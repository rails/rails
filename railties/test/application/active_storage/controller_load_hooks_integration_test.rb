# frozen_string_literal: true

require "isolation/abstract_unit"
require "rack/test"

module ApplicationTests
  class ControllerLoadHooksIntegrationTest < ActiveSupport::TestCase
    include ActiveSupport::Testing::Isolation
    include Rack::Test::Methods

    self.file_fixture_path = "test/fixtures/files"

    def setup
      build_app
    end

    def teardown
      teardown_app
    end

    def test_initializer_can_authorize_direct_uploads_through_the_load_hook
      app_file "config/initializers/active_storage_authorization.rb", <<~RUBY
        ActiveSupport.on_load(:active_storage_direct_uploads_controller) do
          before_action { head :forbidden unless request.headers["X-Api-Token"] == "secret" }
        end
      RUBY

      rails "active_storage:install"
      rails "db:migrate"

      app("development")

      post "/rails/active_storage/direct_uploads", direct_upload_params.to_json,
        "CONTENT_TYPE" => "application/json"
      assert_equal 403, last_response.status

      post "/rails/active_storage/direct_uploads", direct_upload_params.to_json,
        "CONTENT_TYPE" => "application/json", "HTTP_X_API_TOKEN" => "secret"
      assert_equal 200, last_response.status
    end

    def test_authorization_concern_from_the_guide
      setup_authorization_from_the_guide

      app("development")

      owner = create_user("owner@example.com")
      other = create_user("other@example.com")
      document = Document.create!(user: owner, file: file_fixture("racecar.jpg"))
      paths = blob_paths(document.file)

      [ nil, other ].each do |user|
        sign_in user

        paths.each_value do |path|
          get path
          assert_equal 404, last_response.status, path
        end
      end

      sign_in nil
      post "/rails/active_storage/direct_uploads", direct_upload_params.to_json, "CONTENT_TYPE" => "application/json"
      assert_equal 401, last_response.status

      sign_in owner

      paths.each do |name, path|
        get path

        if name.end_with?("redirect")
          assert_equal 302, last_response.status, path
        else
          assert_equal 200, last_response.status, path
          assert_equal "no-store", last_response.headers["Cache-Control"], path
        end
      end

      post "/rails/active_storage/direct_uploads", direct_upload_params.to_json, "CONTENT_TYPE" => "application/json"
      assert_equal 200, last_response.status
    end

    private
      # The code from "Adding Authorization to the Built-in Controllers" in the Active Storage guide.
      def setup_authorization_from_the_guide
        guide = File.read("#{RAILS_FRAMEWORK_ROOT}/guides/source/active_storage_overview.md")

        %w[
          app/controllers/concerns/blob_authorization.rb
          config/initializers/active_storage_authorization.rb
        ].each do |path|
          app_file path, guide[/^```ruby\n(# #{Regexp.escape(path)}\n.*?)^```$/m, 1]
        end

        # The authentication generator runs Bundler, so copy the files it creates instead.
        templates = "#{RAILS_FRAMEWORK_ROOT}/railties/lib/rails/generators/rails/authentication/templates"

        %w[
          app/controllers/concerns/authentication.rb
          app/controllers/sessions_controller.rb
          app/models/current.rb
          app/models/session.rb
        ].each do |path|
          app_file path, File.read("#{templates}/#{path}.tt")
        end

        app_file "app/controllers/application_controller.rb", <<~RUBY
          class ApplicationController < ActionController::Base
            include Authentication
          end
        RUBY

        rails "generate", "migration", "CreateUsers", "email_address:string", "password_digest:string"
        rails "generate", "migration", "CreateSessions", "user:references", "ip_address:string", "user_agent:string"
        rails "generate", "model", "document", "user:references", "file:attachment"
        rails "active_storage:install"
        rails "db:migrate"

        app_file "app/models/user.rb", <<~RUBY
          class User < ApplicationRecord
            has_secure_password
            has_many :sessions

            def owns?(blob)
              blob.attachments.any? { |attachment| attachment.record.user == self }
            end
          end
        RUBY

        app_file "config/routes.rb", <<~RUBY
          Rails.application.routes.draw do
            resource :session
            root "rails/health#show"
          end
        RUBY
      end

      def create_user(email_address)
        User.create!(email_address: email_address, password: "password")
      end

      def sign_in(user)
        clear_cookies
        return unless user

        post "/session", email_address: user.email_address, password: "password"
        assert last_response.cookies.key?("session_id")
      end

      def blob_paths(file)
        blob = file.blob
        variant = file.variant(resize_to_limit: [ 100, 100 ])
        representation = "#{blob.signed_id}/#{variant.variation.key}/#{blob.filename}"

        {
          "blob redirect" => "/rails/active_storage/blobs/redirect/#{blob.signed_id}/#{blob.filename}",
          "blob proxy" => "/rails/active_storage/blobs/proxy/#{blob.signed_id}/#{blob.filename}",
          "representation redirect" => "/rails/active_storage/representations/redirect/#{representation}",
          "representation proxy" => "/rails/active_storage/representations/proxy/#{representation}"
        }
      end

      def direct_upload_params
        file = file_fixture("racecar.jpg")

        { blob: {
          key: SecureRandom.base58(24),
          filename: file.basename.to_s,
          content_type: "image/jpeg",
          byte_size: file.size,
          checksum: OpenSSL::Digest::MD5.new(file.read).base64digest
        } }
      end
  end
end
