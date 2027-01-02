# frozen_string_literal: true

require "service/shared_service_tests"
require "net/http"

if SERVICE_CONFIGURATIONS[:s3]
  class ActiveStorage::Service::S3PrefixedServiceTest < ActiveSupport::TestCase
    PREFIX = "active_storage_tests/prefixed"
    SERVICE = ActiveStorage::Service.configure(:s3, SERVICE_CONFIGURATIONS.deep_merge(s3: { prefix: PREFIX }))

    include ActiveStorage::Service::SharedServiceTests

    test "storing objects under the prefix" do
      assert @service.bucket.object("#{PREFIX}/#{@key}").exists?
      assert_not @service.bucket.object(@key).exists?
    end

    test "direct upload under the prefix" do
      key      = SecureRandom.base58(24)
      data     = "Something else entirely!"
      checksum = OpenSSL::Digest::MD5.base64digest(data)
      url      = @service.url_for_direct_upload(key, expires_in: 5.minutes, content_type: "text/plain", content_length: data.size, checksum: checksum)

      uri = URI.parse url
      request = Net::HTTP::Put.new uri.request_uri
      request.body = data
      request.add_field "Content-Type", "text/plain"
      request.add_field "Content-MD5", checksum
      Net::HTTP.start(uri.host, uri.port, use_ssl: true) do |http|
        http.request request
      end

      assert_equal data, @service.bucket.object("#{PREFIX}/#{key}").get.body.read
    ensure
      @service.delete key
    end

    test "signed URL generation under the prefix" do
      url = @service.url(@key, expires_in: 5.minutes, disposition: :inline, filename: ActiveStorage::Filename.new("avatar.png"), content_type: "image/png")

      assert_includes url, "#{PREFIX}/#{@key}"
      assert_equal "200", Net::HTTP.get_response(URI(url)).code
    end

    test "uploading a large object in multiple parts under the prefix" do
      service = ActiveStorage::Service.configure(:s3, SERVICE_CONFIGURATIONS.deep_merge(s3: { prefix: PREFIX, upload: { multipart_threshold: 5.megabytes } }))

      begin
        key  = SecureRandom.base58(24)
        data = SecureRandom.bytes(8.megabytes)

        service.upload key, StringIO.new(data), checksum: OpenSSL::Digest::MD5.base64digest(data)
        assert service.bucket.object("#{PREFIX}/#{key}").exists?
        assert data == service.download(key)
      ensure
        service.delete key
      end
    end
  end
else
  puts "Skipping S3 Prefixed Service tests because no S3 configuration was supplied"
end

class ActiveStorage::Service::S3PrefixedServiceOfflineTest < ActiveSupport::TestCase
  setup do
    @service = ActiveStorage::Service.configure(:s3, s3: {
      service: "S3",
      bucket: "bucket",
      prefix: "prefixed",
      region: "us-east-1",
      stub_responses: true,
      upload: { multipart_threshold: 5.megabytes }
    })
  end

  test "direct upload URL points to the prefixed object" do
    checksum = OpenSSL::Digest::MD5.base64digest("Some text")
    url = @service.url_for_direct_upload("key", expires_in: 5.minutes, content_type: "text/plain", content_length: 9, checksum: checksum)

    assert_equal "/prefixed/key", URI(url).path
  end

  test "signed URL points to the prefixed object" do
    url = @service.url("key", expires_in: 5.minutes, disposition: :inline, filename: ActiveStorage::Filename.new("test.txt"), content_type: "text/plain")

    assert_equal "/prefixed/key", URI(url).path
  end

  test "multipart uploads and compose write to the prefixed key" do
    @service.upload "large", StringIO.new("x" * 5.megabytes)
    @service.compose %w[ a b ], "composed"

    assert_equal %w[ prefixed/large prefixed/composed ], requested(:create_multipart_upload, :key)
  end

  test "deleting by key prefix lists only under the service prefix" do
    @service.delete_prefixed "variants/key/"

    assert_equal %w[ prefixed/variants/key/ ], requested(:list_objects_v2, :prefix)
  end

  private
    def requested(operation, param)
      @service.client.client.api_requests.filter_map do |request|
        request[:params][param] if request[:operation_name] == operation
      end
    end
end
