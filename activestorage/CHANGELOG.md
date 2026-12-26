*   Process representations after all `before_action` callbacks have run.

    The representation controllers generated the variant or preview in a
    `before_action` of their base class. A callback added to these controllers,
    such as an authorization check, could refuse the request only after the blob
    had been downloaded and processed. Processing now happens right before the
    action runs.

    Code that overrides `set_representation` to handle processing errors should
    use `rescue_from` instead.

    *Yaroslav Shmarov*

*   Add load hooks to Active Storage controllers, so applications can apply their
    own logic such as authentication or authorization.

    ```ruby
    ActiveSupport.on_load(:active_storage_direct_uploads_controller) do
      rate_limit to: 10, within: 1.minute
    end
    ```

    The proxy controllers send `Cache-Control: no-store` for a file when their
    new private method `publicly_cacheable?` returns `false`.

    *Shouichi Kamiya*

*   Give each parallel test worker its own directory for Disk services.

    When tests run in parallel processes, each worker uses a subdirectory of the
    configured root, for example `tmp/storage/worker-0`. Move any uploads made
    before the fork into `parallelize_setup` so workers can read them.

    *Shouichi Kamiya*

*   Add ability to define named variant transformations dynamically.

    Transformation values given as a `Proc` are called with the record when the variant is generated.

    ```ruby
    class User < ApplicationRecord
      has_one_attached :avatar do |attachable|
        attachable.variant :thumb, resize_to_limit: :thumb_size.to_proc
        attachable.variant :cropped, crop: ->(user) { user.crop_area }
      end
    end
    ```

    *Carlos Palhares*

*   Only accept `attachment` or `inline` as the disposition of streamed blobs.

    The proxy controllers passed `params[:disposition]` straight into the
    `Content-Disposition` header, so a request could add its own parameters,
    such as an extra `filename`. Any other value now falls back to `inline`,
    as it already does for redirect and Disk service URLs.

    *Richard Desmarais*

*   Fix variants being re-processed on every request when a transformation is given as a Symbol.

    A variation's digest is derived from `Marshal.dump`, which encodes `format: :webp` (as kept
    in memory for named variants) differently from the `"webp"` the JSON message serializer
    returns when decoding a signed variation key. The variant was stored under one digest and
    looked up under another, so it was re-processed on every request. The digest is now taken
    from the transformations as JSON decodes them, so both forms resolve to the same variant.

    Applications still using the Marshal message serializer (`load_defaults` below 7.1) will
    reprocess variants with Symbol values in their transformations once.

    Fixes #57302.

    *Hans Canonico*

*   Discard `ActiveStorage::TransformJob` and `ActiveStorage::CreateVariantsJob`
    when the blob's file is missing.

    Generating a variant or preview of a blob whose file is no longer in the
    service can never succeed, but the jobs failed and were retried. They now
    discard on `ActiveStorage::FileNotFoundError`, as `AnalyzeJob` and
    `MirrorJob` do.

    *Andy Wang*

*   Decide the `:process` option of a variant per record.

    Along with `:immediately`, `:later`, and `:lazily`, `:process` now accepts a proc or the name of
    a method on the record. Either one is called with the record and returns one of the three modes,
    so an attachment can be preprocessed for the records that need it and stay lazy for the others.

    ```ruby
    class User < ApplicationRecord
      has_one_attached :avatar do |attachable|
        attachable.variant :thumb, resize_to_limit: [100, 100],
          process: ->(user) { user.public_profile? ? :later : :lazily }
      end
    end
    ```

    *Chedli Bourguiba*

*   Store blobs composed with `ActiveStorage::Blob.compose` on the service of the given blobs.

    `compose` looked for the files on the default service, so it raised for blobs
    stored on another service and left a saved blob without a file.

    *Andy Wang*

*   Dispatch `direct-upload:success` with `blob` and `hiddenInput`

    The `direct-upload:success` event is dispatched before `direct-upload:end`.
    The `blob` is the response from `ActiveStorage::DirectUploadsController#create`.
    The `hiddenInput` is the `<input type="hidden">` element created by the upload.

    *Sean Doyle*

*   Add load hooks for all Active Storage job classes.

    Applications can now use the lazy load hook system to extend Active Storage
    jobs without eager loading them, e.g. to register additional retry or
    discard handlers:

    ```ruby
    ActiveSupport.on_load(:active_storage_create_variants_job) do
      discard_on Vips::Error
    end
    ```

    *Chedli Bourguiba*

