# frozen_string_literal: true

require "abstract_unit"
require "active_support/testing/ractors_assertions"
require "timeout"
require "rack/content_length"

class ResponseTest < ActiveSupport::TestCase
  def setup
    @response = ActionDispatch::Response.create
    @response.request = ActionDispatch::Request.empty
  end

  def test_can_wait_until_commit
    t = Thread.new {
      @response.await_commit
    }
    @response.commit!
    assert_predicate @response, :committed?
    assert t.join(0.5)
  end

  def test_stream_close
    @response.stream.close
    assert_predicate @response.stream, :closed?
  end

  def test_stream_write
    @response.stream.write "foo"
    @response.stream.close
    assert_equal "foo", @response.body
  end

  def test_stream_write_returns_bytesize
    result = @response.stream.write "foo"
    @response.stream.close
    assert_equal 3, result
  end

  def test_stream_write_dups_string_for_io_copy_stream_safety
    sio = StringIO.new("Ho")
    IO.copy_stream(sio, @response.stream)
    @response.stream.write "me"
    @response.stream.close
    assert_equal "Home", @response.body
  end

  def test_write_after_close
    @response.stream.close

    e = assert_raises(IOError) do
      @response.stream.write "omg"
    end
    assert_equal "closed stream", e.message
  end

  def test_each_isnt_called_if_str_body_is_written
    # Controller writes and reads response body
    each_counter = 0

    @response.body = Object.new.tap do |object|
      object.singleton_class.define_method(:each) { |&block| each_counter += 1; block.call "foo" }
      object.singleton_class.define_method(:to_ary) { enum_for(:each).to_a }
    end

    @response["X-Foo"] = @response.body

    assert_equal 1, each_counter, "#each was not called once"

    # Build response
    status, headers, body = @response.to_a

    assert_equal 200, status
    assert_equal "foo", headers["X-Foo"]
    assert_equal "foo", body.each.to_a.join

    # Show that #each was not called twice
    assert_equal 1, each_counter, "#each was not called once"
  end

  def test_set_header_after_read_body_during_action
    @response.body

    # set header after the action reads back @response.body
    @response["x-header"] = "Best of all possible worlds."

    # the response can be built.
    status, headers, body = @response.to_a
    assert_equal 200, status
    assert_equal "", body.body

    assert_equal "Best of all possible worlds.", headers["x-header"]
  end

  def test_read_body_during_action
    @response.body = "Hello, World!"

    # even though there's no explicitly set content-type,
    assert_nil @response.content_type

    # after the action reads back @response.body,
    assert_equal "Hello, World!", @response.body

    # the response can be built.
    status, headers, body = @response.to_a
    assert_equal 200, status
    assert_headers({
      "content-type" => "text/html; charset=utf-8"
    }, headers)

    parts = []
    body.each { |part| parts << part }
    assert_equal ["Hello, World!"], parts
  end

  def test_response_body_encoding
    body = ["hello".encode(Encoding::UTF_8)]
    response = ActionDispatch::Response.new 200, {}, body
    response.request = ActionDispatch::Request.empty
    assert_equal Encoding::UTF_8, response.body.encoding
  end

  def test_response_charset_writer
    @response.charset = "utf-16"
    assert_equal "utf-16", @response.charset
    @response.charset = nil
    assert_equal "utf-8", @response.charset
  end

  def test_setting_content_type_header_impacts_content_type_method
    @response.headers["Content-Type"] = "application/aaron"
    assert_equal "application/aaron", @response.content_type
  end

  def test_content_type_header_set_directly_after_being_read_is_picked_up
    @response.content_type = "text/html"
    assert_equal "text/html", @response.media_type

    @response.headers["Content-Type"] = "application/aaron; charset=utf-16"
    assert_equal "application/aaron", @response.media_type
    assert_equal "utf-16", @response.charset

    @response.headers.delete("Content-Type")
    assert_nil @response.media_type
    assert_equal "utf-8", @response.charset
  end

  def test_content_type_set_through_the_writers_reads_back_like_a_parsed_header
    [
      ["text/html", nil],
      ["text/html", "utf-16"],
      ["text/html", :UTF8],
      ["text/html", Encoding::UTF_8],
      ["text/html", ""],
      ["text/html", '"utf-8"'],
      ["text/html", "utf 8"],
      ["multipart/form-data; boundary=abc", "utf-8"],
      ["text/html;charset=utf-16", nil],
      [" text/html ", nil],
      ["", "utf-8"],
      ["", nil],
      [nil, "utf-8"],
      [nil, nil],
      ["text/plain".b, nil],
      ["text/plain".b, "utf-8"],
      ["text/plain".encode(Encoding::US_ASCII), "utf-8"],
      ["text/html", "utf-16".b],
    ].each do |content_type, charset|
      written = ActionDispatch::Response.new
      written.send(:set_content_type, content_type, charset)

      parsed = ActionDispatch::Response.new
      parsed.headers["Content-Type"] = written.headers["Content-Type"]

      label = "content_type=#{content_type.inspect} charset=#{charset.inspect} header=#{written.headers["Content-Type"].inspect}"
      read = ->(response) { [response.media_type, response.charset, response.content_type].map { |value| [value, value&.encoding] } }
      assert_equal read.(parsed), read.(written), label
    end
  end

  def test_responses_do_not_share_changes_to_their_content_type
    first = ActionDispatch::Response.new
    first.content_type = :html
    first.headers["Content-Type"] << "; a=b"
    first.media_type << "x"
    first.charset << "x"

    second = ActionDispatch::Response.new
    second.content_type = :html
    assert_equal "text/html; charset=utf-8", second.headers["Content-Type"]
    assert_equal "text/html", second.media_type
    assert_equal "utf-8", second.charset
  end

  def test_content_type_follows_the_default_charset
    original = ActionDispatch::Response.default_charset

    [Encoding::UTF_8, "utf-8", "UTF-8", Encoding::Shift_JIS, "iso-8859-1", Encoding::UTF_8].each do |charset|
      ActionDispatch::Response.default_charset = charset
      response = ActionDispatch::Response.new
      response.content_type = "text/html"
      name = charset.to_s.downcase
      assert_equal "text/html; charset=#{name}", response.content_type
      assert_equal name, response.charset
      assert_equal Encoding::UTF_8, response.charset.encoding
    end
  ensure
    ActionDispatch::Response.default_charset = original
  end

  def test_content_types_equal_in_another_encoding_keep_their_own
    [Encoding::UTF_8, Encoding::US_ASCII, Encoding::BINARY, Encoding::UTF_8].each do |encoding|
      response = ActionDispatch::Response.new
      response.headers["Content-Type"] = "text/html; charset=utf-16".encode(encoding)
      assert_equal encoding, response.media_type.encoding
      assert_equal encoding, response.charset.encoding
    end
  end

  def test_more_content_types_than_are_remembered
    201.times do |i|
      response = ActionDispatch::Response.new
      response.content_type = "multipart/mixed; boundary=#{i}"
      assert_equal "multipart/mixed; boundary=#{i}", response.media_type
      assert_equal "utf-8", response.charset
    end

    parsed = ActiveSupport::Ractors.store_if_absent(:action_dispatch_response_parsed_content_types) { Concurrent::Map.new }
    assert_operator parsed.size, :<=, 100
  end

  def test_filtered_location
    @response.request = ActionDispatch::Request.new("action_dispatch.parameter_filter" => [:token])

    {
      "http://www.example.com" => "http://www.example.com",
      "https://www.example.com/posts/1;a=b/%C3%A9" => "https://www.example.com/posts/1;a=b/%C3%A9",
      "http://www.example.com/posts?token=a&page=2" => "http://www.example.com/posts?token=[FILTERED]&page=2",
      "http://www.example.com/%zz" => "[FILTERED]",
      "http://www.example.com/a b" => "[FILTERED]",
      "http://www.example.com/\xFF" => "[FILTERED]",
    }.each do |location, filtered_location|
      @response.location = location
      assert_equal filtered_location, @response.filtered_location
      assert_not_same location, @response.filtered_location
    end
  end

  def test_empty_content_type_returns_nil
    @response.headers["Content-Type"] = ""
    assert_nil @response.content_type
  end

  test "a Content-Type header set to a Mime::Type is read and committed" do
    @response.headers["Content-Type"] = Mime[:json]

    assert_equal "application/json", @response.media_type
    assert_equal "utf-8", @response.charset

    _status, headers, _body = @response.to_a
    assert_equal "application/json", headers["Content-Type"].to_s
  end

  test "media type and charset follow changes to the Content-Type header" do
    @response.headers["Content-Type"] = +"text/csv; charset=iso-8859-1"
    assert_equal "text/csv", @response.media_type
    assert_equal "iso-8859-1", @response.charset

    @response.headers["Content-Type"].replace("text/plain; charset=utf-16")
    assert_equal "text/plain", @response.media_type
    assert_equal "utf-16", @response.charset

    @response.headers["Content-Type"] = "application/json"
    assert_equal "application/json", @response.media_type
    assert_equal "utf-8", @response.charset

    @response.headers.delete("Content-Type")
    assert_nil @response.media_type
    assert_equal "utf-8", @response.charset
  end

  test "media type and charset return a new string on every read" do
    @response.content_type = "text/csv; charset=iso-8859-1"

    @response.media_type << "-changed"
    @response.charset << "-changed"

    assert_equal "text/csv", @response.media_type
    assert_equal "iso-8859-1", @response.charset
    assert_not_same @response.media_type, @response.media_type
    assert_not_same @response.charset, @response.charset
    assert_equal "text/csv; charset=iso-8859-1", @response.headers["Content-Type"]
  end

  test "removing the charset leaves a Content-Type header that can be changed in place" do
    @response.content_type = :html
    @response.charset = false
    @response.headers["Content-Type"] << "; header=present"

    assert_equal "text/html; header=present", @response.headers["Content-Type"]
    assert_equal "text/html", Mime[:html].to_s

    @response.content_type = :pdf
    @response.sending_file = true
    @response.headers["Content-Type"] << "; header=present"

    assert_equal "application/pdf; header=present", @response.headers["Content-Type"]
    assert_equal "application/pdf", Mime[:pdf].to_s
  end

  test "media type is parsed from the Content-Type header as is" do
    {
      "text/plain" => "text/plain",
      "text/plain " => "text/plain ",
      "text/plain\t" => "text/plain\t",
      " text/plain" => nil,
      "text/plain; header=present" => "text/plain; header=present",
      "text/plain;charset=utf-16" => "text/plain",
      "" => nil,
    }.each do |header, media_type|
      @response.headers["Content-Type"] = header
      if media_type
        assert_equal media_type, @response.media_type, header.inspect
      else
        assert_nil @response.media_type, header.inspect
      end
    end

    @response.headers["Content-Type"] = "text/plain".b
    assert_equal Encoding::BINARY, @response.media_type.encoding
    @response.headers["Content-Type"] = "text/plain"
    assert_equal Encoding::UTF_8, @response.media_type.encoding

    @response.headers["Content-Type"] = "text/plain".html_safe
    assert_instance_of String, @response.media_type
  end

  test "a Content-Type header with invalid bytes raises on every read" do
    @response.headers["Content-Type"] = "text/html; charset=\xFF"

    assert_raises(ArgumentError) { @response.media_type }
    assert_raises(ArgumentError) { @response.media_type }
  end

  test "simple output" do
    @response.body = "Hello, World!"

    status, headers, body = @response.to_a
    assert_equal 200, status

    assert_headers({ "content-type" => "text/html; charset=utf-8" }, headers)

    parts = []
    body.each { |part| parts << part }
    assert_equal ["Hello, World!"], parts
  end

  test "status handled properly in initialize" do
    assert_equal 200, ActionDispatch::Response.new("200 OK").status
  end

  def test_only_set_charset_still_defaults_to_text_html
    response = ActionDispatch::Response.new
    response.charset = "utf-16"
    _, headers, _ = response.to_a
    assert_equal "text/html; charset=utf-16", headers["Content-Type"]
  end

  test "utf8 output" do
    @response.body = [1090, 1077, 1089, 1090].pack("U*")

    status, headers, _ = @response.to_a
    assert_equal 200, status
    assert_headers({
      "content-type" => "text/html; charset=utf-8"
    }, headers)
  end

  test "content length" do
    [100, 101, 102, 103, 204].each do |c|
      @response = ActionDispatch::Response.new
      @response.status = c.to_s
      @response.set_header "Content-Length", "0"
      _, headers, _ = @response.to_a
      assert_not headers.has_key?("Content-Length"), "#{c} must not have a Content-Length header field"
    end
  end

  test "does not contain a message-body" do
    [100, 101, 102, 103, 204, 304].each do |c|
      @response = ActionDispatch::Response.new
      @response.status = c.to_s
      @response.body = "Body must not be included"
      _, _, body = @response.to_a
      assert_empty body, "#{c} must not have a message-body but actually contains #{body}"
    end
  end

  test "content type" do
    [204, 304].each do |c|
      @response = ActionDispatch::Response.new
      @response.status = c.to_s
      _, headers, _ = @response.to_a
      assert_not headers.has_key?("Content-Type"), "#{c} should not have Content-Type header"
    end

    [200, 302, 404, 500].each do |c|
      @response = ActionDispatch::Response.new
      @response.status = c.to_s
      _, headers, _ = @response.to_a
      assert headers.has_key?("Content-Type"), "#{c} did not have Content-Type header"
    end
  end

  test "does not include Status header" do
    @response.status = "200 OK"
    _, headers, _ = @response.to_a
    assert_not headers.has_key?("Status")
  end

  test "response code" do
    @response.status = "200 OK"
    assert_equal 200, @response.response_code

    @response.status = "200"
    assert_equal 200, @response.response_code

    @response.status = 200
    assert_equal 200, @response.response_code
  end

  test "code" do
    @response.status = "200 OK"
    assert_equal "200", @response.code

    @response.status = "200"
    assert_equal "200", @response.code

    @response.status = 200
    assert_equal "200", @response.code
  end

  test "message" do
    @response.status = "200 OK"
    assert_equal "OK", @response.message

    @response.status = "200"
    assert_equal "OK", @response.message

    @response.status = 200
    assert_equal "OK", @response.message
  end

  include CookieAssertions

  test "cookies" do
    @response.set_cookie("user_name", value: "david", path: "/")
    _status, headers, _body = @response.to_a
    assert_set_cookie_header "user_name=david; path=/", headers["Set-Cookie"]
    assert_equal({ "user_name" => "david" }, @response.cookies)
  end

  test "multiple cookies" do
    @response.set_cookie("user_name", value: "david", path: "/")
    @response.set_cookie("login", value: "foo&bar", path: "/", expires: Time.utc(2005, 10, 10, 5))
    _status, headers, _body = @response.to_a
    assert_set_cookie_header "user_name=david; path=/\nlogin=foo%26bar; path=/; expires=Mon, 10 Oct 2005 05:00:00 GMT", headers["Set-Cookie"]
    assert_equal({ "login" => "foo&bar", "user_name" => "david" }, @response.cookies)
  end

  test "delete cookies" do
    @response.set_cookie("user_name", value: "david", path: "/")
    @response.set_cookie("login", value: "foo&bar", path: "/", expires: Time.utc(2005, 10, 10, 5))
    @response.delete_cookie("login")
    assert_equal({ "user_name" => "david", "login" => nil }, @response.cookies)
  end

  test "read ETag and Cache-Control" do
    resp = ActionDispatch::Response.new.tap { |response|
      response.cache_control[:public] = true
      response.etag = "123"
      response.body = "Hello"
    }
    resp.to_a

    assert_predicate resp, :etag?
    assert_predicate resp, :weak_etag?
    assert_not_predicate resp, :strong_etag?
    assert_equal('W/"202cb962ac59075b964b07152d234b70"', resp.etag)
    assert_equal({ public: true }, resp.cache_control)

    assert_equal("public", resp.headers["Cache-Control"])
    assert_equal('W/"202cb962ac59075b964b07152d234b70"', resp.headers["ETag"])
  end

  test "read strong ETag" do
    resp = ActionDispatch::Response.new.tap { |response|
      response.cache_control[:public] = true
      response.strong_etag = "123"
      response.body = "Hello"
    }
    resp.to_a

    assert_predicate resp, :etag?
    assert_not_predicate resp, :weak_etag?
    assert_predicate resp, :strong_etag?
    assert_equal('"202cb962ac59075b964b07152d234b70"', resp.etag)
  end

  test "read charset and content type" do
    resp = ActionDispatch::Response.new.tap { |response|
      response.charset = "utf-16"
      response.content_type = Mime[:xml]
      response.body = "Hello"
    }
    resp.to_a

    assert_equal("utf-16", resp.charset)
    assert_equal(Mime[:xml], resp.media_type)
    assert_equal("application/xml; charset=utf-16", resp.content_type)
    assert_equal("application/xml; charset=utf-16", resp.headers["Content-Type"])
  end

  test "respect no-store cache-control" do
    resp = ActionDispatch::Response.new.tap { |response|
      response.cache_control[:public] = true
      response.cache_control[:no_store] = true
      response.body = "Hello"
    }
    resp.to_a

    assert_equal("no-store", resp.headers["Cache-Control"])
  end

  test "respect private, no-store cache-control" do
    resp = ActionDispatch::Response.new.tap { |response|
      response.cache_control[:private] = true
      response.cache_control[:no_store] = true
      response.body = "Hello"
    }
    resp.to_a

    assert_equal("private, no-store", resp.headers["Cache-Control"])
  end

  test "respect private, no-cache cache-control" do
    resp = ActionDispatch::Response.new.tap { |response|
      response.cache_control[:private] = true
      response.cache_control[:no_cache] = true
      response.body = "Hello"
    }
    resp.to_a

    assert_equal("private, no-cache", resp.headers["Cache-Control"])
  end

  test "public takes precedence over private in no-cache cache-control" do
    resp = ActionDispatch::Response.new.tap { |response|
      response.headers["Cache-Control"] = "private, no-cache"
      response.cache_control[:public] = true
      response.cache_control[:no_cache] = true
      response.body = "Hello"
    }
    resp.to_a

    assert_equal("public, no-cache", resp.headers["Cache-Control"])
  end

  test "read content type with default charset utf-8" do
    resp = ActionDispatch::Response.new(200, "Content-Type" => "text/xml")
    assert_equal("utf-8", resp.charset)
  end

  test "read content type with charset utf-16" do
    original = ActionDispatch::Response.default_charset
    begin
      ActionDispatch::Response.default_charset = "utf-16"
      resp = ActionDispatch::Response.new(200, "Content-Type" => "text/xml")
      assert_equal("utf-16", resp.charset)
    ensure
      ActionDispatch::Response.default_charset = original
    end
  end

  test "read x_frame_options, x_content_type_options, x_xss_protection, x_permitted_cross_domain_policies and referrer_policy" do
    original_default_headers = ActionDispatch::Response.default_headers
    begin
      ActionDispatch::Response.default_headers = {
        "X-Frame-Options" => "DENY",
        "X-Content-Type-Options" => "nosniff",
        "X-XSS-Protection" => "0",
        "X-Permitted-Cross-Domain-Policies" => "none",
        "Referrer-Policy" => "strict-origin-when-cross-origin"
      }
      resp = ActionDispatch::Response.create.tap { |response|
        response.body = "Hello"
      }
      resp.to_a

      assert_equal("DENY", resp.headers["X-Frame-Options"])
      assert_equal("nosniff", resp.headers["X-Content-Type-Options"])
      assert_equal("0", resp.headers["X-XSS-Protection"])
      assert_equal("none", resp.headers["X-Permitted-Cross-Domain-Policies"])
      assert_equal("strict-origin-when-cross-origin", resp.headers["Referrer-Policy"])
    ensure
      ActionDispatch::Response.default_headers = original_default_headers
    end
  end

  test "read custom default_header" do
    original_default_headers = ActionDispatch::Response.default_headers
    begin
      ActionDispatch::Response.default_headers = {
        "X-XX-XXXX" => "Here is my phone number"
      }
      resp = ActionDispatch::Response.create.tap { |response|
        response.body = "Hello"
      }
      resp.to_a

      assert_equal("Here is my phone number", resp.headers["X-XX-XXXX"])
    ensure
      ActionDispatch::Response.default_headers = original_default_headers
    end
  end

  test "respond_to? accepts include_private" do
    assert_not_respond_to @response, :method_missing
    assert @response.respond_to?(:method_missing, true)
  end

  include HeadersAssertions

  test "can be explicitly destructured into status, headers and an enumerable body" do
    response = ActionDispatch::Response.new(404, { "Content-Type" => "text/plain" }, ["Not Found"])
    response.request = ActionDispatch::Request.empty
    status, headers, body = *response

    assert_equal 404, status
    assert_headers({ "content-type" => "text/plain" }, headers)
    assert_equal ["Not Found"], body.each.to_a
  end

  test "[response.to_a].flatten does not recurse infinitely" do
    Timeout.timeout(1) do # use a timeout to prevent it stalling indefinitely
      status, headers, body = [@response.to_a].flatten
      assert_equal 200, status
      assert_equal headers, @response.headers
      assert_nil body
    end
  end

  test "compatibility with Rack::ContentLength" do
    @response.body = "Hello"
    app = lambda { |env| @response.to_a }
    env = Rack::MockRequest.env_for("/")

    _status, headers, _body = app.call(env)
    assert_not_header "content-length", headers

    _status, headers, _body = Rack::ContentLength.new(app).call(env)
    assert_header "content-length", "5", headers
  end

  class RactorTest < ActiveSupport::TestCase
    include ActiveSupport::Testing::RactorsAssertions

    test "default_charset is readable from a non-main Ractor" do
      assert_equal "utf-8", on_ractor { ActionDispatch::Response.default_charset }
    end

    test "default_headers assigned on the main Ractor are readable from a non-main Ractor" do
      headers = { "x-frame-options" => "SAMEORIGIN" }.freeze

      ActionDispatch::Response.with(default_headers: headers) do
        assert_equal headers, on_ractor { ActionDispatch::Response.default_headers }
      end
    end
  end
