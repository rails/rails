# frozen_string_literal: true

require "test_helper"
require "active_storage/service/s3_service"

# Runs against stubbed S3 responses, so it needs no S3 configuration and can
# reproduce an object disappearing between two requests.
class ActiveStorage::Service::S3ServiceStubbedTest < ActiveSupport::TestCase
  test "streaming an object deleted after the existence check raises FileNotFoundError" do
    service = build_service(head_object: { content_length: 10 }, get_object: "NoSuchKey")

    assert_raises(ActiveStorage::FileNotFoundError) do
      service.download("key") { }
    end
  end

  test "streaming an object deleted before its size is read raises FileNotFoundError" do
    service = build_service(head_object: [ { content_length: 10 }, "NotFound" ])

    assert_raises(ActiveStorage::FileNotFoundError) do
      service.download("key") { }
    end
  end

  private
    def build_service(stub_responses)
      ActiveStorage::Service::S3Service.new(
        bucket: "bucket", region: "us-east-1",
        access_key_id: "id", secret_access_key: "secret",
        stub_responses: stub_responses
      )
    end
end