*   Return 404 from the representation controllers when the original file is missing.

    Generating a variant or preview downloads the original. When the file was
    gone from the service, the redirect and proxy controllers raised
    `ActiveStorage::FileNotFoundError` and answered 500. They now answer 404 with
    `Cache-Control: no-store`, as blob streaming already does.

    *Yaroslav Shmarov*

*   Enqueue `ActiveStorage::AnalyzeJob` once when the same blob object is attached to several records in one commit.

    Each attachment's commit callback saw the blob as unanalyzed and enqueued its own job.

    *Andrew Fader*

*   Discard `ActiveStorage::AnalyzeJob` when the blob's file is missing.

    Analysis of a blob whose file is no longer in the service can never
    succeed, but the job retried it. `AnalyzeJob` now discards on
    `ActiveStorage::FileNotFoundError`, as `MirrorJob` does.

    `S3Service` now raises `ActiveStorage::FileNotFoundError` from a streaming
    download whose object is deleted after the download starts, instead of
    `Aws::S3::Errors::NoSuchKey` or `Aws::S3::Errors::NotFound`.

    *Yaroslav Shmarov*

*   Keep named elements on the page from breaking Active Storage direct uploads.

    A named element such as `<img name="head">` on the page, or an
    `<input name="disabled">` inside a form, shadowed the `document` and form
    properties that the direct upload JavaScript reads, so uploads could fail or
    form inputs could stay disabled.

    *Gannon McGibbon*

*   Fix subclasses missing `has_one_attached` and `has_many_attached` attachments added to their parent class later.

    A subclass that had already declared an attachment of its own did not see
    attachments declared on its parent afterwards, so attaching a file to them
    on the subclass raised `NoMethodError` and their options were ignored.

    *Carlos Daniel Pohlod*

*   Save the blob before writing its file in `ActiveStorage::Blob.compose`.

    `compose` wrote the composed file to the service and then saved the blob.
    If the save failed, the file stayed in the service with no blob referring
    to it, and a custom `key` already used by another blob replaced that
    blob's file. The blob is now saved first, as in `create_and_upload!`, and
    nothing is written if the save fails. If the write fails, the saved blob
    remains, as it does when an upload fails.

    *Gannon McGibbon*

*   Prevent caches from storing errors from Active Storage proxy downloads.

    A cache could store a 404 before an upload completed and continue to serve
    it after the file became available. Active Storage now sends
    `Cache-Control: no-store` if the download fails before Rails commits the
    response.

    *Joseph Izaguirre*

*   Allow variants of blobs the image processor cannot transform.

    Transformers registered in `config.active_storage.transformers` are asked whether they accept a
    blob, the way previewers already are. A blob accepted by one is variable, so `variant` and
    `representation` work for media types that are not images. Such a variant defaults to the blob's
    own format rather than to PNG.

        # lib/audio_transformer.rb
        class AudioTransformer < ActiveStorage::Transformers::Transformer
          def self.accept?(blob)
            blob.content_type.start_with?("audio/")
          end

          private
            def process(file, format:)
              # ...
            end
        end

        # config/application.rb
        require_relative "../lib/audio_transformer" # to resolve AudioTransformer
        config.active_storage.transformers = [ AudioTransformer ]

    Images remain governed by `ActiveStorage.variable_content_types` and the transformer configured
    by `config.active_storage.variant_processor`.

    `ActiveStorage::Variation#transform` now takes an optional `transformer:` keyword argument,
    which defaults to `ActiveStorage.variant_transformer`.

    *Julian Rubisch*

*   Add `ActiveStorage::Blob#pdf?`

    Returns true if the content type is "application/pdf" or a PDF-based file
    like Illustrator.

    *Petrik de Heus*

*   Preserve committed proxy responses when a storage error interrupts a
    streamed download.

    [GHSA-4v2w-w6g6-f8f8]

    *Jeremy Daer*

*   Derive `ActiveStorage::Filename#base` and `#extension` from the sanitized
    filename.

    This prevents null bytes and invalid byte sequences in stored filename
    metadata from raising when a blob is opened or represented. Existing blob
    records are handled without a data migration.

    [GHSA-p2pm-g2h6-7j5j]

    *Jeremy Daer*

