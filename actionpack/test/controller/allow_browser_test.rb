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

  private
    def head_upgrade_required
      head :upgrade_required
    end
end

class AllowBrowserTest < ActionController::TestCase
  tests AllowBrowserController

  CHROME_118    = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/118 Safari/537.36"
  CHROME_120    = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120 Safari/537.36"
  SAFARI_17_2_0 = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.2.0 Safari/605.1.15"
  FIREFOX_114   = "Mozilla/5.0 (Windows NT 10.0; Win64; x64; rv:109.0) Gecko/20100101 Firefox/114.0"
  IE_11         = "Mozilla/5.0 (Windows NT 10.0; WOW64; Trident/7.0; rv:11.0) like Gecko"
  OPERA_106     = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36 OPR/106.0.0.0"
  GOOGLE_BOT    = "Mozilla/5.0 (Linux; Android 6.0.1; Nexus 5X Build/MMB29P) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/W.X.Y.Z Mobile Safari/537.36 (compatible; Googlebot/2.1; +http://www.google.com/bot.html)"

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

  test "bots" do
    get_with_agent :hello, GOOGLE_BOT
    assert_response :ok

    get_with_agent :modern, GOOGLE_BOT
    assert_response :ok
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
      get_with_agent :modern, "#{CHROME_118} ReadOnce"
    end

    assert_response :upgrade_required
    assert_equal({ version: 1, browser: 1 }, reads)
  end

  test "the same user agent gets the answer for each action's versions" do
    chrome_119 = CHROME_120.sub("120", "119")

    2.times do
      get_with_agent :hello, chrome_119
      assert_response :ok

      get_with_agent :modern, chrome_119
      assert_response :upgrade_required
    end
  end

  test "user agents longer than browsers send aren't remembered" do
    remembered = remembered_user_agents

    assert_no_difference -> { remembered.size } do
      2.times do
        get_with_agent :modern, "#{CHROME_118} #{"a" * 512}"
        assert_response :upgrade_required
      end
    end
  end

  test "a limited number of user agents is remembered" do
    1001.times do |i|
      request = ActionDispatch::Request.new("HTTP_USER_AGENT" => "#{CHROME_118} #{i}")
      assert_predicate ActionController::AllowBrowser::BrowserBlocker.new(request, versions: :modern), :blocked?
    end

    assert_operator remembered_user_agents.size, :<=, 500
  end

  test "threads remember user agents together" do
    answers = Array.new(8) do
      Thread.new do
        Array.new(600) do |j|
          request = ActionDispatch::Request.new("HTTP_USER_AGENT" => (j.even? ? CHROME_118 : CHROME_120) + " Threads/#{j}")
          ActionController::AllowBrowser::BrowserBlocker.new(request, versions: :modern).blocked? == j.even?
        end
      end
    end.flat_map(&:value)

    assert answers.all?
  end

  test "missing and blank user agents" do
    get_with_agent :modern, nil
    assert_response :ok

    get_with_agent :modern, " "
    assert_response :ok
  end

  private
    def get_with_agent(action, agent)
      @request.headers["User-Agent"] = agent
      get action
    end

    def remembered_user_agents
      ActiveSupport::Ractors.store_if_absent(:action_controller_blocked_browsers) { Concurrent::Map.new }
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
