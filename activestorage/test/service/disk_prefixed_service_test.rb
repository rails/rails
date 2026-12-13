# frozen_string_literal: true

require "service/shared_service_tests"

class ActiveStorage::Service::DiskPrefixedServiceTest < ActiveSupport::TestCase
  ROOT = Dir.mktmpdir("active_storage_tests_prefixed")

  tmp_config = {
    tmp_prefixed: { service: "Disk", root: ROOT, prefix: "prefixed/path" },
    tmp: { service: "Disk", root: ROOT }
  }
  SERVICE = ActiveStorage::Service.configure(:tmp_prefixed, tmp_config)
  UNPREFIXED_SERVICE = ActiveStorage::Service.configure(:tmp, tmp_config)

  include ActiveStorage::Service::SharedServiceTests

  test "prefix" do
    assert_equal "prefixed/path", @service.prefix
    assert_nil UNPREFIXED_SERVICE.prefix
  end

  test "storing files under the prefix" do
    assert File.exist?(File.join(ROOT, "prefixed/path", @key[0..1], @key[2..3], @key))
    assert_not UNPREFIXED_SERVICE.exist?(@key)
  end

  test "deleting by key prefix stays within the service prefix" do
    key = SecureRandom.base58(24)
    @service.upload "#{key}/a", StringIO.new("prefixed")
    UNPREFIXED_SERVICE.upload "#{key}/a", StringIO.new("unprefixed")

    @service.delete_prefixed("#{key}/")

    assert_not @service.exist?("#{key}/a")
    assert_equal "unprefixed", UNPREFIXED_SERVICE.download("#{key}/a")
  ensure
    UNPREFIXED_SERVICE.delete("#{key}/a")
  end

  test "leading and trailing slashes are removed from the prefix" do
    assert_equal "prefixed/path", build_service(prefix: "/prefixed/path/").prefix
  end

  test "blank prefix" do
    assert_nil build_service(prefix: "").prefix
    assert_nil build_service(prefix: nil).prefix
  end

  test "symbol and pathname prefixes" do
    assert_equal "prefixed", build_service(prefix: :prefixed).prefix
    assert_equal "prefixed/path", build_service(prefix: Pathname("prefixed/path")).prefix
  end

  test "prefix with empty or relative segments is rejected" do
    [ "..", "prefixed/../path", "prefixed/./path", "prefixed//path" ].each do |prefix|
      assert_raises(ArgumentError, prefix) { build_service(prefix: prefix) }
    end
  end

  test "prefix with control characters is rejected" do
    [ "prefixed\0path", "prefixed\n", "prefixed\tpath" ].each do |prefix|
      assert_raises(ArgumentError, prefix.inspect) { build_service(prefix: prefix) }
    end
  end

  test "prefix that is not a string, symbol, or pathname is rejected" do
    [ false, 2026, [ "prefixed", "path" ], { path: "prefixed" } ].each do |prefix|
      assert_raises(ArgumentError, prefix.inspect) { build_service(prefix: prefix) }
    end
  end

  private
    def build_service(prefix:)
      ActiveStorage::Service.configure(:tmp, tmp: { service: "Disk", root: ROOT, prefix: prefix })
    end
end
