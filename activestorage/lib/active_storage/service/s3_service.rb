# frozen_string_literal: true

gem "aws-sdk-s3", "~> 1.48"

require "aws-sdk-s3"
require "active_support/core_ext/numeric/bytes"

module ActiveStorage
  # Active Storage \S3 \Service
  # ===========================
  #
  # Wraps the Amazon Simple Storage Service (S3) as an Active Storage service.
  # See ActiveStorage::Service for the generic API documentation that applies to all services.
  class Service::S3Service < Service
    attr_reader :client, :bucket, :default_digest_type, :default_digest_class
    attr_reader :multipart_upload_threshold, :upload_options

    #: (bucket: String, ?upload: Hash[Symbol, top], ?public: boolish, ?default_digest_type: Symbol | String, **untyped) -> void
    def initialize(bucket:, upload: {}, public: false, default_digest_type: :md5, **options)
      @client = Aws::S3::Resource.new(**options)
      @transfer_manager = Aws::S3::TransferManager.new(client: @client.client) if defined?(Aws::S3::TransferManager)
      @bucket = @client.bucket(bucket)

      @default_digest_type = default_digest_type.downcase.to_sym
      @default_digest_class = digest_to_class(@default_digest_type)

      @multipart_upload_threshold = upload.delete(:multipart_threshold) || 100.megabytes
      @public = public

      @upload_options = upload
      @upload_options[:acl] = "public-read" if public? && ActiveStorage.s3_public_uploads_via_acl
    end

    def upload(key, io, checksum: nil, filename: nil, content_type: nil, disposition: nil, custom_metadata: {}, **)
      instrument :upload, key: key, checksum: checksum do
        content_disposition = content_disposition_with(filename: filename, type: disposition) if disposition && filename

        if io.size < multipart_upload_threshold
          upload_with_single_part key, io, checksum: checksum, content_type: content_type, content_disposition: content_disposition, custom_metadata: custom_metadata
        else
          upload_with_multipart key, io, content_type: content_type, content_disposition: content_disposition, custom_metadata: custom_metadata
        end
      end
    end

    def download(key, &block)
      if block_given?
        instrument :streaming_download, key: key do
          stream(key, &block)
        end
      else
        instrument :download, key: key do
          object_for(key).get.body.string.force_encoding(Encoding::BINARY)
        rescue Aws::S3::Errors::NoSuchKey
          raise ActiveStorage::FileNotFoundError
        end
      end
    end

    def download_chunk(key, range)
      instrument :download_chunk, key: key, range: range do
        object_for(key).get(range: "bytes=#{range.begin}-#{range.exclude_end? ? range.end - 1 : range.end}").body.string.force_encoding(Encoding::BINARY)
      rescue Aws::S3::Errors::NoSuchKey
        raise ActiveStorage::FileNotFoundError
      end
    end

    def delete(key)
      instrument :delete, key: key do
        object_for(key).delete
      end
    end

    def delete_prefixed(prefix)
      instrument :delete_prefixed, prefix: prefix do
        bucket.objects(prefix: prefix).batch_delete!
      end
    end

    def exist?(key)
      instrument :exist, key: key do |payload|
        answer = object_for(key).exists?
        payload[:exist] = answer
        answer
      end
    end

    def url_for_direct_upload(key, expires_in:, content_type:, content_length:, checksum:, custom_metadata: {})
      instrument :url, key: key do |payload|
        options = { expires_in: expires_in.to_i, content_type: content_type, content_length: content_length,
          metadata: custom_metadata, whitelist_headers: ["content-length"] }

        payload[:url] = if checksum&.start_with?("sha256:")
          presigned_sha256_request(key, checksum, **options).first
        else
          object_for(key).presigned_url(:put, **options, **s3_sdk_upload_params(checksum), **upload_options)
        end
      end
    end

    def headers_for_direct_upload(key, content_type:, checksum:, filename: nil, disposition: nil, custom_metadata: {}, **)
      content_disposition = content_disposition_with(type: disposition, filename: filename) if filename

      if checksum&.start_with?("sha256:")
        _, headers = presigned_sha256_request(key, checksum, metadata: custom_metadata)
      else
        algorithm, digest = checksum_parts(checksum)
        headers = custom_metadata_headers(custom_metadata)
        headers["Content-MD5"] = digest if digest && algorithm == :md5
      end

      { "Content-Type" => content_type, "Content-Disposition" => content_disposition, **headers }
    end

    def compose(source_keys, destination_key, filename: nil, content_type: nil, disposition: nil, custom_metadata: {})
      content_disposition = content_disposition_with(type: disposition, filename: filename) if disposition && filename

      upload_stream(
        key: destination_key,
        content_type: content_type,
        content_disposition: content_disposition,
        part_size: MINIMUM_UPLOAD_PART_SIZE,
        metadata: custom_metadata,
        **upload_options
      ) do |out|
        source_keys.each do |source_key|
          stream(source_key) do |chunk|
            IO.copy_stream(StringIO.new(chunk), out)
          end
        end
      end
    end

    def compute_checksum(file, **options)
      digest_type = options[:check_digest_type] || default_digest_type
      digest_type == :md5 ? super : "#{digest_type}:#{super}"
    end

    def checksum_implementation(check_digest_type: nil, **)
      return default_digest_class unless check_digest_type && check_digest_type != default_digest_type
      digest_to_class(check_digest_type)
    end

    private
      def digest_to_class(check_digest_type)
        case check_digest_type
        when :md5
          OpenSSL::Digest::MD5
        when :sha256
          OpenSSL::Digest::SHA256
        else
          raise ActiveStorage::IntegrityError, "Digest type #{check_digest_type} is not supported"
        end
      end

      def checksum_parts(checksum)
        if checksum&.include?(":")
          algorithm, digest = checksum.split(":", 2)
          digest_to_class(algorithm.to_sym)
          [ algorithm.to_sym, digest ]
        elsif default_digest_type == :sha256 && checksum&.bytesize == 44
          [ :sha256, checksum ]
        else
          [ :md5, checksum ]
        end
      end

      def s3_sdk_upload_params(checksum)
        return {} unless checksum

        algorithm, digest = checksum_parts(checksum)
        algorithm == :md5 ? { content_md5: digest } : { checksum_algorithm: "SHA256", checksum_sha256: digest }
      end

      def presigned_sha256_request(key, checksum, **options)
        object_for(key).presigned_request(:put, **options, checksum_sha256: checksum.delete_prefix("sha256:"), **upload_options)
      end

      def verify_integrity_of(file, checksum:)
        algorithm, digest = checksum_parts(checksum)
        actual_digest = checksum_implementation(check_digest_type: algorithm).file(file).base64digest
        unless actual_digest == digest
          raise ActiveStorage::IntegrityError, "Checksum verification failed expecting #{checksum}, but downloaded file having #{actual_digest}"
        end
      end

      def upload_stream(key:, **options, &block)
        if @transfer_manager
          @transfer_manager.upload_stream(key: key, bucket: bucket.name, **options, &block)
        else
          object_for(key).upload_stream(**options, &block)
        end
      end

      def private_url(key, expires_in:, filename:, disposition:, content_type:, **client_opts)
        object_for(key).presigned_url :get, expires_in: expires_in.to_i,
          response_content_disposition: content_disposition_with(type: disposition, filename: filename),
          response_content_type: content_type, **client_opts
      end

      def public_url(key, **client_opts)
        object_for(key).public_url(**client_opts)
      end

      MAXIMUM_UPLOAD_PARTS_COUNT = 10000
      MINIMUM_UPLOAD_PART_SIZE   = 5.megabytes

      def upload_with_single_part(key, io, checksum: nil, content_type: nil, content_disposition: nil, custom_metadata: {})
        object_for(key).put(body: io, **s3_sdk_upload_params(checksum), content_type: content_type, content_disposition: content_disposition, metadata: custom_metadata, **upload_options)
      rescue Aws::S3::Errors::BadDigest
        raise ActiveStorage::IntegrityError
      end

      def upload_with_multipart(key, io, content_type: nil, content_disposition: nil, custom_metadata: {})
        part_size = [ io.size.fdiv(MAXIMUM_UPLOAD_PARTS_COUNT).ceil, MINIMUM_UPLOAD_PART_SIZE ].max

        upload_stream(
          key: key,
          content_type: content_type,
          content_disposition: content_disposition,
          part_size: part_size,
          metadata: custom_metadata,
          **upload_options
        ) do |out|
          IO.copy_stream(io, out)
        end
      end

      def object_for(key)
        bucket.object(key)
      end

      # Reads the object for the given key in chunks, yielding each to the block.
      def stream(key)
        object = object_for(key)

        chunk_size = 5.megabytes
        offset = 0

        raise ActiveStorage::FileNotFoundError unless object.exists?

        while offset < object.content_length
          yield object.get(range: "bytes=#{offset}-#{offset + chunk_size - 1}").body.string.force_encoding(Encoding::BINARY)
          offset += chunk_size
        end
      rescue Aws::S3::Errors::NoSuchKey, Aws::S3::Errors::NotFound
        raise ActiveStorage::FileNotFoundError
      end

      def custom_metadata_headers(metadata)
        metadata.transform_keys { |key| "x-amz-meta-#{key}" }
      end
  end
end
