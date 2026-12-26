# frozen_string_literal: true

require "abstract_unit"
require "active_support/testing/ractors_assertions"

class BaseRequestTest < ActiveSupport::TestCase
  def setup
    @original_tld_length = ActionDispatch::Http::URL.tld_length
  end

  def teardown
    ActionDispatch::Http::URL.tld_length = @original_tld_length
  end

  def url_for(options = {})
    options = { host: "www.example.com" }.merge!(options)
    ActionDispatch::Http::URL.url_for(options)
  end

  class RactorTest < ActiveSupport::TestCase
    include ActiveSupport::Testing::Isolation
    include ActiveSupport::Testing::RactorsAssertions

    test "LOCALHOST is Ractor shareable" do
      assert_ractor_shareable ActionDispatch::Request::LOCALHOST
    end

    test "local? matches loopback addresses on a non-main Ractor" do
      local = on_ractor do
        ActionDispatch::Request.new("REMOTE_ADDR" => "127.0.0.1", "action_dispatch.remote_ip" => "::1").local?
      end

      assert local
    end
  end

  private
    def stub_request(env = {})
      ip_spoofing_check = env.key?(:ip_spoofing_check) ? env.delete(:ip_spoofing_check) : true
      ActionDispatch::Http::URL.tld_length = env.delete(:tld_length) if env.key?(:tld_length)

      uri = env["HTTPS"] == "on" ? "https://www.example.org" : "http://www.example.org"

      env = Rack::MockRequest.env_for(uri, env)
      @additional_trusted_proxy ||= nil
      trusted_proxies = ActionDispatch::RemoteIp::TRUSTED_PROXIES + [@additional_trusted_proxy]

      ip_app = Rack::Lint.new(
        ActionDispatch::RemoteIp.new(
          Rack::Lint.new(Proc.new { [200, {}, []] }),
          ip_spoofing_check,
          trusted_proxies,
        )
      )
      ip_app.call(env)

      ActionDispatch::Request.new(env)
    end
end

class RequestUrlFor < BaseRequestTest
  test "url_for class method" do
    e = assert_raise(ArgumentError) { url_for(host: nil) }
    assert_match(/Please provide the :host parameter/, e.message)

    assert_equal "/books", url_for(only_path: true, path: "/books")

    assert_equal "http://www.example.com",  url_for
    assert_equal "http://api.example.com",  url_for(subdomain: "api")
    assert_equal "http://example.com",      url_for(subdomain: false)
    assert_equal "http://www.ror.com",      url_for(domain: "ror.com")
    assert_equal "http://api.ror.co.uk",    url_for(host: "www.ror.co.uk", subdomain: "api", tld_length: 2)
    assert_equal "http://www.example.com:8080",   url_for(port: 8080)
    assert_equal "https://www.example.com",       url_for(protocol: "https")
    assert_equal "http://www.example.com/docs",   url_for(path: "/docs")
    assert_equal "http://www.example.com#signup", url_for(anchor: "signup")
    assert_equal "http://www.example.com/",       url_for(trailing_slash: true)
    assert_equal "http://dhh:supersecret@www.example.com", url_for(user: "dhh", password: "supersecret")
    assert_equal "http://www.example.com?search=books",    url_for(params: { search: "books" })
    assert_equal "http://www.example.com?params=",  url_for(params: "")
    assert_equal "http://www.example.com?params=1", url_for(params: 1)
  end

  test "url_for does not mutate the passed params hash" do
    params = { a: 1, b: nil }
    assert_equal "http://www.example.com?a=1", url_for(params: params)
    assert_equal({ a: 1, b: nil }, params)
  end

  test "url_for accepts a frozen params hash" do
    assert_equal "/x?a=1", url_for(only_path: true, path: "/x", params: { a: 1, b: nil }.freeze)
  end

  test "url_for keeps query params and anchor with a trailing slash and a blank path" do
    assert_equal "http://www.example.com/?search=books", url_for(trailing_slash: true, params: { search: "books" })
    assert_equal "http://www.example.com/#signup", url_for(trailing_slash: true, anchor: "signup")
    assert_equal "/?a=1", url_for(only_path: true, trailing_slash: true, path: "", params: { a: 1 })
  end
end

