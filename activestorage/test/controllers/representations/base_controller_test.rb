# frozen_string_literal: true

require "test_helper"
require "database/setup"

class ActiveStorage::Representations::BaseControllerTest < ActionDispatch::IntegrationTest
  class ForbiddenRedirectController < ActiveStorage::Representations::RedirectController
    before_action { head :forbidden }
  end

  class ForbiddenProxyController < ActiveStorage::Representations::ProxyController
    before_action { head :forbidden }
  end

  class CustomRedirectController < ActiveStorage::Representations::RedirectController
    def show
      render plain: @representation.processed?
    end
  end

  class CustomProxyController < ActiveStorage::Representations::ProxyController
    def show
      render plain: @representation.processed?
    end
  end

  with_routing do |routes|
    routes.draw do
      [ForbiddenRedirectController, ForbiddenProxyController, CustomRedirectController, CustomProxyController].each do |controller|
        get "/#{controller.controller_path}/:signed_blob_id/:variation_key" => "#{controller.controller_path}#show"
      end
    end
  end

  test "halting in a before_action does not process a variant" do
    assert_not_processed { create_image }
  end

  test "halting in a before_action does not process an untracked variant" do
    without_variant_tracking do
      assert_not_processed { create_image }
    end
  end

  test "halting in a before_action does not process a preview" do
    assert_not_processed { create_pdf }
  end

  test "an action defined in a subclass gets a processed variant" do
    assert_processed { create_image }
  end

  test "an action defined in a subclass gets a processed untracked variant" do
    without_variant_tracking do
      assert_processed { create_image }
    end
  end

  test "an action defined in a subclass gets a processed preview" do
    assert_processed { create_pdf }
  end

  private
    def assert_not_processed
      [ForbiddenRedirectController, ForbiddenProxyController].each do |controller|
        blob = yield

        assert_no_notifications(/(download|transform|preview).*\.active_storage/) do
          get_representation controller, blob
        end

        assert_response :forbidden
      end
    end

    def assert_processed
      [CustomRedirectController, CustomProxyController].each do |controller|
        get_representation controller, yield

        assert_response :ok
        assert_equal "true", response.body
      end
    end

    def get_representation(controller, blob)
      get "/#{controller.controller_path}/#{blob.signed_id}/#{ActiveStorage::Variation.encode(resize_to_limit: [100, 100])}"
    end

    def create_image
      create_file_blob(filename: "racecar.jpg")
    end

    def create_pdf
      create_file_blob(filename: "report.pdf", content_type: "application/pdf")
    end
end