*   Ship an ImageMagick security policy and apply it to every ImageMagick
    process MiniMagick spawns.

    ImageMagick chooses a coder from the content of the file it is given, and
    some coders act on files named inside the image rather than on the image
    itself. Active Storage constrained none of them, so an uploaded file could
    reach any coder the host's policy allowed, through the ImageMagick analyzer
    at attach time, with no variant or `analyze` call in the application.

    Active Storage now ships a `policy.xml` in
    `ActiveStorage::ImageMagick::POLICY_DIRECTORY` and prepends that directory
    to `MAGICK_CONFIGURE_PATH` through `MiniMagick.cli_env`. ImageMagick applies
    every policy file on its search path, so the shipped policy adds to the
    host's policy rather than replacing it. A `MAGICK_CONFIGURE_PATH` set in the
    environment or in `MiniMagick.cli_env`, including by an initializer or
    dotenv, is kept after the shipped directory.

    The shipped policy denies the coders that script ImageMagick (`MSL`), read
    or delete files other than the image (`TEXT`, `EPHEMERAL`), fetch remote
    references (`URL`, `HTTP`, `HTTPS`, `FTP`), display to a screen (`SHOW`,
    `WIN`, `PLT`), or hand the file to Ghostscript (the `PS`, `EPS`, `EPT` and
    `PDF` coders, every alias of them, and the `gs` delegate), or reach a file
    directly (`FILE`, `MPC`, `XPS`, `PCL`), and it refuses `@filename`
    indirection. The policy applies to every ImageMagick command MiniMagick
    runs, not only Active Storage's.

    These applications must act:

    *   One whose variant processor is `:mini_magick` has to use mini_magick 5.1
        or later, which applying the policy requires. With an older mini_magick,
        it raises at boot.
    *   One that renders PostScript or PDF through ImageMagick has to re-allow
        the `gs` delegate and the coders it uses in the host's `policy.xml`. A
        host policy that allows a coder overrides the shipped deny.
    *   One that replaces `MiniMagick.cli_env` after it boots, clears the
        environment with `MiniMagick.cli_prefix`, or installs its own
        `MiniMagick::Shell` never receives the shipped policy and has to carry
        its rules in ImageMagick's system policy. So does one that uses
        GraphicsMagick, which does not read ImageMagick policies.

    Every other application needs no change. See "ImageMagick Security Policy"
    in the Active Storage guide.

    [GHSA-f3w6-w445-fwh9]

    *Mike Dalessio*

*   Enforce the declared content length on Google Cloud Storage direct uploads.

    The signed URL now requires an `x-goog-content-length-range` header matching the blob's
    `byte_size`, so Cloud Storage rejects a body of any other size.

    Browsers send the new header, so a bucket's CORS configuration must list
    `x-goog-content-length-range` in `responseHeader`, or direct uploads from the browser fail.

    [GHSA-hfr4-8rjc-97m2]

    *Mike Dalessio*

*   Sign GCS direct uploads with V2 when `cache_control` is set.

    V4 signatures did not bind the Content-Type or Content-MD5 headers, so the uploader could
    choose the stored Content-Type. Direct-upload URLs with `cache_control` are no longer limited
    to 7 days, and the client sends `Cache-Control` unsigned.

    [GHSA-3w93-6hmw-whh4]

    *Mike Dalessio*

*   Stop an uploaded filename choosing the extension of the tempfile Active
    Storage hands to an external tool.

    `ActiveStorage::Blob#open` named its tempfile after the uploaded filename,
    extension and all. Tools that select a decoder from the extension alone,
    such as FFmpeg's AviSynth demuxer on `.avs`, therefore took their
    instructions from the uploader. The extension is now kept only when it
    denotes the blob's recorded media type, and dropped otherwise.

    [GHSA-v924-7rp8-4mxh]

    *Mike Dalessio*

*   Restrict the formats ffmpeg and ffprobe will open when previewing and
    analyzing video and audio.

    Active Storage now passes `-format_whitelist` before the input at every
    ffmpeg and ffprobe call site, limiting demuxer selection to common audio and
    video container formats. Configure the list with
    `config.active_storage.ffmpeg_allowed_formats`, or set it to `nil` to let
    ffmpeg choose any demuxer it was built with.

    Files in other formats, such as MXF, DV, AC3, WavPack, AU, W64, and raw
    H.264 or MPEG-1/2 video streams, now fail to preview with
    `ActiveStorage::PreviewError`, and their analysis stores no media metadata
    and logs a warning. Add their demuxers to the list to keep them.

    ```ruby
    config.active_storage.ffmpeg_allowed_formats += %w[ mxf ]
    ```

    [GHSA-3f4q-8x5m-76v8]

    *Mike Dalessio*