class RequestIP < BaseRequestTest
  test "remote ip" do
    request = stub_request "REMOTE_ADDR" => "1.2.3.4"
    assert_equal "1.2.3.4", request.remote_ip

    request = stub_request "REMOTE_ADDR" => "1.2.3.4,3.4.5.6"
    assert_equal "3.4.5.6", request.remote_ip

    request = stub_request "REMOTE_ADDR" => "1.2.3.4",
                           "HTTP_X_FORWARDED_FOR" => "3.4.5.6"
    assert_equal "3.4.5.6", request.remote_ip

    request = stub_request "REMOTE_ADDR" => "127.0.0.1",
                           "HTTP_X_FORWARDED_FOR" => "3.4.5.6"
    assert_equal "3.4.5.6", request.remote_ip

    request = stub_request "REMOTE_ADDR" => "127.0.0.1",
                           "HTTP_X_FORWARDED_FOR" => "172.31.4.4, 10.0.0.1"
    assert_equal "172.31.4.4", request.remote_ip

    request = stub_request "HTTP_X_FORWARDED_FOR" => "3.4.5.6,unknown"
    assert_equal "3.4.5.6", request.remote_ip

    request = stub_request "HTTP_X_FORWARDED_FOR" => "3.4.5.6,172.16.0.1"
    assert_equal "3.4.5.6", request.remote_ip

    request = stub_request "HTTP_X_FORWARDED_FOR" => "3.4.5.6,192.168.0.1"
    assert_equal "3.4.5.6", request.remote_ip

    request = stub_request "HTTP_X_FORWARDED_FOR" => "3.4.5.6,10.0.0.1"
    assert_equal "3.4.5.6", request.remote_ip

    request = stub_request "HTTP_X_FORWARDED_FOR" => "172.31.4.4, 10.0.0.1"
    assert_equal "172.31.4.4", request.remote_ip

    request = stub_request "HTTP_X_FORWARDED_FOR" => "3.4.5.6, 10.0.0.1, 10.0.0.1"
    assert_equal "3.4.5.6", request.remote_ip

    request = stub_request "HTTP_X_FORWARDED_FOR" => "3.4.5.6,127.0.0.1"
    assert_equal "3.4.5.6", request.remote_ip

    request = stub_request "HTTP_X_FORWARDED_FOR" => "3.4.5.6:1234,127.0.0.1"
    assert_equal "3.4.5.6", request.remote_ip

    request = stub_request "HTTP_X_FORWARDED_FOR" => "unknown,192.168.0.1"
    assert_equal "192.168.0.1", request.remote_ip

    request = stub_request "HTTP_X_FORWARDED_FOR" => "9.9.9.9, 3.4.5.6, 172.31.4.4, 10.0.0.1"
    assert_equal "3.4.5.6", request.remote_ip

    request = stub_request "HTTP_X_FORWARDED_FOR" => "not_ip_address"
    assert_nil request.remote_ip

    request = stub_request "REMOTE_ADDR" => "1.2.3.4"
    assert_equal "1.2.3.4", request.remote_ip
    request.remote_ip = "2.3.4.5"
    assert_equal "2.3.4.5", request.remote_ip
  end

  test "remote ip spoof detection" do
    request = stub_request "HTTP_X_FORWARDED_FOR" => "1.1.1.1",
                           "HTTP_CLIENT_IP"       => "2.2.2.2"
    e = assert_raise(ActionDispatch::RemoteIp::IpSpoofAttackError) {
      request.remote_ip
    }
    assert_match(/IP spoofing attack/, e.message)
    assert_match(/HTTP_X_FORWARDED_FOR="1\.1\.1\.1"/, e.message)
    assert_match(/HTTP_CLIENT_IP="2\.2\.2\.2"/, e.message)
  end

  test "remote ip spoof detection with both headers" do
    request = stub_request "HTTP_X_FORWARDED_FOR" => "1.1.1.1",
                           "HTTP_FORWARDED"       => "for=2.2.2.2, for=3.3.3.3",
                           "HTTP_CLIENT_IP"       => "127.0.0.1"
    e = assert_raise(ActionDispatch::RemoteIp::IpSpoofAttackError) {
      request.remote_ip
    }
    assert_match(/IP spoofing attack/, e.message)
    assert_match(/HTTP_X_FORWARDED_FOR="1\.1\.1\.1"/, e.message)
    assert_match(/HTTP_FORWARDED="for=2\.2\.2\.2, for=3\.3\.3\.3"/, e.message)
    assert_match(/HTTP_CLIENT_IP="127\.0\.0\.1"/, e.message)
  end

  test "remote ip spoof detection with conflicting Forwarded and X-Forwarded-For" do
    request = stub_request "HTTP_FORWARDED"       => "for=9.9.9.9",
                           "HTTP_X_FORWARDED_FOR" => "3.4.5.6"
    if Rack.release < "3"
      # Rack 2 does not read the `Forwarded` header.
      assert_equal "3.4.5.6", request.remote_ip
    else
      e = assert_raise(ActionDispatch::RemoteIp::IpSpoofAttackError) {
        request.remote_ip
      }
      assert_match(/IP spoofing attack/, e.message)
      assert_match(/HTTP_X_FORWARDED_FOR="3\.4\.5\.6"/, e.message)
      assert_match(/HTTP_FORWARDED="for=9\.9\.9\.9"/, e.message)
    end
  end

  test "remote ip spoof detection with the X-Forwarded-For client listed before a spoofed Forwarded address" do
    request = stub_request "HTTP_FORWARDED"       => "for=3.4.5.6, for=9.9.9.9",
                           "HTTP_X_FORWARDED_FOR" => "3.4.5.6"
    if Rack.release < "3"
      assert_equal "3.4.5.6", request.remote_ip
    else
      assert_raise(ActionDispatch::RemoteIp::IpSpoofAttackError) {
        request.remote_ip
      }
    end
  end

  test "remote ip spoof detection with conflicting Forwarded and X-Forwarded-For carrying a port" do
    request = stub_request "HTTP_FORWARDED"       => "for=9.9.9.9",
                           "HTTP_X_FORWARDED_FOR" => "3.4.5.6:1234"
    if Rack.release < "3"
      assert_equal "3.4.5.6", request.remote_ip
    else
      assert_raise(ActionDispatch::RemoteIp::IpSpoofAttackError) {
        request.remote_ip
      }
    end

    request = stub_request "HTTP_FORWARDED"       => "for=9.9.9.9",
                           "HTTP_X_FORWARDED_FOR" => "[2001:db8::1]:443"
    if Rack.release < "3"
      assert_equal "2001:db8::1", request.remote_ip
    else
      assert_raise(ActionDispatch::RemoteIp::IpSpoofAttackError) {
        request.remote_ip
      }
    end
  end

  test "remote ip spoof detection with the X-Forwarded-For client spelled differently in Forwarded" do
    request = stub_request "HTTP_FORWARDED"       => 'for="3.4.5.6/32"',
                           "HTTP_X_FORWARDED_FOR" => "3.4.5.6"
    if Rack.release < "3"
      assert_equal "3.4.5.6", request.remote_ip
    else
      assert_raise(ActionDispatch::RemoteIp::IpSpoofAttackError) {
        request.remote_ip
      }
    end

    request = stub_request "HTTP_FORWARDED"       => 'for="[2001:DB8::1]"',
                           "HTTP_X_FORWARDED_FOR" => "2001:db8::1"
    if Rack.release < "3"
      assert_equal "2001:db8::1", request.remote_ip
    else
      assert_raise(ActionDispatch::RemoteIp::IpSpoofAttackError) {
        request.remote_ip
      }
    end
  end

  test "remote ip spoof detection with conflicting Forwarded and X-Forwarded-For when Rack reads only Forwarded" do
    if Rack.release < "3"
      request = stub_request "HTTP_FORWARDED"       => "for=9.9.9.9",
                             "HTTP_X_FORWARDED_FOR" => "3.4.5.6"
      assert_equal "3.4.5.6", request.remote_ip
    else
      original_priority = Rack::Request.forwarded_priority
      begin
        Rack::Request.forwarded_priority = [:forwarded]
        request = stub_request "HTTP_FORWARDED"       => "for=9.9.9.9",
                               "HTTP_X_FORWARDED_FOR" => "3.4.5.6"
        assert_raise(ActionDispatch::RemoteIp::IpSpoofAttackError) {
          request.remote_ip
        }
      ensure
        Rack::Request.forwarded_priority = original_priority
      end
    end
  end

  test "remote ip spoof detection with unparseable Forwarded hiding X-Forwarded-For" do
    request = stub_request "HTTP_FORWARDED"       => "for=unknown",
                           "HTTP_X_FORWARDED_FOR" => "3.4.5.6"
    if Rack.release < "3"
      assert_equal "3.4.5.6", request.remote_ip
    else
      assert_raise(ActionDispatch::RemoteIp::IpSpoofAttackError) {
        request.remote_ip
      }
    end
  end

  test "remote ip with agreeing Forwarded and X-Forwarded-For" do
    request = stub_request "HTTP_FORWARDED"       => "for=3.4.5.6;proto=https",
                           "HTTP_X_FORWARDED_FOR" => "3.4.5.6"
    assert_equal "3.4.5.6", request.remote_ip

    # Ports are stripped.
    request = stub_request "HTTP_FORWARDED"       => 'for="3.4.5.6:5555"',
                           "HTTP_X_FORWARDED_FOR" => "3.4.5.6:1234"
    assert_equal "3.4.5.6", request.remote_ip

    # Square brackets are also stripped.
    request = stub_request "HTTP_FORWARDED"       => 'for="[2001:db8::1]"',
                           "HTTP_X_FORWARDED_FOR" => "2001:db8::1"
    assert_equal "2001:db8::1", request.remote_ip
  end

  test "remote ip with Forwarded and trusted-proxy-only X-Forwarded-For" do
    request = stub_request "HTTP_FORWARDED"       => "for=3.4.5.6",
                           "HTTP_X_FORWARDED_FOR" => "10.0.0.1",
                           "REMOTE_ADDR"          => "127.0.0.1"
    if Rack.release < "3"
      assert_equal "10.0.0.1", request.remote_ip
    else
      assert_equal "3.4.5.6", request.remote_ip
    end
  end

  test "remote ip with conflicting Forwarded and X-Forwarded-For and spoof detection disabled" do
    request = stub_request "HTTP_FORWARDED"       => "for=9.9.9.9",
                           "HTTP_X_FORWARDED_FOR" => "3.4.5.6",
                           :ip_spoofing_check     => false
    if Rack.release < "3"
      assert_equal "3.4.5.6", request.remote_ip
    else
      assert_equal "9.9.9.9", request.remote_ip
    end
  end

  test "remote ip with spoof detection disabled" do
    request = stub_request "HTTP_X_FORWARDED_FOR" => "1.1.1.1",
                           "HTTP_CLIENT_IP"       => "2.2.2.2",
                           :ip_spoofing_check => false
    assert_equal "1.1.1.1", request.remote_ip
  end

  test "remote ip spoof protection ignores private addresses" do
    request = stub_request "HTTP_X_FORWARDED_FOR" => "172.17.19.51",
                           "HTTP_CLIENT_IP"       => "172.17.19.51",
                           "REMOTE_ADDR"          => "1.1.1.1",
                           "HTTP_X_BLUECOAT_VIA"  => "de462e07a2db325e"
    assert_equal "1.1.1.1", request.remote_ip
  end

  test "remote ip v6" do
    request = stub_request "REMOTE_ADDR" => "2001:0db8:85a3:0000:0000:8a2e:0370:7334"
    assert_equal "2001:0db8:85a3:0000:0000:8a2e:0370:7334", request.remote_ip

    request = stub_request "REMOTE_ADDR" => "2001:0db8:85a3:0000:0000:8a2e:0370:7335,2001:0db8:85a3:0000:0000:8a2e:0370:7334"
    assert_equal "2001:0db8:85a3:0000:0000:8a2e:0370:7334", request.remote_ip

    request = stub_request "REMOTE_ADDR" => "2001:0db8:85a3:0000:0000:8a2e:0370:7334",
                           "HTTP_X_FORWARDED_FOR" => "2001:0db8:85a3:0000:0000:8a2e:0370:7335"
    assert_equal "2001:0db8:85a3:0000:0000:8a2e:0370:7335", request.remote_ip

    request = stub_request "REMOTE_ADDR" => "::1",
                           "HTTP_X_FORWARDED_FOR" => "2001:0db8:85a3:0000:0000:8a2e:0370:7335"
    assert_equal "2001:0db8:85a3:0000:0000:8a2e:0370:7335", request.remote_ip

    request = stub_request "HTTP_X_FORWARDED_FOR" => "2001:0db8:85a3:0000:0000:8a2e:0370:7335,unknown"
    assert_equal "2001:0db8:85a3:0000:0000:8a2e:0370:7335", request.remote_ip

    request = stub_request "HTTP_X_FORWARDED_FOR" => "[fe80:0000:0000:0000:0202:b3ff:fe1e:8329]:3000,unknown"
    assert_equal "fe80:0000:0000:0000:0202:b3ff:fe1e:8329", request.remote_ip

    request = stub_request "HTTP_X_FORWARDED_FOR" => "fe80:0000:0000:0000:0202:b3ff:fe1e:8329,::1"
    assert_equal "fe80:0000:0000:0000:0202:b3ff:fe1e:8329", request.remote_ip

    request = stub_request "HTTP_X_FORWARDED_FOR" => "2001:0db8:85a3:0000:0000:8a2e:0370:7335, ::1, ::1"
    assert_equal "2001:0db8:85a3:0000:0000:8a2e:0370:7335", request.remote_ip

    request = stub_request "HTTP_X_FORWARDED_FOR" => "unknown,::1"
    assert_equal "::1", request.remote_ip

    request = stub_request "HTTP_X_FORWARDED_FOR" => "2001:0db8:85a3:0000:0000:8a2e:0370:7334, 2001:0db8:85a3:0000:0000:8a2e:0370:7335, ::1, fc00::, fc01::, fdff"
    assert_equal "2001:0db8:85a3:0000:0000:8a2e:0370:7335", request.remote_ip

    request = stub_request "HTTP_X_FORWARDED_FOR" => "FE00::, FDFF::"
    assert_equal "FE00::", request.remote_ip

    request = stub_request "HTTP_X_FORWARDED_FOR" => "not_ip_address"
    assert_nil request.remote_ip
  end

  test "remote ip v6 spoof detection" do
    request = stub_request "HTTP_X_FORWARDED_FOR" => "2001:0db8:85a3:0000:0000:8a2e:0370:7335",
                           "HTTP_CLIENT_IP"       => "2001:0db8:85a3:0000:0000:8a2e:0370:7334"
    e = assert_raise(ActionDispatch::RemoteIp::IpSpoofAttackError) {
      request.remote_ip
    }
    assert_match(/IP spoofing attack/, e.message)
    assert_match(/HTTP_X_FORWARDED_FOR="2001:0db8:85a3:0000:0000:8a2e:0370:7335"/, e.message)
    assert_match(/HTTP_CLIENT_IP="2001:0db8:85a3:0000:0000:8a2e:0370:7334"/, e.message)
  end

  test "remote ip v6 spoof detection disabled" do
    request = stub_request "HTTP_X_FORWARDED_FOR" => "2001:0db8:85a3:0000:0000:8a2e:0370:7335",
                           "HTTP_CLIENT_IP"       => "2001:0db8:85a3:0000:0000:8a2e:0370:7334",
                           :ip_spoofing_check     => false
    assert_equal "2001:0db8:85a3:0000:0000:8a2e:0370:7335", request.remote_ip
  end

  test "remote ip with user specified trusted proxies String" do
    @additional_trusted_proxy = "67.205.106.73"

    request = stub_request "REMOTE_ADDR" => "3.4.5.6",
                           "HTTP_X_FORWARDED_FOR" => "67.205.106.73"
    assert_equal "3.4.5.6", request.remote_ip

    request = stub_request "REMOTE_ADDR" => "172.16.0.1,67.205.106.73",
                           "HTTP_X_FORWARDED_FOR" => "67.205.106.73"
    assert_equal "67.205.106.73", request.remote_ip

    request = stub_request "REMOTE_ADDR" => "67.205.106.73,3.4.5.6",
                           "HTTP_X_FORWARDED_FOR" => "67.205.106.73"
    assert_equal "3.4.5.6", request.remote_ip

    request = stub_request "HTTP_X_FORWARDED_FOR" => "67.205.106.73,unknown"
    assert_equal "67.205.106.73", request.remote_ip # change

    request = stub_request "HTTP_X_FORWARDED_FOR" => "9.9.9.9, 3.4.5.6, 10.0.0.1, 67.205.106.73"
    assert_equal "3.4.5.6", request.remote_ip
  end

  test "remote ip v6 with user specified trusted proxies String" do
    @additional_trusted_proxy = "fe80:0000:0000:0000:0202:b3ff:fe1e:8329"

    request = stub_request "REMOTE_ADDR" => "2001:0db8:85a3:0000:0000:8a2e:0370:7334",
                           "HTTP_X_FORWARDED_FOR" => "fe80:0000:0000:0000:0202:b3ff:fe1e:8329"
    assert_equal "2001:0db8:85a3:0000:0000:8a2e:0370:7334", request.remote_ip

    request = stub_request "REMOTE_ADDR" => "fe80:0000:0000:0000:0202:b3ff:fe1e:8329,2001:0db8:85a3:0000:0000:8a2e:0370:7334",
                           "HTTP_X_FORWARDED_FOR" => "fe80:0000:0000:0000:0202:b3ff:fe1e:8329"
    assert_equal "2001:0db8:85a3:0000:0000:8a2e:0370:7334", request.remote_ip

    request = stub_request "REMOTE_ADDR" => "fe80:0000:0000:0000:0202:b3ff:fe1e:8329,::1",
                           "HTTP_X_FORWARDED_FOR" => "fe80:0000:0000:0000:0202:b3ff:fe1e:8329"
    assert_equal "fe80:0000:0000:0000:0202:b3ff:fe1e:8329", request.remote_ip

    request = stub_request "HTTP_X_FORWARDED_FOR" => "unknown,fe80:0000:0000:0000:0202:b3ff:fe1e:8329"
    assert_equal "fe80:0000:0000:0000:0202:b3ff:fe1e:8329", request.remote_ip

    request = stub_request "HTTP_X_FORWARDED_FOR" => "fe80:0000:0000:0000:0202:b3ff:fe1e:8329,2001:0db8:85a3:0000:0000:8a2e:0370:7334"
    assert_equal "2001:0db8:85a3:0000:0000:8a2e:0370:7334", request.remote_ip
  end

  test "remote ip with user specified trusted proxies Regexp" do
    @additional_trusted_proxy = /^67\.205\.106\.73$/i

    request = stub_request "REMOTE_ADDR" => "67.205.106.73",
                           "HTTP_X_FORWARDED_FOR" => "3.4.5.6"
    assert_equal "3.4.5.6", request.remote_ip

    request = stub_request "HTTP_X_FORWARDED_FOR" => "10.0.0.1, 9.9.9.9, 3.4.5.6, 67.205.106.73"
    assert_equal "3.4.5.6", request.remote_ip
  end

  test "remote ip v6 with user specified trusted proxies Regexp" do
    @additional_trusted_proxy = /^fe80:0000:0000:0000:0202:b3ff:fe1e:8329$/i

    request = stub_request "REMOTE_ADDR" => "2001:0db8:85a3:0000:0000:8a2e:0370:7334",
                           "HTTP_X_FORWARDED_FOR" => "fe80:0000:0000:0000:0202:b3ff:fe1e:8329"
    assert_equal "2001:0db8:85a3:0000:0000:8a2e:0370:7334", request.remote_ip

    request = stub_request "HTTP_X_FORWARDED_FOR" => "2001:0db8:85a3:0000:0000:8a2e:0370:7334, fe80:0000:0000:0000:0202:b3ff:fe1e:8329"
    assert_equal "2001:0db8:85a3:0000:0000:8a2e:0370:7334", request.remote_ip
  end

  test "remote ip ignores addresses with a netmask" do
    # Client-Ip and REMOTE_ADDR, as X-Forwarded-For is parsed by Rack, which drops
    # addresses with a netmask in some versions.
    {
      "1.2.3.0/24" => "10.0.0.1",
      "1.2.3.4/32" => "1.2.3.4/32",
      "3.4.5.6/31" => "10.0.0.1",
      "10.0.0.0/8" => "10.0.0.1",
      "3.4.5.6, 1.2.3.0/24" => "3.4.5.6",
      "1.2.3.0/24, 3.4.5.6" => "3.4.5.6",
      "3.4.5.6/32, 10.0.0.2" => "3.4.5.6/32",
      "2001:db8::/32" => "10.0.0.1",
      "2001:db8::1/128" => "2001:db8::1/128",
      "fe80::1%eth0, 2001:db8::/32" => "fe80::1%eth0",
    }.each do |client_ip, remote_ip|
      request = stub_request "REMOTE_ADDR" => "10.0.0.1", "HTTP_CLIENT_IP" => client_ip
      assert_equal remote_ip, request.remote_ip, client_ip
    end

    {
      "2001:db8::1/128" => "2001:db8::1/128",
      "3.4.5.6, 2001:db8::/32" => "3.4.5.6",
      "2001:db8::2, 2001:db8::1/127" => "2001:db8::2",
    }.each do |remote_addr, remote_ip|
      request = stub_request "REMOTE_ADDR" => remote_addr
      assert_equal remote_ip, request.remote_ip, remote_addr
    end
    assert_nil stub_request("REMOTE_ADDR" => "2001:db8::/32").remote_ip
  end

  test "remote ip is the same when calculated again" do
    request = stub_request "REMOTE_ADDR" => "10.0.0.1", "HTTP_X_FORWARDED_FOR" => "3.4.5.6, 10.0.0.2"
    get_ip = ActionDispatch::RemoteIp::GetIp.new(request, true, ActionDispatch::RemoteIp::TRUSTED_PROXIES)

    assert_equal "3.4.5.6", get_ip.calculate_ip
    assert_equal "3.4.5.6", get_ip.calculate_ip
  end

  test "remote ip can be customized by overriding filter_proxies" do
    get_ip_class = Class.new(ActionDispatch::RemoteIp::GetIp) do
      private
        def filter_proxies(ips)
          super.drop(1)
        end
    end

    request = stub_request "REMOTE_ADDR" => "10.0.0.1", "HTTP_X_FORWARDED_FOR" => "1.2.3.4, 3.4.5.6"
    assert_equal "3.4.5.6", ActionDispatch::RemoteIp::GetIp.new(request, true, ActionDispatch::RemoteIp::TRUSTED_PROXIES).calculate_ip
    assert_equal "1.2.3.4", get_ip_class.new(request, true, ActionDispatch::RemoteIp::TRUSTED_PROXIES).calculate_ip
  end

  test "remote ip middleware not present still returns an IP" do
    request = stub_request("REMOTE_ADDR" => "127.0.0.1")
    assert_equal "127.0.0.1", request.remote_ip
  end
