# frozen_string_literal: true

require "test_helper"
require "active_storage/service/s3_service"
require "database/setup"

class ActiveStorage::Service::S3ServiceChecksumTest < ActiveSupport::TestCase
  setup do
    @data = "Hello"
    @sha256 = OpenSSL::Digest::SHA256.base64digest(@data)
    @md5 = OpenSSL::Digest::MD5.base64digest(@data)
  end

  test "single-part uploads send the raw SHA256 digest" do
    service = build_service(:sha256)
    checksum = service.compute_checksum(StringIO.new(@data))
    assert_equal "sha256:#{@sha256}", checksum
    service.upload("key", StringIO.new(@data), checksum: checksum)

    params = service.client.client.api_requests.last.fetch(:params)
    assert_equal @sha256, params.fetch(:checksum_sha256)
  end

  test "direct uploads sign the same SHA256 checksum sent by the client" do
    [ :md5, :sha256 ].each do |default|
      service = build_service(default)
      query, headers = direct_upload(service, "sha256:#{@sha256}")
      assert_includes query.fetch("X-Amz-SignedHeaders").split(";"), "x-amz-checksum-sha256"
      assert_equal @sha256, headers.fetch("x-amz-checksum-sha256")
    end
  end

  test "SHA256 direct uploads include signed metadata and upload options" do
    service = build_service(:md5, upload: { server_side_encryption: "AES256" })
    query, headers = direct_upload(service, "sha256:#{@sha256}", custom_metadata: { "version" => "one" })
    signed = query.fetch("X-Amz-SignedHeaders").split(";")
    assert_includes signed, "x-amz-meta-version"
    assert_includes signed, "x-amz-server-side-encryption"
    assert_equal "one", headers.fetch("x-amz-meta-version")
    assert_equal "AES256", headers.fetch("x-amz-server-side-encryption")
  end

  test "preserves bare SHA256 for services configured for SHA256" do
    query, headers = direct_upload(build_service(:sha256), @sha256)
    assert_equal @sha256, query.fetch("x-amz-checksum-sha256")
    assert_not headers.key?("Content-MD5")
    assert_not headers.key?("x-amz-checksum-sha256")
  end

  test "bare MD5 direct uploads use Content-MD5 with either service default" do
    [ :md5, :sha256 ].each do |default|
      service = build_service(default)
      query, headers = direct_upload(service, @md5)
      assert_includes query.fetch("X-Amz-SignedHeaders").split(";"), "content-md5"
      assert_equal @md5, headers.fetch("Content-MD5")
    end
  end

  test "checksum prefix reflects the requested digest" do
    assert_equal "sha256:#{@sha256}", build_service(:md5).compute_checksum(StringIO.new(@data), check_digest_type: :sha256)
    assert_equal @md5, build_service(:sha256).compute_checksum(StringIO.new(@data), check_digest_type: :md5)
  end

  test "open verifies the stored digest after the default changes" do
    [ [ :md5, "sha256:#{@sha256}" ], [ :sha256, @md5 ] ].each do |default, checksum|
      service = build_service(default)
      client = service.client.client
      client.stub_responses(:head_object, content_length: @data.bytesize)
      client.stub_responses(:get_object, body: @data)
      service.open("key", checksum: checksum) { |file| assert_equal @data, file.read }
      client.stub_responses(:get_object, body: "Other")
      assert_raises(ActiveStorage::IntegrityError) { service.open("key", checksum: checksum) { } }
    end
  end

  test "rejects unsupported checksum algorithms" do
    service = build_service(:md5)
    assert_raises(ActiveStorage::IntegrityError) { direct_upload(service, "other:#{@md5}") }
  end

  private
    def build_service(default, **options)
      ActiveStorage::Service::S3Service.new(bucket: "test-bucket", region: "us-east-1", stub_responses: true, default_digest_type: default, **options)
    end

    def direct_upload(service, checksum, custom_metadata: {})
      options = { content_type: "text/plain", content_length: @data.bytesize, checksum: checksum, custom_metadata: custom_metadata }
      url = service.url_for_direct_upload("key", expires_in: 1.minute, **options)
      [ URI.decode_www_form(URI(url).query).to_h, service.headers_for_direct_upload("key", **options) ]
    end
end
