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
            pos = 0
            len = value.bytesize
            slash_pos = value.byteindex("\\")

            while pos < len
              unless value.getbyte(pos) == 34 # '"'
                raise(ArgumentError, ERROR % value.inspect)
              end
              pos += 1

              quote_pos = value.byteindex('"', pos)
              raise(ArgumentError, ERROR % value.inspect) unless quote_pos
              slash_pos = value.byteindex("\\", pos) if slash_pos && slash_pos < pos
              if slash_pos.nil? || slash_pos > quote_pos
                key = value.byteslice(pos, quote_pos - pos)
                pos = quote_pos + 1
              else
                key, pos, slash_pos = scan_escaped_quoted(value, pos, quote_pos, slash_pos)
              end

              unless value.getbyte(pos) == 61 # '='
                raise(ArgumentError, ERROR % value.inspect)
              end
              pos += 1
              pos += 1 if value.getbyte(pos) == 62 # '>'

              if value.getbyte(pos) == 78 && # 'N'
                  value.getbyte(pos + 1) == 85 && # 'U'
                  value.getbyte(pos + 2) == 76 && # 'L'
                  value.getbyte(pos + 3) == 76 # 'L'
                val = nil
                pos += 4
              else
                unless value.getbyte(pos) == 34 # '"'
                  raise(ArgumentError, ERROR % value.inspect)
                end
                pos += 1
                quote_pos = value.byteindex('"', pos)
                raise(ArgumentError, ERROR % value.inspect) unless quote_pos
                slash_pos = value.byteindex("\\", pos) if slash_pos && slash_pos < pos
                if slash_pos.nil? || slash_pos > quote_pos
                  val = value.byteslice(pos, quote_pos - pos)
                  pos = quote_pos + 1
                else
                  val, pos, slash_pos = scan_escaped_quoted(value, pos, quote_pos, slash_pos)
                end
              end

              hash[key] = val

              if pos < len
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
              return "" if value.empty?

              result = +""
              first = true
              value.each do |k, v|
                result << ", " unless first
                first = false
                append_escaped_hstore(result, k)
                result << "=>"
                append_escaped_hstore(result, v)
              end
              result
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
            def scan_escaped_quoted(str, pos, quote_pos, slash_pos)
              out = slash_pos > pos ? str.byteslice(pos, slash_pos - pos) : String.new(encoding: str.encoding)
              loop do
                next_byte = str.getbyte(slash_pos + 1)
                unless next_byte == 92 || next_byte == 34 # '\\' or '"'
                  raise(ArgumentError, ERROR % str.inspect)
                end
                out << next_byte
                pos = slash_pos + 2
                if quote_pos == slash_pos + 1
                  quote_pos = str.byteindex('"', pos)
                  raise(ArgumentError, ERROR % str.inspect) unless quote_pos
                end
                slash_pos = str.byteindex("\\", pos)
                break if slash_pos.nil? || slash_pos > quote_pos
                out << str.byteslice(pos, slash_pos - pos) if slash_pos > pos
              end
              out << str.byteslice(pos, quote_pos - pos) if quote_pos > pos
              [out, quote_pos + 1, slash_pos]
            end

            def append_escaped_hstore(out, value)
              if value.nil?
                out << "NULL"
              else
                str = value.to_s
                if str.empty?
                  out << '""'
                elsif !str.include?('"') && !str.include?("\\")
                  out << '"' << str << '"'
                else
                  out << '"' << str.gsub(/(["\\])/, '\\\\\1') << '"'
                end
              end
            end
        end
      end
    end
  end
end