*   Detect axis-swapping orientations in the Vips image analyzer from libvips' normalized
    `orientation` field instead of parsing the `exif-ifd0-Orientation` label.

    This is the same field `autorot` reads when generating variants, so the reported width and
    height now match the variant output by construction. It also covers formats that store the
    orientation outside an EXIF block, such as TIFF, which the label parsing missed.

    *Greg Pavlik*

*   Forward other options from `has_one_attached` and `has_many_attached` to the attachment association.

    ```ruby
    class User < ApplicationRecord
      has_one_attached :avatar, deprecated: true
    end
    ```

    *Jean-Samuel Aubry-Guzzi*

*   Introduce `config.active_storage.s3_public_uploads_via_acl` to stop setting the `public-read` ACL on S3 uploads for services configured with `public: true`.

    Bucket owner enforced is now both the default and the recommended S3 object ownership setting,
    and rejects any request that specifies an ACL. Uploading through a `public: true` service to
    such a bucket previously failed outright because Active Storage always attached a `public-read` ACL,
    with no way to opt out.

    Setting this to `false` skips the ACL; grant public read access through a bucket policy instead.
    Buckets that still use ACLs can restore the previous behavior for a given service by setting the
    `acl` option explicitly in its `upload` configuration.

    The default remains `true`, matching existing behavior. New applications generated with
    `config.load_defaults 8.2` get `false`.

    *Florent Beaurain*

*   Introduce `config.active_storage.draw_direct_upload_route` to disable the direct upload route without affecting the other Active Storage routes.

    When disabled, Action Text's `rich_textarea` omits `data-direct-upload-url` unless one is passed explicitly, and a Trix editor without that attribute hides its attach button and ignores dropped or pasted files.

    *Niklas Häusele*

*   Boot when libvips is missing.

    An application with the ruby-vips gem installed but no libvips could not start. Active Storage
    now treats any `LoadError` from requiring ruby-vips as ruby-vips being unavailable, and stops
    loading `image_processing/vips` once it is. The application boots and logs a warning that
    generating variants needs libvips.

    Fixes #58723.

    *Mike Dalessio*, *Vandenbogaerde Nicolas*

*   Boot with an unsupported libvips or ruby-vips unless the variant processor uses it.

    An installed libvips or ruby-vips too old to block the unfuzzed loaders raised during application
    boot for every variant processor. Active Storage now raises only when the `:vips` processor loads
    or the Vips analyzer reads an image, so `:mini_magick` applications boot again.

    Fixes #58394.

    *Mike Dalessio*

*   Marcel 2 for content type detection

    Broader and more precise MIME type detection, security hardening, and uses canonical types
    instead of aliases (`text/x-yaml` → `application/yaml`).

    *Jeremy Daer*

*   Allow ffmpeg and ffprobe input arguments to be configured.

    Two new configuration parameters are introduced.
    `config.active_storage.video_preview_input_arguments` is passed to ffmpeg before `-i`, and
    `config.active_storage.ffprobe_arguments` is passed to ffprobe before the file path. Both
    default to `""`.

    ffmpeg's flags are position dependent, and these parameters carry the ones that apply to the
    input, such as `-codec_whitelist`, `-f`, and `-protocol_whitelist`. For example, an
    application that accepts only H.264 video with AAC audio:

    ```ruby
    config.active_storage.video_preview_input_arguments = "-codec_whitelist h264,aac"
    config.active_storage.ffprobe_arguments = "-codec_whitelist h264,aac"
    ```

    `ffprobe_arguments` applies to both `ActiveStorage::Analyzer::VideoAnalyzer` and
    `ActiveStorage::Analyzer::AudioAnalyzer`.

    *Mike Dalessio*

*   Allow `config.active_storage.variant_processor` to be set to a transformer class.

    `config.active_storage.variant_processor` now accepts a class, in addition to `:vips`,
    `:mini_magick`, and `:disabled`. The class must implement the interface defined by
    `ActiveStorage::Transformers::Transformer`. Active Storage then uses it for variant processing.

    ```ruby
    config.active_storage.variant_processor = CustomTransformer
    ```

    Note that the built-in image analyzers accept a blob only when `variant_processor` is `:vips` or
    `:mini_magick`, so setting this configuration to a custom class requires adding a custom
    analyzer to `config.active_storage.analyzers` as well.

    An unrecognized value now raises `ArgumentError` while booting, instead of failing later with
    `NoMethodError` when a variant is generated.

    *Mike Dalessio*

