# frozen_string_literal: true

require "test_helper"
require "database/setup"

class ActiveStorage::StrictLoadingTest < ActiveSupport::TestCase
  class Admin < User
    has_one_attached :image, strict_loading: true
    has_many_attached :images, strict_loading: true
    has_one_attached :document
  end

  setup do
    Admin.create!(name: "David")
  end

  test "has_one_attached raises if strict loading and lazy loading" do
    assert_raises ActiveRecord::StrictLoadingViolationError do
      admins = Admin.all
      admins.as_json(include: :image)
    end
  end

  test "touch does not load a pending attachment from a signed ID" do
    admin = Admin.first
    admin.image = create_blob.signed_id

    assert admin.touch
    assert_not admin.association(:image_blob).loaded?
    assert admin.attachment_changes.key?("image")
  end

  test "a pending strict attachment does not interrupt another attachment's upload" do
    admin = Admin.first
    signed_id = create_blob.signed_id

    Admin.transaction do
      admin.document.attach(io: StringIO.new("Document"), filename: "doc.txt")
      admin.image = signed_id
    end

    assert_equal "Document", Admin.find(admin.id).document.download
    assert admin.attachment_changes.key?("image")
  end

  test "has_many_attached raises if strict loading and lazy loading" do
    assert_raises ActiveRecord::StrictLoadingViolationError do
      admins = Admin.all
      admins.as_json(include: :images)
    end
  end
end
