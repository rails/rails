# frozen_string_literal: true

module ActiveStorage
  # Active Storage \Analyzer
  # ========================
  #
  # This is an abstract base class for analyzers, which extract metadata from blobs. See
  # ActiveStorage::Analyzer::VideoAnalyzer for an example of a concrete subclass.
  class Analyzer
    attr_reader :blob

    # Implement this method in a concrete subclass. Have it return `true` when given a blob from which
    # the analyzer can extract metadata.
    #
    #: (ActiveStorage::Blob) -> bool
    def self.accept?(blob)
      false
    end

    # Implement this method in concrete subclasses. It will determine if blob analysis
    # should be done in a job or performed inline. By default, analysis is enqueued in a job.
    #
    #: () -> bool
    def self.analyze_later?
      true
    end

    #: (ActiveStorage::Blob) -> void
    def initialize(blob)
      @blob = blob
    end

    # Override this method in a concrete subclass. Have it return a Hash of metadata.
    #
    #: () -> Hash[Symbol, top]
    def metadata
      raise NotImplementedError
    end

    private
      # Downloads the blob to a tempfile on disk. See ActiveStorage::Blob#open for details.
      def download_blob_to_tempfile(&block) # :doc:
        blob.open tmpdir: tmpdir, &block
      end

      def logger # :doc:
        ActiveStorage.logger
      end

      def tmpdir # :doc:
        Dir.tmpdir
      end

      def instrument(analyzer, &block) # :doc:
        ActiveSupport::Notifications.instrument("analyze.active_storage", analyzer: analyzer, &block)
      end
  end
end
