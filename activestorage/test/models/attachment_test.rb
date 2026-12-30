# frozen_string_literal: true

require "test_helper"
require "database/setup"
require "active_support/testing/method_call_assertions"

class ExtensionRecordingTransformer < ActiveStorage::Transformers::Transformer # :nodoc:
  cattr_accessor :source_paths, default: []

  private
    def process(file, format:)
      self.class.source_paths << file.path
      Tempfile.new([ "recorded", ".png" ], binmode: true)
    end
end

class FailingTransformer < ActiveStorage::Transformers::Transformer # :nodoc:
  class Error < StandardError; end

  private
    def process(file, format:)
      raise Error
    end
end

class FailingAnalyzer < ActiveStorage::Analyzer # :nodoc:
  class Error < StandardError; end

  def self.accept?(blob)
    true
  end

  def metadata
    raise Error
  end
end

class CustomMetadataAnalyzer < ActiveStorage::Analyzer # :nodoc:
  def self.accept?(blob)
    true
  end

  def metadata
    download_blob_to_tempfile { |file| { custom: { "size" => file.size.to_s } } }
  end
end

class ActiveStorage::AttachmentTest < ActiveSupport::TestCase
  include ActiveJob::TestHelper

  setup do
    @user = User.create!(name: "Josh")
  end

  teardown { ActiveStorage::Blob.all.each(&:delete) }

  test "analyzing a directly-uploaded blob after attaching it" do
    blob = directly_upload_file_blob(filename: "racecar.jpg")
    assert_not blob.analyzed?

    perform_enqueued_jobs do
      @user.highlights.attach(blob)
    end

    assert_predicate blob.reload, :analyzed?
    assert_equal 4104, blob.metadata[:width]
    assert_equal 2736, blob.metadata[:height]
  end

  test "attaching an un-analyzable blob" do
    blob = create_blob(filename: "blank.txt")

    assert_not_predicate blob, :analyzed?

    assert_no_enqueued_jobs only: ActiveStorage::AnalyzeJob do
      @user.highlights.attach(blob)
    end

    assert_predicate blob.reload, :analyzed?
  end

  test "attaching a blob doesn't touch the record" do
    data = "Something else entirely!"
    io = StringIO.new(data)
    blob = create_blob_before_direct_upload byte_size: data.size, checksum: OpenSSL::Digest::MD5.base64digest(data)
    blob.upload(io)

    user = User.create!(
      name: "Roger",
      avatar: blob.attachable_signed_id,
      record_callbacks: true,
    )

    assert_equal(1, user.callback_counter)
  end

  test "attaching a blob to a record works when ActiveStorage.touch_attachment_records is false" do
    ActiveStorage.with(touch_attachment_records: false) do
      data = "Something else entirely!"
      io = StringIO.new(data)
      blob = create_blob_before_direct_upload byte_size: data.size, checksum: ActiveStorage.checksum_implementation.base64digest(data)
      blob.upload(io)

      assert_nothing_raised do
        User.create!(
          name: "Roger",
          avatar: blob.attachable_signed_id,
          record_callbacks: true,
        )
      end
    end
  end

  test "attaching a record doesn't reset the previously_new_record flag" do
    @user.highlights.attach(io: ::StringIO.new("dummy"), filename: "dummy.txt")

    assert(@user.notification_sent)
  end

  test "mirroring a directly-uploaded blob after attaching it" do
    with_service("mirror") do
      blob = directly_upload_file_blob
      assert_false ActiveStorage::Blob.service.mirrors.second.exist?(blob.key)

      perform_enqueued_jobs do
        @user.highlights.attach(blob)
      end

      assert_true ActiveStorage::Blob.service.mirrors.second.exist?(blob.key)
    end
  end

  test "directly-uploaded blob identification for one attached occurs before validation" do
    blob = directly_upload_file_blob(filename: "racecar.jpg", content_type: "application/octet-stream")

    assert_blob_identified_before_owner_validated(@user, blob, "image/jpeg") do
      @user.avatar.attach(blob)
    end
  end

  test "directly-uploaded blob identification for many attached occurs before validation" do
    blob = directly_upload_file_blob(filename: "racecar.jpg", content_type: "application/octet-stream")

    assert_blob_identified_before_owner_validated(@user, blob, "image/jpeg") do
      @user.highlights.attach(blob)
    end
  end

  test "directly-uploaded blob identification for one attached occurs outside transaction" do
    blob = directly_upload_file_blob(filename: "racecar.jpg")

    assert_blob_identified_outside_transaction(blob) do
      @user.avatar.attach(blob)
    end
  end

  test "directly-uploaded blob identification for many attached occurs outside transaction" do
    blob = directly_upload_file_blob(filename: "racecar.jpg")

    assert_blob_identified_outside_transaction(blob) do
      @user.highlights.attach(blob)
    end
  end

  test "getting a signed blob ID from an attachment" do
    blob = create_blob
    @user.avatar.attach(blob)

    signed_id = @user.avatar.signed_id
    assert_equal blob, ActiveStorage::Blob.find_signed!(signed_id)
    assert_equal blob, ActiveStorage::Blob.find_signed(signed_id)
  end

  test "getting a signed blob ID from an attachment with a custom purpose" do
    blob = create_blob
    @user.avatar.attach(blob)

    signed_id = @user.avatar.signed_id(purpose: :custom_purpose)
    assert_equal blob, ActiveStorage::Blob.find_signed!(signed_id, purpose: :custom_purpose)
  end

  test "finding a blob from its attachable signed ID without a purpose is deprecated when attachable signed IDs are not required" do
    blob = create_blob

    with_require_attachable_signed_id(false) do
      assert_deprecated(ActiveStorage.deprecator) do
        assert_equal blob, ActiveStorage::Blob.find_signed(blob.attachable_signed_id)
      end

      assert_deprecated(ActiveStorage.deprecator) do
        assert_equal blob, ActiveStorage::Blob.find_signed!(blob.attachable_signed_id)
      end
    end
  end

  test "finding a blob from its attachable signed ID accepts the default purpose as a string when attachable signed IDs are not required" do
    blob = create_blob

    with_require_attachable_signed_id(false) do
      assert_deprecated(ActiveStorage.deprecator) do
        assert_equal blob, ActiveStorage::Blob.find_signed(blob.attachable_signed_id, purpose: "blob_id")
      end
    end
  end

  test "finding a blob is not deprecated when attachable signed IDs are not required and no attachable signed ID is given" do
    blob = create_blob

    with_require_attachable_signed_id(false) do
      assert_not_deprecated(ActiveStorage.deprecator) do
        assert_equal blob, ActiveStorage::Blob.find_signed(blob.signed_id)
        assert_nil ActiveStorage::Blob.find_signed("garbage")
      end
    end
  end

  test "finding a blob from its attachable signed ID without a purpose fails when attachable signed IDs are required" do
    blob = create_blob

    with_require_attachable_signed_id(true) do
      assert_nil ActiveStorage::Blob.find_signed(blob.attachable_signed_id)

      assert_raises(ActiveSupport::MessageVerifier::InvalidSignature) do
        ActiveStorage::Blob.find_signed!(blob.attachable_signed_id)
      end
    end
  end

  test "finding a blob from its attachable signed ID with the attachable purpose is not deprecated" do
    blob = create_blob

    [ true, false ].each do |required|
      with_require_attachable_signed_id(required) do
        assert_not_deprecated(ActiveStorage.deprecator) do
          assert_equal blob, ActiveStorage::Blob.find_signed(blob.attachable_signed_id, purpose: :attachable)
          assert_equal blob, ActiveStorage::Blob.find_signed!(blob.attachable_signed_id, purpose: :attachable)
        end
      end
    end
  end

  test "finding a blob from an attachable signed ID with another purpose fails when attachable signed IDs are not required" do
    blob = create_blob

    with_require_attachable_signed_id(false) do
      assert_nil ActiveStorage::Blob.find_signed(blob.attachable_signed_id, purpose: :custom_purpose)

      assert_raises(ActiveSupport::MessageVerifier::InvalidSignature) do
        ActiveStorage::Blob.find_signed!(blob.attachable_signed_id, purpose: :custom_purpose)
      end
    end
  end

  test "getting a signed blob ID from an attachment with an expires_in" do
    blob = create_blob
    @user.avatar.attach(blob)

    signed_id = @user.avatar.signed_id(expires_in: 1.minute)
    assert_equal blob, ActiveStorage::Blob.find_signed!(signed_id)
  end

  test "fail to find blob within expiration duration" do
    blob = create_blob
    @user.avatar.attach(blob)

    signed_id = @user.avatar.signed_id(expires_in: 1.minute)
    travel 2.minutes
    assert_nil ActiveStorage::Blob.find_signed(signed_id)
  end

  test "getting a signed blob ID from an attachment with an expires_at" do
    blob = create_blob
    @user.avatar.attach(blob)

    signed_id = @user.avatar.signed_id(expires_at: 1.minute.from_now)
    assert_equal blob, ActiveStorage::Blob.find_signed!(signed_id)
  end

  test "fail to find blob within expiration time" do
    blob = create_blob
    @user.avatar.attach(blob)

    signed_id = @user.avatar.signed_id(expires_at: 1.minute.from_now)
    travel 2.minutes
    assert_nil ActiveStorage::Blob.find_signed(signed_id)
  end

  test "signed blob ID backwards compatibility" do
    blob = create_blob
    @user.avatar.attach(blob)

    signed_id_generated_old_way = ActiveStorage.verifier.generate(@user.avatar.blob.id, purpose: :blob_id)
    assert_equal blob, ActiveStorage::Blob.find_signed!(signed_id_generated_old_way)
  end

  test "attaching with strict_loading and getting a signed blob ID from an attachment" do
    blob = create_blob
    @user.strict_loading!(true)
    @user.avatar.attach(blob)

    signed_id = @user.avatar.signed_id
    assert_equal blob, ActiveStorage::Blob.find_signed(signed_id)
  end

  test "can destroy attachment without existing relation" do
    blob = create_blob
    @user.highlights.attach(blob)
    attachment = @user.highlights.find_by(blob_id: blob.id)
    attachment.update_attribute(:name, "old_highlights")
    assert_nothing_raised { attachment.destroy }
  end

  test "can create an attachment with the record having no attachment reflections" do
    assert_nothing_raised { ActiveStorage::Attachment.create!(name: "whatever", record: @user, blob: create_blob) }
  end

  test "create immediate variants on attach" do
    blob = create_file_blob

    assert_changes -> { @user.avatar_with_immediate_variants.variant(:immediate_thumb)&.processed? }, from: nil, to: true do
      @user.avatar_with_immediate_variants.attach blob
    end
  end

  test "immediate variants are processed from a path without the uploaded extension when it does not match the content type" do
    assert_equal [ "" ], immediate_variant_source_extensions
  end

  test "untracked immediate variants are processed from a path without the uploaded extension when it does not match the content type" do
    without_variant_tracking do
      assert_equal [ "" ], immediate_variant_source_extensions
    end
  end

  test "create immediate variants from local file without downloading" do
    # When attaching a fresh file (not an existing blob), immediate variants
    # should be processed from the local io without downloading from the service.
    download_called = false
    original_download = ActiveStorage::Blob.service.method(:download)

    ActiveStorage::Blob.service.define_singleton_method(:download) do |key, &block|
      download_called = true
      original_download.call(key, &block)
    end

    @user.avatar_with_immediate_variants.attach(
      io: file_fixture("racecar.jpg").open,
      filename: "racecar.jpg",
      content_type: "image/jpeg"
    )

    assert @user.avatar_with_immediate_variants.variant(:immediate_thumb).processed?,
      "Immediate variant should be processed"
    assert_not download_called,
      "Download should not be called when processing immediate variants from local file"
  ensure
    # Restore the original method
    ActiveStorage::Blob.service.singleton_class.remove_method(:download) if ActiveStorage::Blob.service.respond_to?(:download, true)
  end

  test "analyze from local file without downloading for immediate variant attachments" do
    # Attachments with process: :immediately variants analyze from local io
    # without downloading from the service.
    download_called = false
    original_download = ActiveStorage::Blob.service.method(:download)

    ActiveStorage::Blob.service.define_singleton_method(:download) do |key, &block|
      download_called = true
      original_download.call(key, &block)
    end

    @user.avatar_with_immediate_variants.attach(
      io: file_fixture("racecar.jpg").open,
      filename: "racecar.jpg",
      content_type: "image/jpeg"
    )

    assert @user.avatar_with_immediate_variants.blob.analyzed?, "Blob should be analyzed"
    assert_equal 4104, @user.avatar_with_immediate_variants.blob.metadata[:width]
    assert_equal 2736, @user.avatar_with_immediate_variants.blob.metadata[:height]
    assert_not download_called,
      "Download should not be called when analyzing from local file"
  ensure
    ActiveStorage::Blob.service.singleton_class.remove_method(:download) if ActiveStorage::Blob.service.respond_to?(:download, true)
  end

  test "stores the file when an immediate variant fails to process" do
    ActiveStorage.with(variant_transformer: FailingTransformer) do
      assert_raises(FailingTransformer::Error) do
        @user.avatar_with_immediate_variants.attach(
          io: file_fixture("racecar.jpg").open,
          filename: "racecar.jpg",
          content_type: "image/jpeg"
        )
      end
    end

    assert_equal file_fixture("racecar.jpg").binread, @user.reload.avatar_with_immediate_variants.download
  end

  test "stores the file when analysis from the local file fails" do
    ActiveStorage.with(analyzers: [ FailingAnalyzer ]) do
      assert_raises(FailingAnalyzer::Error) do
        @user.avatar_with_later_analysis.attach(
          io: file_fixture("racecar.jpg").open,
          filename: "racecar.jpg",
          content_type: "image/jpeg"
        )
      end
    end

    assert_equal file_fixture("racecar.jpg").binread, @user.reload.avatar_with_later_analysis.download
  end

  test "sends custom metadata from local analysis with the S3 upload" do
    require "active_storage/service/s3_service"

    service = ActiveStorage::Service::S3Service.new(bucket: "test", region: "us-east-1", stub_responses: true)

    ActiveStorage.with(analyzers: [ CustomMetadataAnalyzer ]) do
      ActiveStorage::Blob.services.stub(:fetch, ->(_name) { service }) do
        @user.avatar_with_later_analysis.attach(io: StringIO.new("hello"), filename: "hello.txt")
      end
    end

    uploads = service.client.client.api_requests.select { |request| request[:operation_name] == :put_object }
    assert_equal [ { "size" => "5" } ], uploads.map { |request| request[:params][:metadata] }
  end

  test "analyzes the local file when the service closes its upload IO" do
    service = ActiveStorage::Blob.service
    original_upload = service.method(:upload)
    upload = ->(key, io, **options) do
      original_upload.call(key, io, **options)
      io.close
    end

    ActiveStorage.with(analyzers: [ CustomMetadataAnalyzer ]) do
      service.stub(:upload, upload) do
        @user.avatar_with_later_analysis.attach(io: StringIO.new("hello"), filename: "hello.txt")
      end
    end

    assert_equal({ "size" => "5" }, @user.reload.avatar_with_later_analysis.blob.custom_metadata)
  end

  test "stores every file and raises the first error when immediate variants fail to process" do
    transformer = Class.new(ActiveStorage::Transformers::Transformer) do
      private
        def process(file, format:)
          case File.extname(file.path)
          when ".jpg" then raise FailingTransformer::Error, "first failure"
          when ".gif" then raise FailingTransformer::Error, "second failure"
          end

          Tempfile.new([ "variant", ".#{format}" ], binmode: true).tap do |output|
            output.write("variant")
            output.rewind
          end
        end
    end

    filenames = %w( racecar.jpg image.gif racecar.png )
    attachables = filenames.map { |filename| { io: file_fixture(filename).open, filename: filename } }

    ActiveStorage.with(analyzers: [], variant_transformer: transformer) do
      reports = capture_error_reports(FailingTransformer::Error) do
        error = assert_raises(FailingTransformer::Error) do
          @user.highlights_with_immediate_variants.attach(*attachables)
        end
        assert_equal "first failure", error.message
      end
      assert_equal [ "second failure" ], reports.map { |report| report.error.message }
    end

    highlights = @user.reload.highlights_with_immediate_variants
    assert_equal filenames.map { |filename| file_fixture(filename).binread }, highlights.map(&:download)
    assert_equal "variant", highlights.last.variant(:immediate_thumb).download
  end

  test "enqueues create variants job to delay transformations after attach" do
    blob = create_file_blob
    assert_create_variants_job blob:, variants: [{ resize_to_limit: [2, 2] }, { resize_to_limit: [2, 2], saver: { strip: true, quality: 80 } }] do
      @user.avatar_with_later_variants.attach blob
    end
  end

  test "enqueues create variants job for the variants a conditional process makes later" do
    blob = create_file_blob
    @user.update!(name: "transform via proc")

    assert_create_variants_job blob:, variants: [{ resize_to_limit: [2, 2] }] do
      @user.avatar_with_conditional_process.attach blob
    end
  end

  test "enqueues create variants job with the transformations evaluated for the record" do
    blob = create_file_blob
    user = @user.becomes(dynamic_variants_user_class(process: :later))
    user.thumb_size = [3, 3]

    assert_create_variants_job blob:, variants: [{ resize_to_limit: [3, 3] }] do
      user.avatar_with_dynamic_variants.attach blob
    end
  end

  test "processes immediate variants with the transformations evaluated for the record" do
    user_class = dynamic_variants_user_class(process: :immediately)

    uploader = @user.becomes(user_class)
    uploader.thumb_size = [3, 3]
    uploader.avatar_with_dynamic_variants.attach fixture_file_upload("racecar.jpg")

    attacher = User.create!(name: "Jason").becomes(user_class)
    attacher.thumb_size = [4, 4]
    attacher.avatar_with_dynamic_variants.attach create_file_blob(filename: "racecar.jpg")

    assert uploader.avatar_with_dynamic_variants.variant(:thumb).processed?
    assert attacher.avatar_with_dynamic_variants.variant(:thumb).processed?
    assert_equal 1, uploader.avatar_with_dynamic_variants.blob.variant_records.count
    assert_equal 1, attacher.avatar_with_dynamic_variants.blob.variant_records.count
  end

  test "avoids enqueuing create variants job when a conditional process is lazy for the record" do
    blob = create_file_blob

    assert_no_enqueued_jobs only: ActiveStorage::CreateVariantsJob do
      @user.avatar_with_conditional_process.attach blob
    end
  end

  test "creates delayed variants readers can find when the queue does not preserve hash key order" do
    @user.avatar_with_later_variants.attach create_file_blob

    # Postgres jsonb columns (used by GoodJob, for example) hand back object keys in their own order.
    reordered = reverse_hash_keys(enqueued_jobs.find { |job| job["job_class"] == "ActiveStorage::CreateVariantsJob" })
    perform_enqueued_jobs { ActiveJob::Base.execute(reordered) }

    assert @user.avatar_with_later_variants.variant(:later_stripped_thumb).processed?
  end

  test "avoids enqueuing create variants job when lazy" do
    blob = create_file_blob

    assert_no_enqueued_jobs only: ActiveStorage::CreateVariantsJob  do
      @user.avatar_with_lazy_variants.attach blob
    end
  end

  test "avoids enqueuing create variants job when blob is not representable" do
    unrepresentable_blob = create_blob(filename: "hello.txt")

    assert_no_enqueued_jobs only: ActiveStorage::CreateVariantsJob  do
      @user.avatar_with_later_variants.attach unrepresentable_blob
    end
  end

  test "avoids enqueuing create variants job if there aren't any variants" do
    blob = create_file_blob

    assert_no_enqueued_jobs only: ActiveStorage::CreateVariantsJob do
      @user.resume.attach blob
    end
  end

  test "analysis metadata available before validation for immediate variant attachments" do
    # Attachments with process: :immediately variants eagerly analyze,
    # making metadata available during validation.
    validated_width = nil
    validated_height = nil

    User.validate do
      if avatar_with_immediate_variants.attached? && avatar_with_immediate_variants.blob
        validated_width = avatar_with_immediate_variants.blob.metadata[:width]
        validated_height = avatar_with_immediate_variants.blob.metadata[:height]
      end
    end

    user = User.create! \
      name: "Analysis Test",
      avatar_with_immediate_variants: { io: file_fixture("racecar.jpg").open, filename: "racecar.jpg", content_type: "image/jpeg" }

    # Analysis metadata was available during validation
    assert_equal 4104, validated_width
    assert_equal 2736, validated_height

    # And persisted correctly
    assert_equal 4104, user.avatar_with_immediate_variants.blob.metadata[:width]
    assert_equal 2736, user.avatar_with_immediate_variants.blob.metadata[:height]
  ensure
    User.clear_validators!
    User.validates :name, presence: true
  end

  test "analysis metadata available before validation for has_many_attached with immediate variants" do
    validated_widths = []

    User.validate do
      highlights_with_immediate_variants.each do |highlight|
        validated_widths << highlight.blob.metadata[:width] if highlight.blob
      end
    end

    user = User.create! \
      name: "Analysis Test",
      highlights_with_immediate_variants: [
        { io: file_fixture("racecar.jpg").open, filename: "racecar.jpg", content_type: "image/jpeg" }
      ]

    assert_equal [4104], validated_widths
    assert_equal 4104, user.highlights_with_immediate_variants.first.blob.metadata[:width]
  ensure
    User.clear_validators!
    User.validates :name, presence: true
  end

  test "an immediate analyzer can open the local blob without a block" do
    analyzer = Class.new(ActiveStorage::Analyzer) do
      def self.accept?(blob)
        true
      end

      def metadata
        file = blob.open
        { inspected_bytes: file.read.bytesize }
      ensure
        file&.close!
      end
    end

    ActiveStorage.with(analyzers: [analyzer]) do
      @user.avatar_with_immediate_analysis.attach(io: StringIO.new("upload"), filename: "upload.txt")
    end

    blob = @user.avatar_with_immediate_analysis.blob
    assert_equal 6, blob.metadata[:inspected_bytes]
    assert_nil blob.local_io
    assert_equal "upload", blob.download
  end

  test "analyze: :immediately analyzes during validation" do
    validated_width = nil

    User.validate do
      if avatar_with_immediate_analysis.attached? && avatar_with_immediate_analysis.blob
        validated_width = avatar_with_immediate_analysis.blob.metadata[:width]
      end
    end

    user = User.create! \
      name: "Analysis Test",
      avatar_with_immediate_analysis: { io: file_fixture("racecar.jpg").open, filename: "racecar.jpg", content_type: "image/jpeg" }

    assert_equal 4104, validated_width
    assert_equal 4104, user.avatar_with_immediate_analysis.blob.metadata[:width]
  ensure
    User.clear_validators!
    User.validates :name, presence: true
  end

  test "analyze: :later skips analysis during validation but analyzes after upload" do
    validated_width = nil

    User.validate do
      if avatar_with_later_analysis.attached? && avatar_with_later_analysis.blob
        validated_width = avatar_with_later_analysis.blob.metadata[:width]
      end
    end

    user = User.create! \
      name: "Analysis Test",
      avatar_with_later_analysis: { io: file_fixture("racecar.jpg").open, filename: "racecar.jpg", content_type: "image/jpeg" }

    # Not analyzed during validation
    assert_nil validated_width

    # Analyzed after upload (from local io, no job needed)
    assert_equal 4104, user.avatar_with_later_analysis.blob.metadata[:width]
  ensure
    User.clear_validators!
    User.validates :name, presence: true
  end

  test "analyze: :lazily skips analysis during validation" do
    validated_width = nil

    User.validate do
      if avatar_with_lazy_analysis.attached? && avatar_with_lazy_analysis.blob
        validated_width = avatar_with_lazy_analysis.blob.metadata[:width]
      end
    end

    user = User.create! \
      name: "Analysis Test",
      avatar_with_lazy_analysis: { io: file_fixture("racecar.jpg").open, filename: "racecar.jpg", content_type: "image/jpeg" }

    # Not analyzed during validation
    assert_nil validated_width

    # Still not analyzed after save
    assert_nil user.avatar_with_lazy_analysis.blob.metadata[:width]
  ensure
    User.clear_validators!
    User.validates :name, presence: true
  end

  test "global ActiveStorage.analyze = :immediately enables immediate analysis" do
    original = ActiveStorage.analyze
    ActiveStorage.analyze = :immediately

    validated_width = nil

    User.validate do
      if avatar.attached? && avatar.blob
        validated_width = avatar.blob.metadata[:width]
      end
    end

    User.create! \
      name: "Analysis Test",
      avatar: { io: file_fixture("racecar.jpg").open, filename: "racecar.jpg", content_type: "image/jpeg" }

    assert_equal 4104, validated_width
  ensure
    ActiveStorage.analyze = original
    User.clear_validators!
    User.validates :name, presence: true
  end

  test "analyze: :lazily skips enqueuing AnalyzeJob" do
    blob = directly_upload_file_blob(filename: "racecar.jpg")

    assert_no_enqueued_jobs only: ActiveStorage::AnalyzeJob do
      @user.avatar_with_lazy_analysis.attach(blob)
    end
  end

  test "analyze: :later enqueues AnalyzeJob" do
    blob = directly_upload_file_blob(filename: "racecar.jpg")

    assert_enqueued_with job: ActiveStorage::AnalyzeJob do
      @user.avatar_with_later_analysis.attach(blob)
    end
  end

  test "attaching one blob to several records in a transaction enqueues AnalyzeJob once" do
    blob = directly_upload_file_blob(filename: "racecar.jpg")
    group = Group.create!

    assert_enqueued_jobs 1, only: ActiveStorage::AnalyzeJob do
      ActiveRecord::Base.transaction do
        @user.avatar.attach(blob)
        group.avatar.attach(blob)
      end
    end
  end

  test "attaching a freshly loaded copy of an unanalyzed blob still enqueues AnalyzeJob" do
    blob = directly_upload_file_blob(filename: "racecar.jpg")
    @user.avatar.attach(blob)

    assert_enqueued_jobs 1, only: ActiveStorage::AnalyzeJob do
      Group.create!.avatar.attach(ActiveStorage::Blob.find(blob.id))
    end
  end

  test "a later attachment requests analysis again when enqueuing AnalyzeJob failed" do
    blob = directly_upload_file_blob(filename: "racecar.jpg")

    ActiveStorage::AnalyzeJob.stub(:perform_later, false) do
      @user.avatar.attach(blob)
    end

    assert_enqueued_jobs 1, only: ActiveStorage::AnalyzeJob do
      Group.create!.avatar.attach(blob)
    end
  end

  test "analyze_later still enqueues AnalyzeJob for a blob an attachment already queued" do
    blob = directly_upload_file_blob(filename: "racecar.jpg")
    @user.avatar.attach(blob)

    assert_enqueued_jobs 1, only: ActiveStorage::AnalyzeJob do
      blob.analyze_later
    end
  end

  test "global ActiveStorage.analyze = :lazily skips enqueuing AnalyzeJob" do
    original = ActiveStorage.analyze
    ActiveStorage.analyze = :lazily

    blob = directly_upload_file_blob(filename: "racecar.jpg")

    assert_no_enqueued_jobs only: ActiveStorage::AnalyzeJob do
      @user.avatar.attach(blob)
    end
  ensure
    ActiveStorage.analyze = original
  end

  private
    def assert_blob_identified_before_owner_validated(owner, blob, content_type)
      validated_content_type = nil

      owner.class.validate do
        validated_content_type ||= blob.content_type
      end

      yield

      assert_equal content_type, validated_content_type
      assert_equal content_type, blob.reload.content_type
    ensure
      owner.class.clear_validators!
      owner.class.validates :name, presence: true
    end

    def assert_blob_identified_outside_transaction(blob, &block)
      baseline_transaction_depth = ActiveRecord::Base.lease_connection.open_transactions
      max_transaction_depth = -1

      track_transaction_depth = ->(*) do
        max_transaction_depth = [ActiveRecord::Base.lease_connection.open_transactions, max_transaction_depth].max
      end

      blob.stub(:identify_without_saving, track_transaction_depth, &block)

      assert_equal 0, (max_transaction_depth - baseline_transaction_depth)
    end

    def immediate_variant_source_extensions
      previous_transformer = ActiveStorage.variant_transformer
      ActiveStorage.variant_transformer = ExtensionRecordingTransformer
      ExtensionRecordingTransformer.source_paths = []

      Tempfile.open([ "RackMultipart", ".mvg" ], binmode: true) do |io|
        io.write "push graphic-context\nviewbox 0 0 1 1\npop graphic-context\n"
        io.rewind

        @user.avatar_with_immediate_variants.attach(
          ActionDispatch::Http::UploadedFile.new(tempfile: io, filename: "attack.mvg", type: "image/jpeg")
        )
      end

      ExtensionRecordingTransformer.source_paths.map { |path| File.extname(path) }
    ensure
      ActiveStorage.variant_transformer = previous_transformer
    end

    def dynamic_variants_user_class(process:)
      Class.new(User) do
        def self.name; superclass.name; end

        attr_accessor :thumb_size

        has_one_attached :avatar_with_dynamic_variants do |attachable|
          attachable.variant :thumb, resize_to_limit: ->(user) { user.thumb_size }, process: process
        end
      end
    end

    def reverse_hash_keys(value)
      case value
      when Hash then value.reverse_each.to_h { |key, nested| [key, reverse_hash_keys(nested)] }
      when Array then value.map { |nested| reverse_hash_keys(nested) }
      else value
      end
    end

    def assert_create_variants_job(blob:, variants:, &block)
      assert_enqueued_with(
        job: ActiveStorage::CreateVariantsJob,
        args: [ blob, variants:, process: :later ], &block
      )
    end
end
