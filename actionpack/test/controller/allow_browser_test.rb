# frozen_string_literal: true

require "abstract_unit"
require "active_support/testing/ractors_assertions"

class AllowBrowserController < ActionController::Base
  allow_browser versions: { safari: "16.4", chrome: "119", firefox: "123", opera: "106", ie: false }, block: -> { head :upgrade_required }, only: :hello
  def hello
    head :ok
  end

  allow_browser versions: { safari: "16.4", chrome: "119", firefox: "123", opera: "106", ie: false }, block: :head_upgrade_required, only: :hello_method_name
  def hello_method_name
    head :ok
  end

  allow_browser versions: :modern, block: -> { head :upgrade_required }, only: :modern
  def modern
    head :ok
  end

  allow_browser versions: { opera: "106" }, block: -> { head :upgrade_required }, only: :opera_106
  def opera_106
    head :ok
  end

  allow_browser versions: { opera: "106", chrome: false }, block: -> { head :upgrade_required }, only: :opera_106_no_chrome
  def opera_106_no_chrome
    head :ok
  end

  allow_browser versions: { opera: "60", chrome: "120" }, block: -> { head :upgrade_required }, only: :opera_60_chrome_120
  def opera_60_chrome_120
    head :ok
  end

  allow_browser versions: { opera: false, vivaldi: "6", chrome: "119" }, block: -> { head :upgrade_required }, only: :no_opera
  def no_opera
    head :ok
  end

  private
    def head_upgrade_required
      head :upgrade_required
    end
end

