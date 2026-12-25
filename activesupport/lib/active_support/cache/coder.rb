# frozen_string_literal: true

require_relative "entry"

module ActiveSupport
  module Cache
    class Coder # :nodoc:
      def initialize(serializer, compressor, legacy_serializer: false)
        @serializer = serializer
        @compressor = compressor
        @legacy_serializer = legacy_serializer
      end

      def dump(entry)
        return @serializer.dump(entry) if @legacy_serializer

        dump_compressed(entry, Float::INFINITY)
      end

      def dump_compressed(entry, threshold)
        return @serializer.dump_compressed(entry, threshold) if @legacy_serializer

        value = entry.value

        # If value is a string with a supported encoding, use it as the payload
        # instead of passing it through the serializer.
        if type = type_for_string(value)
          payload = value.encoding == Encoding::BINARY ? value : value.b
        else
          type = OBJECT_DUMP_TYPE
          payload = @serializer.dump(value)
        end

        if compressed = try_compress(payload, threshold)
          payload = compressed
          type |= COMPRESSED_FLAG
        end

        expires_at = entry.expires_at || -1.0

        if (entry_version = entry.version)
          version = dump_version(entry_version)
          version_length = version.bytesize
        else
          version_length = -1
        end

        header = [type, expires_at, version_length].pack(PACKED_TEMPLATE)

        "#{SIGNATURE}#{header}#{version}#{payload}".freeze
      end

      def load(dumped)
        unless signature?(dumped)
          return begin
            @serializer.load(dumped)
          rescue => error
            ActiveSupport.error_reporter.report(error, source: "active_support.cache")
          end
        end

        begin
          type = dumped.unpack1(PACKED_TYPE_TEMPLATE)
          expires_at = dumped.unpack1(PACKED_EXPIRES_AT_TEMPLATE)
          version_length = dumped.unpack1(PACKED_VERSION_LENGTH_TEMPLATE)

          expires_at = nil if expires_at < 0
          version = load_version(dumped.byteslice(PACKED_VERSION_INDEX, version_length)) if version_length >= 0
          payload_offset = version_length > 0 ? PACKED_VERSION_INDEX + version_length : PACKED_VERSION_INDEX
          payload = dumped.byteslice(payload_offset, dumped.bytesize - payload_offset)
        rescue ArgumentError, TypeError => error
          ActiveSupport.error_reporter.report(error, source: "active_support.cache")
          return
        end

        compressor = @compressor if type & COMPRESSED_FLAG > 0
        serializer = STRING_DESERIALIZERS[type & ~COMPRESSED_FLAG] || @serializer

        LazyEntry.build(serializer, compressor, payload, version, expires_at)
      end

      private
        SIGNATURE = "\x00\x11".b.freeze

        OBJECT_DUMP_TYPE = 0x01

        STRING_ENCODINGS = {
          0x02 => Encoding::UTF_8,
          0x03 => Encoding::BINARY,
          0x04 => Encoding::US_ASCII,
        }.freeze
        STRING_ENCODING_TYPES = STRING_ENCODINGS.invert.freeze

        COMPRESSED_FLAG = 0x80

        PACKED_TEMPLATE = "CEl<"
        PACKED_TYPE_TEMPLATE = "@#{SIGNATURE.bytesize}C".freeze
        PACKED_EXPIRES_AT_TEMPLATE = "@#{[0].pack(PACKED_TYPE_TEMPLATE).bytesize}E".freeze
        PACKED_VERSION_LENGTH_TEMPLATE = "@#{[0].pack(PACKED_EXPIRES_AT_TEMPLATE).bytesize}l<".freeze
        PACKED_VERSION_INDEX = [0].pack(PACKED_VERSION_LENGTH_TEMPLATE).bytesize

        MARSHAL_SIGNATURE = "\x04\x08".b.freeze

        class StringDeserializer
          #: (Encoding) -> void
          def initialize(encoding)
            @encoding = encoding
          end

          def load(payload)
            payload.force_encoding(@encoding)
          end
        end

        STRING_DESERIALIZERS = STRING_ENCODINGS.transform_values { |encoding| StringDeserializer.new(encoding).freeze }.freeze

        class LazyEntry < Cache::Entry
          def self.build(serializer, compressor, payload, version, expires_at)
            entry = allocate
            entry.send(:initialize_lazy_entry, serializer, compressor, payload, version, expires_at)
            entry
          end

          def initialize(serializer, compressor, payload, **options)
            super(payload, **options)
            @serializer = serializer
            @compressor = compressor
            @resolved = false
          end

          def value
            if !@resolved
              @value = begin
                @serializer.load(@compressor ? @compressor.inflate(@value) : @value)
              rescue => error
                ActiveSupport.error_reporter.report(error, source: "active_support.cache")
                raise DeserializationError, error.message
              end
              @resolved = true
            end
            @value
          end

          def mismatched?(version)
            super.tap { |mismatched| value if !mismatched }
          rescue Cache::DeserializationError
            true
          end

          private
            def initialize_lazy_entry(serializer, compressor, payload, version, expires_at)
              initialize_entry(payload, false, version, nil, expires_at)
              @serializer = serializer
              @compressor = compressor
              @resolved = false
            end
        end

        def signature?(dumped)
          dumped.is_a?(String) && dumped.start_with?(SIGNATURE)
        end

        def type_for_string(value)
          STRING_ENCODING_TYPES[value.encoding] if value.instance_of?(String)
        end

        def try_compress(string, threshold)
          if @compressor && string.bytesize >= threshold
            compressed = @compressor.deflate(string)
            compressed if compressed.bytesize < string.bytesize
          end
        end

        def dump_version(version)
          if version.encoding != Encoding::UTF_8 || version.start_with?(MARSHAL_SIGNATURE)
            Marshal.dump(version)
          else
            version.b
          end
        end

        def load_version(dumped_version)
          if dumped_version.start_with?(MARSHAL_SIGNATURE)
            Marshal.load(dumped_version)
          else
            dumped_version.force_encoding(Encoding::UTF_8)
          end
        end
    end
  end
end
