# frozen_string_literal: true

require "test_helper"
require "database/setup"

class ActiveStorage::AttachedTransactionTest < ActiveSupport::TestCase
  include ActiveJob::TestHelper

  self.use_transactional_tests = false

  setup do
    @user = User.create!(name: "Josh")
  end

  teardown do
    @user.destroy!
    ActiveStorage::Blob.all.each(&:purge)
  end

  test "touching a record after a rolled back save keeps the new blobs" do
    @user.avatar = { io: StringIO.new("STUFF"), filename: "funky.jpg", content_type: "image/jpeg" }
    @user.highlights = [ { io: StringIO.new("THINGS"), filename: "town.jpg", content_type: "image/jpeg" } ]

    ActiveRecord::Base.transaction do
      @user.save!
      raise ActiveRecord::Rollback
    end

    @user.touch
    @user.save!

    assert_equal "STUFF", @user.reload.avatar.download
    assert_equal [ "THINGS" ], @user.highlights.map(&:download)
  end
end
