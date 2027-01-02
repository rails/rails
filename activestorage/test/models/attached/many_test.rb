# frozen_string_literal: true

require "test_helper"
require "database/setup"

class ActiveStorage::ManyAttachedTest < ActiveSupport::TestCase
  include ActiveJob::TestHelper

  setup do
    @user = User.create!(name: "Josh")
  end

  teardown do
    ActiveStorage::Blob.all.each(&:delete)
  end

  test "attaching existing blobs to an existing record" do
    @user.highlights.attach create_blob(filename: "funky.jpg"), create_blob(filename: "town.jpg")
    assert_equal "funky.jpg", @user.highlights.first.filename.to_s
    assert_equal "town.jpg", @user.highlights.second.filename.to_s

    assert_not_empty @user.highlights_attachments
    assert_equal 2, @user.highlights_blobs.count
  end

  test "attaching existing blobs from signed IDs to an existing record" do
    @user.highlights.attach create_blob(filename: "funky.jpg").signed_id, create_blob(filename: "town.jpg").signed_id
    assert_equal "funky.jpg", @user.highlights.first.filename.to_s
    assert_equal "town.jpg", @user.highlights.second.filename.to_s
  end

  test "attaching new blobs from Hashes to an existing record" do
    @user.highlights.attach(
      { io: StringIO.new("STUFF"), filename: "funky.jpg", content_type: "image/jpeg" },
      { io: StringIO.new("THINGS"), filename: "town.jpg", content_type: "image/jpeg" })

    assert_equal "funky.jpg", @user.highlights.first.filename.to_s
    assert_equal "town.jpg", @user.highlights.second.filename.to_s
  end

  test "attaching new blobs from uploaded files to an existing record" do
    @user.highlights.attach fixture_file_upload("racecar.jpg"), fixture_file_upload("video.mp4")
    assert_equal "racecar.jpg", @user.highlights.first.filename.to_s
    assert_equal "video.mp4", @user.highlights.second.filename.to_s
  end

  test "attaching existing blobs to an existing, changed record" do
    @user.name = "Tina"
    assert_predicate @user, :changed?

    @user.highlights.attach create_blob(filename: "funky.jpg"), create_blob(filename: "town.jpg")
    assert_equal "funky.jpg", @user.highlights.first.filename.to_s
    assert_equal "town.jpg", @user.highlights.second.filename.to_s
    assert_not @user.highlights.first.persisted?
    assert_not @user.highlights.second.persisted?
    assert_predicate @user, :will_save_change_to_name?

    @user.save!
    assert_equal "funky.jpg", @user.highlights.reload.first.filename.to_s
    assert_equal "town.jpg", @user.highlights.second.filename.to_s
  end

  test "attaching existing blobs from signed IDs to an existing, changed record" do
    @user.name = "Tina"
    assert_predicate @user, :changed?

    @user.highlights.attach create_blob(filename: "funky.jpg").signed_id, create_blob(filename: "town.jpg").signed_id
    assert_equal "funky.jpg", @user.highlights.first.filename.to_s
    assert_equal "town.jpg", @user.highlights.second.filename.to_s
    assert_not @user.highlights.first.persisted?
    assert_not @user.highlights.second.persisted?
    assert_predicate @user, :will_save_change_to_name?

    @user.save!
    assert_equal "funky.jpg", @user.highlights.reload.first.filename.to_s
    assert_equal "town.jpg", @user.highlights.second.filename.to_s
  end

  test "attaching new blobs from Hashes to an existing, changed record" do
    @user.name = "Tina"
    assert_predicate @user, :changed?

    @user.highlights.attach(
      { io: StringIO.new("STUFF"), filename: "funky.jpg", content_type: "image/jpeg" },
      { io: StringIO.new("THINGS"), filename: "town.jpg", content_type: "image/jpeg" })

    assert_equal "funky.jpg", @user.highlights.first.filename.to_s
    assert_equal "town.jpg", @user.highlights.second.filename.to_s
    assert_not @user.highlights.first.persisted?
    assert_not @user.highlights.second.persisted?
    assert_predicate @user, :will_save_change_to_name?

    @user.save!
    assert_equal "funky.jpg", @user.highlights.reload.first.filename.to_s
    assert_equal "town.jpg", @user.highlights.second.filename.to_s
  end

  test "attaching new blobs from uploaded files to an existing, changed record" do
    @user.name = "Tina"
    assert_predicate @user, :changed?

    @user.highlights.attach fixture_file_upload("racecar.jpg"), fixture_file_upload("video.mp4")
    assert_equal "racecar.jpg", @user.highlights.first.filename.to_s
    assert_equal "video.mp4", @user.highlights.second.filename.to_s
    assert_not @user.highlights.first.persisted?
    assert_not @user.highlights.second.persisted?
    assert_predicate @user, :will_save_change_to_name?

    @user.save!
    assert_equal "racecar.jpg", @user.highlights.reload.first.filename.to_s
    assert_equal "video.mp4", @user.highlights.second.filename.to_s
  end

  test "attaching new blobs from uploaded files to an existing, changed record one at a time" do
    @user.name = "Tina"
    assert_predicate @user, :changed?

    @user.highlights.attach fixture_file_upload("racecar.jpg")
    @user.highlights.attach fixture_file_upload("video.mp4")
    assert_equal "racecar.jpg", @user.highlights.first.filename.to_s
    assert_equal "video.mp4", @user.highlights.second.filename.to_s
    assert_not @user.highlights.first.persisted?
    assert_not @user.highlights.second.persisted?
    assert_predicate @user, :will_save_change_to_name?
    assert_false ActiveStorage::Blob.service.exist?(@user.highlights.first.key)
    assert_false ActiveStorage::Blob.service.exist?(@user.highlights.second.key)

    @user.save!
    assert_equal "racecar.jpg", @user.highlights.reload.first.filename.to_s
    assert_equal "video.mp4", @user.highlights.second.filename.to_s
    assert_true ActiveStorage::Blob.service.exist?(@user.highlights.first.key)
    assert_true ActiveStorage::Blob.service.exist?(@user.highlights.second.key)
  end

  test "attaching new blobs within a transaction uploads all the files" do
    @user.highlights.attach fixture_file_upload("image.gif")

    ActiveRecord::Base.transaction do
      @user.highlights.attach fixture_file_upload("racecar.jpg")
      @user.highlights.attach fixture_file_upload("video.mp4")
    end

    assert_equal "image.gif", @user.highlights.first.filename.to_s
    assert_equal "racecar.jpg", @user.highlights.second.filename.to_s
    assert_equal "video.mp4", @user.highlights.third.filename.to_s
    assert_true ActiveStorage::Blob.service.exist?(@user.highlights.first.key)
    assert_true ActiveStorage::Blob.service.exist?(@user.highlights.second.key)
    assert_true ActiveStorage::Blob.service.exist?(@user.highlights.third.key)
  end

  test "attaching many new blobs within a transaction uploads all the files" do
    ActiveRecord::Base.transaction do
      @user.highlights.attach [fixture_file_upload("image.gif"), fixture_file_upload("racecar.jpg")]
      @user.highlights.attach fixture_file_upload("video.mp4")
    end

    assert_equal "image.gif", @user.highlights.first.filename.to_s
    assert_equal "racecar.jpg", @user.highlights.second.filename.to_s
    assert_equal "video.mp4", @user.highlights.third.filename.to_s
    assert_true ActiveStorage::Blob.service.exist?(@user.highlights.first.key)
    assert_true ActiveStorage::Blob.service.exist?(@user.highlights.second.key)
    assert_true ActiveStorage::Blob.service.exist?(@user.highlights.third.key)
  end

  test "attaching many new blobs within a transaction on a dirty record uploads all the files" do
    @user.name = "Tina"

    ActiveRecord::Base.transaction do
      @user.highlights.attach fixture_file_upload("image.gif")
      @user.highlights.attach fixture_file_upload("racecar.jpg")
    end

    @user.highlights.attach fixture_file_upload("video.mp4")
    @user.save

    assert_equal "image.gif", @user.highlights.first.filename.to_s
    assert_equal "racecar.jpg", @user.highlights.second.filename.to_s
    assert_equal "video.mp4", @user.highlights.third.filename.to_s
    assert_true ActiveStorage::Blob.service.exist?(@user.highlights.first.key)
    assert_true ActiveStorage::Blob.service.exist?(@user.highlights.second.key)
    assert_true ActiveStorage::Blob.service.exist?(@user.highlights.third.key)
  end

  test "attaching many new blobs within a transaction on a new record uploads all the files" do
    user = User.create!(name: "John") do |user|
      user.highlights.attach(io: StringIO.new("STUFF"), filename: "funky.jpg", content_type: "image/jpeg")
      user.highlights.attach(io: StringIO.new("THINGS"), filename: "town.jpg", content_type: "image/jpeg")
    end

    assert_equal 2, user.highlights.count
    assert_equal "funky.jpg", user.highlights.first.filename.to_s
    assert_equal "town.jpg", user.highlights.second.filename.to_s
    assert_true ActiveStorage::Blob.service.exist?(user.highlights.first.key)
    assert_true ActiveStorage::Blob.service.exist?(user.highlights.second.key)
  end

  test "attaching new blobs within a transaction create the exact amount of records" do
    assert_difference -> { ActiveStorage::Blob.count }, +2 do
      ActiveRecord::Base.transaction do
        @user.highlights.attach fixture_file_upload("racecar.jpg")
        @user.highlights.attach fixture_file_upload("video.mp4")
      end
    end

    assert_equal 2, @user.highlights.count
    assert_equal "racecar.jpg", @user.highlights.first.filename.to_s
    assert_equal "video.mp4", @user.highlights.second.filename.to_s
    assert_true ActiveStorage::Blob.service.exist?(@user.highlights.first.key)
    assert_true ActiveStorage::Blob.service.exist?(@user.highlights.second.key)
  end

  test "committing a transaction uploads the saved blobs and keeps the ones that aren't saved yet" do
    saved_io = StringIO.new("STUFF")

    ActiveRecord::Base.transaction do
      @user.highlights.attach(io: saved_io, filename: "funky.jpg", content_type: "image/jpeg")
      @user.name = "Tina"
      @user.highlights.attach(io: StringIO.new("THINGS"), filename: "town.jpg", content_type: "image/jpeg")
    end

    saved_io.close
    assert_equal [ "STUFF" ], User.find(@user.id).highlights.map(&:download)

    @user.save!
    assert_equal [ "STUFF", "THINGS" ], @user.reload.highlights.map(&:download)
  end

  test "touching an existing record keeps new blobs that aren't saved yet" do
    @user.highlights = [ fixture_file_upload("racecar.jpg"), fixture_file_upload("video.mp4") ]
    @user.touch
    @user.save!

    assert_equal [ "racecar.jpg", "video.mp4" ], @user.reload.highlights.map { |highlight| highlight.filename.to_s }
    assert ActiveStorage::Blob.service.exist?(@user.highlights.first.key)
    assert ActiveStorage::Blob.service.exist?(@user.highlights.second.key)
  end

  test "touching an existing record keeps a removal that isn't saved yet" do
    @user.highlights.attach create_blob(filename: "funky.jpg"), create_blob(filename: "town.jpg")

    @user.highlights = [ @user.highlights.first.blob ]
    @user.touch
    @user.save!
    assert_equal [ "funky.jpg" ], @user.reload.highlights.map { |highlight| highlight.filename.to_s }

    @user.highlights = []
    @user.touch
    @user.save!

    assert_nil @user.attachment_changes["highlights"]
    assert_not @user.reload.highlights.attached?
  end

  test "replacing new blobs before saving an existing record doesn't upload the replaced ones" do
    @user.highlights = [ fixture_file_upload("racecar.jpg") ]
    replaced_key = @user.highlights.first.key

    @user.highlights = [ fixture_file_upload("video.mp4") ]
    @user.save!

    assert_equal [ "video.mp4" ], @user.reload.highlights.map { |highlight| highlight.filename.to_s }
    assert_not ActiveStorage::Blob.service.exist?(replaced_key)
  end

  test "attaching existing blobs to an existing record one at a time" do
    @user.highlights.attach create_blob(filename: "funky.jpg")
    @user.highlights.attach create_blob(filename: "town.jpg")
    assert_equal "funky.jpg", @user.highlights.first.filename.to_s
    assert_equal "town.jpg", @user.highlights.second.filename.to_s

    @user.reload
    assert_equal "funky.jpg", @user.highlights.first.filename.to_s
    assert_equal "town.jpg", @user.highlights.second.filename.to_s
  end

  test "updating an existing record to attach existing blobs" do
    @user.update! highlights: [ create_file_blob(filename: "racecar.jpg"), create_file_blob(filename: "video.mp4") ]
    assert_equal "racecar.jpg", @user.highlights.first.filename.to_s
    assert_equal "video.mp4", @user.highlights.second.filename.to_s
  end

  test "updating an existing record to attach existing blobs from signed IDs" do
    @user.update! highlights: [ create_blob(filename: "funky.jpg").signed_id, create_blob(filename: "town.jpg").signed_id ]
    assert_equal "funky.jpg", @user.highlights.first.filename.to_s
    assert_equal "town.jpg", @user.highlights.second.filename.to_s
  end

  test "successfully updating an existing record to attach new blobs from uploaded files" do
    @user.highlights = [ fixture_file_upload("racecar.jpg"), fixture_file_upload("video.mp4") ]
    assert_equal "racecar.jpg", @user.highlights.first.filename.to_s
    assert_equal "video.mp4", @user.highlights.second.filename.to_s
    assert_false ActiveStorage::Blob.service.exist?(@user.highlights.first.key)
    assert_false ActiveStorage::Blob.service.exist?(@user.highlights.second.key)

    @user.save!
    assert_true ActiveStorage::Blob.service.exist?(@user.highlights.first.key)
    assert_true ActiveStorage::Blob.service.exist?(@user.highlights.second.key)
  end

  test "unsuccessfully updating an existing record to attach new blobs from uploaded files" do
    assert_not @user.update(name: "", highlights: [ fixture_file_upload("racecar.jpg"), fixture_file_upload("video.mp4") ])
    assert_equal "racecar.jpg", @user.highlights.first.filename.to_s
    assert_equal "video.mp4", @user.highlights.second.filename.to_s
    assert_false ActiveStorage::Blob.service.exist?(@user.highlights.first.key)
    assert_false ActiveStorage::Blob.service.exist?(@user.highlights.second.key)
  end

  test "replacing existing, dependent attachments on an existing record via assign and attach" do
    [ create_blob(filename: "funky.jpg"), create_blob(filename: "town.jpg") ].tap do |old_blobs|
      @user.highlights.attach old_blobs

      @user.highlights = []
      assert_false @user.highlights.attached?

      perform_enqueued_jobs do
        @user.highlights.attach create_blob(filename: "whenever.jpg"), create_blob(filename: "wherever.jpg")
      end

      assert_equal "whenever.jpg", @user.highlights.first.filename.to_s
      assert_equal "wherever.jpg", @user.highlights.second.filename.to_s
      assert_not ActiveStorage::Blob.exists?(old_blobs.first.id)
      assert_not ActiveStorage::Blob.exists?(old_blobs.second.id)
      assert_false ActiveStorage::Blob.service.exist?(old_blobs.first.key)
      assert_false ActiveStorage::Blob.service.exist?(old_blobs.second.key)
    end
  end

  test "replacing existing, independent attachments on an existing record via assign and attach" do
    @user.vlogs.attach create_blob(filename: "funky.mp4"), create_blob(filename: "town.mp4")

    @user.vlogs = []
    assert_false @user.vlogs.attached?

    assert_no_enqueued_jobs only: ActiveStorage::PurgeJob do
      @user.vlogs.attach create_blob(filename: "whenever.mp4"), create_blob(filename: "wherever.mp4")
    end

    assert_equal "whenever.mp4", @user.vlogs.first.filename.to_s
    assert_equal "wherever.mp4", @user.vlogs.second.filename.to_s
  end

  test "replacing attachments with an empty list" do
    @user.highlights = []
    assert_empty @user.highlights
  end

  test "replacing attachments with a list containing empty items" do
    @user.highlights = [""]
    assert_empty @user.highlights
  end

  test "replacing attachments with a list containing a mixture of empty and present items" do
    @user.highlights = [ "", fixture_file_upload("racecar.jpg") ]
    assert_equal 1, @user.highlights.size
    assert_equal "racecar.jpg", @user.highlights.first.filename.to_s
  end

  test "successfully updating an existing record to replace existing, dependent attachments" do
    [ create_blob(filename: "funky.jpg"), create_blob(filename: "town.jpg") ].tap do |old_blobs|
      @user.highlights.attach old_blobs

      perform_enqueued_jobs do
        @user.update! highlights: [ create_blob(filename: "whenever.jpg"), create_blob(filename: "wherever.jpg") ]
      end

      assert_equal "whenever.jpg", @user.highlights.first.filename.to_s
      assert_equal "wherever.jpg", @user.highlights.second.filename.to_s
      assert_not ActiveStorage::Blob.exists?(old_blobs.first.id)
      assert_not ActiveStorage::Blob.exists?(old_blobs.second.id)
      assert_false ActiveStorage::Blob.service.exist?(old_blobs.first.key)
      assert_false ActiveStorage::Blob.service.exist?(old_blobs.second.key)
    end
  end

  test "successfully updating an existing record to replace existing, independent attachments" do
    @user.vlogs.attach create_blob(filename: "funky.mp4"), create_blob(filename: "town.mp4")

    assert_no_enqueued_jobs only: ActiveStorage::PurgeJob do
      @user.update! vlogs: [ create_blob(filename: "whenever.mp4"), create_blob(filename: "wherever.mp4") ]
    end

    assert_equal "whenever.mp4", @user.vlogs.first.filename.to_s
    assert_equal "wherever.mp4", @user.vlogs.second.filename.to_s
  end

  test "unsuccessfully updating an existing record to replace existing attachments" do
    @user.highlights.attach create_blob(filename: "funky.jpg"), create_blob(filename: "town.jpg")

    assert_no_enqueued_jobs do
      assert_not @user.update(name: "", highlights: [ fixture_file_upload("racecar.jpg"), fixture_file_upload("video.mp4") ])
    end

    assert_equal "racecar.jpg", @user.highlights.first.filename.to_s
    assert_equal "video.mp4", @user.highlights.second.filename.to_s
    assert_false ActiveStorage::Blob.service.exist?(@user.highlights.first.key)
    assert_false ActiveStorage::Blob.service.exist?(@user.highlights.second.key)
  end

  test "updating an existing record to attach one new blob and one previously-attached blob" do
    [ create_blob(filename: "funky.jpg"), create_blob(filename: "town.jpg") ].tap do |blobs|
      @user.highlights.attach blobs.first

      perform_enqueued_jobs do
        assert_no_changes -> { @user.highlights_attachments.first.id } do
          @user.update! highlights: blobs
        end
      end

      assert_equal "funky.jpg", @user.highlights.first.filename.to_s
      assert_equal "town.jpg", @user.highlights.second.filename.to_s
      assert_true ActiveStorage::Blob.service.exist?(@user.highlights.first.key)
    end
  end

  test "updating an existing record to keep one of several previously-attached blobs" do
    blobs = [ create_blob(filename: "funky.jpg"), create_blob(filename: "town.jpg"), create_blob(filename: "racecar.jpg") ]
    @user.highlights.attach blobs.reverse
    attachment_id = @user.highlights_attachments.find { |attachment| attachment.blob_id == blobs.first.id }.id

    @user.update! highlights: [ create_blob(filename: "video.mp4"), blobs.first ]

    assert_equal %w[ funky.jpg video.mp4 ], @user.reload.highlights.map { |attachment| attachment.filename.to_s }.sort
    assert_equal attachment_id, @user.highlights_attachments.find_by!(blob: blobs.first).id
  end

  test "assigning new blobs to an existing record does not load its attachments" do
    @user.highlights.attach create_blob(filename: "funky.jpg")
    @user.reload

    @user.highlights = [ fixture_file_upload("racecar.jpg") ]

    assert_not_predicate @user.highlights_attachments, :loaded?
  end

  test "updating an existing record to remove dependent attachments" do
    [ create_blob(filename: "funky.jpg"), create_blob(filename: "town.jpg") ].tap do |blobs|
      @user.highlights.attach blobs

      assert_enqueued_with job: ActiveStorage::PurgeJob, args: [ blobs.first ] do
        assert_enqueued_with job: ActiveStorage::PurgeJob, args: [ blobs.second ] do
          @user.update! highlights: []
        end
      end

      assert_false @user.highlights.attached?
    end
  end

  test "updating an existing record to remove independent attachments" do
    [ create_blob(filename: "funky.mp4"), create_blob(filename: "town.mp4") ].tap do |blobs|
      @user.vlogs.attach blobs

      assert_no_enqueued_jobs only: ActiveStorage::PurgeJob do
        @user.update! vlogs: []
      end

      assert_false @user.vlogs.attached?
    end
  end

  test "updating an existing record with attachments" do
    @user.highlights.attach create_blob(filename: "funky.jpg"), create_blob(filename: "town.jpg")

    assert_difference -> { @user.reload.highlights.count }, -2 do
      @user.update! highlights: []
    end

    assert_difference -> { @user.reload.highlights.count }, 2 do
      @user.update! highlights: [ create_blob(filename: "whenever.jpg"), create_blob(filename: "wherever.jpg") ]
    end

    assert_difference -> { @user.reload.highlights.count }, -2 do
      @user.update! highlights: nil
    end
  end

  test "attaching existing blobs to a new record" do
    User.new(name: "Jason").tap do |user|
      user.highlights.attach create_blob(filename: "funky.jpg"), create_blob(filename: "town.jpg")
      assert_predicate user, :new_record?
      assert_equal "funky.jpg", user.highlights.first.filename.to_s
      assert_equal "town.jpg", user.highlights.second.filename.to_s

      user.save!
      assert_equal "funky.jpg", user.highlights.first.filename.to_s
      assert_equal "town.jpg", user.highlights.second.filename.to_s
    end
  end

  test "attaching an existing blob from a signed ID to a new record" do
    User.new(name: "Jason").tap do |user|
      user.highlights.attach create_blob(filename: "funky.jpg").signed_id
      assert_predicate user, :new_record?
      assert_equal "funky.jpg", user.highlights.first.filename.to_s

      user.save!
      assert_equal "funky.jpg", user.reload.highlights.first.filename.to_s
    end
  end

  test "attaching new blobs from Hashes to a new record" do
    User.new(name: "Jason").tap do |user|
      user.highlights.attach(
        { io: StringIO.new("STUFF"), filename: "funky.jpg", content_type: "image/jpeg" },
        { io: StringIO.new("THINGS"), filename: "town.jpg", content_type: "image/jpeg" })

      assert_predicate user, :new_record?
      assert_predicate user.highlights.first, :new_record?
      assert_predicate user.highlights.second, :new_record?
      assert_predicate user.highlights.first.blob, :new_record?
      assert_predicate user.highlights.second.blob, :new_record?
      assert_equal "funky.jpg", user.highlights.first.filename.to_s
      assert_equal "town.jpg", user.highlights.second.filename.to_s
      assert_false ActiveStorage::Blob.service.exist?(user.highlights.first.key)
      assert_false ActiveStorage::Blob.service.exist?(user.highlights.second.key)

      user.save!
      assert_predicate user.highlights.first, :persisted?
      assert_predicate user.highlights.second, :persisted?
      assert_predicate user.highlights.first.blob, :persisted?
      assert_predicate user.highlights.second.blob, :persisted?
      assert_equal "funky.jpg", user.reload.highlights.first.filename.to_s
      assert_equal "town.jpg", user.highlights.second.filename.to_s
      assert_true ActiveStorage::Blob.service.exist?(user.highlights.first.key)
      assert_true ActiveStorage::Blob.service.exist?(user.highlights.second.key)
    end
  end

  test "attaching new blobs from uploaded files to a new record" do
    User.new(name: "Jason").tap do |user|
      user.highlights.attach fixture_file_upload("racecar.jpg"), fixture_file_upload("video.mp4")
      assert_predicate user, :new_record?
      assert_predicate user.highlights.first, :new_record?
      assert_predicate user.highlights.second, :new_record?
      assert_predicate user.highlights.first.blob, :new_record?
      assert_predicate user.highlights.second.blob, :new_record?
      assert_equal "racecar.jpg", user.highlights.first.filename.to_s
      assert_equal "video.mp4", user.highlights.second.filename.to_s
      assert_false ActiveStorage::Blob.service.exist?(user.highlights.first.key)
      assert_false ActiveStorage::Blob.service.exist?(user.highlights.second.key)

      user.save!
      assert_predicate user.highlights.first, :persisted?
      assert_predicate user.highlights.second, :persisted?
      assert_predicate user.highlights.first.blob, :persisted?
      assert_predicate user.highlights.second.blob, :persisted?
      assert_equal "racecar.jpg", user.reload.highlights.first.filename.to_s
      assert_equal "video.mp4", user.highlights.second.filename.to_s
      assert_true ActiveStorage::Blob.service.exist?(user.highlights.first.key)
      assert_true ActiveStorage::Blob.service.exist?(user.highlights.second.key)
    end
  end

  test "creating a record with existing blobs attached" do
    user = User.create!(name: "Jason", highlights: [ create_blob(filename: "funky.jpg"), create_blob(filename: "town.jpg") ])
    assert_equal "funky.jpg", user.reload.highlights.first.filename.to_s
    assert_equal "town.jpg", user.reload.highlights.second.filename.to_s
  end

  test "creating a record with an existing blob from signed IDs attached" do
    user = User.create!(name: "Jason", highlights: [
      create_blob(filename: "funky.jpg").signed_id, create_blob(filename: "town.jpg").signed_id ])
    assert_equal "funky.jpg", user.reload.highlights.first.filename.to_s
    assert_equal "town.jpg", user.reload.highlights.second.filename.to_s
  end

  test "creating a record with new blobs from uploaded files attached" do
    User.new(name: "Jason", highlights: [ fixture_file_upload("racecar.jpg"), fixture_file_upload("video.mp4") ]).tap do |user|
      assert_predicate user, :new_record?
      assert_predicate user.highlights.first, :new_record?
      assert_predicate user.highlights.second, :new_record?
      assert_predicate user.highlights.first.blob, :new_record?
      assert_predicate user.highlights.second.blob, :new_record?
      assert_equal "racecar.jpg", user.highlights.first.filename.to_s
      assert_equal "video.mp4", user.highlights.second.filename.to_s
      assert_false ActiveStorage::Blob.service.exist?(user.highlights.first.key)
      assert_false ActiveStorage::Blob.service.exist?(user.highlights.second.key)

      user.save!
      assert_equal "racecar.jpg", user.highlights.first.filename.to_s
      assert_equal "video.mp4", user.highlights.second.filename.to_s
    end
  end

  test "creating a record with an unexpected object attached" do
    error = assert_raises(ArgumentError) { User.create!(name: "Jason", highlights: :foo) }
    assert_equal "Could not find or build blob: expected attachable, got :foo", error.message
  end

  test "detaching" do
    [ create_blob(filename: "funky.jpg"), create_blob(filename: "town.jpg") ].tap do |blobs|
      @user.highlights.attach blobs
      assert_true @user.highlights.attached?

      perform_enqueued_jobs do
        @user.highlights.detach
      end

      assert_false @user.highlights.attached?
      assert ActiveStorage::Blob.exists?(blobs.first.id)
      assert ActiveStorage::Blob.exists?(blobs.second.id)
      assert_true ActiveStorage::Blob.service.exist?(blobs.first.key)
      assert_true ActiveStorage::Blob.service.exist?(blobs.second.key)
    end
  end

  test "detaching when record is not persisted" do
    [ create_blob(filename: "funky.jpg"), create_blob(filename: "town.jpg") ].tap do |blobs|
      user = User.new
      user.highlights.attach blobs
      assert_true user.highlights.attached?

      perform_enqueued_jobs do
        user.highlights.detach
      end

      assert_false user.highlights.attached?
      assert ActiveStorage::Blob.exists?(blobs.first.id)
      assert ActiveStorage::Blob.exists?(blobs.second.id)
      assert_true ActiveStorage::Blob.service.exist?(blobs.first.key)
      assert_true ActiveStorage::Blob.service.exist?(blobs.second.key)
    end
  end

  test "purging" do
    [ create_blob(filename: "funky.jpg"), create_blob(filename: "town.jpg") ].tap do |blobs|
      @user.highlights.attach blobs
      assert_true @user.highlights.attached?

      assert_changes -> { @user.updated_at } do
        @user.highlights.purge
      end
      assert_false @user.highlights.attached?
      assert_not ActiveStorage::Blob.exists?(blobs.first.id)
      assert_not ActiveStorage::Blob.exists?(blobs.second.id)
      assert_false ActiveStorage::Blob.service.exist?(blobs.first.key)
      assert_false ActiveStorage::Blob.service.exist?(blobs.second.key)
    end
  end

  test "purging attachment with shared blobs" do
    [
      create_blob(filename: "funky.jpg"),
      create_blob(filename: "town.jpg"),
      create_blob(filename: "worm.jpg")
    ].tap do |blobs|
      @user.highlights.attach blobs
      assert_true @user.highlights.attached?

      another_user = User.create!(name: "John")
      shared_blobs = [blobs.second, blobs.third]
      another_user.highlights.attach shared_blobs
      assert_true another_user.highlights.attached?

      @user.highlights.purge
      assert_false @user.highlights.attached?

      assert_not ActiveStorage::Blob.exists?(blobs.first.id)
      assert ActiveStorage::Blob.exists?(blobs.second.id)
      assert ActiveStorage::Blob.exists?(blobs.third.id)

      assert_false ActiveStorage::Blob.service.exist?(blobs.first.key)
      assert_true ActiveStorage::Blob.service.exist?(blobs.second.key)
      assert_true ActiveStorage::Blob.service.exist?(blobs.third.key)
    end
  end

  test "purging when record is not persisted" do
    [ create_blob(filename: "funky.jpg"), create_blob(filename: "town.jpg") ].tap do |blobs|
      user = User.new
      user.highlights.attach blobs
      assert_true user.highlights.attached?

      attachments = user.highlights.attachments
      user.highlights.purge

      assert_false user.highlights.attached?
      assert attachments.all?(&:destroyed?)
      blobs.each do |blob|
        assert_not ActiveStorage::Blob.exists?(blob.id)
        assert_false ActiveStorage::Blob.service.exist?(blob.key)
      end
    end
  end

  test "purging delete changes when record is not persisted" do
    user = User.new
    user.highlights = []

    user.highlights.purge

    assert_nil user.attachment_changes["highlights"]
  end

  test "purge attached blobs now when the record is destroyed" do
    @user.favorites.attach create_blob(filename: "funky.jpg"), create_blob(filename: "wonky.jpg")
    favorite_keys = @user.favorites.collect(&:key)

    @user.reload.destroy

    assert_nil ActiveStorage::Blob.find_by(key: favorite_keys.first)
    assert_false ActiveStorage::Blob.service.exist?(favorite_keys.first)

    assert_nil ActiveStorage::Blob.find_by(key: favorite_keys.second)
    assert_false ActiveStorage::Blob.service.exist?(favorite_keys.second)
  end

  test "purging later" do
    [ create_blob(filename: "funky.jpg"), create_blob(filename: "town.jpg") ].tap do |blobs|
      @user.highlights.attach blobs
      assert_true @user.highlights.attached?

      perform_enqueued_jobs do
        assert_changes -> { @user.updated_at } do
          @user.highlights.purge_later
        end
      end

      assert_false @user.highlights.attached?
      assert_not ActiveStorage::Blob.exists?(blobs.first.id)
      assert_not ActiveStorage::Blob.exists?(blobs.second.id)
      assert_false ActiveStorage::Blob.service.exist?(blobs.first.key)
      assert_false ActiveStorage::Blob.service.exist?(blobs.second.key)
    end
  end

  test "purging attachment later with shared blobs" do
    [
      create_blob(filename: "funky.jpg"),
      create_blob(filename: "town.jpg"),
      create_blob(filename: "worm.jpg")
    ].tap do |blobs|
      @user.highlights.attach blobs
      assert_true @user.highlights.attached?

      another_user = User.create!(name: "John")
      shared_blobs = [blobs.second, blobs.third]
      another_user.highlights.attach shared_blobs
      assert_true another_user.highlights.attached?

      perform_enqueued_jobs do
        @user.highlights.purge_later
      end

      assert_false @user.highlights.attached?
      assert_not ActiveStorage::Blob.exists?(blobs.first.id)
      assert ActiveStorage::Blob.exists?(blobs.second.id)
      assert ActiveStorage::Blob.exists?(blobs.third.id)

      assert_false ActiveStorage::Blob.service.exist?(blobs.first.key)
      assert_true ActiveStorage::Blob.service.exist?(blobs.second.key)
      assert_true ActiveStorage::Blob.service.exist?(blobs.third.key)
    end
  end

  test "purging attachment later when record is not persisted" do
    [ create_blob(filename: "funky.jpg"), create_blob(filename: "town.jpg") ].tap do |blobs|
      user = User.new
      user.highlights.attach blobs
      assert_true user.highlights.attached?

      perform_enqueued_jobs do
        user.highlights.purge_later
      end

      assert_false user.highlights.attached?
      blobs.each do |blob|
        assert_not ActiveStorage::Blob.exists?(blob.id)
        assert_false ActiveStorage::Blob.service.exist?(blob.key)
      end
    end
  end

  test "purging dependent attachment later on destroy" do
    [ create_blob(filename: "funky.jpg"), create_blob(filename: "town.jpg") ].tap do |blobs|
      @user.highlights.attach blobs

      perform_enqueued_jobs do
        @user.destroy!
      end

      assert_not ActiveStorage::Blob.exists?(blobs.first.id)
      assert_not ActiveStorage::Blob.exists?(blobs.second.id)
      assert_false ActiveStorage::Blob.service.exist?(blobs.first.key)
      assert_false ActiveStorage::Blob.service.exist?(blobs.second.key)
    end
  end

  test "not purging independent attachment on destroy" do
    [ create_blob(filename: "funky.mp4"), create_blob(filename: "town.mp4") ].tap do |blobs|
      @user.vlogs.attach blobs

      assert_no_enqueued_jobs do
        @user.destroy!
      end
    end
  end

  test "duped record does not share attachments" do
    @user.highlights.attach [ create_blob(filename: "funky.jpg") ]

    assert_not_equal @user.highlights.first, @user.dup.highlights.first
  end

  test "duped record does not share attachment changes" do
    @user.highlights.attach [ create_blob(filename: "funky.jpg") ]
    assert_not_predicate @user, :changed_for_autosave?

    @user.dup.highlights.attach [ create_blob(filename: "town.mp4") ]
    assert_not_predicate @user, :changed_for_autosave?
  end

  test "clearing change on reload" do
    @user.highlights = [ create_blob(filename: "funky.jpg"), create_blob(filename: "town.jpg") ]
    assert_true @user.highlights.attached?

    @user.reload
    assert_false @user.highlights.attached?
  end

  test "overriding attached reader" do
    @user.highlights.attach create_blob(filename: "funky.jpg"), create_blob(filename: "town.jpg")

    assert_equal "funky.jpg", @user.highlights.first.filename.to_s
    assert_equal "town.jpg", @user.highlights.second.filename.to_s

    begin
      User.class_eval do
        def highlights
          super.reverse
        end
      end

      assert_equal "town.jpg", @user.highlights.first.filename.to_s
      assert_equal "funky.jpg", @user.highlights.second.filename.to_s
    ensure
      User.remove_method :highlights
    end
  end

  test "attaching a new blob from a Hash with a custom service" do
    with_service("mirror") do
      @user.highlights.attach io: StringIO.new("STUFF"), filename: "town.jpg", content_type: "image/jpeg"
      @user.vlogs.attach io: StringIO.new("STUFF"), filename: "town.jpg", content_type: "image/jpeg"

      assert_instance_of ActiveStorage::Service::MirrorService, @user.highlights.first.service
      assert_instance_of ActiveStorage::Service::DiskService, @user.vlogs.first.service
    end
  end

  test "attaching a new blob from an uploaded file with a custom service" do
    with_service("mirror") do
      @user.highlights.attach fixture_file_upload("racecar.jpg")
      @user.vlogs.attach fixture_file_upload("racecar.jpg")

      assert_instance_of ActiveStorage::Service::MirrorService, @user.highlights.first.service
      assert_instance_of ActiveStorage::Service::DiskService, @user.vlogs.first.service
    end
  end

  test "attaching a new blob from an uploaded file with a service defined at runtime" do
    extra_attached = Class.new(User) do
      def self.name; superclass.name; end

      has_many_attached :signatures, service: ->(user) { "disk_#{user.mirror_region}" }

      def mirror_region
        :mirror_2
      end
    end

    @user = @user.becomes(extra_attached)

    @user.signatures.attach fixture_file_upload("cropped.pdf")
    assert_equal :disk_mirror_2, @user.signatures.first.service.name
  end

  test "passing other options to the attachment association" do
    extra_attached = Class.new(User) do
      def self.name; superclass.name; end

      has_many_attached :signatures, deprecated: true
    end

    assert_predicate(extra_attached.reflect_on_association(:signatures_attachments), :deprecated?)
    assert_not_predicate(extra_attached.reflect_on_association(:signatures_blobs), :deprecated?)
  end

  test "attaching blobs to a persisted, unchanged, and valid record, returns the attachments" do
    @user.highlights.attach create_blob(filename: "racecar.jpg")
    return_value = @user.highlights.attach create_blob(filename: "funky.jpg"), create_blob(filename: "town.jpg")
    assert_equal @user.highlights, return_value
  end

  test "attaching blobs to a persisted, unchanged, and invalid record, returns nil" do
    @user.update_attribute(:name, nil)
    assert_not @user.valid?

    @user.highlights.attach create_blob(filename: "racecar.jpg")
    return_value = @user.highlights.attach create_blob(filename: "funky.jpg"), create_blob(filename: "town.jpg")
    assert_nil return_value
  end

  test "raises error when calling attach! to attach blobs to a persisted, unchanged, and invalid record" do
    @user.update_attribute(:name, nil)
    assert_not @user.valid?

    assert_raises(ActiveRecord::RecordNotSaved) do
      @user.highlights.attach! create_blob(filename: "racecar.jpg"), create_blob(filename: "funky.jpg"), create_blob(filename: "town.jpg")
    end
  end

  test "attaching blobs to a changed record, returns the attachments" do
    @user.name = "Tina"
    @user.highlights.attach create_blob(filename: "racecar.jpg")
    return_value = @user.highlights.attach create_blob(filename: "funky.jpg"), create_blob(filename: "town.jpg")
    assert_equal @user.highlights, return_value
  end

  test "attaching blobs to a non persisted record, returns the attachments" do
    user = User.new(name: "John")
    user.highlights.attach create_blob(filename: "racecar.jpg")
    return_value = user.highlights.attach create_blob(filename: "funky.jpg"), create_blob(filename: "town.jpg")
    assert_equal user.highlights, return_value
  end

  test "raises error when global service configuration is missing" do
    Rails.configuration.active_storage.stub(:service, nil) do
      error = assert_raises RuntimeError do
        User.class_eval do
          has_many_attached :featured_photos
        end
      end

      assert_match(/Missing Active Storage service name. Specify Active Storage service name for config.active_storage.service in config\/environments\/test.rb/, error.message)
    end
  end

  test "raises error when misconfigured service is passed" do
    error = assert_raises ArgumentError do
      User.class_eval do
        has_many_attached :featured_photos, service: :unknown
      end
    end

    assert_match(/Cannot configure service :unknown for User#featured_photos/, error.message)
  end

  test "raises error when misconfigured service is defined at runtime" do
    extra_attached = Class.new(User) do
      def self.name; superclass.name; end

      has_many_attached :featured_vlogs, service: ->(*) { :unknown }
    end

    @user = @user.becomes(extra_attached)

    assert_raises match: /Cannot configure service :unknown for .+#featured_vlog/ do
      @user.featured_vlogs.attach fixture_file_upload("video.mp4")
    end
  end

  test "creating variation by variation name" do
    assert_no_enqueued_jobs only: ActiveStorage::TransformJob do
      @user.highlights_with_variants.attach fixture_file_upload("racecar.jpg")
    end
    variant = @user.highlights_with_variants.first.variant(:thumb).processed

    image = read_image(variant)
    assert_equal "JPEG", image.type
    assert_equal 100, image.width
    assert_equal 67, image.height
  end

  test "creating variation with dynamic transformations" do
    extra_attached = Class.new(User) do
      def self.name; superclass.name; end

      attr_accessor :thumb_size

      has_many_attached :highlights_with_dynamic do |attachable|
        attachable.variant :thumb, resize_to_limit: :thumb_size.to_proc
        attachable.variant :thumb_lambda, resize_to_limit: ->(user) { user.thumb_size }
      end
    end

    @user = @user.becomes(extra_attached)
    @user.thumb_size = [100, 100]

    @user.highlights_with_dynamic.attach fixture_file_upload("racecar.jpg")

    highlight = @user.highlights_with_dynamic.first

    assert_equal({ format: "jpg", resize_to_limit: [100, 100] }, highlight.variant(:thumb).variation.transformations)
    assert_equal({ format: "jpg", resize_to_limit: [100, 100] }, highlight.variant(:thumb_lambda).variation.transformations)

    @user.thumb_size = [200, 200]

    assert_equal({ format: "jpg", resize_to_limit: [200, 200] }, highlight.variant(:thumb).variation.transformations)
    assert_equal({ format: "jpg", resize_to_limit: [200, 200] }, highlight.variant(:thumb_lambda).variation.transformations)
  end

  test "creating variation does not evaluate symbol transformation values" do
    extra_attached = Class.new(User) do
      def self.name; superclass.name; end

      has_many_attached :highlights_as_png do |attachable|
        attachable.variant :thumb, resize_to_limit: [100, 100], format: :png
      end
    end

    @user = @user.becomes(extra_attached)
    @user.highlights_as_png.attach fixture_file_upload("racecar.jpg")

    variation = @user.highlights_as_png.first.variant(:thumb).variation

    assert_equal({ format: :png, resize_to_limit: [100, 100] }, variation.transformations)
  end

  test "raises error when unknown variant name is used to generate variant" do
    @user.highlights_with_variants.attach fixture_file_upload("racecar.jpg")

    error = assert_raises ArgumentError do
      @user.highlights_with_variants.first.variant(:unknown).processed
    end

    assert_match(/Cannot find variant :unknown for User#highlights_with_variants/, error.message)
  end

  test "creating preview by variation name" do
    @user.highlights_with_variants.attach fixture_file_upload("report.pdf")
    preview = @user.highlights_with_variants.first.preview(:thumb).processed

    image = read_image(preview.send(:variant))
    assert_equal "PNG", image.type
    assert_equal 77, image.width
    assert_equal 100, image.height
  end

  test "raises error when unknown variant name is used to generate preview" do
    @user.highlights_with_variants.attach fixture_file_upload("report.pdf")

    error = assert_raises ArgumentError do
      @user.highlights_with_variants.first.preview(:unknown).processed
    end

    assert_match(/Cannot find variant :unknown for User#highlights_with_variants/, error.message)
  end

  test "creating representation by variation name" do
    @user.highlights_with_variants.attach fixture_file_upload("racecar.jpg")
    variant = @user.highlights_with_variants.first.representation(:thumb).processed

    image = read_image(variant)
    assert_equal "JPEG", image.type
    assert_equal 100, image.width
    assert_equal 67, image.height
  end

  test "raises error when unknown variant name is used to generate representation" do
    @user.highlights_with_variants.attach fixture_file_upload("racecar.jpg")

    error = assert_raises ArgumentError do
      @user.highlights_with_variants.first.representation(:unknown).processed
    end

    assert_match(/Cannot find variant :unknown for User#highlights_with_variants/, error.message)
  end

  test "successfully attaches new blobs and destroys attachments marked for destruction via nested attributes" do
    town_blob = create_blob(filename: "town.jpg")
    @user.highlights.attach(town_blob)
    @user.reload

    racecar_blob = fixture_file_upload("racecar.jpg")
    attachment_id = town_blob.attachments.find_by!(record: @user).id
    @user.update(
      highlights: [racecar_blob],
      highlights_attachments_attributes: [{ id: attachment_id, _destroy: true }]
    )

    assert_true @user.reload.highlights.attached?
    assert_equal 1, @user.highlights.count
    assert_equal "racecar.jpg", @user.highlights.blobs.first.filename.to_s
  end

  test "getting the combined byte size of persisted attachments" do
    blobs = [ create_blob(filename: "funky.jpg"), create_blob(filename: "town.jpg") ]
    @user.highlights.attach(blobs)

    assert_equal blobs.sum(&:byte_size), @user.highlights.byte_size
  end

  test "getting the combined byte size of non persisted attachments" do
    blobs = [ create_blob(filename: "funky.jpg"), create_blob(filename: "town.jpg") ]
    @user.highlights = blobs

    assert_equal blobs.sum(&:byte_size), @user.highlights.byte_size
  end

  test "as_json returns an empty array when no attachments are present" do
    assert_equal [], @user.highlights.as_json
  end

  test "as_json returns the attachment records when attached" do
    @user.highlights.attach(create_blob(filename: "funky.jpg"))
    assert_equal @user.highlights_attachments.as_json, @user.highlights.as_json
  end

  test "to_json on the record does not stack overflow when an attribute shadows the many-attached name" do
    @user.highlights.attach(create_blob(filename: "funky.jpg"))
    user = User.select("name AS highlights").find(@user.id)
    assert_nothing_raised { user.to_json }
  end

  test "preserves attachment changes when using STI" do
    user = User.new(name: "John", highlights: [create_blob(filename: "funky.jpg")])
    special_user = user.becomes(SpecialUser)
    assert_true special_user.highlights.attached?
  end
end
