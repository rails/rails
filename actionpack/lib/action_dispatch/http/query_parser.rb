# frozen_string_literal: true

require "cgi/escape"
require "rack"

module ActionDispatch
  class QueryParser
    DEFAULT_SEP = /& */n
    COMMON_SEP = { ";" => /; */n, ";," => /[;,] */n, "&" => /& */n, "&;" => /[&;] */n }.freeze

    #--
    # Note this departs from WHATWG's specified parsing algorithm by
    # giving a nil value for keys that do not use '='. Callers that need
    # the standard's interpretation can use `v.to_s`.
    def self.each_pair(s, separator = nil)
      return enum_for(:each_pair, s, separator) unless block_given?

      s ||= ""

      splitter =
        if separator
          COMMON_SEP[separator] || /[#{separator}] */n
        else
          # Without spaces to skip, splitting on a string gives the same parts.
          s.ascii_only? && !s.include?(" ") ? "&" : DEFAULT_SEP
        end

      s.split(splitter).each do |part|
        next if part.empty?

        k, v = part.split("=", 2)

        k = unescape(k)
        v &&= unescape(v)

        yield k, v
      end

      nil
    end

    # Same as URI.decode_www_form_component, with the decoding done in C.
    def self.unescape(string) # :nodoc:
      raise ArgumentError, "invalid %-encoding (#{string})" if /%(?!\h\h)/.match?(string)
      CGI.unescape(string, Encoding::UTF_8).force_encoding(Encoding::UTF_8)
    end
  end
end