*   Disable libvips's unfuzzed image loaders and savers.

    libvips flags some of its loaders and savers as "unfuzzed" or "untrusted", meaning they are only
    safe for trusted content. Active Storage will call `Vips.block_untrusted(true)` to disable them
    while booting. An application that needs a specific loader or saver may re-enable it in an
    initializer.

    This is a breaking change for applications that process image types with an unfuzzed loader or
    saver. Variant transformation of BMP, ICO, and PSD attachments will raise `Vips::Error`, and
    analysis of these and other types such as SVG, JPEG XL, JPEG 2000, and Netpbm will no longer
    record `width` and `height`. Requesting an unfuzzed output format, typically FITS, JXL, or
    anything delegated to ImageMagick, will also raise `Vips::Error`. Attaching, storing, and
    downloading are unchanged.

    An application seeing `Vips::Error` raised during image transformation may wish to remove the
    affected content types from `config.active_storage.variable_content_types` in an initializer.
    Active Storage will then treat those attachments as not variable and will not generate variants
    for them. This most often matters to an application that transforms images during a request
    rather than in a background job, where the failure surfaces as an error response instead of a
    failed job.

    ```ruby
    Rails.application.config.active_storage.variable_content_types -=
      %w[ image/bmp image/vnd.microsoft.icon image/vnd.adobe.photoshop ]
    ```

    Applications using the `:mini_magick` variant processor will see no change in how their
    attachments are processed, but the loaders and savers will be disabled process-wide whenever
    ruby-vips is installed, and the version requirements below will still apply. Such an application
    may remove ruby-vips from its Gemfile to avoid both.

    The minimum supported version of libvips is now 8.13, and the minimum supported version of
    ruby-vips is now 2.2.1. These are the earliest versions that are capable of disabling untrusted
    operations. When ruby-vips is installed and either minimum is not met, Active Storage will raise
    a `RuntimeError` while booting rather than run in an unsecurable environment.

    [GHSA-xr9x-r78c-5hrm]
    [CVE-2026-66066]

    *Mike Dalessio*
*   Validate variant transformations against a libvips allowlist when using the
    Vips transformer.

    The fix for CVE-2025-24293 only guarded the `ImageMagick` transformer, so
    transformation names reaching the `Vips` transformer were dispatched to
    libvips without any validation.

    Method and argument validation now lives in
    `ActiveStorage::Transformers::ImageProcessingTransformer`, and each backend
    declares its own allowlist, since ImageMagick options and libvips operations
    do not share the same vocabulary. ImageMagick keeps
    `ActiveStorage.supported_image_processing_methods`, and libvips uses the new
    `ActiveStorage.supported_vips_image_processing_methods`, which can be
    extended with `config.active_storage.supported_vips_image_processing_methods`.

    Transformers inheriting from
    `ActiveStorage::Transformers::ImageProcessingTransformer` are now required to
    implement `supported_methods`.

    *Nicolas Vandenbogaerde*

*   Fix `MirrorService#mirror` losing blob metadata when copying to mirrors.

    Mirrored copies on S3, Azure, and GCS were served as `application/octet-stream`
    because `content_type`, `filename`, `disposition`, and `custom_metadata` were
    dropped. Forward the blob's `service_metadata` to each mirror's upload.

    Fixes #57270.

    *Maksim Romanov* + *Andrii Furmanets*

*   Offload ActiveStorage::Blob#metadata sync to background

    Problem:

    A data race can occur when both a http server and a background worker (
    `ActiveStorage::AnalyzeJob`) attempt to update a blob's metadata
    simultaneously. This leads to a 409 conflict on GCS.

    Solution:

    Offload the metadata upload to a background job so the 409 no longer breaks
    the request with a 500. Applications can add `retry_on` to
    `ActiveStorage::SyncMetadataJob` to retry the conflict for their service.

    `ActiveStorage::Service#update_metadata` now instruments the work and
    delegates it to a new `update_metadata_for` method. Custom services that
    overrode `update_metadata` should override `update_metadata_for` instead, so
    the work runs inside the instrumentation.

    *Shouichi Kamiya*

