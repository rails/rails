# frozen_string_literal: true

require "service/shared_service_tests"
require "net/http"

if SERVICE_CONFIGURATIONS[:gcs]
  class ActiveStorage::Service::GCSPrefixedServiceTest < ActiveSupport::TestCase
    PREFIX = "active_storage_tests/prefixed"
    SERVICE = ActiveStorage::Service.configure(:gcs, SERVICE_CONFIGURATIONS.deep_merge(gcs: { prefix: PREFIX }))

    include ActiveStorage::Service::SharedServiceTests

    test "storing files under the prefix" do
      assert @service.bucket.file("#{PREFIX}/#{@key}")
      assert_nil @service.bucket.file(@key)
    end

    test "direct upload under the prefix" do
      key      = SecureRandom.base58(24)
      data     = "Something else entirely!"
      checksum = OpenSSL::Digest::MD5.base64digest(data)
      url      = @service.url_for_direct_upload(key, expires_in: 5.minutes, content_type: "text/plain", content_length: data.size, checksum: checksum)

      uri = URI.parse url
      request = Net::HTTP::Put.new uri.request_uri
      request.body = data
      request.add_field "Content-Type", ""
      request.add_field "Content-MD5", checksum
      request.add_field "x-goog-content-length-range", "#{data.size},#{data.size}"
      Net::HTTP.start(uri.host, uri.port, use_ssl: true) do |http|
        http.request request
      end

      assert_equal data, @service.bucket.file("#{PREFIX}/#{key}").download.string
    ensure
      @service.delete key
    end
  end
else
  puts "Skipping GCS Prefixed Service tests because no GCS configuration was supplied"
end

class ActiveStorage::Service::GCSPrefixedServiceOfflineTest < ActiveSupport::TestCase
  setup do
    @service = ActiveStorage::Service.configure(:gcs, gcs: {
      service: "GCS",
      bucket: "bucket",
      prefix: "prefixed",
      project_id: "project",
      credentials: {
        type: "service_account",
        project_id: "project",
        client_email: "uploader@project.iam.gserviceaccount.com",
        private_key: OpenSSL::PKey::RSA.new(2048).to_pem
      }
    })
  end

  test "direct upload URL points to the prefixed file" do
    checksum = OpenSSL::Digest::MD5.base64digest("Some text")
    url = @service.url_for_direct_upload("key", expires_in: 5.minutes, content_type: "text/plain", content_length: 9, checksum: checksum)

    assert_equal "/bucket/prefixed/key", URI(url).path
  end

  test "signed URL points to the prefixed file" do
    url = @service.url("key", expires_in: 5.minutes, disposition: :inline, filename: ActiveStorage::Filename.new("test.txt"), content_type: "text/plain")

    assert_equal "/bucket/prefixed/key", URI(url).path
  end

  test "deleting by key prefix lists only under the service prefix" do
    listed = []
    list_files = ->(prefix:) { listed << prefix; Google::Cloud::Storage::File::List.new }

    @service.bucket.stub(:files, list_files) do
      @service.delete_prefixed "variants/key/"
    end

    assert_equal %w[ prefixed/variants/key/ ], listed
  end

  test "compose reads and writes prefixed files" do
    composed = []
    composed_file = @service.bucket.file("prefixed/composed", skip_lookup: true)
    compose = ->(sources, destination) { composed << [ sources, destination ]; composed_file }
    attributes = Struct.new(:content_type, :content_disposition, :metadata).new

    @service.bucket.stub(:compose, compose) do
      composed_file.stub(:update, nil, attributes) do
        @service.compose %w[ a b ], "composed"
      end
    end

    assert_equal [ [ %w[ prefixed/a prefixed/b ], "prefixed/composed" ] ], composed
  end
end