end

class RequestDomain < BaseRequestTest
  test "domains" do
    request = stub_request "HTTP_HOST" => "192.168.1.200"
    assert_nil request.domain

    request = stub_request "HTTP_HOST" => "foo.192.168.1.200"
    assert_nil request.domain

    request = stub_request "HTTP_HOST" => "192.168.1.200.com"
    assert_equal "200.com", request.domain

    request = stub_request "HTTP_HOST" => "www.rubyonrails.org"
    assert_equal "rubyonrails.org", request.domain

    request = stub_request "HTTP_HOST" => "www.rubyonrails.co.uk"
    assert_equal "rubyonrails.co.uk", request.domain(2)

    request = stub_request "HTTP_HOST" => "www.rubyonrails.co.uk", :tld_length => 2
    assert_equal "rubyonrails.co.uk", request.domain
  end

  test "subdomains" do
    request = stub_request "HTTP_HOST" => "foobar.foobar.com"
    assert_equal %w( foobar ), request.subdomains
    assert_equal "foobar", request.subdomain

    request = stub_request "HTTP_HOST" => "192.168.1.200"
    assert_equal [], request.subdomains
    assert_equal "", request.subdomain

    request = stub_request "HTTP_HOST" => "foo.192.168.1.200"
    assert_equal [], request.subdomains
    assert_equal "", request.subdomain

    request = stub_request "HTTP_HOST" => "192.168.1.200.com"
    assert_equal %w( 192 168 1 ), request.subdomains
    assert_equal "192.168.1", request.subdomain

    request = stub_request "HTTP_HOST" => ""
    assert_equal [], request.subdomains
    assert_equal "", request.subdomain

    request = stub_request "HTTP_HOST" => "www.rubyonrails.org"
    assert_equal %w( www ), request.subdomains
    assert_equal "www", request.subdomain

    request = stub_request "HTTP_HOST" => "www.rubyonrails.co.uk"
    assert_equal %w( www ), request.subdomains(2)
    assert_equal "www", request.subdomain(2)

    request = stub_request "HTTP_HOST" => "dev.www.rubyonrails.co.uk"
    assert_equal %w( dev www ), request.subdomains(2)
    assert_equal "dev.www", request.subdomain(2)

    request = stub_request "HTTP_HOST" => "dev.www.rubyonrails.co.uk", :tld_length => 2
    assert_equal %w( dev www ), request.subdomains
    assert_equal "dev.www", request.subdomain
  end
end

class RequestDomainExtractor < BaseRequestTest
  module CustomExtractor
    extend self

    def domain_from(_, _)
      "world"
    end

    def subdomains_from(_, _)
      ["hello"]
    end
  end

  setup { ActionDispatch::Http::URL.domain_extractor = CustomExtractor }

  teardown { ActionDispatch::Http::URL.domain_extractor = ActionDispatch::Http::URL::DomainExtractor }

  test "domain" do
    request = stub_request "HTTP_HOST" => "foobar.foobar.com"
    assert_equal "world", request.domain
  end

  test "subdomains" do
    request = stub_request "HTTP_HOST" => "foobar.foobar.com"
    assert_equal "hello", request.subdomain
  end
end

class RequestPort < BaseRequestTest
  test "standard_port" do
    request = stub_request
    assert_equal 80, request.standard_port

    request = stub_request "HTTPS" => "on"
    assert_equal 443, request.standard_port
  end

  test "standard_port?" do
    request = stub_request
    assert_not_predicate request, :ssl?
    assert_true request.standard_port?

    request = stub_request "HTTPS" => "on"
    assert_predicate request, :ssl?
    assert_true request.standard_port?

    request = stub_request "HTTP_HOST" => "www.example.org:8080"
    assert_not_predicate request, :ssl?
    assert_false request.standard_port?

    request = stub_request "HTTP_HOST" => "www.example.org:8443", "HTTPS" => "on"
    assert_predicate request, :ssl?
    assert_false request.standard_port?
  end

  test "optional port" do
    request = stub_request "HTTP_HOST" => "www.example.org:80"
    assert_nil request.optional_port

    request = stub_request "HTTP_HOST" => "www.example.org:8080"
    assert_equal 8080, request.optional_port
  end

  test "port string" do
    request = stub_request "HTTP_HOST" => "www.example.org:80"
    assert_equal "", request.port_string

    request = stub_request "HTTP_HOST" => "www.example.org:8080"
    assert_equal ":8080", request.port_string
  end

  test "server port" do
    request = stub_request "SERVER_PORT" => "8080"
    assert_equal 8080, request.server_port

    request = stub_request "SERVER_PORT" => "80"
    assert_equal 80, request.server_port

    request = stub_request "SERVER_PORT" => "0"
    assert_equal 0, request.server_port
  end
end

class RequestPath < BaseRequestTest
  test "full path" do
    request = stub_request "SCRIPT_NAME" => "", "PATH_INFO" => "/path/of/some/uri", "QUERY_STRING" => "mapped=1"
    assert_equal "/path/of/some/uri?mapped=1", request.fullpath
    assert_equal "/path/of/some/uri",          request.path_info

    request = stub_request "SCRIPT_NAME" => "", "PATH_INFO" => "/path/of/some/uri"
    assert_equal "/path/of/some/uri", request.fullpath
    assert_equal "/path/of/some/uri", request.path_info

    request = stub_request "SCRIPT_NAME" => "", "PATH_INFO" => "/"
    assert_equal "/", request.fullpath
    assert_equal "/", request.path_info

    request = stub_request "SCRIPT_NAME" => "", "PATH_INFO" => "/", "QUERY_STRING" => "m=b"
    assert_equal "/?m=b", request.fullpath
    assert_equal "/",     request.path_info

    request = stub_request "SCRIPT_NAME" => "/hieraki", "PATH_INFO" => "/"
    assert_equal "/hieraki/", request.fullpath
    assert_equal "/",         request.path_info

    request = stub_request "SCRIPT_NAME" => "/collaboration/hieraki", "PATH_INFO" => "/books/edit/2"
    assert_equal "/collaboration/hieraki/books/edit/2", request.fullpath
    assert_equal "/books/edit/2",                       request.path_info

    request = stub_request "SCRIPT_NAME" => "/path", "PATH_INFO" => "/of/some/uri", "QUERY_STRING" => "mapped=1"
    assert_equal "/path/of/some/uri?mapped=1", request.fullpath
    assert_equal "/of/some/uri",               request.path_info
  end

  test "original_fullpath returns ORIGINAL_FULLPATH" do
    request = stub_request("ORIGINAL_FULLPATH" => "/foo?bar")

    path = request.original_fullpath
    assert_equal "/foo?bar", path
  end

  test "original_url returns URL built using ORIGINAL_FULLPATH" do
    request = stub_request("ORIGINAL_FULLPATH" => "/foo?bar",
                           "HTTP_HOST"         => "example.org",
                           "rack.url_scheme"   => "http")

    url = request.original_url
    assert_equal "http://example.org/foo?bar", url
  end

  test "original_fullpath returns fullpath if ORIGINAL_FULLPATH is not present" do
    request = stub_request("PATH_INFO"    => "/foo",
                           "QUERY_STRING" => "bar")

    path = request.original_fullpath
    assert_equal "/foo?bar", path
  end
end