*   Update Active Storage for ImageProcessing 2.0.

    ImageProcessing 2.0 now requires adding `ruby-vips` or `mini_magick` gems explicitly to the Gemfile.

    *Janko Marohnić*

*   Prevent `ActiveStorage.touch_attachment_records = false` from crashing the attachment of a Blob.

    When `ActiveStorage.touch_attachment_records` was set to `false`, attaching a existing Blob to a Record
    would raise an error. This is now fixed.

    *Edouard Chin*

*   Parallelize `exist?` checks and uploads in `MirrorService#mirror` using
    the existing internal thread pool. With N mirrors, wall time drops from
    O(N) to O(1) network round-trips for both phases.

    *Denis Savchuk*

*   Fix `MirrorService#mirror` raising `ActiveStorage::IntegrityError` when
    mirroring without a checksum (e.g., `track_variants: false`).

    *Denis Savchuk*

*   Don't bump `lock_version` on attachment records' parents during blob analysis.

    `ActiveStorage::AnalyzeJob` writes only to `Blob#metadata`. The cascade
    that touches attached records (and their parents) exists for cache-key
    invalidation; when those records use optimistic locking, the previous
    behavior bumped `lock_version`, causing concurrent form edits to raise
    spurious `ActiveRecord::StaleObjectError`s. The `updated_at` cascade is
    preserved; the `lock_version` bump on this code path is now suppressed.

    Fixes #55764.

    *Greg Pavlik*

*   Accept Tempfile as ActiveStorage attachable.

    ```ruby
    tempfile = Tempfile.open(["users", ".csv"])
    write_csv_to(tempfile)
    export.csv.attach(tempfile)
    ```

    *Shouichi Kamiya*

*   Require image processing backend upfront when Active Storage is being loaded.

    This removes extra overhead when processing first variant after deploy and improves copy-on-write for preforking web servers.

    *Janko Marohnić*

*   ActiveStorage ProxyController now set relevant `Last-Modified`

    It is now set to `Blob#created_at` instead of being hardcoded to January 1st 2011.

    *Jean Boussier*

*   Preserve attachment changes when converting record to another class using STI.

    *fatkodima*

*   Add a helper to get the combined byte size of blobs attached via `has_many_attached`.

    ```ruby
    document.images.byte_size # => 2048
    ```

    *Sandip Mane*, *fatkodima*

*   Implement `attach!` as a bang counterpart to `attach`.

    This method raises an exception if the attachment was not saved, similar
    to how `save!` raises an exception if an Active Record object is found to
    be invalid prior to be persisted.

    *Quentin de Metz*

*   Correct unexpected behavior resulting from dependent: :purge when using
    has_one_attached or has_many_attached. Fixes #36423.

    *Mark Oveson*

*   Allow configuring Active Storage base controller parent class

    This enables users to change the parent class for
    `ActiveStorage::BaseController`, including the option to inherit from
    `ActionController::API` for api-only apps.

    *Andrew White*, *Santiago Bartesaghi*, *zzak*

*   Fix image analyzer reporting wrong dimensions for EXIF orientations involving a mirror.

    `rotated_image?` was swapping width/height for orientations 2 and 4 (flip-only, no 90°
    rotation), which do not change portrait/landscape orientation. It was also missing orientations
    5 and 7 (flip + 90° rotation), which do require a swap. Only orientations 5, 6, 7, and 8
    involve a 90° or 270° rotation and should trigger a dimension swap.

    *Bogdan Gusiev*

*   Define `as_json` on `ActiveStorage::Attached::One` and `ActiveStorage::Attached::Many`.

    The proxies hold a back-reference to the owning record in `@record`. Without an explicit
    `as_json`, the default `Object#as_json` fall back serialized `instance_values`, which made
    `record.to_json` recurse infinitely whenever the attached name collided with a model
    attribute (e.g. an `ignored_columns` column brought back by `select('*')`).

    `Attached::One#as_json` now returns the attachment record's JSON when attached and `nil`
    otherwise. `Attached::Many#as_json` returns the attachment records' JSON as an array.

    *Renxiang Cai*

*   Configurable maximum streaming chunk size

    Makes sure that byte ranges for blobs don't exceed 100mb by default.
    Content ranges that are too big can result in denial of service.

    *Gannon McGibbon*

