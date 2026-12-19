# frozen_string_literal: true

require "test_helper"
require "database/setup"
require "minitest/mock"

class ActiveStorage::Blobs::ProxyControllerTest < ActionDispatch::IntegrationTest
  test "invalid signed ID" do
    get rails_service_blob_proxy_url("invalid", "racecar.jpg")
    assert_response :not_found
  end

  test "HTTP caching" do
    get rails_storage_proxy_url(create_file_blob(filename: "racecar.jpg"))
    assert_response :success
    assert_equal "max-age=3155695200, public, immutable", response.headers["Cache-Control"]
  end

  test "returns a 404 with no-store if the file is not found on download" do
    blob = create_file_blob(filename: "racecar.jpg")
    mock_download = lambda do |_|
      raise ActiveStorage::FileNotFoundError.new "File still uploading!"
    end
    blob.service.stub(:download, mock_download) do
      get rails_storage_proxy_url(blob)
    end
    assert_response :not_found
    assert_equal "no-store", response.headers["Cache-Control"]
  end

  test "returns a 500 with no-store if an error is raised on download" do
    blob = create_file_blob(filename: "racecar.jpg")
    mock_download = lambda do |_|
      raise StandardError.new "Something is not cool!"
    end
    blob.service.stub(:download, mock_download) do
      get rails_storage_proxy_url(blob)
    end
    assert_response :internal_server_error
    assert_equal "no-store", response.headers["Cache-Control"]
  end

  test "preserves a committed HTTP/1.0 response when the file disappears during download" do
    assert_committed_download_failure_preserves_response ActiveStorage::FileNotFoundError, protocol: "HTTP/1.0"
  end

  test "preserves a committed HTTP/1.1 response when the file disappears during download" do
    assert_committed_download_failure_preserves_response ActiveStorage::FileNotFoundError, protocol: "HTTP/1.1"
  end

  test "preserves a committed HTTP/1.0 response when storage raises during download" do
    assert_committed_download_failure_preserves_response StandardError, protocol: "HTTP/1.0"
  end

  test "preserves a committed HTTP/1.1 response when storage raises during download" do
    assert_committed_download_failure_preserves_response StandardError, protocol: "HTTP/1.1"
  end


  test "forcing Content-Type to binary" do
    get rails_storage_proxy_url(create_blob(content_type: "text/html"))
    assert_equal "application/octet-stream", response.headers["Content-Type"]
  end

  test "forcing Content-Disposition to attachment based on type" do
    get rails_storage_proxy_url(create_blob(content_type: "application/zip"))
    assert_match(/^attachment; /, response.headers["Content-Disposition"])
  end

  test "caller can change disposition to attachment" do
    url = rails_storage_proxy_url(create_blob(content_type: "image/jpeg"), disposition: :attachment)
    get url
    assert_match(/^attachment; /, response.headers["Content-Disposition"])
  end

  test "caller can't set an arbitrary disposition" do
    url = rails_storage_proxy_url(create_blob(content_type: "image/jpeg"), disposition: 'attachment; filename="invoice.exe"')
    get url
    assert_match(/^inline; /, response.headers["Content-Disposition"])
    assert_no_match(/invoice\.exe/, response.headers["Content-Disposition"])
  end

  test "caller can't set an arbitrary disposition nested within disposition" do
    url = rails_storage_proxy_url(create_blob(content_type: "image/jpeg"), disposition: { disposition: "attachment; filename*=UTF-8''evil.hta" })
    get url
    assert_match(/^inline; /, response.headers["Content-Disposition"])
    assert_no_match(/evil\.hta/, response.headers["Content-Disposition"])
  end

  test "caller can change filename" do
    blob = create_blob(content_type: "image/jpeg", filename: "from_blob.jpg")
    url = rails_storage_proxy_url(blob, disposition: { disposition: "attachment", filename: "from_parameter.jpg" })
    get url
    assert_match(/^attachment; filename="from_parameter\.jpg";/, response.headers["Content-Disposition"])
  end

  test "caller can change the filename but not its extension" do
    blob = create_file_blob(filename: "racecar.jpg")
    get rails_storage_proxy_url(blob, disposition: { disposition: "attachment", filename: "evil.hta" })
    assert_response :ok
    assert_match(/^attachment; filename="evil\.jpg";/, response.headers["Content-Disposition"])
    assert_equal "image/jpeg", response.headers["Content-Type"]
  end

  test "filename without an extension keeps the blob's extension" do
    blob = create_file_blob(filename: "racecar.jpg")
    get rails_storage_proxy_url(blob, disposition: { disposition: "attachment", filename: "from_parameter" })
    assert_match(/^attachment; filename="from_parameter\.jpg";/, response.headers["Content-Disposition"])
  end

  test "filename of a blob without an extension or content type does not choose the content type" do
    blob = create_blob(filename: "hello", content_type: nil, identify: false)
    get rails_storage_proxy_url(blob, disposition: { disposition: "attachment", filename: "evil.html" })
    assert_response :ok
    assert_match(/^attachment; filename="evil";/, response.headers["Content-Disposition"])
    assert_no_match(%r{text/html}, response.headers["Content-Type"].to_s)
    assert_equal blob.download, response.body
  end

  test "filename is sanitized" do
    blob = create_blob(filename: "hello", content_type: nil, identify: false)
    get rails_storage_proxy_url(blob, disposition: { disposition: "attachment", filename: "a/b\u0000.html" })
    assert_response :ok
    assert_match(/^attachment; filename="a-b-";/, response.headers["Content-Disposition"])
    assert_equal blob.download, response.body
  end

  test "filename that is not a string falls back to the blob's filename" do
    blob = create_blob(content_type: "image/jpeg", filename: "from_blob.jpg")
    get rails_storage_proxy_url(blob, disposition: { disposition: "attachment", filename: ["from_parameter.jpg"] })
    assert_response :ok
    assert_match(/^attachment; filename="from_blob\.jpg";/, response.headers["Content-Disposition"])
    assert_equal blob.download, response.body

    get rails_storage_proxy_url(blob, disposition: { disposition: "attachment", filename: { name: "from_parameter.jpg" } })
    assert_response :ok
    assert_match(/^attachment; filename="from_blob\.jpg";/, response.headers["Content-Disposition"])
    assert_equal blob.download, response.body
  end

  test "blank filename falls back to the blob's filename" do
    blob = create_blob(content_type: "image/jpeg", filename: "from_blob.jpg")
    get rails_storage_proxy_url(blob, disposition: { disposition: "attachment", filename: " " })
    assert_response :ok
    assert_match(/^attachment; filename="from_blob\.jpg";/, response.headers["Content-Disposition"])
  end

  test "caller can change filename of a range request" do
    blob = create_file_blob(filename: "racecar.jpg")
    get rails_storage_proxy_url(blob, disposition: { disposition: "attachment", filename: "evil.hta" }), headers: { "Range" => "bytes=5-9" }
    assert_response :partial_content
    assert_match(/^attachment; filename="evil\.jpg";/, response.headers["Content-Disposition"])
  end

  test "signed ID within expiration duration" do
    get rails_storage_proxy_url(create_file_blob(filename: "racecar.jpg"), expires_in: 1.minute)
    assert_response :success
  end

  test "Expired signed ID within expiration duration" do
    url = rails_storage_proxy_url(create_file_blob(filename: "racecar.jpg"), expires_in: 1.minute)
    travel 2.minutes
    get url
    assert_response :not_found
  end

  test "signed ID within expiration time" do
    get rails_storage_proxy_url(create_file_blob(filename: "racecar.jpg"), expires_at: 1.minute.from_now)
    assert_response :success
  end

  test "Expired signed ID within expiration time" do
    url = rails_storage_proxy_url(create_file_blob(filename: "racecar.jpg"), expires_at: 1.minute.from_now)
    travel 2.minutes
    get url
    assert_response :not_found
  end

  test "single Byte Range" do
    get rails_storage_proxy_url(create_file_blob(filename: "racecar.jpg")), headers: { "Range" => "bytes=5-9" }
    assert_response :partial_content
    assert_equal "5", response.headers["Content-Length"]
    assert_equal "bytes 5-9/1124062", response.headers["Content-Range"]
    assert_equal "image/jpeg", response.headers["Content-Type"]
    assert_equal " Exif", response.body
  end

  test "invalid Byte Range" do
    get rails_storage_proxy_url(create_file_blob(filename: "racecar.jpg")), headers: { "Range" => "bytes=*/1234" }
    assert_response :range_not_satisfiable
  end

  test "Byte Range is too big" do
    with_streaming_chunk_max_size(1.kilobyte) do
      get rails_storage_proxy_url(create_file_blob(filename: "racecar.jpg")), headers: { "Range" => "bytes=0-" }
      assert_response :range_not_satisfiable
    end
  end

  test "Byte Range is too big overall" do
    with_streaming_chunk_max_size(8.bytes) do
      get rails_storage_proxy_url(create_file_blob(filename: "racecar.jpg")), headers: { "Range" => "bytes=0-5,6-12" }
      assert_response :range_not_satisfiable
    end
  end

  test "multiple Byte Ranges" do
    previous_streaming_max_ranges = ActiveStorage.streaming_max_ranges
    ActiveStorage.streaming_max_ranges = 2

    boundary = SecureRandom.hex
    SecureRandom.stub :hex, boundary do
      get rails_storage_proxy_url(create_file_blob(filename: "racecar.jpg")), headers: { "Range" => "bytes=5-9,13-17" }
      assert_response :partial_content
      assert_equal "252", response.headers["Content-Length"]
      assert_equal "multipart/byteranges; boundary=#{boundary}", response.headers["Content-Type"]
      assert_equal(
        [
          "",
          "--#{boundary}",
          "Content-Type: image/jpeg",
          "Content-Range: bytes 5-9/1124062",
          "",
          " Exif",
          "--#{boundary}",
          "Content-Type: image/jpeg",
          "Content-Range: bytes 13-17/1124062",
          "",
          "I*\u0000\b\u0000",
          "--#{boundary}--",
          ""
        ].join("\r\n"),
        response.body
      )
    end
  ensure
    ActiveStorage.streaming_max_ranges = previous_streaming_max_ranges
  end

  test "uses a Live::Response" do
    # This tests for a regression of #45102. If the controller doesn't respond
    # with an ActionController::Live::Response, it will serve corrupted files
    # over 5mb when using S3 services.
    request = ActionController::TestRequest.create({})
    assert_instance_of ActionController::Live::Response, ActiveStorage::Blobs::ProxyController.make_response!(request)
  end

  test "sessions are disabled" do
    get rails_storage_proxy_url(create_file_blob(filename: "racecar.jpg"))
    assert request.session_options[:skip],
      "Expected request.session_options[:skip] to be true"
  end

  test "a session cookie under a rotated secret is not rewritten" do
    old_key_generator = ActiveSupport::KeyGenerator.new("old secret key base", iterations: 1000)
    old_secret = old_key_generator.generate_key("authenticated encrypted cookie", 32)
    session_key = Rails.application.config.session_options[:key]

    old_cookie_jar = ActionDispatch::Request.new(Rails.application.env_config.merge("action_dispatch.key_generator" => old_key_generator)).cookie_jar
    old_cookie_jar.encrypted[session_key] = { value: { "session_id" => SecureRandom.hex(16) } }

    rotations = ActiveSupport::Messages::RotationConfiguration.new
    rotations.rotate :encrypted, old_secret

    with_env_config("action_dispatch.cookies_rotations" => rotations) do
      get rails_storage_proxy_url(create_file_blob(filename: "racecar.jpg")),
        headers: { "Cookie" => "#{session_key}=#{Rack::Utils.escape(old_cookie_jar[session_key])}" }
    end

    assert_response :success
    assert_nil response.headers["Set-Cookie"]
  end

  test "rails_storage_proxy include Content-Length header" do
    Rails.application.config.active_storage.resolve_model_to_route = :rails_storage_proxy
    blob = create_file_blob(filename: "racecar.jpg")

    get rails_storage_proxy_url(blob)

    assert_response :success
    assert_not_nil response.headers["Content-Length"], "Content-Length header should be included in proxy mode"
    assert_equal blob.byte_size.to_s, response.headers["Content-Length"], "Content-Length header should match blob size"
  end

  private
    def assert_committed_download_failure_preserves_response(error_class, protocol:)
      blob = create_file_blob(filename: "racecar.jpg")
      mock_download = lambda do |_, &block|
        block.call "first chunk"
        raise error_class, "Something is not cool!"
      end

      live_buffers = []
      new_live_buffer = ActionController::Live::Buffer.method(:new)
      record_live_buffer = ->(*args) { new_live_buffer.call(*args).tap { |buffer| live_buffers << buffer } }

      ActionController::Live::Buffer.stub(:new, record_live_buffer) do
        blob.service.stub(:download, mock_download) do
          get rails_storage_proxy_url(blob), env: { "SERVER_PROTOCOL" => protocol }
        end
      end

      assert_response :ok
      assert_equal "max-age=3155695200, public, immutable", response.headers["Cache-Control"]
      assert_equal "first chunk", response.body
      assert live_buffers.all?(&:closed?), "Expected each Live::Buffer to be closed"
      assert_equal (protocol == "HTTP/1.1" ? 1 : 0), live_buffers.size
    end

    def with_streaming_chunk_max_size(size)
      old_size = ActiveStorage.streaming_chunk_max_size
      ActiveStorage.streaming_chunk_max_size = size
      yield
    ensure
      ActiveStorage.streaming_chunk_max_size = old_size
    end

    def with_env_config(overrides)
      env_config = Rails.application.env_config
      original = env_config.slice(*overrides.keys)
      env_config.merge!(overrides)
      yield
    ensure
      env_config.except!(*overrides.keys).merge!(original)
    end
end

class ActiveStorage::Blobs::ExpiringProxyControllerTest < ActionDispatch::IntegrationTest
  setup do
    @old_urls_expire_in = ActiveStorage.urls_expire_in
    ActiveStorage.urls_expire_in = 1.minutes
  end

  teardown do
    ActiveStorage.urls_expire_in = @old_urls_expire_in
  end

  test "signed ID within expiration date" do
    get rails_storage_proxy_url(create_file_blob(filename: "racecar.jpg"))
    assert_response :success
  end

  test "Expired signed ID" do
    url = rails_storage_proxy_url(create_file_blob(filename: "racecar.jpg"))
    travel 2.minutes
    get url
    assert_response :not_found
  end
end