class RequestControllerClass < BaseRequestTest
  class WidgetsController < ActionController::Base; end
  class GadgetsController < ActionController::Base; end

  test "controller_class returns the controller named in the path parameters" do
    request = stub_request
    request.path_parameters = { controller: "request_controller_class/widgets", action: "index" }
    assert_equal WidgetsController, request.controller_class
  end

  test "controller_class follows changes to the path parameters" do
    request = stub_request
    request.path_parameters = { controller: "request_controller_class/widgets", action: "index" }
    assert_equal WidgetsController, request.controller_class

    request.path_parameters = { controller: "request_controller_class/gadgets", action: "index" }
    assert_equal GadgetsController, request.controller_class
  end

  test "controller_class raises MissingController when there is no controller in the path parameters" do
    request = stub_request
    error = assert_raises(ActionDispatch::MissingController) { request.controller_class }
    assert_match(/No :controller in path parameters/, error.message)
  end

  test "controller_class_for resolves a controller defined after a failed lookup" do
    request = stub_request
    assert_raises(ActionDispatch::MissingController) { request.controller_class_for("defined_later") }

    Object.const_set(:DefinedLaterController, Class.new(ActionController::Base))
    assert_equal DefinedLaterController, request.controller_class_for("defined_later")
    assert_equal DefinedLaterController, request.controller_class_for("defined_later")
  ensure
    Object.send(:remove_const, :DefinedLaterController) if Object.const_defined?(:DefinedLaterController)
  end

  test "controller_class_for resolves a redefined controller afresh" do
    request = stub_request
    Object.const_set(:RedefinedController, Class.new(ActionController::Base))
    first = request.controller_class_for("redefined")
    assert_equal RedefinedController, first

    Object.send(:remove_const, :RedefinedController)
    Object.const_set(:RedefinedController, Class.new(ActionController::Base))
    assert_equal RedefinedController, request.controller_class_for("redefined")
    assert_not_same first, request.controller_class_for("redefined")
  ensure
    Object.send(:remove_const, :RedefinedController) if Object.const_defined?(:RedefinedController)
  end

  test "controller_class raises MissingController when the controller does not exist" do
    request = stub_request
    request.path_parameters = { controller: "request_controller_class/nonexistent", action: "index" }
    assert_raises(ActionDispatch::MissingController) { request.controller_class }
  end
end

class RequestHost < BaseRequestTest
  test "host without specifying port" do
    request = stub_request "HTTP_HOST" => "rubyonrails.org"
    assert_equal "rubyonrails.org", request.host_with_port
  end

  test "host with default port" do
    request = stub_request "HTTP_HOST" => "rubyonrails.org:80"
    assert_equal "rubyonrails.org", request.host_with_port
  end

  test "host with non default port" do
    request = stub_request "HTTP_HOST" => "rubyonrails.org:81"
    assert_equal "rubyonrails.org:81", request.host_with_port
  end

  test "raw without specifying port" do
    request = stub_request "HTTP_HOST" => "rubyonrails.org"
    assert_equal "rubyonrails.org", request.raw_host_with_port
  end

  test "raw host with default port" do
    request = stub_request "HTTP_HOST" => "rubyonrails.org:80"
    assert_equal "rubyonrails.org:80", request.raw_host_with_port
  end

  test "raw host with non default port" do
    request = stub_request "HTTP_HOST" => "rubyonrails.org:81"
    assert_equal "rubyonrails.org:81", request.raw_host_with_port
  end

  test "proxy request" do
    request = stub_request "HTTP_HOST" => "glu.ttono.us:80"
    assert_equal "glu.ttono.us", request.host_with_port
  end

  test "host strips a trailing port and nothing else" do
    assert_equal "example.com", stub_request("HTTP_HOST" => "example.com").host
    assert_equal "example.com", stub_request("HTTP_HOST" => "example.com:8080").host
    assert_equal "[::1]", stub_request("HTTP_HOST" => "[::1]").host
    assert_equal "[::1]", stub_request("HTTP_HOST" => "[::1]:3000").host
    assert_equal "example.com", stub_request("HTTP_X_FORWARDED_HOST" => "example.com:8080", "HTTP_HOST" => "internal:3000").host
  end

  test "host is memoized per request" do
    request = stub_request("HTTP_HOST" => "example.com:8080")
    assert_same request.host, request.host
    assert_same request.raw_host_with_port, request.raw_host_with_port
  end

  test "http host" do
    request = stub_request "HTTP_HOST" => "rubyonrails.org:8080"
    assert_equal "rubyonrails.org", request.host
    assert_equal "rubyonrails.org:8080", request.host_with_port

    request = stub_request "HTTP_X_FORWARDED_HOST" => "www.firsthost.org, www.secondhost.org"
    assert_equal "www.secondhost.org", request.host

    request = stub_request "HTTP_X_FORWARDED_HOST" => "", "HTTP_HOST" => "rubyonrails.org"
    assert_equal "rubyonrails.org", request.host
  end

  test "http host with default port overrides server port" do
    request = stub_request "HTTP_HOST" => "rubyonrails.org"
    assert_equal "rubyonrails.org", request.host_with_port
  end

  test "ignores blank forwarded hosts" do
    [",", ",,", ", ,", " , , ", "\t,\t", "forwarded.example,  "].each do |forwarded_host|
      request = stub_request "HTTP_X_FORWARDED_HOST" => forwarded_host, "HTTP_HOST" => "rubyonrails.org:8080"

      assert_equal "rubyonrails.org:8080", request.raw_host_with_port
      assert_equal "rubyonrails.org", request.host
      assert_equal 8080, request.port
    end
  end

  test "host with port if http standard port is specified" do
    request = stub_request "HTTP_X_FORWARDED_HOST" => "glu.ttono.us:80"
    assert_equal "glu.ttono.us", request.host_with_port
  end

  test "host with port if https standard port is specified" do
    request = stub_request(
      "HTTP_X_FORWARDED_PROTO" => "https",
      "HTTP_X_FORWARDED_HOST" => "glu.ttono.us:443"
    )
    assert_equal "glu.ttono.us", request.host_with_port
  end

  test "host if ipv6 reference" do
    request = stub_request "HTTP_HOST" => "[2001:1234:5678:9abc:def0::dead:beef]"
    assert_equal "[2001:1234:5678:9abc:def0::dead:beef]", request.host
  end

  test "host if ipv6 reference with port" do
    request = stub_request "HTTP_HOST" => "[2001:1234:5678:9abc:def0::dead:beef]:8008"
    assert_equal "[2001:1234:5678:9abc:def0::dead:beef]", request.host
  end
end

class RequestCGI < BaseRequestTest
  test "CGI environment variables" do
    request = stub_request(
      "AUTH_TYPE" => "Basic",
      "GATEWAY_INTERFACE" => "CGI/1.1",
      "HTTP_ACCEPT" => "*/*",
      "HTTP_ACCEPT_CHARSET" => "UTF-8",
      "HTTP_ACCEPT_ENCODING" => "gzip, deflate",
      "HTTP_ACCEPT_LANGUAGE" => "en",
      "HTTP_CACHE_CONTROL" => "no-cache, max-age=0",
      "HTTP_FROM" => "googlebot",
      "HTTP_HOST" => "glu.ttono.us:8007",
      "HTTP_NEGOTIATE" => "trans",
      "HTTP_PRAGMA" => "no-cache",
      "HTTP_REFERER" => "http://www.google.com/search?q=glu.ttono.us",
      "HTTP_USER_AGENT" => "Mozilla/5.0 (Macintosh; U; PPC Mac OS X; en)",
      "PATH_INFO" => "/homepage/",
      "PATH_TRANSLATED" => "/home/kevinc/sites/typo/public/homepage/",
      "QUERY_STRING" => "",
      "REMOTE_ADDR" => "207.7.108.53",
      "REMOTE_HOST" => "google.com",
      "REMOTE_IDENT" => "kevin",
      "REMOTE_USER" => "kevin",
      "REQUEST_METHOD" => "GET",
      "SCRIPT_NAME" => "/dispatch.fcgi",
      "SERVER_NAME" => "glu.ttono.us",
      "SERVER_PORT" => "8007",
      "SERVER_PROTOCOL" => "HTTP/1.1",
      "SERVER_SOFTWARE" => "lighttpd/1.4.5",
    )

    assert_equal "Basic", request.auth_type
    assert_equal 0, request.content_length
    assert_nil request.content_mime_type
    assert_equal "CGI/1.1", request.gateway_interface
    assert_equal "*/*", request.accept
    assert_equal "UTF-8", request.accept_charset
    assert_equal "gzip, deflate", request.accept_encoding
    assert_equal "en", request.accept_language
    assert_equal "no-cache, max-age=0", request.cache_control
    assert_equal "googlebot", request.from
    assert_equal "glu.ttono.us", request.host
    assert_equal "trans", request.negotiate
    assert_equal "no-cache", request.pragma
    assert_equal "http://www.google.com/search?q=glu.ttono.us", request.referer
    assert_equal "Mozilla/5.0 (Macintosh; U; PPC Mac OS X; en)", request.user_agent
    assert_equal "/homepage/", request.path_info
    assert_equal "/home/kevinc/sites/typo/public/homepage/", request.path_translated
    assert_equal "", request.query_string
    assert_equal "207.7.108.53", request.remote_addr
    assert_equal "google.com", request.remote_host
    assert_equal "kevin", request.remote_ident
    assert_equal "kevin", request.remote_user
    assert_equal "GET", request.request_method
    assert_equal "/dispatch.fcgi", request.script_name
    assert_equal "glu.ttono.us", request.server_name
    assert_equal 8007, request.server_port
    assert_equal "HTTP/1.1", request.server_protocol
    assert_equal "lighttpd", request.server_software
  end

  test "each ENV_METHODS entry has a matching reader" do
    headers = ActionDispatch::Request::ENV_METHODS.index_with { |name| "value for #{name}" }
    request = ActionDispatch::Request.new(headers)

    headers.each do |name, value|
      reader = name.delete_prefix("HTTP_").downcase
      assert_equal value, request.public_send(reader), "#{reader} should read #{name}"
    end
  end
end

class LocalhostTest < BaseRequestTest
  test "IPs that match localhost" do
    request = stub_request("REMOTE_IP" => "127.1.1.1", "REMOTE_ADDR" => "127.1.1.1")
    assert_predicate request, :local?
  end
end

class RequestCookie < BaseRequestTest
  test "cookie syntax resilience" do
    request = stub_request("HTTP_COOKIE" => "_session_id=c84ace84796670c052c6ceb2451fb0f2; is_admin=yes")
    assert_equal "c84ace84796670c052c6ceb2451fb0f2", request.cookies["_session_id"], request.cookies.inspect
    assert_equal "yes", request.cookies["is_admin"], request.cookies.inspect
  end
end

class RequestParamsParsing < BaseRequestTest
  test "doesn't break when content type has charset" do
    request = stub_request(
      "REQUEST_METHOD" => "POST",
      "CONTENT_LENGTH" => "flamenco=love".length.to_s,
      "CONTENT_TYPE" => "application/x-www-form-urlencoded; charset=utf-8",
      :input => "flamenco=love"
    )

    assert_equal({ "flamenco" => "love" }, request.request_parameters)
  end

  test "doesn't interpret request uri as query string when missing" do
    request = stub_request("REQUEST_URI" => "foo")
    assert_equal({}, request.query_parameters)
  end

  # partially mimics https://github.com/rack/rack/blob/249dd785625f0cbe617d3144401de90ecf77025a/test/spec_multipart.rb#L114
  test "request_parameters raises BadRequest when content length lower than actual data length for a multipart request" do
    request = stub_request(
      "CONTENT_TYPE" => "multipart/form-data; boundary=AaB03x",
      "CONTENT_LENGTH" => "9", # lower than data length
      "REQUEST_METHOD" => "POST",
      :input => "0123456789"
    )

    err = assert_raises(ActionController::BadRequest) do
      request.request_parameters
    end

    # original error message is Rack::Multipart::EmptyContentError for rack > 3 otherwise EOFError
    assert_match "Invalid request parameters:", err.message
  end

  # Rack::BadRequest was introduced in Rack 3.1
  if defined?(Rack::BadRequest)
    test "request_parameters raises BadRequest when the multipart boundary is too long" do
      boundary = "A" * 71
      input = "--#{boundary}\r\ncontent-disposition: form-data; name=\"foo\"\r\n\r\nbar\r\n--#{boundary}--\r\n"
      request = stub_request(
        "CONTENT_TYPE" => "multipart/form-data; boundary=#{boundary}",
        "CONTENT_LENGTH" => input.bytesize.to_s,
        "REQUEST_METHOD" => "PUT",
        :input => input
      )

      err = assert_raises(ActionController::BadRequest) do
        request.request_parameters
      end

      assert_match "Invalid request parameters: multipart boundary size too large", err.message
    end

    test "request_parameters raises BadRequest when the multipart file limit is exceeded" do
      parts = (Rack::Utils.multipart_file_limit + 1).times.map do |i|
        "--AaB03x\r\ncontent-disposition: form-data; name=\"f#{i}\"; filename=\"f#{i}\"\r\ncontent-type: text/plain\r\n\r\nx\r\n"
      end
      input = parts.join + "--AaB03x--\r\n"
      request = stub_request(
        "CONTENT_TYPE" => "multipart/form-data; boundary=AaB03x",
        "CONTENT_LENGTH" => input.bytesize.to_s,
        "REQUEST_METHOD" => "POST",
        :input => input
      )

      assert_raises(ActionController::BadRequest) do
        request.request_parameters
      end
    end
  end

  test "request_parameters raises BadRequest when content length is higher than actual data length" do
    request = stub_request(
      "CONTENT_TYPE" => "multipart/form-data; boundary=AaB03x",
      "CONTENT_LENGTH" => "11", # higher than data length
      "REQUEST_METHOD" => "POST",
      :input => "0123456789"
    )

    err = assert_raises(ActionController::BadRequest) do
      request.request_parameters
    end

    assert_equal "Invalid request parameters: bad content body", err.message
  end