class AllowBrowserTest < ActionController::TestCase
  tests AllowBrowserController

  CHROME_118    = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/118 Safari/537.36"
  CHROME_120    = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120 Safari/537.36"
  SAFARI_9_0_1  = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_11_1) AppleWebKit/601.2.4 (KHTML, like Gecko) Version/9.0.1 Safari/601.2.4"
  SAFARI_17_2_0 = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.2.0 Safari/605.1.15"
  FIREFOX_114   = "Mozilla/5.0 (Windows NT 10.0; Win64; x64; rv:109.0) Gecko/20100101 Firefox/114.0"
  IE_11         = "Mozilla/5.0 (Windows NT 10.0; WOW64; Trident/7.0; rv:11.0) like Gecko"
  OPERA_105     = "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/119.0.0.0 Safari/537.36 OPR/105.0.0.0"
  OPERA_106     = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36 OPR/106.0.0.0"
  OPERA_ANDROID_CHROME_119 = "Mozilla/5.0 (Linux; Android 10; K) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/119.0.0.0 Mobile Safari/537.36 OPR/79.0.0.0"
  OPERA_ANDROID_CHROME_149 = "Mozilla/5.0 (Linux; Android 10; K) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/149.0.0.0 Mobile Safari/537.36 OPR/100.0.0.0"
  OPERA_TABLET_CHROME_149  = "Mozilla/5.0 (Linux; Android 10; K) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/149.0.0.0 Safari/537.36 OPR/100.0.0.0"
  OPERA_MINI_WEBVIEW_CHROME_149 = "Mozilla/5.0 (Linux; U; Android 14; M-KOPA M10 Build/UP1A.231005.007; wv) AppleWebKit/537.36 (KHTML, like Gecko) Version/4.0 Chrome/149.0.7827.93 Mobile Safari/537.36 OPR/99.3.2254.1265"
  VIVALDI_ANDROID_CHROME_118 = "Mozilla/5.0 (Linux; Android 10; K) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/118.0.0.0 Mobile Safari/537.36 Vivaldi/6.4"
  OPERA_MINI    = "Opera/9.80 (Android; Opera Mini/36.2.2254/119.132; U; en) Presto/2.12.423 Version/12.16"
  GOOGLE_BOT    = "Mozilla/5.0 (Linux; Android 6.0.1; Nexus 5X Build/MMB29P) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/W.X.Y.Z Mobile Safari/537.36 (compatible; Googlebot/2.1; +http://www.google.com/bot.html)"
  APPLE_PREVIEW = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_11_1) AppleWebKit/601.2.4 (KHTML, like Gecko) Version/9.0.1 Safari/601.2.4 facebookexternalhit/1.1 Facebot Twitterbot/1.0"

  test "blocked browser below version limit with callable" do
    get_with_agent :hello, FIREFOX_114
    assert_response :upgrade_required
  end

  test "blocked browser below version limit with method name" do
    get_with_agent :hello_method_name, FIREFOX_114
    assert_response :upgrade_required
  end

  test "blocked browser by name" do
    get_with_agent :hello, IE_11
    assert_response :upgrade_required
  end

  test "allowed browsers above specific version limit" do
    get_with_agent :hello, SAFARI_17_2_0
    assert_response :ok

    get_with_agent :hello, CHROME_120
    assert_response :ok

    get_with_agent :hello, OPERA_106
    assert_response :ok
  end

  test "browsers against modern limit" do
    get_with_agent :modern, SAFARI_17_2_0
    assert_response :ok

    get_with_agent :modern, CHROME_118
    assert_response :upgrade_required

    get_with_agent :modern, CHROME_120
    assert_response :ok

    get_with_agent :modern, OPERA_106
    assert_response :ok
  end

  test "Opera for Android below the minimum version is allowed when the version of Chrome it's based on meets its minimum" do
    [OPERA_ANDROID_CHROME_149, OPERA_TABLET_CHROME_149, OPERA_MINI_WEBVIEW_CHROME_149].each do |agent|
      get_with_agent :modern, agent
      assert_response :ok
    end

    [OPERA_ANDROID_CHROME_119, OPERA_MINI].each do |agent|
      get_with_agent :modern, agent
      assert_response :upgrade_required
    end

    get_with_agent :hello, OPERA_ANDROID_CHROME_119
    assert_response :ok
  end

  test "Opera for Android is matched by its own version without a minimum version of Chrome" do
    [:opera_106, :opera_106_no_chrome].each do |action|
      get_with_agent action, OPERA_ANDROID_CHROME_149
      assert_response :upgrade_required
    end
  end

  test "Opera for Android is allowed when its own version meets the minimum" do
    get_with_agent :opera_60_chrome_120, OPERA_ANDROID_CHROME_119
    assert_response :ok
  end

  test "Opera for Android is blocked by name" do
    get_with_agent :no_opera, OPERA_ANDROID_CHROME_149
    assert_response :upgrade_required
  end

  test "Opera for desktop is matched by its own version" do
    get_with_agent :opera_106, OPERA_105
    assert_response :upgrade_required
  end

  test "other browsers for Android are matched by their own version" do
    get_with_agent :no_opera, VIVALDI_ANDROID_CHROME_118
    assert_response :ok
  end

  test "bots" do
    get_with_agent :hello, GOOGLE_BOT
    assert_response :ok

    get_with_agent :modern, GOOGLE_BOT
    assert_response :ok
  end

  test "bots that report a browser below version limit" do
    get_with_agent :modern, APPLE_PREVIEW
    assert_response :ok

    get_with_agent :modern, "#{SAFARI_9_0_1} PreviewBot/1.0 Extra/1.0"
    assert_response :ok

    get_with_agent :modern, SAFARI_9_0_1
    assert_response :upgrade_required

    get_with_agent :modern, "#{SAFARI_9_0_1} Botanist/1.0"
    assert_response :upgrade_required
  end

  test "a blocked request instruments a browser_block.action_controller event" do
    notification = assert_notification("browser_block.action_controller") do
      get_with_agent :modern, CHROME_118
    end

    assert_equal request, notification.payload[:request]
    assert_not_empty notification.payload[:versions]
  end

  test "the user agent's version and browser are read once" do
    reads = Hash.new(0)
    counting_agent = Class.new(SimpleDelegator) do
      define_method(:version) { reads[:version] += 1; super() }
      define_method(:browser) { reads[:browser] += 1; super() }
    end
    parse = UserAgent.method(:parse)

    UserAgent.stub(:parse, ->(string) { counting_agent.new(parse.(string)) }) do
      get_with_agent :modern, CHROME_118
    end

    assert_response :upgrade_required
    assert_equal({ version: 1, browser: 1 }, reads)
  end

  private
    def get_with_agent(action, agent)
      @request.headers["User-Agent"] = agent
      get action
    end
end

class AllowBrowserRactorTest < ActiveSupport::TestCase
  include ActiveSupport::Testing::RactorsAssertions

  test "the default block is shareable" do
    assert_ractor_shareable ActionController::AllowBrowser::ClassMethods.const_get(:DEFAULT_UNSUPPORTED_BROWSER_RESPONSE)
  end

  test "the expanded named version sets are shareable" do
    assert_ractor_shareable ActionController::AllowBrowser::BrowserBlocker::EXPANDED_SETS
  end

  test "allow_browser registers a shareable callback when the application opts in" do
    old_action = ActiveSupport::Ractors.unshareable_proc_action
    ActiveSupport::Ractors.unshareable_proc_action = :raise

    klass = Class.new(ActionController::Base) do
      allow_browser versions: :modern
    end

    assert_equal ActionController::Base._process_action_callbacks.count + 1,
      klass._process_action_callbacks.count
  ensure
    ActiveSupport::Ractors.unshareable_proc_action = old_action
  end
end
