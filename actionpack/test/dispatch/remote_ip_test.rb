# frozen_string_literal: true

require "abstract_unit"

class RemoteIpTest < ActiveSupport::TestCase
  # The app sits behind one trusted proxy that writes X-Forwarded-For.
  # The client is 198.51.100.7. See https://github.com/rails/rails/issues/60493.
  PROXIED = {
    "REMOTE_ADDR" => "10.0.0.1",
    "HTTP_X_FORWARDED_FOR" => "198.51.100.7"
  }.freeze

  X_FORWARDED_FOR_ONLY = [:x_forwarded_for, :client_ip].freeze

  # RFC 7239 allows `unknown` and an obfuscated identifier, and a proxy on the
  # client's side may name only a private address.
  NO_CLIENT = {
    "unknown" => "for=unknown",
    "hidden" => "for=_hidden",
    "trusted proxy" => "for=10.1.2.3"
  }.freeze

  test "X-Forwarded-For alone is the client" do
    assert_equal "198.51.100.7", remote_ip(PROXIED)
  end

  test "Forwarded without a client does not escape the application" do
    NO_CLIENT.each_value do |forwarded|
      assert_nothing_raised do
        status, body = dispatch(PROXIED.merge("HTTP_FORWARDED" => forwarded))

        if Rack.release < "3"
          # Rack 2 does not read Forwarded, so the X-Forwarded-For client is used.
          assert_equal 200, status
          assert_equal "198.51.100.7", body
        else
          assert_equal 400, status
          assert_equal File.read("#{FIXTURE_LOAD_PATH}/public/400.html"), body
        end
      end
    end
  end

  test "Forwarded without a client is raised when exceptions are not shown" do
    skip "Rack 2 does not read Forwarded" if Rack.release < "3"

    NO_CLIENT.each_value do |forwarded|
      assert_raises(ActionDispatch::RemoteIp::IpSpoofAttackError) do
        dispatch(PROXIED.merge("HTTP_FORWARDED" => forwarded), show_exceptions: :none)
      end
    end
  end

  test "Forwarded without a client conflicts with X-Forwarded-For" do
    skip "Rack 2 does not read Forwarded" if Rack.release < "3"

    NO_CLIENT.each_value do |forwarded|
      error = assert_raises(ActionDispatch::RemoteIp::IpSpoofAttackError) do
        remote_ip(PROXIED.merge("HTTP_FORWARDED" => forwarded))
      end

      assert_match(/IP spoofing attack/, error.message)
      assert_match(/HTTP_X_FORWARDED_FOR="198\.51\.100\.7"/, error.message)
      assert_match(/HTTP_FORWARDED="#{Regexp.escape(forwarded)}"/, error.message)
      assert_match(/HTTP_CLIENT_IP=nil/, error.message)
    end
  end

  test "quoted obfuscated Forwarded identifier conflicts with X-Forwarded-For" do
    skip "Rack 2 does not read Forwarded" if Rack.release < "3"

    assert_raises(ActionDispatch::RemoteIp::IpSpoofAttackError) do
      remote_ip(PROXIED.merge("HTTP_FORWARDED" => 'for="_hidden"'))
    end
  end

  test "Forwarded unknown without X-Forwarded-For is the socket address" do
    assert_equal "203.0.113.4", remote_ip({
      "REMOTE_ADDR" => "203.0.113.4",
      "HTTP_FORWARDED" => "for=unknown"
    })
  end

  test "proxy that writes X-Forwarded-For can ignore Forwarded" do
    NO_CLIENT.each_value do |forwarded|
      assert_equal "198.51.100.7", remote_ip(
        PROXIED.merge("HTTP_FORWARDED" => forwarded),
        remote_ip_headers: X_FORWARDED_FOR_ONLY
      )
    end
  end

  test "ignoring Forwarded does not adopt a client-supplied Forwarded address" do
    assert_equal "198.51.100.7", remote_ip(
      PROXIED.merge("HTTP_FORWARDED" => "for=203.0.113.9"),
      remote_ip_headers: X_FORWARDED_FOR_ONLY
    )
  end

  test "ignoring Forwarded still walks past trusted proxies in X-Forwarded-For" do
    assert_equal "198.51.100.7", remote_ip(
      PROXIED.merge(
        "HTTP_X_FORWARDED_FOR" => "198.51.100.7, 10.0.0.1",
        "HTTP_FORWARDED" => "for=unknown"
      ),
      remote_ip_headers: X_FORWARDED_FOR_ONLY
    )
  end

  test "ignoring Forwarded does not depend on Rack forwarded_priority" do
    if Rack.release < "3"
      skip "Rack 2 does not read Forwarded"
    end

    original = Rack::Request.forwarded_priority
    begin
      Rack::Request.forwarded_priority = [:forwarded]

      assert_equal "198.51.100.7", remote_ip(
        PROXIED.merge("HTTP_FORWARDED" => "for=_hidden"),
        remote_ip_headers: X_FORWARDED_FOR_ONLY
      )
    ensure
      Rack::Request.forwarded_priority = original
    end
  end

  test "ignoring X-Forwarded-For does not adopt a client-supplied X-Forwarded-For" do
    skip "Rack 2 does not read Forwarded" if Rack.release < "3"

    assert_equal "203.0.113.9", remote_ip(
      PROXIED.merge("HTTP_FORWARDED" => "for=203.0.113.9"),
      remote_ip_headers: [:forwarded, :client_ip]
    )

    assert_equal "10.0.0.1", remote_ip(
      PROXIED.merge("HTTP_FORWARDED" => "for=unknown"),
      remote_ip_headers: [:forwarded]
    )

    assert_equal "10.1.2.3", remote_ip(
      PROXIED.merge("HTTP_FORWARDED" => "for=10.1.2.3"),
      remote_ip_headers: [:forwarded]
    )
  end

  test "spoofing check still fires when Forwarded and X-Forwarded-For name different clients" do
    skip "Rack 2 does not read Forwarded" if Rack.release < "3"

    error = assert_raises(ActionDispatch::RemoteIp::IpSpoofAttackError) do
      remote_ip(PROXIED.merge("HTTP_FORWARDED" => "for=203.0.113.9"))
    end
    assert_match(/HTTP_FORWARDED="for=203\.0\.113\.9"/, error.message)
  end

  test "spoofing check still fires for Client-Ip when Forwarded is ignored" do
    error = assert_raises(ActionDispatch::RemoteIp::IpSpoofAttackError) do
      remote_ip(
        PROXIED.merge("HTTP_CLIENT_IP" => "203.0.113.9", "HTTP_FORWARDED" => "for=unknown"),
        remote_ip_headers: X_FORWARDED_FOR_ONLY
      )
    end
    assert_match(/HTTP_CLIENT_IP="203\.0\.113\.9"/, error.message)
    assert_match(/HTTP_X_FORWARDED_FOR="198\.51\.100\.7"/, error.message)
  end

  test "agreeing Forwarded and X-Forwarded-For is the client" do
    assert_equal "198.51.100.7", remote_ip(
      PROXIED.merge("HTTP_FORWARDED" => "for=198.51.100.7")
    )
  end

  test "remote_ip_headers rejects an unknown header" do
    error = assert_raises(ArgumentError) do
      build_middleware(remote_ip_headers: [:x_forwarded_host])
    end
    assert_match(/Unknown remote IP header: :x_forwarded_host/, error.message)
  end

  test "remote_ip_headers rejects an empty list" do
    error = assert_raises(ArgumentError) do
      build_middleware(remote_ip_headers: [])
    end
    assert_match(/remote_ip_headers is empty/, error.message)
  end

  private
    def remote_ip(env, remote_ip_headers: nil, ip_spoofing_check: true)
      env = Rack::MockRequest.env_for("http://example.org/", env)
      build_middleware(remote_ip_headers: remote_ip_headers, ip_spoofing_check: ip_spoofing_check).call(env)
      ActionDispatch::Request.new(env).remote_ip
    end

    def dispatch(env, remote_ip_headers: nil, show_exceptions: :all)
      # Rails::Rack::Logger reads remote_ip while building the "Started" line.
      # ShowExceptions has to be outside that read, or the error never becomes
      # the application's 400 page.
      logger = lambda do |inner|
        ActionDispatch::Request.new(inner).remote_ip
        [200, { "content-type" => "text/plain" }, [ActionDispatch::Request.new(inner).remote_ip]]
      end
      exceptions_app = ActionDispatch::PublicExceptions.new("#{FIXTURE_LOAD_PATH}/public")
      app = build_middleware(
        ActionDispatch::ShowExceptions.new(logger, exceptions_app),
        remote_ip_headers: remote_ip_headers
      )

      env = Rack::MockRequest.env_for("http://example.org/", env)
      env["action_dispatch.show_exceptions"] = show_exceptions
      status, _headers, body = app.call(env)
      chunks = []
      body.each { |chunk| chunks << chunk }
      [status, chunks.join]
    ensure
      body.close if defined?(body) && body.respond_to?(:close)
    end

    def build_middleware(app = nil, remote_ip_headers: nil, ip_spoofing_check: true)
      app ||= lambda { |env| [200, { "content-type" => "text/plain" }, []] }
      ActionDispatch::RemoteIp.new(app, ip_spoofing_check, nil, remote_ip_headers: remote_ip_headers)
    end
end