end

if Rack.release < "3"
  class RequestRewind < BaseRequestTest
    test "body should be rewound" do
      data = "rewind"
      env = {
        :input => data,
        "CONTENT_LENGTH" => data.length.to_s,
        "CONTENT_TYPE" => "application/x-www-form-urlencoded; charset=utf-8"
      }

      # Read the request body by parsing params.
      request = stub_request(env)
      request.request_parameters

      # Should have rewound the body.
      assert_equal "rewind", request.body.read
    end

    test "raw_post rewinds rack.input if RAW_POST_DATA is nil" do
      request = stub_request(
        :input => "raw",
        "CONTENT_LENGTH" => "3"
      )
      assert_equal "raw", request.raw_post
      assert_equal "raw", request.env["rack.input"].read
    end
  end
end

class RequestProtocol < BaseRequestTest
  test "server software" do
    assert_equal "lighttpd", stub_request("SERVER_SOFTWARE" => "lighttpd/1.4.5").server_software
    assert_equal "apache", stub_request("SERVER_SOFTWARE" => "Apache3.422").server_software
  end

  test "xml http request" do
    request = stub_request

    assert_false request.xml_http_request?
    assert_not_predicate request, :xhr?

    request = stub_request "HTTP_X_REQUESTED_WITH" => "DefinitelyNotAjax1.0"
    assert_false request.xml_http_request?
    assert_not_predicate request, :xhr?

    request = stub_request "HTTP_X_REQUESTED_WITH" => "XMLHttpRequest"
    assert_true request.xml_http_request?
    assert_predicate request, :xhr?
  end

  test "reports ssl" do
    assert_not_predicate stub_request, :ssl?
    assert_predicate stub_request("HTTPS" => "on"), :ssl?
  end

  test "reports ssl when proxied via lighttpd" do
    assert_predicate stub_request("HTTP_X_FORWARDED_PROTO" => "https"), :ssl?
  end

  test "scheme returns https when proxied" do
    request = stub_request "rack.url_scheme" => "http"
    assert_not_predicate request, :ssl?
    assert_equal "http", request.scheme

    request = stub_request(
      "rack.url_scheme" => "http",
      "HTTP_X_FORWARDED_PROTO" => "https"
    )
    assert_predicate request, :ssl?
    assert_equal "https", request.scheme
  end
end

class RequestMethod < BaseRequestTest
  test "method returns environment's request method when it has not been
    overridden by middleware".squish do
    ActionDispatch::Request::HTTP_METHODS.each do |method|
      request = stub_request("REQUEST_METHOD" => method)

      assert_equal method, request.method
      assert_equal method.underscore.to_sym, request.method_symbol
    end
  end

  test "allow request method hacking" do
    request = stub_request("REQUEST_METHOD" => "POST")

    assert_equal "POST", request.request_method
    assert_equal "POST", request.env["REQUEST_METHOD"]

    request.request_method = "GET"

    assert_equal "GET", request.request_method
    assert_equal "GET", request.env["REQUEST_METHOD"]
    assert_predicate request, :get?
  end

  test "invalid http method raises exception" do
    assert_raise(ActionController::UnknownHttpMethod) do
      stub_request("REQUEST_METHOD" => "RANDOM_METHOD").request_method
    end
  end

  test "method returns original value of environment request method on POST" do
    request = stub_request("rack.methodoverride.original_method" => "POST")
    assert_equal "POST", request.method
  end

  test "method raises exception on invalid HTTP method" do
    assert_raise(ActionController::UnknownHttpMethod) do
      stub_request("rack.methodoverride.original_method" => "_RANDOM_METHOD").method
    end

    assert_raise(ActionController::UnknownHttpMethod) do
      stub_request("REQUEST_METHOD" => "_RANDOM_METHOD").method
    end
  end

  test "exception on invalid HTTP method unaffected by I18n settings" do
    old_locales = I18n.available_locales
    old_enforce = I18n.config.enforce_available_locales

    begin
      I18n.available_locales = [:nl]
      I18n.config.enforce_available_locales = true
      assert_raise(ActionController::UnknownHttpMethod) do
        stub_request("REQUEST_METHOD" => "_RANDOM_METHOD").method
      end
    ensure
      I18n.available_locales = old_locales
      I18n.config.enforce_available_locales = old_enforce
    end
  end

  test "post masquerading as patch" do
    request = stub_request(
      "REQUEST_METHOD" => "PATCH",
      "rack.methodoverride.original_method" => "POST"
    )

    assert_equal "POST", request.method
    assert_equal "PATCH",  request.request_method
    assert_predicate request, :patch?
  end

  test "post masquerading as put" do
    request = stub_request(
      "REQUEST_METHOD" => "PUT",
      "rack.methodoverride.original_method" => "POST"
    )
    assert_equal "POST", request.method
    assert_equal "PUT",  request.request_method
    assert_predicate request, :put?
  end

  test "post uneffected by local inflections" do
    existing_acronyms = ActiveSupport::Inflector.inflections.acronyms.dup
    begin
      ActiveSupport::Inflector.inflections do |inflect|
        inflect.acronym "POS"
      end
      assert_equal "pos_t", "POST".underscore
      request = stub_request "REQUEST_METHOD" => "POST"
      assert_equal :post, ActionDispatch::Request::HTTP_METHOD_LOOKUP["POST"]
      assert_equal :post, request.method_symbol
      assert_predicate request, :post?
    ensure
      # Reset original acronym set
      ActiveSupport::Inflector.inflections do |inflect|
        inflect.instance_variable_set :@acronyms, existing_acronyms
        inflect.send(:define_acronym_regex_patterns)
      end
    end
  end

  test "delegates to Object#method if an argument is passed" do
    request = stub_request

    assert_nothing_raised do
      request.method(:POST)
    end
  end

  test "QUERY method is recognized" do
    request = stub_request("REQUEST_METHOD" => "QUERY")

    assert_equal "QUERY", request.request_method
    assert_equal :query, request.request_method_symbol
    assert_true request.query?
    assert_not_predicate request, :get?
    assert_not_predicate request, :post?
  end

  test "query? returns false when the request is not a QUERY" do
    request = stub_request("REQUEST_METHOD" => "GET")

    assert_false request.query?
  end

  test "post masquerading as query" do
    request = stub_request(
      "REQUEST_METHOD" => "QUERY",
      "rack.methodoverride.original_method" => "POST"
    )

    assert_equal "POST", request.method
    assert_equal :post, request.method_symbol
    assert_equal "QUERY", request.request_method
    assert_true request.query?
  end
end

class RequestSafety < BaseRequestTest
  %w[GET HEAD QUERY OPTIONS TRACE].each do |method|
    test "#{method} is a safe method" do
      request = stub_request("REQUEST_METHOD" => method)
      assert_true request.safe_method?
      assert_false request.unsafe_method?
    end
  end

  %w[POST PUT PATCH DELETE].each do |method|
    test "#{method} is an unsafe method" do
      request = stub_request("REQUEST_METHOD" => method)
      assert_false request.safe_method?
      assert_true request.unsafe_method?
    end
  end
end

class RequestFormat < BaseRequestTest
  test "xml format" do
    request = stub_request "QUERY_STRING" => "format=xml"

    assert_equal Mime[:xml], request.format
  end

  test "xhtml format" do
    request = stub_request "QUERY_STRING" => "format=xhtml"

    assert_equal Mime[:html], request.format
  end

  test "txt format" do
    request = stub_request "QUERY_STRING" => "format=txt"

    assert_equal Mime[:text], request.format
  end

  test "XMLHttpRequest" do
    request = stub_request(
      "HTTP_X_REQUESTED_WITH" => "XMLHttpRequest",
      "HTTP_ACCEPT" => [Mime[:js], Mime[:html], Mime[:xml], "text/xml", "*/*"].join(","),
      "QUERY_STRING" => ""
    )

    assert_predicate request, :xhr?
    assert_equal Mime[:js], request.format
  end

  test "can override format with parameter negative" do
    request = stub_request("QUERY_STRING" => "format=txt")

    assert_not_predicate request.format, :xml?
  end

  test "can override format with parameter positive" do
    request = stub_request("QUERY_STRING" => "format=xml")

    assert_predicate request.format, :xml?
  end

  test "formats text/html with accept header" do
    request = stub_request "HTTP_ACCEPT" => "text/html"
    assert_equal [Mime[:html]], request.formats
  end

  test "formats blank with accept header" do
    request = stub_request "HTTP_ACCEPT" => ""
    assert_equal [Mime[:html]], request.formats
  end

  test "formats XMLHttpRequest with accept header" do
    request = stub_request "HTTP_X_REQUESTED_WITH" => "XMLHttpRequest"
    assert_equal [Mime[:js]], request.formats
  end

  test "formats application/xml with accept header" do
    request = stub_request("CONTENT_TYPE" => "application/xml; charset=UTF-8",
                           "HTTP_X_REQUESTED_WITH" => "XMLHttpRequest")
    assert_equal [Mime[:xml]], request.formats
  end

  test "formats format:text with accept header" do
    request = stub_request("QUERY_STRING" => "format=txt")

    assert_equal [Mime[:text]], request.formats
  end

  test "formats format:unknown with accept header" do
    request = stub_request("QUERY_STRING" => "format=unknown")

    assert_instance_of Mime::NullType, request.format
  end

  test "format is not nil with unknown format" do
    request = stub_request("QUERY_STRING" => "format=hello")

    assert_true request.format.nil?
    assert_false request.format.html?
    assert_not_predicate request.format, :xml?
    assert_not_predicate request.format, :json?
  end

  test "format does not throw exceptions when malformed GET parameters" do
    request = stub_request("QUERY_STRING" => "x[y]=1&x[y][][w]=2")
    assert request.formats
    assert_true request.format.html?
  end

  test "format does not throw exceptions when invalid POST parameters" do
    body = "{record:{content:127.0.0.1}}"

    request = stub_request(
      "REQUEST_METHOD" => "POST",
      "CONTENT_LENGTH" => body.length.to_s,
      "CONTENT_TYPE" => "application/json",
      :input => body,
      "action_dispatch.logger" => Logger.new(output = StringIO.new)
    )
    assert request.formats
    assert_true request.format.html?

    output.rewind && (err = output.read)
    assert_match(/Error occurred while parsing request parameters/, err)
  end

  test "formats with xhr request" do
    request = stub_request "HTTP_X_REQUESTED_WITH" => "XMLHttpRequest",
                           "QUERY_STRING" => ""

    assert_equal [Mime[:js]], request.formats
  end

  test "ignore_accept_header" do
    old_ignore_accept_header = ActionDispatch::Request.ignore_accept_header
    ActionDispatch::Request.ignore_accept_header = true

    begin
      request = stub_request "HTTP_ACCEPT" => "application/xml",
                             "QUERY_STRING" => ""

      assert_equal [ Mime[:html] ], request.formats

      request = stub_request "HTTP_ACCEPT" => "koz-asked/something-wild",
                             "QUERY_STRING" => ""

      assert_equal [ Mime[:html] ], request.formats

      request = stub_request "HTTP_ACCEPT" => "*/*;q=0.1",
                             "QUERY_STRING" => ""

      assert_equal [ Mime[:html] ], request.formats

      request = stub_request "HTTP_ACCEPT" => "application/jxw",
                             "QUERY_STRING" => ""

      assert_equal [ Mime[:html] ], request.formats

      request = stub_request "HTTP_ACCEPT" => "application/xml",
                             "HTTP_X_REQUESTED_WITH" => "XMLHttpRequest",
                             "QUERY_STRING" => ""

      assert_equal [ Mime[:js] ], request.formats

      request = stub_request "HTTP_ACCEPT" => "application/xml",
                             "HTTP_X_REQUESTED_WITH" => "XMLHttpRequest",
                             "QUERY_STRING" => "format=json"

      assert_equal [ Mime[:json] ], request.formats
    ensure
      ActionDispatch::Request.ignore_accept_header = old_ignore_accept_header
    end
  end

  test "format taken from the path extension" do
    request = stub_request "PATH_INFO" => "/foo.xml", "QUERY_STRING" => ""

    assert_equal [Mime[:xml]], request.formats

    request = stub_request "PATH_INFO" => "/foo.123", "QUERY_STRING" => ""

    assert_equal [Mime[:html]], request.formats
  end

  test "formats from accept headers have higher precedence than path extension" do
    request = stub_request "HTTP_ACCEPT" => "application/json",
                           "PATH_INFO" => "/foo.xml",
                           "QUERY_STRING" => ""

    assert_equal [Mime[:json]], request.formats
  end
