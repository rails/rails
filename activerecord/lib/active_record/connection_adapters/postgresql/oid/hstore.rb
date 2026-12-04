# frozen_string_literal: true

module ActiveRecord
  module ConnectionAdapters
    module PostgreSQL
      module OID # :nodoc:
        class Hstore < Type::Value # :nodoc:
          ERROR = "Invalid Hstore document: %s"

          include ActiveModel::Type::Helpers::Mutable

          def type
            :hstore
          end

          def deserialize(value)
            return value unless value.is_a?(::String)

            hash = {}
            return hash if value.empty?

            # The document is parsed by searching for ASCII bytes, so like
            # documents from PostgreSQL, it must be valid in an ASCII-compatible
            # encoding.
            unless value.valid_encoding? && value.encoding.ascii_compatible?
              raise(ArgumentError, ERROR % value.inspect)
            end

            pos = 0

            while pos < value.bytesize
              key, pos = read_string(value, pos)

              raise(ArgumentError, ERROR % value.inspect) unless value.getbyte(pos) == 61 # "="
              pos += 1
              pos += 1 if value.getbyte(pos) == 62 # ">"

              if value.getbyte(pos) == 78 && value.byteslice(pos, 4) == "NULL"
                hash_value = nil
                pos += 4
              else
                hash_value, pos = read_string(value, pos)
              end

              hash[key] = hash_value

              if pos < value.bytesize
                unless value.getbyte(pos) == 44 && value.getbyte(pos + 1) == 32 # ", "
                  raise(ArgumentError, ERROR % value.inspect)
                end
                pos += 2
              end
            end

            hash
          end

          def serialize(value)
            if value.is_a?(::Hash)
              value.map { |k, v| "#{escape_hstore(k)}=>#{escape_hstore(v)}" }.join(", ")
            elsif value.respond_to?(:to_unsafe_h)
              serialize(value.to_unsafe_h)
            else
              value
            end
          end

          def accessor
            ActiveRecord::Store::StringKeyedHashAccessor
          end

          # Will compare the Hash equivalents of `raw_old_value` and `new_value`.
          # By comparing hashes, this avoids an edge case where the order of
          # the keys change between the two hashes, and they would not be marked
          # as equal.
          def changed_in_place?(raw_old_value, new_value)
            deserialize(raw_old_value) != new_value
          end

          private
            # Reads the double-quoted string at byte offset pos, in which a
            # backslash escapes a backslash or a double quote. Returns it
            # unescaped, and the offset after its closing quote.
            def read_string(value, pos)
              raise(ArgumentError, ERROR % value.inspect) unless value.getbyte(pos) == 34 # '"'
              start = pos + 1
              quote_pos = value.byteindex('"', start)
              raise(ArgumentError, ERROR % value.inspect) unless quote_pos

              string = value.byteslice(start, quote_pos - start)
              return [string, quote_pos + 1] unless string.include?("\\")

              pos = start
              while (backslash_pos = value.byteindex("\\", pos)) && backslash_pos < quote_pos
                unless (byte = value.getbyte(backslash_pos + 1)) == 92 || byte == 34 # "\\" or '"'
                  raise(ArgumentError, ERROR % value.inspect)
                end
                pos = backslash_pos + 2

                # The quote was escaped, so the string goes on.
                if quote_pos < pos
                  quote_pos = value.byteindex('"', pos)
                  raise(ArgumentError, ERROR % value.inspect) unless quote_pos
                  string = nil
                end
              end

              string ||= value.byteslice(start, quote_pos - start)
              string.gsub!('\"', '"')
              string.gsub!("\\\\", "\\")
              [string, quote_pos + 1]
            end

            def escape_hstore(value)
              if value.nil?
                "NULL"
              else
                if value == ""
                  '""'
                else
                  '"%s"' % value.to_s.gsub(/(["\\])/, '\\\\\1')
                end
              end
            end
        end
      end
    end
  end
end
