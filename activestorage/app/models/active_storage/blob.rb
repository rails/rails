# frozen_string_literal: true

# Active Storage \Blob
# ====================
#
# A blob is a record that contains the metadata about a file and a key for where that file resides on the service.
# Blobs can be created in two ways:
#
# 1. Ahead of the file being uploaded server-side to the service, via `create_and_upload!`. A rewindable
#    `io` with the file contents must be available at the server for this operation.
# 2. Ahead of the file being directly uploaded client-side to the service, via `create_before_direct_upload!`.
#
# The first option doesn't require any client-side JavaScript integration, and can be used by any other back-end
# service that deals with files. The second option is faster, since you're not using your own server as a staging
# point for uploads, and can work with deployments like Heroku that do not provide large amounts of disk space.
#
# Blobs are intended to be immutable in as-so-far as their reference to a specific file goes. You're allowed to
# update a blob's metadata on a subsequent pass, but you should not update the key or change the uploaded file.
# If you need to create a derivative or otherwise change the blob, simply create a new blob and purge the old one.
#
# When using a custom `key`, the value is treated as trusted. Using untrusted user input
# as the key may result in unexpected behavior.
class ActiveStorage::Blob < ActiveStorage::Record
  MINIMUM_TOKEN_LENGTH = 28

  has_secure_token :key, length: MINIMUM_TOKEN_LENGTH

  # FIXME: these property should never have been stored in the metadata.
  # The blob table should be migrated to have dedicated columns for these.
  PROTECTED_METADATA = %w(analyzed identified composed).freeze
  private_constant :PROTECTED_METADATA
  store :metadata, accessors: [ :analyzed, :identified, :composed ], coder: ActiveRecord::Coders::JSON

  # Temporary reference to a local io during the upload flow. When set,
  # `open` will use this instead of downloading from the service. This
  # enables analysis and other operations to run on the local file before
  # uploading, avoiding a download round-trip.
  attr_accessor :local_io

  class_attribute :services, default: {}
  class_attribute :service, instance_accessor: false

  ##
  # :method:
  #
  # Returns the associated ActiveStorage::Attachment instances.
  has_many :attachments, autosave: false

  ##
  # :singleton-method:
  #
  # Returns the blobs that aren't attached to any record.
  scope :unattached, -> { where.missing(:attachments) }

  after_initialize do
    self.service_name ||= self.class.service&.name
  end

  after_update :touch_attachments

  after_update_commit :sync_metadata_later, if: -> { content_type_previously_changed? || metadata_previously_changed? }

  before_destroy(prepend: true) do
    raise ActiveRecord::InvalidForeignKey if attachments.exists?
  end

  validates :service_name, presence: true
  validates :checksum, presence: true, unless: :composed

  validate do
    if service_name_changed? && service_name.present?
      services.fetch(service_name) do
        errors.add(:service_name, :invalid)
      end
    end
  end

  class << self
    # You can use the signed ID of a blob to refer to it on the client side without fear of tampering.
    # This is particularly helpful for direct uploads where the client-side needs to refer to the blob
    # that was created ahead of the upload itself on form submission. Direct uploads submit the blob's
    # `attachable_signed_id`, which needs the `:attachable` purpose:
    #
    # ```ruby
    # ActiveStorage::Blob.find_signed(params[:avatar], purpose: :attachable)
    # ```
    #
    # The default purpose is for the `signed_id`, which is used to create stable URLs for the blob through the
    # BlobsController.
    def find_signed(id, record: nil, purpose: :blob_id)
      blob = super(id, purpose: purpose)

      if blob.nil? && attachable_purpose_optional_for?(purpose)
        blob = super(id, purpose: :attachable)
        warn_about_missing_attachable_purpose if blob
      end

      blob
    end

    # Works like `find_signed`, but will raise an `ActiveSupport::MessageVerifier::InvalidSignature`
    # exception if the `signed_id` has either expired, has a purpose mismatch, or has been tampered with.
    # It will also raise an `ActiveRecord::RecordNotFound` exception if the valid signed id can't find a record.
    def find_signed!(id, record: nil, purpose: :blob_id)
      super(id, purpose: purpose)
    rescue ActiveSupport::MessageVerifier::InvalidSignature
      raise unless attachable_purpose_optional_for?(purpose)

      super(id, purpose: :attachable).tap { warn_about_missing_attachable_purpose }
    end

    # Finds the blob to attach from a signed ID received from the client. Raises the same exceptions as `find_signed!`.
    def find_attachable_signed!(id, record: nil) # :nodoc:
      find_signed!(id, record: record, purpose: :attachable)
    rescue ActiveSupport::MessageVerifier::InvalidSignature
      raise if ActiveStorage.require_attachable_signed_id

      find_signed!(id, record: record).tap do
        ActiveStorage.deprecator.warn(<<~MSG.squish)
          Attaching a blob using its `signed_id` is deprecated and will raise an error in Rails 8.3.
          Use `attachable_signed_id` instead.
        MSG
      end
    end

    def build_after_unfurling(key: nil, io:, filename:, content_type: nil, metadata: nil, service_name: nil, identify: true, record: nil) # :nodoc:
      new(key: key, filename: filename, content_type: content_type, metadata: metadata, service_name: service_name).tap do |blob|
        blob.unfurl(io, identify: identify)
      end
    end

    def create_after_unfurling!(key: nil, io:, filename:, content_type: nil, metadata: nil, service_name: nil, identify: true, record: nil) # :nodoc:
      build_after_unfurling(key: key, io: io, filename: filename, content_type: content_type, metadata: metadata, service_name: service_name, identify: identify).tap(&:save!)
    end

    # Creates a new blob instance and then uploads the contents of
    # the given `io` to the service. The blob instance is going to
    # be saved before the upload begins to prevent the upload clobbering another due to key collisions.
    # When providing a content type, pass `identify: false` to bypass
    # automatic content type inference.
    #
    # The optional `key` parameter is treated as trusted. Using untrusted user input
    # as the key may result in unexpected behavior.
    def create_and_upload!(key: nil, io:, filename:, content_type: nil, metadata: nil, service_name: nil, identify: true, record: nil)
      create_after_unfurling!(key: key, io: io, filename: filename, content_type: content_type, metadata: metadata, service_name: service_name, identify: identify).tap do |blob|
        blob.upload_without_unfurling(io)
      end
    end

    # Returns a saved blob *without* uploading a file to the service. This blob will point to a key where there is
    # no file yet. It's intended to be used together with a client-side upload, which will first create the blob
    # in order to produce the signed URL for uploading. This signed URL points to the key generated by the blob.
    # Once the form using the direct upload is submitted, the blob can be associated with the right record using
    # the signed ID.
    def create_before_direct_upload!(key: nil, filename:, byte_size:, checksum:, content_type: nil, metadata: nil, service_name: nil, record: nil)
      metadata = filter_metadata(metadata)
      create! key: key, filename: filename, byte_size: byte_size, checksum: checksum, content_type: content_type, metadata: metadata, service_name: service_name
    end

    # To prevent problems with case-insensitive filesystems, especially in combination
    # with databases which treat indices as case-sensitive, all blob keys generated are going
    # to only contain the base-36 character alphabet and will therefore be lowercase. To maintain
    # the same or higher amount of entropy as in the base-58 encoding used by `has_secure_token`
    # the number of bytes used is increased to 28 from the standard 24
    def generate_unique_secure_token(length: MINIMUM_TOKEN_LENGTH)
      SecureRandom.base36(length)
    end

    # Customize signed ID purposes for backwards compatibility.
    def combine_signed_id_purposes(purpose) # :nodoc:
      purpose.to_s
    end

    # Customize the default signed ID verifier for backwards compatibility.
    #
    # We override the reader (.signed_id_verifier) instead of just calling the writer (.signed_id_verifier=)
    # to guard against the case where ActiveStorage.verifier isn't yet initialized at load time.
    def signed_id_verifier # :nodoc:
      @signed_id_verifier ||= ActiveStorage.verifier
    end

    def scope_for_strict_loading # :nodoc:
      if self.strict_loading_by_default? && ActiveStorage.track_variants
        includes(
          variant_records: { image_attachment: :blob },
          preview_image_attachment: { blob: { variant_records: { image_attachment: :blob } } }
        )
      else
        all
      end
    end

    # Concatenate multiple blobs into a single "composed" blob. The blob instance is going to
    # be saved before the composed file is written to the service, so a failed save writes nothing.
    # The composed blob uses the same service as the given blobs.
    def compose(blobs, key: nil, filename:, content_type: nil, metadata: nil)
      raise ActiveRecord::RecordNotSaved, "All blobs must be persisted." if blobs.any?(&:new_record?)

      content_type ||= blobs.pluck(:content_type).compact.first
      service_name = blobs.pluck(:service_name).first

      new(key: key, filename: filename, content_type: content_type, metadata: metadata, service_name: service_name, byte_size: blobs.sum(&:byte_size)).tap do |combined_blob|
        combined_blob.composed = true
        combined_blob.save!
        combined_blob.compose(blobs.pluck(:key))
      end
    end

    private
      def filter_metadata(metadata)
        if metadata.is_a?(Hash)
          metadata.without(*PROTECTED_METADATA)
        else
          metadata
        end
      end

      def attachable_purpose_optional_for?(purpose)
        purpose.to_s == "blob_id" && !ActiveStorage.require_attachable_signed_id
      end

      def warn_about_missing_attachable_purpose
        ActiveStorage.deprecator.warn(<<~MSG.squish)
          Finding a blob from its `attachable_signed_id` without `purpose: :attachable`
          is deprecated and will not work in Rails 8.3.
        MSG
      end
  end

  include Analyzable
  include Identifiable
  include Representable
  include Servable

  ##
  # :method: content_type
  #
  # Returns the content type of the associated file:
  #
  # ```
  # ActiveStorage::Blob.first.content_type
  # => "image/png"
  # ```

  ##
  # :method: metadata
  #
  # Returns a Hash of metadata extracted from the associated file.
  # ActiveStorage also stores whether the file has been identified and analyzed:
  #
  # ```
  # ActiveStorage::Blob.first.metadata
  # => {"identified" => true, "width" => 763, "height" => 588, "analyzed" => true}
  # ```

  # Returns a signed ID for this blob that's suitable for reference on the client-side without fear of tampering.
  #
  # This signed ID is part of the blob's URLs, so everyone who can view the file knows it. Use
  # `attachable_signed_id` when the client has to submit the signed ID back to attach the blob to a record.
  def signed_id(purpose: :blob_id, expires_in: nil, expires_at: nil)
    super
  end

  # Returns a signed ID which can be used to attach this blob to a record, for example from a hidden form field.
  # Only reveal it to users who are allowed to attach the blob, and do not use it in URLs.
  #
  # ```erb
  # <%= form.hidden_field :avatar, value: user.avatar.attachable_signed_id %>
  # ```
  def attachable_signed_id(expires_in: nil, expires_at: nil)
    signed_id(purpose: :attachable, expires_in: expires_in, expires_at: expires_at)
  end

  # Returns the key pointing to the file on the service that's associated with this blob. The key is the
  # secure-token format from \Rails in lower case. So it'll look like: xtapjjcjiudrlk3tmwyjgpuobabd.
  # This key is not intended to be revealed directly to the user.
  # Always refer to blobs using the signed_id or a verified form of the key.
  #
  #: () -> String
  def key
    # We can't wait until the record is first saved to have a key for it
    self[:key] ||= self.class.generate_unique_secure_token(length: MINIMUM_TOKEN_LENGTH)
  end

  # Returns an ActiveStorage::Filename instance of the filename that can be
  # queried for basename, extension, and a sanitized version of the filename
  # that's safe to use in URLs.
  #
  #: () -> ActiveStorage::Filename
  def filename
    ActiveStorage::Filename.new(self[:filename])
  end

  # Returns a Hash of the custom metadata to be stored on the cloud storage provider.
  #
  #: () -> Hash[String | Symbol, top]
  def custom_metadata
    self[:metadata][:custom] || {}
  end

  # Sets custom metadata to be stored on the cloud storage provider.
  # Keys should not contain the cloud storage provider prefix as these get added automatically.
  #
  # ```
  # blob = ActiveStorage::Blob.new
  # blob.custom_metadata = { optimized: true }
  # blob.service_headers_for_direct_upload["x-amz-meta-optimized"]
  # => true
  # ```
  #
  #: (Hash[String | Symbol, top]) -> void
  def custom_metadata=(metadata)
    self[:metadata] = self[:metadata].merge(custom: metadata)
  end

  # Returns true if the content_type of this blob is in the image range, like image/png.
  def image?
    content_type&.start_with?("image")
  end

  # Returns true if the content_type of this blob is in the audio range, like audio/mpeg.
  def audio?
    content_type&.start_with?("audio")
  end

  # Returns true if the content_type of this blob is in the video range, like video/mp4.
  def video?
    content_type&.start_with?("video")
  end

  # Returns true if the content_type of this blob is in the text range, like text/plain.
  def text?
    content_type&.start_with?("text")
  end

  # Returns true if the content_type of this blob is application/pdf or a
  # PDF-based file, like Illustrator.
  def pdf?
    Marcel::Magic.child? content_type, "application/pdf"
  end

  # Returns the URL of the blob on the service. This returns a permanent URL for public files, and returns a
  # short-lived URL for private files. Private files are signed, and not for public use. Instead,
  # the URL should only be exposed as a redirect from a stable, possibly authenticated URL. Hiding the
  # URL behind a redirect also allows you to change services without updating all URLs.
  def url(expires_in: ActiveStorage.service_urls_expire_in, disposition: :inline, filename: nil, **options)
    service.url key, expires_in: expires_in, filename: ActiveStorage::Filename.wrap(filename || self.filename),
      content_type: content_type_for_serving, disposition: forced_disposition_for_serving || disposition, **options
  end

  # Returns a URL that can be used to directly upload a file for this blob on the service. This URL is intended to be
  # short-lived for security and only generated on-demand by the client-side JavaScript responsible for doing the uploading.
  def service_url_for_direct_upload(expires_in: ActiveStorage.service_urls_expire_in)
    service.url_for_direct_upload key, expires_in: expires_in, content_type: content_type, content_length: byte_size, checksum: checksum, custom_metadata: custom_metadata
  end

  # Returns a Hash of headers for `service_url_for_direct_upload` requests.
  #
  #: () -> Hash[String, top]
  def service_headers_for_direct_upload
    service.headers_for_direct_upload key, filename: filename, content_type: content_type, content_length: byte_size, checksum: checksum, custom_metadata: custom_metadata
  end


  # Uploads the `io` to the service on the `key` for this blob. Blobs are intended to be immutable, so you shouldn't be
  # using this method after a file has already been uploaded to fit with a blob. If you want to create a derivative blob,
  # you should instead simply create a new blob based on the old one.
  #
  # Prior to uploading, we compute the checksum, which is sent to the service for transit integrity validation. If the
  # checksum does not match what the service receives, an exception will be raised. We also measure the size of the `io`
  # and store that in `byte_size` on the blob record. The content type is automatically extracted from the `io` unless
  # you specify a `content_type` and pass `identify` as false.
  #
  # Normally, you do not have to call this method directly at all. Use the `create_and_upload!` class method instead.
  # If you do use this method directly, make sure you are using it on a persisted Blob as otherwise another blob's
  # data might get overwritten on the service.
  def upload(io, identify: true)
    unfurl io, identify: identify
    upload_without_unfurling io
  end

  def unfurl(io, identify: true) # :nodoc:
    self.checksum     = service&.compute_checksum(io)
    self.content_type = extract_content_type(io) if content_type.nil? || identify
    self.byte_size    = io.size
    self.identified   = true
  end

  def upload_without_unfurling(io) # :nodoc:
    service.upload key, io, checksum: checksum, **service_metadata
  end

  def compose(keys) # :nodoc:
    service.compose(keys, key, **service_metadata)
  end

  def service_metadata # :nodoc:
    if forcibly_serve_as_binary?
      { content_type: ActiveStorage.binary_content_type, disposition: :attachment, filename: filename, custom_metadata: custom_metadata }
    elsif !allowed_inline?
      { content_type: content_type, disposition: :attachment, filename: filename, custom_metadata: custom_metadata }
    else
      { content_type: content_type, custom_metadata: custom_metadata }
    end
  end

  # Downloads the file associated with this blob. If no block is given, the entire file is read into memory and returned.
  # That'll use a lot of RAM for very large files. If a block is given, then the download is streamed and yielded in chunks.
  def download(&block)
    service.download key, &block
  end

  # Downloads a part of the file associated with this blob.
  def download_chunk(range)
    service.download_chunk key, range
  end

  # Downloads the blob to a temporary file on disk. If a block is given, the file is automatically closed and unlinked
  # after the block executed. Otherwise the file is returned and you are responsible for closing and unlinking.
  #
  # The tempfile's name is prefixed with `ActiveStorage-` and the blob's ID. It keeps the blob filename's
  # extension when that extension denotes the blob's content type, and has no extension otherwise.
  #
  # By default, the tempfile is created in `Dir.tmpdir`. Pass `tmpdir:` to create it in a different directory:
  #
  # ```
  # blob.open(tmpdir: "/path/to/tmp") do |file|
  #   # ...
  # end
  # ```
  #
  # Raises ActiveStorage::IntegrityError if the downloaded data does not match the blob's checksum.
  def open(tmpdir: nil, &block)
    if local_io
      open_local_io(tmpdir: tmpdir, &block)
    else
      service.open(
        key,
        checksum: checksum,
        verify: !composed,
        name: [ "ActiveStorage-#{id}-", tempfile_extension ],
        tmpdir: tmpdir,
        &block
      )
    end
  end

  def mirror_later # :nodoc:
    service.mirror_later key, checksum: checksum if service.respond_to?(:mirror_later)
  end

  # Deletes the files on the service associated with the blob. This should only be done if the blob is going to be
  # deleted as well or you will essentially have a dead reference. It's recommended to use #purge and #purge_later
  # methods in most circumstances.
  #
  #: () -> void
  def delete
    service.delete(key)
    service.delete_prefixed("variants/#{key}/") if image?
  end

  # Destroys the blob record and then deletes the file on the service. This is the recommended way to dispose of unwanted
  # blobs. Note, though, that deleting the file off the service will initiate an HTTP connection to the service, which may
  # be slow or prevented, so you should not use this method inside a transaction or in callbacks. Use #purge_later instead.
  #
  #: () -> void
  def purge
    destroy
    delete if previously_persisted?
  rescue ActiveRecord::InvalidForeignKey
  end

  # Enqueues an ActiveStorage::PurgeJob to call #purge. This is the recommended way to purge blobs from a transaction,
  # an Active Record callback, or in any other real-time scenario.
  #
  #: () -> void
  def purge_later
    ActiveStorage::PurgeJob.perform_later(self)
  end

  def sync_metadata # :nodoc:
    service.update_metadata key, **service_metadata if service_metadata.any?
  end

  # Returns an instance of service, which can be configured globally or per attachment
  #
  #: () -> ActiveStorage::Service?
  def service
    services.fetch(service_name) if service_name
  end

  private
    # The extension is there for tools that cannot tell the type from the bytes (316d87e4: ImageMagick
    # needs it for an SVG with no XML declaration), but some tools choose a decoder on it alone: FFmpeg
    # runs a `.avs` file as an AviSynth script. So the uploaded extension is kept only when it denotes
    # the blob's media type.
    def tempfile_extension
      extension = filename.extension_with_delimiter
      return "" if extension.blank?

      type_for_extension = Marcel::MimeType.for(name: filename.to_s)
      return "" if type_for_extension == Marcel::MimeType::BINARY || type_for_extension != media_type

      extension
    end

    # Marcel answers in canonical lowercase, so drop parameters and case before comparing.
    def media_type
      content_type.to_s.split(";").first.to_s.strip.downcase
    end

    # Opens a local io for reading, yielding a file-like object. If the io
    # is already a File with a path, yield it directly. Otherwise, copy to
    # a tempfile first since analyzers need file paths. Without a block, the
    # copy is returned and the caller is responsible for closing and unlinking it.
    #
    # Rack's multipart tempfile carries the uploaded filename's extension, so it is only yielded
    # directly when that is the extension #tempfile_extension would give it.
    def open_local_io(tmpdir:)
      if block_given? && local_io.respond_to?(:path) && local_io.path && File.exist?(local_io.path) &&
          File.extname(local_io.path) == tempfile_extension
        local_io.rewind if local_io.respond_to?(:rewind)
        return yield local_io
      end

      file = Tempfile.new([ "ActiveStorage-#{id}-", tempfile_extension ], tmpdir, binmode: true)
      local_io.rewind if local_io.respond_to?(:rewind)
      IO.copy_stream(local_io, file)
      local_io.rewind if local_io.respond_to?(:rewind)
      file.rewind

      if block_given?
        yield file
      else
        keep_file = true
        file
      end
    ensure
      file&.close! unless keep_file
    end

    def extract_content_type(io)
      Marcel::MimeType.for io, name: filename.to_s, declared_type: content_type
    end

    def web_image?
      ActiveStorage.web_image_content_types.include?(content_type)
    end

    def touch_attachments
      # The cascade exists to invalidate cache keys; it must not bump
      # +lock_version+ on parents, since blob analysis does not modify any
      # field of theirs and would otherwise race with concurrent edits.
      ActiveRecord::Locking::Optimistic.preserve_lock_version_on_touch do
        attachments.then do |relation|
          if ActiveStorage.touch_attachment_records
            relation.includes(:record)
          else
            relation
          end
        end.each do |attachment|
          attachment.touch unless attachment.new_record?
        end
      end
    end

    def sync_metadata_later
      ActiveStorage::SyncMetadataJob.perform_later(self)
    end
end

ActiveSupport.run_load_hooks :active_storage_blob, ActiveStorage::Blob
