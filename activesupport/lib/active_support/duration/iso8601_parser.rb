# frozen_string_literal: true

module ActiveSupport
  class Duration
    # Parses a string formatted according to ISO 8601 Duration into the hash.
    #
    # See [ISO 8601](https://en.wikipedia.org/wiki/ISO_8601#Durations) for more information.
    #
    # This parser allows negative parts to be present in pattern.
    class ISO8601Parser # :nodoc:
      class ParsingError < ::ArgumentError; end

      PERIOD = "."
      COMMA = ","

      SIGN_MARKER = /\A[-+]?/

      DATE_TO_PART = { "Y" => :years, "M" => :months, "W" => :weeks, "D" => :days }.freeze
      TIME_TO_PART = { "H" => :hours, "M" => :minutes, "S" => :seconds }.freeze

      DATE_COMPONENTS = [:years, :months, :days].freeze
      TIME_COMPONENTS = [:hours, :minutes, :seconds].freeze

      attr_reader :parts
      attr_accessor :mode, :sign

      def initialize(string)
        # Raises TypeError for non-strings, like nil.
        @string = String.new(string)
        @position = 0
        @parts = {}
        @mode = :start
        @sign = 1
      end

      def parse!
        while !finished?
          case mode
          when :start
            # Matching a regexp first also raises for strings that regexps
            # can't match, like those with invalid byte sequences, before
            # the bytes are read below.
            sign_marker = @string[SIGN_MARKER]
            self.sign = -1 if sign_marker == "-"
            @position = sign_marker.bytesize
            self.mode = :sign

          when :sign
            if skip("P")
              self.mode = :date
            else
              raise_parsing_error
            end

          when :date
            if skip("T")
              self.mode = :time
            elsif !scan_part(DATE_TO_PART)
              raise_parsing_error
            end

          when :time
            raise_parsing_error unless scan_part(TIME_TO_PART)

          end
        end

        validate!
        parts
      end

      private
        def finished?
          @position == @string.bytesize
        end

        def skip(character)
          @position += 1 if @string.getbyte(@position) == character.ord
        end

        # Scans a number followed by one of the units, like "-1,5H", and sets
        # the part for that unit. The number can be a float with either a
        # comma or a period.
        def scan_part(units)
          position = @position
          position += 1 if @string.getbyte(position) == 45 # "-"

          integer_end = skip_digits(position)
          return false if integer_end == position
          position = integer_end

          fraction = false
          separator = @string.getbyte(position)
          if separator == 46 || separator == 44 # "." or ","
            fraction_end = skip_digits(position + 1)
            if fraction_end > position + 1
              fraction = true
              position = fraction_end
            end
          end

          part = units[@string.byteslice(position, 1)]
          return false unless part

          number = @string.byteslice(@position, position - @position)
          number = fraction ? number.tr(COMMA, PERIOD).to_f : number.to_i
          parts[part] = number * sign
          @position = position + 1
          true
        end

        def skip_digits(position)
          while (byte = @string.getbyte(position)) && byte >= 48 && byte <= 57 # "0".."9"
            position += 1
          end
          position
        end

        def raise_parsing_error(reason = nil)
          raise ParsingError, "Invalid ISO 8601 duration: #{@string.inspect} #{reason}".strip
        end

        # Checks for various semantic errors as stated in ISO 8601 standard.
        def validate!
          raise_parsing_error("is empty duration") if parts.empty?

          # Mixing any of Y, M, D with W is invalid.
          if parts.key?(:weeks) && parts.keys.intersect?(DATE_COMPONENTS)
            raise_parsing_error("mixing weeks with other date parts not allowed")
          end

          # Specifying an empty T part is invalid.
          if mode == :time && !parts.keys.intersect?(TIME_COMPONENTS)
            raise_parsing_error("time part marker is present but time part is empty")
          end

          fractions = parts.values.reject(&:zero?).select { |a| (a % 1) != 0 }
          unless fractions.empty? || (fractions.size == 1 && fractions.last == @parts.values.reject(&:zero?).last)
            raise_parsing_error "(only last part can be fractional)"
          end

          true
        end
    end
  end
end
