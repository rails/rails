# frozen_string_literal: true

module ActionDispatch
  module Journey # :nodoc:
    class Router # :nodoc:
      class Utils # :nodoc:
        # Normalizes URI path.
        #
        # Strips off trailing slash, ensures there is a leading slash, and collapses
        # repeated slashes into one. Also converts downcase URL encoded string to
        # uppercase.
        #
        #     normalize_path("/foo")      # => "/foo"
        #     normalize_path("/foo/")     # => "/foo"
        #     normalize_path("//foo")     # => "/foo"
        #     normalize_path("/foo//bar") # => "/foo/bar"
        #     normalize_path("foo")       # => "/foo"
        #     normalize_path("")          # => "/"
        #     normalize_path("/%ab")      # => "/%AB"
        def self.normalize_path(path)
          return "/".dup unless path

          # Fast path for the overwhelming majority of paths that don't need
          # to be normalized. Callers may mutate the result (the route mapper
          # does), so the input is still copied.
          if normalized_path?(path)
            return path.dup
          end

          # Slow path
          encoding = path.encoding
          path = +"/#{path}"
          path.squeeze!("/")

          unless path == "/"
            path.delete_suffix!("/")
            path.gsub!(/(%[a-f0-9]{2})/i) { $1.upcase }
          end

          path.force_encoding(encoding)
        end

        # Whether normalize_path's fast path applies: the path is already in
        # normalized form and would come back unchanged, apart from the copy,
        # so hot paths can skip the call and the copy entirely. Conservative
        # by design: a path with percent escapes is reported as not normalized
        # even when they are already uppercase.
        def self.normalized_path?(path)
          return false unless path

          path == "/" || (path.start_with?("/") && !path.end_with?("/") && !path.match?(%r{%|//}))
        end

        # URI path and fragment escaping https://tools.ietf.org/html/rfc3986
        class UriEncoder # :nodoc:
          ENCODE   = "%%%02X"
          US_ASCII = Encoding::US_ASCII
          EMPTY    = (+"").force_encoding(US_ASCII).freeze
          DEC2HEX  = (0..255).map { |i| (ENCODE % i).force_encoding(US_ASCII).freeze }.freeze

          ALPHA = "a-zA-Z"
          DIGIT = "0-9"
          UNRESERVED = "#{ALPHA}#{DIGIT}\\-\\._~".freeze
          SUB_DELIMS = "!\\$&'\\(\\)\\*\\+,;="

          FRAGMENT = /[^#{UNRESERVED}#{SUB_DELIMS}:@\/?]/
          SEGMENT  = /[^#{UNRESERVED}#{SUB_DELIMS}:@]/
          PATH     = /[^#{UNRESERVED}#{SUB_DELIMS}:@\/]/

          def escape_fragment(fragment)
            escape(fragment, FRAGMENT)
          end

          def escape_path(path)
            escape(path, PATH)
          end

          def escape_segment(segment)
            escape(segment, SEGMENT)
          end

          private
            def escape(component, pattern)
              return component unless component.match?(pattern)

              component.gsub(pattern) { |unsafe| percent_encode(unsafe) }.force_encoding(US_ASCII)
            end

            def percent_encode(unsafe)
              safe = EMPTY.dup
              unsafe.each_byte { |b| safe << DEC2HEX[b] }
              safe
            end
        end

        ENCODER = UriEncoder.new.freeze

        def self.escape_path(path)
          ENCODER.escape_path(path.to_s)
        end

        def self.escape_segment(segment)
          ENCODER.escape_segment(segment.to_s)
        end

        def self.escape_fragment(fragment)
          ENCODER.escape_fragment(fragment.to_s)
        end
      end
    end
  end
end