end

class ResponseHeadersTest < ActiveSupport::TestCase
  def setup
    @response = ActionDispatch::Response.create
    @response.set_header "Foo", "1"
  end

  test "has_header?" do
    assert @response.has_header? "Foo"
    assert @response.has_header? "foo"
  end

  test "get_header" do
    assert_equal "1", @response.get_header("Foo")
    assert_equal "1", @response.get_header("foo")
  end

  test "set_header" do
    assert_equal "2", @response.set_header("Foo", "2")
    assert @response.has_header?("Foo")
    assert_equal "2", @response.get_header("Foo")

    assert_nil @response.set_header("Foo", nil)
    assert @response.has_header?("Foo")
    assert_nil @response.get_header("Foo")
  end

  test "delete_header" do
    assert_equal "1", @response.delete_header("Foo")
    assert_not @response.has_header?("Foo")
  end

  include HeadersAssertions

  test "add_header" do
    # Add a value to an existing header
    assert_header_value "1,2", @response.add_header("Foo", "2")
    assert_header_value "1,2", @response.get_header("Foo")

    # Add nil to an existing header
    assert_header_value "1,2", @response.add_header("Foo", nil)
    assert_header_value "1,2", @response.get_header("Foo")

    # Add nil to a nonexistent header
    assert_nil @response.add_header("Bar", nil)
    assert_not @response.has_header?("Bar")
    assert_nil @response.get_header("Bar")

    # Add a value to a nonexistent header
    assert_header_value "1", @response.add_header("Bar", "1")
    assert @response.has_header?("Bar")
    assert_header_value "1", @response.get_header("Bar")
  end