end

class RequestAccepts < BaseRequestTest
  test "accepts returns the MIME types in the Accept header in order of preference" do
    request = stub_request "HTTP_ACCEPT" => "text/html;q=0.5, application/json"

    assert_equal [Mime[:json], Mime[:html]], request.accepts
  end

  test "accepts falls back to the content type without an Accept header" do
    request = stub_request "CONTENT_TYPE" => "application/json"

    assert_equal [Mime[:json]], request.accepts
  end

  test "accepts falls back to the content type with a blank Accept header" do
    request = stub_request "HTTP_ACCEPT" => "", "CONTENT_TYPE" => "application/json"

    assert_equal [Mime[:json]], request.accepts
  end

  test "accepts is empty without an Accept header or a content type" do
    assert_equal [], stub_request.accepts
  end
end

class RequestMimeType < BaseRequestTest
  test "content type" do
    request = stub_request("CONTENT_TYPE" => "text/html")

    assert_equal(Mime[:html], request.content_mime_type)
    assert_equal("text/html", request.media_type)
    assert_nil(request.content_charset)
    assert_equal({}, request.media_type_params)
    assert_equal("text/html", request.content_type)
  end

  test "no content type" do
    request = stub_request

    assert_nil(request.content_mime_type)
    assert_nil(request.media_type)
    assert_nil(request.content_charset)
    assert_equal({}, request.media_type_params)
    assert_nil(request.content_type)
  end

  test "content type is XML" do
    request = stub_request("CONTENT_TYPE" => "application/xml")

    assert_equal(Mime[:xml], request.content_mime_type)
    assert_equal("application/xml", request.media_type)
    assert_nil(request.content_charset)
    assert_equal({}, request.media_type_params)
    assert_equal("application/xml", request.content_type)
  end

  test "content type with charset" do
    request = stub_request("CONTENT_TYPE" => "application/xml; charset=UTF-8")

    assert_equal(Mime[:xml], request.content_mime_type)
    assert_equal("application/xml", request.media_type)
    assert_equal("UTF-8", request.content_charset)
    assert_equal({ "charset" => "UTF-8" }, request.media_type_params)
    assert_equal("application/xml; charset=UTF-8", request.content_type)
  end

  test "uppercase content type" do
    request = stub_request("CONTENT_TYPE" => "APPLICATION/JSON; charset=utf-8")

    assert_equal(Mime[:json], request.content_mime_type)
  end

  test "bare uppercase content type" do
    request = stub_request("CONTENT_TYPE" => "APPLICATION/JSON")

    assert_equal(Mime[:json], request.content_mime_type)
  end

  test "content type with surrounding whitespace" do
    request = stub_request("CONTENT_TYPE" => " application/json ; charset=utf-8")

    assert_equal(Mime[:json], request.content_mime_type)
  end

  test "content type with a comma" do
    request = stub_request("CONTENT_TYPE" => "text/html, application/json")

    assert_equal(Mime[:html], request.content_mime_type)
  end

  test "user agent" do
    assert_equal "TestAgent", stub_request("HTTP_USER_AGENT" => "TestAgent").user_agent
  end

  test "negotiate_mime" do
    request = stub_request(
      "HTTP_ACCEPT" => "text/html",
      "HTTP_X_REQUESTED_WITH" => "XMLHttpRequest"
    )

    assert_nil request.negotiate_mime([Mime[:xml], Mime[:json]])
    assert_equal Mime[:html], request.negotiate_mime([Mime[:xml], Mime[:html]])
    assert_equal Mime[:html], request.negotiate_mime([Mime[:xml], Mime::ALL])
  end

  test "negotiate_mime with content_type" do
    request = stub_request(
      "CONTENT_TYPE" => "application/xml; charset=UTF-8",
      "HTTP_X_REQUESTED_WITH" => "XMLHttpRequest"
    )

    assert_equal Mime[:xml], request.negotiate_mime([Mime[:xml], Mime[:csv]])
  end
end

class RequestParameters < BaseRequestTest
  test "parameters" do
    request = stub_request "CONTENT_TYPE" => "application/json",
                           "CONTENT_LENGTH" => "9",
                           "RAW_POST_DATA" => '{"foo":1}',
                           "QUERY_STRING" => "bar=2"

    assert_equal({ "foo" => 1, "bar" => "2" }, request.parameters)
    assert_equal({ "foo" => 1 }, request.request_parameters)
    assert_equal({ "bar" => "2" }, request.query_parameters)
  end

  test "parameters not accessible after rack parse error" do
    request = stub_request("QUERY_STRING" => "x[y]=1&x[y][][w]=2")

    2.times do
      assert_raises(ActionController::BadRequest) do
        # rack will raise a Rack::Utils::ParameterTypeError when parsing this query string
        request.parameters
      end
    end
  end

  test "path parameters with invalid UTF8 encoding" do
    request = stub_request

    err = assert_raises(ActionController::BadRequest) do
      request.path_parameters = { foo: "\xBE" }
    end

    assert_predicate err.message, :valid_encoding?
    assert_equal "Invalid path parameters: Invalid encoding for parameter: �", err.message
  end

  test "path parameters don't re-encode frozen strings" do
    request = stub_request

    ActionDispatch::Http::Utils::CustomParamEncoder.stub(:action_encoding_template, Hash.new { Encoding::BINARY }) do
      request.path_parameters = { foo: "frozen", bar: +"mutable", controller: "test_controller" }
      assert_equal Encoding::BINARY, request.params[:bar].encoding
      assert_equal Encoding::UTF_8, request.params[:foo].encoding
    end
  end

  test "parameters containing an invalid UTF8 character" do
    request = stub_request("QUERY_STRING" => "foo=%81E")
    assert_raises(ActionController::BadRequest) { request.parameters }
  end

  test "parameters key containing an invalid UTF8 character" do
    request = stub_request("QUERY_STRING" => "foo%81E=bar")

    err = assert_raises(ActionController::BadRequest) { request.parameters }

    assert_predicate err.message, :valid_encoding?
    assert_equal "Invalid query parameters: Invalid encoding for parameter: foo�E", err.message
  end

  test "parameters containing a deeply nested invalid UTF8 character" do
    request = stub_request("QUERY_STRING" => "foo[bar]=%81E")
    assert_raises(ActionController::BadRequest) { request.parameters }
  end

  test "POST parameters containing invalid UTF8 character" do
    data = "foo=%81E"
    request = stub_request(
      "REQUEST_METHOD" => "POST",
      "CONTENT_LENGTH" => data.length.to_s,
      "CONTENT_TYPE" => "application/x-www-form-urlencoded; charset=utf-8",
      :input => data
    )

    err = assert_raises(ActionController::BadRequest) { request.parameters }

    assert_predicate err.message, :valid_encoding?
    assert_equal "Invalid request parameters: Invalid encoding for parameter: �E", err.message
  end

  test "JSON parameters key containing an invalid UTF8 character" do
    data = +"{\"foo\x81E\":\"bar\"}"
    request = stub_request(
      "REQUEST_METHOD" => "POST",
      "CONTENT_LENGTH" => data.bytesize.to_s,
      "CONTENT_TYPE" => "application/json",
      :input => data
    )

    err = assert_raises(ActionController::BadRequest) { request.parameters }

    assert_predicate err.message, :valid_encoding?
    assert_equal "Invalid request parameters: Invalid encoding for parameter: foo�E", err.message
  end

  test "JSON parameters containing a deeply nested key with an invalid UTF8 character" do
    data = +"{\"foo\":[{\"bar\":{\"\x81E\":1}}]}"
    request = stub_request(
      "REQUEST_METHOD" => "POST",
      "CONTENT_LENGTH" => data.bytesize.to_s,
      "CONTENT_TYPE" => "application/json",
      :input => data
    )

    assert_raises(ActionController::BadRequest) { request.parameters }
  end

  test "query parameters specified as ASCII_8BIT encoded do not raise InvalidParameterError" do
    request = stub_request("QUERY_STRING" => "foo=%81E")

    ActionDispatch::Http::Utils::CustomParamEncoder.stub(:action_encoding_template, { "foo" => Encoding::ASCII_8BIT }) do
      assert_nothing_raised do
        request.parameters
      end
    end
  end

  test "POST parameters specified as ASCII_8BIT encoded do not raise InvalidParameterError" do
    data = "foo=%81E"
    request = stub_request(
      "REQUEST_METHOD" => "POST",
      "CONTENT_LENGTH" => data.length.to_s,
      "CONTENT_TYPE" => "application/x-www-form-urlencoded; charset=utf-8",
      :input => data
    )

    ActionDispatch::Http::Utils::CustomParamEncoder.stub(:action_encoding_template, { "foo" => Encoding::ASCII_8BIT }) do
      assert_nothing_raised do
        request.parameters
      end
    end
  end

  test "parameters not accessible after rack parse error 1" do
    request = stub_request(
      "REQUEST_METHOD" => "POST",
      "CONTENT_LENGTH" => "a%=".length.to_s,
      "CONTENT_TYPE" => "application/x-www-form-urlencoded; charset=utf-8",
      :input => "a%="
    )

    assert_raises(ActionController::BadRequest) do
      # rack will raise a Rack::Utils::ParameterTypeError when parsing this query string
      request.parameters
    end
  end

  test "we have access to the original exception" do
    request = stub_request("QUERY_STRING" => "x[y]=1&x[y][][w]=2")

    e = assert_raises(ActionController::BadRequest) do
      # rack will raise a Rack::Utils::ParameterTypeError when parsing this query string
      request.parameters
    end

    assert_not_nil e.cause
    assert_equal e.cause.backtrace, e.backtrace
  end

  test "reading content_length preserves form parameters on a non-rewindable input" do
    input = StringIO.new("name=David")
    input.singleton_class.undef_method(:rewind)
    env = { "REQUEST_METHOD" => "POST", "CONTENT_TYPE" => "application/x-www-form-urlencoded", "rack.input" => input }

    assert_equal input.size, ActionDispatch::Request.new(env).content_length
    assert_equal({ "name" => "David" }, ActionDispatch::Request.new(env).request_parameters)
  end

  test "reading raw_post preserves multipart parameters on a non-rewindable input" do
    data = "--abc\r\nContent-Disposition: form-data; name=\"name\"\r\n\r\nDavid\r\n--abc--\r\n"
    input = StringIO.new(data)
    def input.rewind; true; end
    env = { "REQUEST_METHOD" => "POST", "CONTENT_TYPE" => "multipart/form-data; boundary=abc", "rack.input" => input }

    assert_equal data, ActionDispatch::Request.new(env).raw_post
    assert_equal({ "name" => "David" }, ActionDispatch::Request.new(env).request_parameters)
  end

  test "reading raw_post does not make Rack parse a form again" do
    data = "--abc\r\nContent-Disposition: form-data; name=\"file\"; filename=\"a.txt\"\r\n\r\nDavid\r\n--abc--\r\n"
    env = { "REQUEST_METHOD" => "POST", "CONTENT_TYPE" => "multipart/form-data; boundary=abc", "rack.input" => StringIO.new(data) }
    method_override = Rack::MethodOverride.new(->(_) { [200, {}, []] })
    method_override.call(env)
    form = env["rack.request.form_hash"]

    assert_equal data, ActionDispatch::Request.new(env).raw_post
    method_override.call(env)
    assert_same form, env["rack.request.form_hash"]
  end

  test "the connection of an upgrade request is not read as its body" do
    input = StringIO.new
    def input.read(length = nil) = length == 0 ? "" : raise("would block")
    env = { "REQUEST_METHOD" => "GET", "CONTENT_TYPE" => "application/json", "rack.protocol" => ["h2c"], "rack.input" => input }

    [env, env.merge("HTTP_TRANSFER_ENCODING" => "chunked")].each do |upgrade_env|
      request = ActionDispatch::Request.new(upgrade_env)

      assert_equal 0, request.content_length
      assert_empty request.request_parameters
      assert_equal "", request.raw_post
    end
  end

  test "an empty body skips an invalid content type" do
    env = { "CONTENT_TYPE" => "", "rack.input" => StringIO.new }

    assert_empty ActionDispatch::Request.new(env.merge("CONTENT_LENGTH" => "0")).request_parameters
    assert_empty ActionDispatch::Request.new(env.merge("HTTP_TRANSFER_ENCODING" => "chunked")).request_parameters
    assert_empty ActionDispatch::Request.new(env).request_parameters
  end

  test "an empty JSON body of unknown length is not parsed" do
    request = ActionDispatch::Request.new("CONTENT_TYPE" => "application/json", "rack.input" => StringIO.new)

    assert_empty request.request_parameters
  end

  test "an invalid content type still raises for a declared or transfer-encoded body" do
    env = { "CONTENT_TYPE" => "", "rack.input" => StringIO.new("x") }

    assert_raises(ActionDispatch::Http::MimeNegotiation::InvalidType) do
      ActionDispatch::Request.new(env.merge("CONTENT_LENGTH" => "1")).request_parameters
    end
    assert_raises(ActionDispatch::Http::MimeNegotiation::InvalidType) do
      ActionDispatch::Request.new(env.merge("HTTP_TRANSFER_ENCODING" => "chunked")).request_parameters
    end
  end

  test "request_parameters leaves an unparsed body of unknown length unread" do
    input = StringIO.new("data")
    request = ActionDispatch::Request.new("rack.input" => input, "CONTENT_TYPE" => "application/octet-stream")

    assert_empty request.request_parameters
    assert_same input, request.body
    assert_equal "data", request.raw_post
  end

  test "raw_post does not raise when rack.input is nil" do
    request = stub_request

    # "" on Rack < 3.1, nil on Rack 3.1+
    assert_predicate request.raw_post, :blank?
  end
