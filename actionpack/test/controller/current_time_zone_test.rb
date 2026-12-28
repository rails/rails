# frozen_string_literal: true

require "abstract_unit"

class CurrentTimeZoneController < ActionController::Base
  set_current_time_zone_from -> { cookies[:time_zone] }

  def show
    render plain: Time.zone.name
  end

  def conditional
    render plain: Time.zone.name if stale?(etag: "resource", template: false)
  end

  def failure
    raise "failure in #{Time.zone.name}"
  end
end

class CurrentTimeZoneMethodController < ActionController::Base
  set_current_time_zone_from :venue_time_zone, only: :show

  def show
    render plain: Time.zone.name
  end

  def index
    render plain: Time.zone.name
  end

  private
    def venue_time_zone
      "America/Chicago"
    end
end

class CurrentTimeZoneApiController < ActionController::API
  set_current_time_zone_from -> { request.headers["X-Time-Zone"] }

  def show
    render plain: Time.zone.name
  end
end

class CurrentTimeZoneTest < ActionController::TestCase
  tests CurrentTimeZoneController

  around { |_test, block| Time.use_zone("UTC", &block) }

  test "uses the time zone returned by the lambda" do
    cookies[:time_zone] = "America/New_York"
    get :show
    assert_equal "America/New_York", response.body
  end

  test "keeps the time zone when the lambda returns nil" do
    get :show
    assert_equal "UTC", response.body
  end

  test "keeps the time zone when the lambda returns an unknown time zone" do
    cookies[:time_zone] = "Not/ATimezone"
    get :show
    assert_equal "UTC", response.body
  end

  test "restores the time zone after the action" do
    cookies[:time_zone] = "America/New_York"
    get :show
    assert_equal "UTC", Time.zone.name
  end

  test "restores the time zone when the action raises" do
    cookies[:time_zone] = "America/New_York"
    error = assert_raises(RuntimeError) { get :failure }
    assert_equal "failure in America/New_York", error.message
    assert_equal "UTC", Time.zone.name
  end
end

class CurrentTimeZoneEtagTest < ActionDispatch::IntegrationTest
  test "does not reuse a response rendered in another time zone" do
    with_routing do |set|
      set.draw { get "/conditional", to: "current_time_zone#conditional" }

      get "/conditional", headers: { "Cookie" => "time_zone=America/New_York" }
      etag = response.headers["ETag"]

      get "/conditional", headers: { "Cookie" => "time_zone=America/New_York", "If-None-Match" => etag }
      assert_response :not_modified

      get "/conditional", headers: { "Cookie" => "time_zone=Asia/Tokyo", "If-None-Match" => etag }
      assert_response :success
      assert_equal "Asia/Tokyo", response.body
    end
  end
end

class CurrentTimeZoneMethodTest < ActionController::TestCase
  tests CurrentTimeZoneMethodController

  around { |_test, block| Time.use_zone("UTC", &block) }

  test "uses the time zone returned by the method" do
    get :show
    assert_equal "America/Chicago", response.body
  end

  test "passes options to around_action" do
    get :index
    assert_equal "UTC", response.body
  end
end

class CurrentTimeZoneApiTest < ActionController::TestCase
  tests CurrentTimeZoneApiController

  around { |_test, block| Time.use_zone("UTC", &block) }

  test "is available in API controllers" do
    @request.headers["X-Time-Zone"] = "Asia/Tokyo"
    get :show
    assert_equal "Asia/Tokyo", response.body
  end
end
