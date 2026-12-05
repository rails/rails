# frozen_string_literal: true

require "active_support/core_ext/erb/util"

module ActionView
  class Template
    module Handlers
      class ERB # :nodoc:
        autoload :Erubi, "action_view/template/handlers/erb/erubi"
        autoload :Herb, "action_view/template/handlers/erb/herb"

        # Specify trim mode for the ERB compiler. Defaults to '-'.
        # See ERB documentation for suitable values.
        class_attribute :erb_trim_mode, default: "-"

        # Default implementation used.
        class_attribute :erb_implementation, default: Erubi

        # Do not escape templates of these mime types.
        class_attribute :escape_ignore_list, default: ["text/plain"]

        # Strip trailing newlines from rendered output
        class_attribute :strip_trailing_newlines, default: false

        ENCODING_TAG = Regexp.new("\\A(<%#{ENCODING_FLAG}-?%>)[ \\t]*").freeze

        LocationParsingError = Class.new(StandardError) # :nodoc:

        def self.call(template, source)
          new.call(template, source)
        end

        def supports_streaming?
          true
        end

        def handles_encoding?
          true
        end

        # Translate an error location returned by ErrorHighlight to the correct
        # source location inside the template.
        def translate_location(spot, _backtrace_location, source)
          compiled = spot[:script_lines]
          highlight = compiled[spot[:first_lineno] - 1]&.byteslice((spot[:first_column] - 1)...spot[:last_column])
          return nil if highlight.blank?

          source_lines = source.lines
          lineno_delta = find_lineno_offset(compiled, source_lines, highlight, spot[:first_lineno])

          tokens = ::ERB::Util.tokenize(source_lines[spot[:first_lineno] - lineno_delta - 1])
          column_delta = find_offset(spot[:snippet], tokens, spot[:first_column])

          spot[:first_lineno] -= lineno_delta
          spot[:last_lineno] -= lineno_delta
          spot[:first_column] -= column_delta
          spot[:last_column] -= column_delta
          spot[:script_lines] = source_lines

          spot
        rescue NotImplementedError, LocationParsingError
          nil
        end

        def call(template, source, implementation: nil, **overrides)
          # First, convert to BINARY, so in case the encoding is
          # wrong, we can still find an encoding tag
          # (<%# encoding %>) inside the String using a regular
          # expression
          template_source = source.b

          erb = template_source.gsub(ENCODING_TAG, "")
          encoding = $2

          erb.force_encoding valid_encoding(source.dup, encoding)

          # Always make sure we return a String in the default_internal
          erb.encode!

          # Strip trailing newlines from the template if enabled
          erb.chomp! if strip_trailing_newlines

          options = {
            escape: (self.class.escape_ignore_list.include? template.type),
            trim: (self.class.erb_trim_mode == "-"),
            filename: template.identifier
          }

          if ActionView::Base.annotate_rendered_view_with_filenames && template.format == :html
            options[:preamble] = "@output_buffer.safe_append='<!-- BEGIN #{template.short_identifier}\n-->';"
            options[:postamble] = "@output_buffer.safe_append='<!-- END #{template.short_identifier} -->';@output_buffer"
          end

          (implementation || implementation_for(template)).new(erb, options.merge(overrides)).src
        end

      private
        def implementation_for(template)
          implementation = self.class.erb_implementation

          # Referencing Herb triggers its autoload, which requires the herb gem.
          # If it hasn't been loaded yet, the implementation can't be Herb.
          if !ERB.autoload?(:Herb) && implementation == Herb && template.format != :html
            Erubi
          else
            implementation
          end
        end

        def valid_encoding(string, encoding)
          # If a magic encoding comment was found, tag the
          # String with this encoding. This is for a case
          # where the original String was assumed to be,
          # for instance, UTF-8, but a magic comment
          # proved otherwise
          string.force_encoding(encoding) if encoding

          # If the String is valid, return the encoding we found
          return string.encoding if string.valid_encoding?

          # Otherwise, raise an exception
          raise WrongEncodingError.new(string, string.encoding)
        end

        # Return the offset between the error lineno and the source lineno.
        # Searches in reverse from the backtrace lineno so we have a better
        # chance of finding the correct line
        #
        # The compiled template is likely to be longer than the source.
        # Use the difference between the compiled and source sizes to
        # determine the earliest line that could contain the highlight.
        def find_lineno_offset(compiled, source_lines, highlight, error_lineno)
          first_index = error_lineno - 1 - compiled.size + source_lines.size
          first_index = 0 if first_index < 0

          last_index = error_lineno - 1
          last_index = source_lines.size - 1 if last_index >= source_lines.size

          last_index.downto(first_index) do |line_index|
            next unless source_lines[line_index].include?(highlight)
            return error_lineno - 1 - line_index
          end

          raise LocationParsingError, "Couldn't find code snippet"
        end

        # Find which token in the source template spans the byte range that
        # contains the error_column, then return the offset compared to the
        # original source template.
        #
        # Iterate consecutive pairs of CODE or TEXT tokens, requiring
        # a match of the first token before matching either token.
        #
        # For example, if we want to find tokens A, B, C, we do the following:
        #
        # 1. Find the next match for A: test error_column or advance past it.
        # 2. Find the next match for B or A, whichever comes first:
        #   1.  If B: start over with next token set (B, C).
        #   1.  If A: test error_column or advance past it.
        #
        # Prioritize matching the next token over the current token once
        # a match for the current token has been found. This is to prevent
        # the current token from looping past the next token if they both
        # match (i.e. if the current token is a single space character).
        #
        # The search is on the bytes of the strings, as offsets are in bytes.
        def find_offset(compiled, source_tokens, error_column)
          compiled = compiled.b
          pos = 0
          offset_source_tokens(source_tokens).each_cons(2) do |(name, str, offset), (_, next_str, _)|
            str = str.b
            next_str = next_str&.b
            matched_str = false

            while pos < compiled.bytesize
              str_pos = compiled.byteindex(str, pos)
              next_str_pos = matched_str && next_str && compiled.byteindex(next_str, pos)

              if next_str_pos && (str_pos.nil? || next_str_pos <= str_pos)
                pos = next_str_pos
                break
              elsif str_pos
                matched_str = true

                if name == :CODE && str_pos <= error_column && str_pos + str.bytesize >= error_column
                  return str_pos - offset
                end

                pos = str_pos + str.bytesize
              else
                pos = compiled.bytesize
              end
            end
          end

          raise LocationParsingError, "Couldn't find code snippet"
        end

        def offset_source_tokens(source_tokens)
          source_offset = 0
          with_offset = source_tokens.filter_map do |name, str|
            result = [:CODE, str, source_offset] if name == :CODE || name == :PLAIN
            result = [:TEXT, str, source_offset] if name == :TEXT
            source_offset += str.bytesize
            result
          end
          with_offset << [:EOS, nil, source_offset]
        end
      end
    end
  end
end