end

class RequestParameterFilter < BaseRequestTest
  test "filtered_parameters returns params filtered" do
    request = stub_request(
      "action_dispatch.request.parameters" => {
        "lifo" => "Pratik",
        "amount" => "420",
        "step" => "1"
      },
      "action_dispatch.parameter_filter" => [:lifo, :amount]
    )

    params = request.filtered_parameters
    assert_equal "[FILTERED]", params["lifo"]
    assert_equal "[FILTERED]", params["amount"]
    assert_equal "1", params["step"]
  end

  test "filtered_env filters env as a whole" do
    request = stub_request(
      "action_dispatch.request.parameters" => {
        "amount" => "420",
        "step" => "1"
      },
      "RAW_POST_DATA" => "yada yada",
      "action_dispatch.parameter_filter" => [:lifo, :amount]
    )
    request = stub_request(request.filtered_env)

    assert_equal "[FILTERED]", request.raw_post
    assert_equal "[FILTERED]", request.params["amount"]
    assert_equal "1", request.params["step"]
  end

  test "filtered_env filters rack.request.form_pairs" do
    request = stub_request(
      "REQUEST_METHOD" => "POST",
      "rack.request.form_pairs" => [["credit_card_payment[card_number]", "4111111111111111"]],
      "action_dispatch.parameter_filter" => [:card_number]
    )

    assert_equal "[FILTERED]", request.filtered_env["rack.request.form_pairs"]
  end

  test "filtered_path returns path with filtered query string" do
    %w(; &).each do |sep|
      request = stub_request(
        "QUERY_STRING" => %w(username=sikachu secret=bd4f21f api_key=b1bc3b3cd352f68d79d7).join(sep),
        "PATH_INFO" => "/authenticate",
        "action_dispatch.parameter_filter" => [:secret, :api_key]
      )

      path = request.filtered_path
      assert_equal %w(/authenticate?username=sikachu secret=[FILTERED] api_key=[FILTERED]).join(sep), path
    end
  end

  test "filtered_path applies dotted filters to nested query string keys" do
    request = stub_request(
      "QUERY_STRING" => "user%5Bphone_number%5D=5550100&user[address][zip]=12345&user%5Bname%5D=sikachu",
      "PATH_INFO" => "/users",
      "action_dispatch.parameter_filter" => ["user.phone_number", "user.address.zip"]
    )

    path = request.filtered_path
    assert_equal request.script_name + "/users?user%5Bphone_number%5D=[FILTERED]&user[address][zip]=[FILTERED]&user%5Bname%5D=sikachu", path
  end

  test "filtered_path applies dotted filters to nested array query string keys" do
    request = stub_request(
      "QUERY_STRING" => "user[tags][]=admin&user[addresses][][zip]=12345&user[addresses][][city]=Ottawa",
      "PATH_INFO" => "/users",
      "action_dispatch.parameter_filter" => [/\Auser\.tags\z/, "user.addresses.zip"]
    )

    path = request.filtered_path
    assert_equal request.script_name + "/users?user[tags][]=[FILTERED]&user[addresses][][zip]=[FILTERED]&user[addresses][][city]=Ottawa", path
  end

  test "filtered_path passes the parameter to a proc filter as the original params" do
    request = stub_request(
      "QUERY_STRING" => "username=sikachu&secret=bd4f21f",
      "PATH_INFO" => "/authenticate",
      "action_dispatch.parameter_filter" => [
        ->(key, value, original_params) { value.replace("[FILTERED]") if original_params[key] == "bd4f21f" }
      ]
    )

    path = request.filtered_path
    assert_equal request.script_name + "/authenticate?username=sikachu&secret=[FILTERED]", path
  end

  test "filtered_path matches decoded query parameter names" do
    [
      ["%70assword", :password],
      ["%70%61%73%73%77%6f%72%64", /\Apassword\z/],
      ["user%5B%70assword%5D", :password],
      ["access+token", "access token"],
      ["access%20token", "access token"],
      ["p%C3%A4ssword", "pässword"]
    ].each do |key, filter|
      request = stub_request(
        "QUERY_STRING" => "#{key}=secret&visible=hello%20world&#{key}=another-secret",
        "PATH_INFO" => "/authenticate",
        "action_dispatch.parameter_filter" => [filter]
      )

      assert_equal "/authenticate?#{key}=[FILTERED]&visible=hello%20world&#{key}=[FILTERED]", request.filtered_path
    end
  end

  test "filtered_path passes decoded query parameter names to proc filters" do
    request = stub_request(
      "QUERY_STRING" => "%70assword=secret&visible=hello%20world",
      "PATH_INFO" => "/authenticate",
      "action_dispatch.parameter_filter" => [
        ->(key, value, original_params) { value.replace("[FILTERED]") if key == "password" && original_params[key] == "secret" }
      ]
    )

    assert_equal "/authenticate?%70assword=[FILTERED]&visible=hello%20world", request.filtered_path
  end

  test "filtered_path decodes query parameter names only once" do
    request = stub_request(
      "QUERY_STRING" => "%2570assword=visible&password=secret",
      "PATH_INFO" => "/authenticate",
      "action_dispatch.parameter_filter" => [:password]
    )

    assert_equal "/authenticate?%2570assword=visible&password=[FILTERED]", request.filtered_path
  end

  test "filtered_path masks values of query parameter names that cannot be decoded" do
    request = stub_request(
      "QUERY_STRING" => "%=secret&%GG=secret&%FF=secret&password%=secret&%FFpassword=secret&visible=hello%20world",
      "PATH_INFO" => "/authenticate",
      "action_dispatch.parameter_filter" => [:password]
    )

    assert_equal "/authenticate?%=[FILTERED]&%GG=[FILTERED]&%FF=[FILTERED]&password%=[FILTERED]&%FFpassword=[FILTERED]&visible=hello%20world", request.filtered_path
  end

  test "filtered_path should not unescape a genuine '[FILTERED]' value" do
    request = stub_request(
      "QUERY_STRING" => "secret=bd4f21f&genuine=%5BFILTERED%5D",
      "PATH_INFO" => "/authenticate",
      "action_dispatch.parameter_filter" => [:secret]
    )

    path = request.filtered_path
    assert_equal request.script_name + "/authenticate?secret=[FILTERED]&genuine=%5BFILTERED%5D", path
  end

  test "filtered_path should preserve duplication of keys in query string" do
    request = stub_request(
      "QUERY_STRING" => "username=sikachu&secret=bd4f21f&username=fxn",
      "PATH_INFO" => "/authenticate",
      "action_dispatch.parameter_filter" => [:secret]
    )

    path = request.filtered_path
    assert_equal request.script_name + "/authenticate?username=sikachu&secret=[FILTERED]&username=fxn", path
  end

  test "filtered_path should ignore searchparts" do
    request = stub_request(
      "QUERY_STRING" => "secret",
      "PATH_INFO" => "/authenticate",
      "action_dispatch.parameter_filter" => [:secret]
    )

    path = request.filtered_path
    assert_equal request.script_name + "/authenticate?secret", path
  end

  test "parameter_filter returns the same instance of ActiveSupport::ParameterFilter" do
    request = stub_request(
      "action_dispatch.parameter_filter" => [:secret]
    )

    filter = request.parameter_filter

    assert_kind_of ActiveSupport::ParameterFilter, filter
    assert_equal({ "secret" => "[FILTERED]", "something" => "bar" }, filter.filter("secret" => "foo", "something" => "bar"))
    assert_same filter, request.parameter_filter
  end
end