end

class ResponseIntegrationTest < ActionDispatch::IntegrationTest
  test "response cache control from railsish app" do
    @app = lambda { |env|
      ActionDispatch::Response.new.tap { |resp|
        resp.cache_control[:public] = true
        resp.etag = "123"
        resp.body = "Hello"
        resp.request = ActionDispatch::Request.empty
      }.to_a
    }

    get "/"
    assert_response :success

    assert_equal("public", @response.headers["Cache-Control"])
    assert_equal('W/"202cb962ac59075b964b07152d234b70"', @response.headers["ETag"])

    assert_equal('W/"202cb962ac59075b964b07152d234b70"', @response.etag)
    assert_equal({ public: true }, @response.cache_control)
  end

  test "response cache control from rackish app" do
    @app = lambda { |env|
      [200,
        { "ETag" => 'W/"202cb962ac59075b964b07152d234b70"',
          "Cache-Control" => "public" }, ["Hello"]]
    }

    get "/"
    assert_response :success

    assert_equal("public", @response.headers["Cache-Control"])
    assert_equal('W/"202cb962ac59075b964b07152d234b70"', @response.headers["ETag"])

    assert_equal('W/"202cb962ac59075b964b07152d234b70"', @response.etag)
    assert_equal({ public: true }, @response.cache_control)
  end

  test "response charset and content type from railsish app" do
    @app = lambda { |env|
      ActionDispatch::Response.new.tap { |resp|
        resp.charset = "utf-16"
        resp.content_type = Mime[:xml]
        resp.body = "Hello"
        resp.request = ActionDispatch::Request.empty
      }.to_a
    }

    get "/"
    assert_response :success

    assert_equal("utf-16", @response.charset)
    assert_equal(Mime[:xml], @response.media_type)
    assert_equal("application/xml; charset=utf-16", @response.content_type)
    assert_equal("application/xml; charset=utf-16", @response.headers["Content-Type"])
  end

  test "response charset and content type from rackish app" do
    @app = lambda { |env|
      [200,
        { "Content-Type" => "application/xml; charset=utf-16" },
        ["Hello"]]
    }

    get "/"
    assert_response :success

    assert_equal("utf-16", @response.charset)
    assert_equal(Mime[:xml], @response.media_type)
    assert_equal("application/xml; charset=utf-16", @response.content_type)
    assert_equal("application/xml; charset=utf-16", @response.headers["Content-Type"])
  end

  test "strong ETag validator" do
    @app = lambda { |env|
      ActionDispatch::Response.new.tap { |resp|
        resp.strong_etag = "123"
        resp.body = "Hello"
        resp.request = ActionDispatch::Request.empty
      }.to_a
    }

    get "/"
    assert_response :ok

    assert_equal('"202cb962ac59075b964b07152d234b70"', @response.headers["ETag"])
    assert_equal('"202cb962ac59075b964b07152d234b70"', @response.etag)
  end

  test "response Content-Type with optional parameters" do
    @app = lambda { |env|
      [
        200,
        { "Content-Type" => "text/csv; charset=utf-16; header=present" },
        ["Hello"]
      ]
    }

    get "/"
    assert_response :success

    assert_equal("text/csv; charset=utf-16; header=present", @response.headers["Content-Type"])
    assert_equal("text/csv; charset=utf-16; header=present", @response.content_type)
    assert_equal("text/csv", @response.media_type)
    assert_equal("utf-16", @response.charset)
  end

  test "response Content-Type with optional parameters that set before charset" do
    @app = lambda { |env|
      [
        200,
        { "Content-Type" => "text/csv; header=present; charset=utf-16" },
        ["Hello"]
      ]
    }

    get "/"
    assert_response :success

    assert_equal("text/csv; header=present; charset=utf-16", @response.headers["Content-Type"])
    assert_equal("text/csv; header=present; charset=utf-16", @response.content_type)
    assert_equal("text/csv; header=present", @response.media_type)
    assert_equal("utf-16", @response.charset)
  end

  test "response Content-Type with quoted-string" do
    @app = lambda { |env|
      [
        200,
        { "Content-Type" => 'text/csv; header=present; charset="utf-16"' },
        ["Hello"]
      ]
    }

    get "/"
    assert_response :success

    assert_equal('text/csv; header=present; charset="utf-16"', @response.headers["Content-Type"])
    assert_equal('text/csv; header=present; charset="utf-16"', @response.content_type)
    assert_equal("text/csv; header=present", @response.media_type)
    assert_equal("utf-16", @response.charset)
  end

  test "response body with enumerator" do
    @app = lambda { |env|
      [
        200,
        { "Content-Type" => "text/plain" },
        Enumerator.new { |enumerator| 10.times { |n| enumerator << n.to_s } }
      ]
    }
    get "/"
    assert_response :success

    assert_equal("text/plain", @response.headers["Content-Type"])
    assert_equal("text/plain", @response.content_type)
    assert_equal("text/plain", @response.media_type)
    assert_equal("utf-8", @response.charset)
    assert_equal("0123456789", @response.body)
  end

  test "response body with lazy enumerator" do
    @app = lambda { |env|
      [
        200,
        { "Content-Type" => "text/plain" },
        (0..10).lazy
      ]
    }
    get "/"
    assert_response :success

    assert_equal("text/plain", @response.headers["Content-Type"])
    assert_equal("text/plain", @response.content_type)
    assert_equal("text/plain", @response.media_type)
    assert_equal("utf-8", @response.charset)
    assert_equal("012345678910", @response.body)
  end

  test "response does not buffer enumerator body" do
    # This is an enumerable body, and it should not be buffered:
    body = Enumerator.new do |enumerator|
      enumerator << "Hello World"
    end

    # The response created here should not attempt to buffer the body:
    response = ActionDispatch::Response.new(200, { "content-type" => "text/plain" }, body)

    # The body should be the same enumerator object, i.e. it should be passed through unchanged:
    assert_equal body, response.body
  end
end
