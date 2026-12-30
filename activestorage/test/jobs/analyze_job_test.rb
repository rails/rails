# frozen_string_literal: true

require "test_helper"
require "database/setup"

class ActiveStorage::AnalyzeJobTest < ActiveJob::TestCase
  setup { @blob = create_blob }

  test "ignores missing blob" do
    @blob.purge

    perform_enqueued_jobs do
      assert_nothing_raised do
        ActiveStorage::AnalyzeJob.perform_later @blob
      end
    end
  end

  test "raises when the blob's file is missing" do
    blob = create_file_blob(filename: "racecar.jpg")
    blob.service.delete(blob.key)

    assert_raises(ActiveStorage::FileNotFoundError) do
      ActiveStorage::AnalyzeJob.perform_now blob
    end
  end
end