class RequestEtag < BaseRequestTest
  test "always matches *" do
    request = stub_request("HTTP_IF_NONE_MATCH" => "*")

    assert_equal "*", request.if_none_match
    assert_equal ["*"], request.if_none_match_etags

    assert request.etag_matches?('"strong"')
    assert request.etag_matches?('W/"weak"')
    assert_not request.etag_matches?(nil)
  end

  test "doesn't match absent If-None-Match" do
    request = stub_request

    assert_nil request.if_none_match
    assert_equal [], request.if_none_match_etags

    assert_not request.etag_matches?("foo")
    assert_not request.etag_matches?(nil)
  end

  test "matches opaque ETag validators without unquoting" do
    header = '"the-etag"'
    request = stub_request("HTTP_IF_NONE_MATCH" => header)

    assert_equal header, request.if_none_match
    assert_equal ['"the-etag"'], request.if_none_match_etags

    assert request.etag_matches?('"the-etag"')
    assert_not request.etag_matches?("the-etag")
  end

  test "if_none_match_etags multiple" do
    header = 'etag1, etag2, "third etag", "etag4"'
    expected = ["etag1", "etag2", '"third etag"', '"etag4"']
    request = stub_request("HTTP_IF_NONE_MATCH" => header)

    assert_equal header, request.if_none_match
    assert_equal expected, request.if_none_match_etags
    expected.each do |etag|
      assert request.etag_matches?(etag), "Etag #{etag} did not match HTTP_IF_NONE_MATCH values"
    end
  end
end

class RequestVariant < BaseRequestTest
  def setup
    super
    @request = stub_request
  end

  test "setting variant to a symbol" do
    @request.variant = :phone

    assert_predicate @request.variant, :phone?
    assert_not_predicate @request.variant, :tablet?
    assert @request.variant.any?(:phone, :tablet)
    assert_not @request.variant.any?(:tablet, :desktop)
  end

  test "setting variant to an array of symbols" do
    @request.variant = [:phone, :tablet]

    assert_predicate @request.variant, :phone?
    assert_predicate @request.variant, :tablet?
    assert_not_predicate @request.variant, :desktop?
    assert @request.variant.any?(:tablet, :desktop)
    assert_not @request.variant.any?(:desktop, :watch)
  end

  test "clearing variant" do
    @request.variant = nil

    assert_empty @request.variant
    assert_not_predicate @request.variant, :phone?
    assert_not @request.variant.any?(:phone, :tablet)
  end

  test "setting variant to a non-symbol value" do
    assert_raise ArgumentError do
      @request.variant = "phone"
    end
  end

  test "setting variant to an array containing a non-symbol value" do
    assert_raise ArgumentError do
      @request.variant = [:phone, "tablet"]
    end
  end
end

class RequestFormData < BaseRequestTest
  test "media_type is from the FORM_DATA_MEDIA_TYPES array" do
    assert_true stub_request("CONTENT_TYPE" => "application/x-www-form-urlencoded").form_data?
    assert_true stub_request("CONTENT_TYPE" => "multipart/form-data").form_data?
  end

  test "media_type is not from the FORM_DATA_MEDIA_TYPES array" do
    assert_false stub_request("CONTENT_TYPE" => "application/xml").form_data?
    assert_false stub_request("CONTENT_TYPE" => "multipart/related").form_data?
  end

  test "no Content-Type header is provided and the request_method is POST" do
    request = stub_request("REQUEST_METHOD" => "POST")

    assert_nil request.media_type
    assert_equal "POST", request.request_method
    assert_false request.form_data?
  end
end

class EarlyHintsRequestTest < BaseRequestTest
  def setup
    super
    @request = stub_request({ "rack.early_hints" => lambda { |links| links } })
  end

  test "when early hints is set in the env link headers are sent" do
    early_hints = @request.send_early_hints("link" => "</style.css>; rel=preload; as=style,</script.js>; rel=preload")
    expected_hints = { "link" => "</style.css>; rel=preload; as=style,</script.js>; rel=preload" }

    assert_equal expected_hints, early_hints
  end
end

class RequestInspectTest < BaseRequestTest
  test "inspect" do
    request = stub_request(
      "REQUEST_METHOD" => "POST",
      "REMOTE_ADDR" => "1.2.3.4",
      "HTTP_X_FORWARDED_PROTO" => "https",
      "HTTP_X_FORWARDED_HOST" => "example.com:443",
      "PATH_INFO" => "/path/",
      "QUERY_STRING" => "q=1"
    )
    assert_match %r(#<ActionDispatch::Request POST "https://example.com/path/\?q=1" for 1.2.3.4>), request.inspect
  end
end

class RequestSession < BaseRequestTest
  def setup
    super
    @request = stub_request
  end

  test "#session" do
    @request.session

    assert_not_predicate(ActionDispatch::Http::Session.find(@request), :enabled?)
    assert_instance_of(ActionDispatch::Http::Session::Options, ActionDispatch::Http::Session::Options.find(@request))
  end
end

class RequestBearerToken < BaseRequestTest
  test "bearer_token returns token from Authorization header" do
    request = stub_request("HTTP_AUTHORIZATION" => "Bearer my-secret-token")
    assert_equal "my-secret-token", request.bearer_token
  end

  test "bearer_token returns nil when no Authorization header" do
    request = stub_request
    assert_nil request.bearer_token
  end

  test "bearer_token returns nil when Authorization header is not Bearer" do
    request = stub_request("HTTP_AUTHORIZATION" => "Basic dXNlcjpwYXNzd29yZA==")
    assert_nil request.bearer_token
  end

  test "bearer_token handles empty Authorization header" do
    request = stub_request("HTTP_AUTHORIZATION" => "")
    assert_nil request.bearer_token
  end

  test "bearer_token handles Bearer with no token" do
    request = stub_request("HTTP_AUTHORIZATION" => "Bearer ")
    assert_nil request.bearer_token
  end

  test "bearer_token returns token via X-HTTP_AUTHORIZATION header" do
    request = stub_request("X-HTTP_AUTHORIZATION" => "Bearer my-secret-token")
    assert_equal "my-secret-token", request.bearer_token
  end

  test "bearer_token recognizes case-insensitive scheme" do
    request = stub_request("HTTP_AUTHORIZATION" => "bearer my-secret-token")
    assert_equal "my-secret-token", request.bearer_token
  end
end

class RequestIfModifiedSince < BaseRequestTest
  # RFC 9110 §5.6.7 requires recipients to accept all three legal HTTP-date
  # formats (IMF-fixdate, RFC 850, and asctime) in `If-Modified-Since`.
  test "if_modified_since parses all three HTTP-date formats" do
    expected = Time.utc(1994, 11, 6, 8, 49, 37)

    {
      "IMF-fixdate" => "Sun, 06 Nov 1994 08:49:37 GMT",
      "RFC 850"     => "Sunday, 06-Nov-94 08:49:37 GMT",
      "asctime"     => "Sun Nov  6 08:49:37 1994",
    }.each do |format, header|
      request = stub_request("HTTP_IF_MODIFIED_SINCE" => header)
      assert_equal expected, request.if_modified_since, "expected #{format} If-Modified-Since to be parsed"
      assert request.not_modified?(expected), "expected #{format} If-Modified-Since to satisfy not_modified?"
    end
  end

  test "if_modified_since is nil for an unparseable header" do
    request = stub_request("HTTP_IF_MODIFIED_SINCE" => "this is not a date")
    assert_nil request.if_modified_since
  end

  test "if_modified_since is nil when the header is absent" do
    assert_nil stub_request.if_modified_since
  end
end

class RequestCacheControlDirectives < BaseRequestTest
  test "lazily initializes cache_control_directives" do
    request = stub_request
    assert_not_includes request.instance_variables, :@cache_control_directives

    request.cache_control_directives
    assert_includes request.instance_variables, :@cache_control_directives
  end

  test "only_if_cached? is true when only-if-cached is the sole directive" do
    request = stub_request("HTTP_CACHE_CONTROL" => "only-if-cached")
    assert_predicate request.cache_control_directives, :only_if_cached?
  end

  test "only_if_cached? is true when only-if-cached appears among multiple directives" do
    request = stub_request("HTTP_CACHE_CONTROL" => "max-age=60, only-if-cached")
    assert_predicate request.cache_control_directives, :only_if_cached?
  end

  test "only_if_cached? is false when Cache-Control header is missing" do
    request = stub_request
    assert_not_predicate request.cache_control_directives, :only_if_cached?
  end

  test "no_cache? properly detects the no-cache directive" do
    request = stub_request("HTTP_CACHE_CONTROL" => "no-cache")
    assert_predicate request.cache_control_directives, :no_cache?
  end

  test "no_store? properly detects the no-store directive" do
    request = stub_request("HTTP_CACHE_CONTROL" => "no-store")
    assert_predicate request.cache_control_directives, :no_store?
  end

  test "no_transform? properly detects the no-transform directive" do
    request = stub_request("HTTP_CACHE_CONTROL" => "no-transform")
    assert_predicate request.cache_control_directives, :no_transform?
  end

  test "max_age properly returns the max-age directive value" do
    request = stub_request("HTTP_CACHE_CONTROL" => "max-age=60")
    assert_equal 60, request.cache_control_directives.max_age
  end

  test "max_stale properly returns the max-stale directive value" do
    request = stub_request("HTTP_CACHE_CONTROL" => "max-stale=300")
    assert_equal 300, request.cache_control_directives.max_stale
  end

  test "max_stale returns true when max-stale is present without a value" do
    request = stub_request("HTTP_CACHE_CONTROL" => "max-stale")
    assert_true request.cache_control_directives.max_stale
  end

  test "max_stale? returns true when max-stale is present with or without a value" do
    request = stub_request("HTTP_CACHE_CONTROL" => "max-stale=300")
    assert_true request.cache_control_directives.max_stale?

    request = stub_request("HTTP_CACHE_CONTROL" => "max-stale")
    assert_true request.cache_control_directives.max_stale?
  end

  test "max_stale? returns false when max-stale is not present" do
    request = stub_request
    assert_false request.cache_control_directives.max_stale?
  end

  test "max_stale_unlimited? returns true only when max-stale is present without a value" do
    request = stub_request("HTTP_CACHE_CONTROL" => "max-stale")
    assert_true request.cache_control_directives.max_stale_unlimited?

    request = stub_request("HTTP_CACHE_CONTROL" => "max-stale=300")
    assert_false request.cache_control_directives.max_stale_unlimited?

    request = stub_request
    assert_false request.cache_control_directives.max_stale_unlimited?
  end

  test "min_fresh properly returns the min-fresh directive value" do
    request = stub_request("HTTP_CACHE_CONTROL" => "min-fresh=120")
    assert_equal 120, request.cache_control_directives.min_fresh
  end

  test "stale_if_error properly returns the stale-if-error directive value" do
    request = stub_request("HTTP_CACHE_CONTROL" => "stale-if-error=600")
    assert_equal 600, request.cache_control_directives.stale_if_error
  end

  test "handles Cache-Control header with whitespace and case insensitivity" do
    request = stub_request("HTTP_CACHE_CONTROL" => " Max-Age=60 , No-Cache ")
    assert_equal 60, request.cache_control_directives.max_age
    assert_predicate request.cache_control_directives, :no_cache?
  end

  test "ignores unrecognized directives" do
    request = stub_request("HTTP_CACHE_CONTROL" => "max-age=60, unknown-directive, foo=bar")
    assert_equal 60, request.cache_control_directives.max_age
    assert_not_predicate request.cache_control_directives, :no_cache?
    assert_not_predicate request.cache_control_directives, :no_store?
  end
end

class RequestMimeNegotiationSettingsTest < ActiveSupport::TestCase
  include ActiveSupport::Testing::RactorsAssertions

  test "the negotiation settings are readable from a non-main Ractor" do
    assert_equal [false, false], on_ractor {
      [
        ActionDispatch::Http::MimeNegotiation.ignore_accept_header,
        ActionDispatch::Request.strict_accept_header,
      ]
    }
  end

  test "request classes delegate the settings to the module" do
    old = ActionDispatch::Request.ignore_accept_header
    ActionDispatch::Request.ignore_accept_header = true

    assert_true ActionDispatch::Http::MimeNegotiation.ignore_accept_header
    assert_true ActionDispatch::TestRequest.ignore_accept_header
  ensure
    ActionDispatch::Request.ignore_accept_header = old
  end
end