*   Prevent path traversal in `DiskService`.

    `DiskService#path_for` now raises an `InvalidKeyError` when passed keys with dot segments (".",
    ".."), or if the resolved path is outside the storage root directory.

    `#path_for` also now consistently raises `InvalidKeyError` if the key is invalid in any way, for
    example containing null bytes or having an incompatible encoding. Previously, the exception
    raised may have been `ArgumentError` or `Encoding::CompatibilityError`.

    `DiskController` now explicitly rescues `InvalidKeyError` with appropriate HTTP status codes.

    *Mike Dalessio*

*   Prevent glob injection in `DiskService#delete_prefixed`.

    Escape glob metacharacters in the resolved path before passing to `Dir.glob`.

    Note that this change breaks any existing code that is relying on `delete_prefixed` to expand
    glob metacharacters. This change presumes that is unintended behavior (as other storage services
    do not respect these metacharacters).

    *Mike Dalessio*


*   Restore ADC when signing URLs with IAM for GCS

    ADC was previously used for automatic authorization when signing URLs with IAM.
    Now it is again, but the auth client is memoized so that new credentials are only
    requested when the current ones expire. Other auth methods can now be used
    instead by setting the authorization on `ActiveStorage::Service::GCSService#iam_client`.

    ```ruby
    ActiveStorage::Blob.service.iam_client.authorization = Google::Auth::ImpersonatedServiceAccountCredentials.new(options)
    ```

    This is safer than setting `Google::Apis::RequestOptions.default.authorization`
    because it only applies to Active Storage and does not affect other Google API
    clients.

    *Justin Malčić*

*   Move responsibility for checksums storage service

    The storage service should implement calculating and
    validating checksums.

    *Matt Pasquini*

*   Analyze attachments before validation

    Attachment metadata (width, height, duration, etc.) is now available for
    model validations:

    ```ruby
    class User < ApplicationRecord
      has_one_attached :avatar

      validate :validate_avatar_dimensions, if: -> { avatar.attached? }

      def validate_avatar_dimensions
        if avatar.metadata[:width] < 200 || avatar.metadata[:height] < 200
          errors.add(:avatar, "must be at least 200x200")
        end
      end
    end
    ```

    Configure when analysis is performed:

    * `analyze: :immediately` (default in 8.2) - Analyze before validation
    * `analyze: :later` - Analyze after upload from local IO or via background job
    * `analyze: :lazily` - Skip automatic analysis; analyze on-demand

    ```ruby
    has_one_attached :document, analyze: :later
    has_many_attached :files, analyze: :lazily

    # Or set the global default:
    config.active_storage.analyze = :later
    ```

    Direct uploads bypass the server so the file isn't locally available
    for analysis. In this case, `:immediately` falls back to `:later`,
    analyzing via background job after upload completes. Metadata isn't
    available for validation; validate on the client side instead.

    *Jeremy Daer*

*   Use local files for immediate variant processing and analysis

    `process: :immediately` variants and blob analysis use local files
    directly instead of re-downloading after upload.

    Applies when attaching uploadable io, not when attaching an existing Blob.

    *Jeremy Daer*

*   Introduce `ActiveStorage::Attachment` upload callbacks

    `after_upload` fires after an attachment's blob is uploaded, enabling
    analysis and processing to run deterministically rather than assuming
    after-commit callback execution ordering.

    ```ruby
    ActiveStorage::Attachment.after_upload do
      # Your custom logic here
    end
    ```

    *Jeremy Daer*

*   Introduce immediate variants that are generated immediately on attachment

    The new `process` option determines when variants are created:

    - `:lazily` (default) - Variants are created dynamically when requested
    - `:later` (replaces `preprocessed: true`) - Variants are created after attachment, in a background job
    - `:immediately` (new) - Variants are created along with the attachment

    ```ruby
    has_one_attached :avatar do |attachable|
      attachable.variant :thumb, resize_to_limit: [100, 100], process: :immediately
    end
    ```

    The `preprocessed: true` option is deprecated in favor of `process: :later`.

    *Tom Rossi*

*   Make `Variant#processed?` and `VariantWithRecord#processed?` public so apps can check variant generation status.

    *Tom Rossi*

*   `ActiveStorage::Blob#open` can now be used without passing a block, like `Tempfile.open`. When using this form the
    returned temporary file must be unlinked manually.

    *Bart de Water*

Please check [8-1-stable](https://github.com/rails/rails/blob/8-1-stable/activestorage/CHANGELOG.md) for previous changes.
