# frozen_string_literal: true

require "test_helper"

class ActiveStorage::ServiceTest < ActiveSupport::TestCase
  test "open cleans up the tempfile when downloading fails" do
    service = ActiveStorage::Blob.service
    file = Tempfile.new("download")
    path = file.path

    Tempfile.stub(:new, file) do
      assert_raises ActiveStorage::FileNotFoundError do
        service.open("missing") { flunk "unexpected yield" }
      end
    end
    assert_predicate file, :closed?
    assert_not File.exist?(path)
  ensure
    file&.close!
  end

  test "open without a block cleans up the tempfile when verification fails" do
    service = ActiveStorage::Blob.service
    key = SecureRandom.base58(28)
    service.upload(key, StringIO.new("data"))
    file = Tempfile.new("download")
    path = file.path

    Tempfile.stub(:new, file) do
      assert_raises(ActiveStorage::IntegrityError) { service.open(key, checksum: "mismatch") }
    end
    assert_predicate file, :closed?
    assert_not File.exist?(path)
  ensure
    file&.close!
    service.delete(key)
  end

  test "inspect attributes" do
    config = {
      local: { service: "Disk", root: "/tmp/active_storage_service_test" },
      tmp: { service: "Disk", root: "/tmp/active_storage_service_test_tmp" },
    }

    service = ActiveStorage::Service.configure(:local, config)
    assert_match(/#<ActiveStorage::Service::DiskService name=:local>/, service.inspect)

    service = ActiveStorage::Service.new
    assert_match(/#<ActiveStorage::Service>/, service.inspect)
  end
end
