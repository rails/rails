# frozen_string_literal: true

require "service/shared_service_tests"
require "database/setup"

class ActiveStorage::Service::MirrorServiceTest < ActiveSupport::TestCase
  mirror_config = (1..3).to_h do |i|
    [ "mirror_#{i}",
      service: "Disk",
      root: Dir.mktmpdir("active_storage_tests_mirror_#{i}") ]
  end

  config = mirror_config.merge \
    mirror:  { service: "Mirror", primary: "primary", mirrors: mirror_config.keys },
    primary: { service: "Disk", root: Dir.mktmpdir("active_storage_tests_primary") }

  SERVICE = ActiveStorage::Service.configure :mirror, config

  include ActiveStorage::Service::SharedServiceTests
  include ActiveJob::TestHelper

  test "name" do
    assert_equal :mirror, @service.name
  end

  test "is not public" do
    assert_false @service.public?
  end

  test "uploading to all services" do
    old_service = ActiveStorage::Blob.service
    ActiveStorage::Blob.service = @service

    key      = SecureRandom.base58(24)
    data     = "Something else entirely!"
    io       = StringIO.new(data)
    checksum = OpenSSL::Digest::MD5.base64digest(data)

    assert_performed_jobs 1, only: ActiveStorage::MirrorJob do
      @service.upload key, io.tap(&:read), checksum: checksum
    end

    assert_predicate io, :eof?

    assert_equal data, @service.primary.download(key)
    @service.mirrors.each do |mirror|
      assert_equal data, mirror.download(key)
    end
  ensure
    @service.delete key
    ActiveStorage::Blob.service = old_service
  end

  test "downloading from primary service" do
    key      = SecureRandom.base58(24)
    data     = "Something else entirely!"
    checksum = OpenSSL::Digest::MD5.base64digest(data)

    @service.primary.upload key, StringIO.new(data), checksum: checksum

    assert_equal data, @service.download(key)
  end

  test "deleting from all services" do
    @service.delete @key

    assert_false SERVICE.primary.exist?(@key)
    SERVICE.mirrors.each do |mirror|
      assert_false mirror.exist?(@key)
    end
  end

  test "mirroring a file from the primary service to secondary services where it doesn't exist" do
    key      = SecureRandom.base58(24)
    data     = "Something else entirely!"
    checksum = OpenSSL::Digest::MD5.base64digest(data)

    @service.primary.upload key, StringIO.new(data), checksum: checksum
    @service.mirrors.third.upload key, StringIO.new("Surprise!")

    @service.mirror key, checksum: checksum
    assert_equal data, @service.mirrors.first.download(key)
    assert_equal data, @service.mirrors.second.download(key)
    assert_equal "Surprise!", @service.mirrors.third.download(key)
  end

  test "mirroring to a service with a prefix" do
    config = {
      unprefixed: { service: "Disk", root: Dir.mktmpdir("active_storage_tests_unprefixed") },
      prefixed: { service: "Disk", root: Dir.mktmpdir("active_storage_tests_prefixed"), prefix: "mirrored" },
      mirror: { service: "Mirror", primary: "unprefixed", mirrors: [ "prefixed" ] }
    }
    service = ActiveStorage::Service.configure(:mirror, config)

    key      = SecureRandom.base58(24)
    data     = "Something else entirely!"
    checksum = OpenSSL::Digest::MD5.base64digest(data)

    service.primary.upload key, StringIO.new(data), checksum: checksum
    service.mirror key, checksum: checksum

    assert_equal data, service.mirrors.first.download(key)
    assert File.exist?(File.join(config[:prefixed][:root], "mirrored", key[0..1], key[2..3], key))
  end

  test "prefix on the mirror service itself is rejected" do
    config = {
      primary: { service: "Disk", root: Dir.mktmpdir("active_storage_tests_primary") },
      secondary: { service: "Disk", root: Dir.mktmpdir("active_storage_tests_secondary") },
      mirror: { service: "Mirror", primary: "primary", mirrors: [ "secondary" ], prefix: "mirrored" }
    }

    error = assert_raises(ArgumentError) { ActiveStorage::Service.configure(:mirror, config) }
    assert_match(/set it on the services it mirrors/, error.message)
  end

  test "mirroring forwards blob metadata to the mirror services" do
    key      = SecureRandom.base58(24)
    data     = "Something else entirely!"
    checksum = OpenSSL::Digest::MD5.base64digest(data)

    @service.primary.upload key, StringIO.new(data), checksum: checksum
    blob = ActiveStorage::Blob.create!(
      key: key, filename: "report.txt", content_type: "text/plain",
      byte_size: data.bytesize, checksum: checksum, service_name: "mirror"
    )

    received = Concurrent::Array.new
    silence_warnings do
      @service.mirrors.each do |mirror|
        mirror.define_singleton_method(:upload) do |k, io, **opts|
          received << opts
          super(k, io, **opts)
        end
      end
    end

    @service.mirror key, checksum: checksum

    assert_equal @service.mirrors.size, received.size
    received.each do |opts|
      assert_equal "text/plain", opts[:content_type]
      assert_equal "report.txt", opts[:filename].to_s
      assert_equal :attachment, opts[:disposition]
    end
  ensure
    @service.mirrors.each do |mirror|
      mirror.singleton_class.remove_method(:upload) if mirror.singleton_class.method_defined?(:upload, false)
    end
    blob&.destroy
    @service.delete key
  end

  test "mirroring without a matching blob row still uploads (no metadata)" do
    key  = SecureRandom.base58(24)
    data = "Something else entirely!"

    @service.primary.upload key, StringIO.new(data)

    assert_nothing_raised { @service.mirror key, checksum: nil }

    @service.mirrors.each do |mirror|
      assert_equal data, mirror.download(key)
    end
  ensure
    @service.delete key
  end

  test "mirroring a file without a checksum does not raise" do
    key  = SecureRandom.base58(24)
    data = "Something else entirely!"

    @service.primary.upload key, StringIO.new(data)

    assert_nothing_raised { @service.mirror key, checksum: nil }

    @service.mirrors.each do |mirror|
      assert_equal data, mirror.download(key)
    end
  ensure
    @service.delete key
  end

  test "mirrors receive correct content when io is at EOF on yield" do
    key  = SecureRandom.base58(24)
    data = "Something else entirely!"

    @service.primary.upload key, StringIO.new(data)

    # Simulate io being at EOF when yielded (as happens when Tempfile.is_a?(File)
    # and compute_checksum takes the File branch without rewinding).
    @service.primary.define_singleton_method(:open) do |k, **opts, &block|
      io = StringIO.new(data)
      io.read # advance to EOF
      block.call(io)
    end

    @service.mirror key, checksum: nil

    @service.mirrors.each do |mirror|
      assert_equal data, mirror.download(key)
    end
  ensure
    @service.delete key
  end

  test "exist? checks run in parallel across mirrors" do
    key  = SecureRandom.base58(24)
    data = "Something else entirely!"

    @service.primary.upload key, StringIO.new(data)

    threads = Concurrent::Array.new
    @service.mirrors.each do |mirror|
      mirror.define_singleton_method(:exist?) do |k|
        threads << Thread.current
        super(k)
      end
    end

    @service.mirror key, checksum: nil

    assert_operator threads.map(&:object_id).uniq.size, :>, 1,
      "Expected exist? checks to run on multiple threads, got: #{threads.map(&:object_id).uniq.size}"
  ensure
    @service.delete key
  end

  test "uploads to mirrors run in parallel" do
    key      = SecureRandom.base58(24)
    data     = "Something else entirely!"
    checksum = OpenSSL::Digest::MD5.base64digest(data)

    @service.primary.upload key, StringIO.new(data), checksum: checksum

    threads = Concurrent::Array.new
    @service.mirrors.each do |mirror|
      mirror.define_singleton_method(:upload) do |k, io, **opts|
        threads << Thread.current
        super(k, io, **opts)
      end
    end

    @service.mirror key, checksum: checksum

    assert_operator threads.map(&:object_id).uniq.size, :>, 1,
      "Expected uploads to run on multiple threads, got: #{threads.map(&:object_id).uniq.size}"
    @service.mirrors.each { |mirror| assert_equal data, mirror.download(key) }
  ensure
    @service.delete key
  end

  test "URL generation in primary service" do
    filename = ActiveStorage::Filename.new("test.txt")

    freeze_time do
      assert_equal @service.primary.url(@key, expires_in: 2.minutes, disposition: :inline, filename: filename, content_type: "text/plain"),
        @service.url(@key, expires_in: 2.minutes, disposition: :inline, filename: filename, content_type: "text/plain")
    end
  end

  test "path for file in primary service" do
    assert_equal @service.primary.path_for(@key), @service.path_for(@key)
  end
end
