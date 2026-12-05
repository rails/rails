# frozen_string_literal: true

module ActionDispatch
  module Journey # :nodoc:
    class Scanner # :nodoc:
      STATIC_TOKENS = Array.new(150)
      STATIC_TOKENS[".".ord] = :DOT
      STATIC_TOKENS["/".ord] = :SLASH
      STATIC_TOKENS["(".ord] = :LPAREN
      STATIC_TOKENS[")".ord] = :RPAREN
      STATIC_TOKENS["|".ord] = :OR
      STATIC_TOKENS[":".ord] = :SYMBOL
      STATIC_TOKENS["*".ord] = :STAR
      STATIC_TOKENS.freeze

      # Bytes matched by \w: ASCII letters, digits, and underscore.
      WORD_BYTES = Array.new(128)
      [*"a".."z", *"A".."Z", *"0".."9", "_"].each { |char| WORD_BYTES[char.ord] = true }
      WORD_BYTES.freeze

      # Bytes that can appear in a literal without a backslash.
      LITERAL_BYTES = WORD_BYTES.dup
      "%-~!$&'*+,;=@".each_byte { |byte| LITERAL_BYTES[byte] = true }
      LITERAL_BYTES.freeze

      # Bytes that can be escaped with a backslash in a literal.
      ESCAPED_BYTES = Array.new(128)
      ":()".each_byte { |byte| ESCAPED_BYTES[byte] = true }
      ESCAPED_BYTES.freeze

      BACKSLASH = "\\".ord

      # Longer than any character in an ASCII-compatible encoding.
      MAX_CHARACTER_BYTES = 8

      def initialize
        @string = nil
        @pos = 0
        @length = nil
        @encoding_checked = false
      end

      def scan_setup(str)
        @string = str
        @pos = 0
        @encoding_checked = str.ascii_only?
      end

      def next_token
        string = @string
        pos = @pos
        return if pos >= string.bytesize

        byte = string.getbyte(pos)
        token = STATIC_TOKENS[byte]

        if token && token != :SYMBOL && token != :STAR
          @pos = pos + 1
          return token
        end

        check_encoding unless @encoding_checked

        # A symbol or star needs at least one word byte after the `:` or `*`.
        # Otherwise, they are scanned as literals.
        start = pos
        if token && (next_byte = string.getbyte(pos + 1)) && WORD_BYTES[next_byte]
          pos += 2
          pos += 1 while (byte = string.getbyte(pos)) && WORD_BYTES[byte]
        else
          token = :LITERAL
          while byte
            if LITERAL_BYTES[byte]
              pos += 1
            elsif byte == BACKSLASH && (escaped = string.getbyte(pos + 1)) && ESCAPED_BYTES[escaped]
              pos += 2
            else
              break
            end
            byte = string.getbyte(pos)
          end

          # Any other character, ASCII or not, is a literal on its own.
          if pos == start
            pos += byte < 128 ? 1 : string.byteslice(pos, MAX_CHARACTER_BYTES).chr.bytesize
          end
        end

        @length = pos - start
        @pos = pos
        token
      end

      def last_string
        -@string.byteslice(@pos - @length, @length)
      end

      def last_literal
        last_str = @string.byteslice(@pos - @length, @length)
        last_str.tr! "\\", ""
        -last_str
      end

      private
        # Matching a regexp raises for a string with an invalid byte sequence,
        # or in an encoding that isn't ASCII-compatible, like the regexps used
        # to scan tokens did.
        def check_encoding
          /\A/.match?(@string)
          @encoding_checked = true
        end
    end
  end
end
