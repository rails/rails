# frozen_string_literal: true

require "securerandom"

module ActiveStorage::Streaming
  extend ActiveSupport::Concern
  DEFAULT_BLOB_STREAMING_DISPOSITION = "inline"

  include ActionController::DataStreaming
  include ActionController::Live

  private
    # Stream the blob in byte ranges specified through the header
    def send_blob_byte_range_data(blob, range_header, disposition: nil, filename: nil)
      ranges = Rack::Utils.get_byte_ranges(range_header, blob.byte_size)

      return head(:range_not_satisfiable) unless ranges_valid?(ranges)
      return head(:range_not_satisfiable) if ranges.length > ActiveStorage.streaming_max_ranges

      if ranges.length == 1
        range = ranges.first
        content_type = blob.content_type_for_serving
        data = blob.download_chunk(range)

        response.headers["Content-Range"] = "bytes #{range.begin}-#{range.end}/#{blob.byte_size}"
      else
        boundary = SecureRandom.hex
        content_type = "multipart/byteranges; boundary=#{boundary}"
        data = +""

        ranges.compact.each do |range|
          chunk = blob.download_chunk(range)

          data << "\r\n--#{boundary}\r\n"
          data << "Content-Type: #{blob.content_type_for_serving}\r\n"
          data << "Content-Range: bytes #{range.begin}-#{range.end}/#{blob.byte_size}\r\n\r\n"
          data << chunk
        end

        data << "\r\n--#{boundary}--\r\n"
      end

      response.headers["Accept-Ranges"] = "bytes"
      response.headers["Content-Length"] = data.length.to_s

      send_data(
        data,
        disposition: blob_disposition_for_serving(blob, disposition),
        filename: blob_filename_for_serving(blob, filename),
        status: :partial_content,
        type: content_type
      )
    end

    def blob_disposition_for_serving(blob, disposition)
      blob.forced_disposition_for_serving || disposition.to_s.presence_in(%w( attachment inline )) || DEFAULT_BLOB_STREAMING_DISPOSITION
    end

    def blob_filename_for_serving(blob, filename)
      blob_filename = blob.filename.sanitized
      requested_filename = ActiveStorage::Filename.new(filename).sanitized if filename.is_a?(String)
      if requested_filename.blank?
        blob_filename
      else
        base = ActiveStorage::Filename.new(requested_filename).base
        extension = ActiveStorage::Filename.new(blob_filename).extension_with_delimiter

        base + extension
      end
    end

    def ranges_valid?(ranges)
      return false if ranges.blank? || ranges.all?(&:blank?)

      ranges.sum { |range| range.end - range.begin } < ActiveStorage.streaming_chunk_max_size
    end

    # Stream the blob from storage directly to the response. The disposition can be controlled by setting `disposition`
    # to `:attachment` or `:inline`; any other value falls back to `inline`. The filename can be set with `filename`,
    # which always keeps the blob's extension. The content type and the default filename are set from the `blob`.
    def send_blob_stream(blob, disposition: nil, filename: nil) # :doc:
      send_stream(
          filename: blob_filename_for_serving(blob, filename),
          disposition: blob_disposition_for_serving(blob, disposition),
          type: blob.content_type_for_serving) do |stream|
        blob.download do |chunk|
          stream.write chunk
        end
      rescue ActiveStorage::FileNotFoundError
        raise if response.committed?

        no_store
        head :not_found
      rescue
        # Until the first chunk is written, status and caching headers are set
        # but not committed. Change the status to 500 manually.
        unless response.committed?
          no_store
          head :internal_server_error
        end

        raise
      end
    end
end
