# frozen_string_literal: true

require "active_support/core_ext/object/json"
require "active_support/core_ext/module/delegation"

module ActiveSupport
  class << self
    delegate :use_standard_json_time_format, :use_standard_json_time_format=,
      :time_precision, :time_precision=,
      :escape_html_entities_in_json, :escape_html_entities_in_json=,
      :escape_js_separators_in_json, :escape_js_separators_in_json=,
      :json_encoder, :json_encoder=,
      to: :'ActiveSupport::JSON::Encoding'
  end

  module JSON
    class << self
      # Dumps objects in JSON (JavaScript Object Notation).
      # See http://www.json.org for more info.
      #
      # ```
      # ActiveSupport::JSON.encode({ team: 'rails', players: '36' })
      # # => "{\"team\":\"rails\",\"players\":\"36\"}"
      # ```
      #
      # By default, it generates JSON that is safe to include in JavaScript, as
      # it escapes U+2028 (Line Separator) and U+2029 (Paragraph Separator):
      #
      # ```
      # ActiveSupport::JSON.encode({ key: "\u2028" })
      # # => "{\"key\":\"\\u2028\"}"
      # ```
      #
      # By default, it also generates JSON that is safe to include in HTML, as
      # it escapes `<`, `>`, and `&`:
      #
      # ```
      # ActiveSupport::JSON.encode({ key: "<>&" })
      # # => "{\"key\":\"\\u003c\\u003e\\u0026\"}"
      # ```
      #
      # This behavior can be changed with the `escape_html_entities` option, or the
      # global escape_html_entities_in_json configuration option.
      #
      # ```
      # ActiveSupport::JSON.encode({ key: "<>&" }, escape_html_entities: false)
      # # => "{\"key\":\"<>&\"}"
      # ```
      #
      # For performance reasons, you can set the `escape` option to false,
      # which will skip all escaping:
      #
      # ```
      # ActiveSupport::JSON.encode({ key: "\u2028<>&" }, escape: false)
      # # => "{\"key\":\"\u2028<>&\"}"
      # ```
      def encode(value, options = nil)
        if options.nil? || options.empty?
          Encoding.encode_without_options(value)
        elsif options == { escape: false }.freeze
          Encoding.encode_without_escape(value)
        else
          Encoding.json_encoder.new(options).encode(value)
        end
      end
      alias_method :dump, :encode
    end

    module Encoding # :nodoc:
      U2028 = -"\u2028".b
      U2029 = -"\u2029".b

      ESCAPED_CHARS = {
        U2028 => -'\u2028'.b,
        U2029 => -'\u2029'.b,
        ">".b => -'\u003e'.b,
        "<".b => -'\u003c'.b,
        "&".b => -'\u0026'.b,
      }.freeze

      HTML_ENTITIES_REGEX = Regexp.union(*(ESCAPED_CHARS.keys - [U2028, U2029])).freeze
      FULL_ESCAPE_REGEX = Regexp.union(*ESCAPED_CHARS.keys).freeze
      JS_SEPARATORS_REGEX = Regexp.union(U2028, U2029).freeze

      UTF8_ESCAPED_CHARS = {
        "\u2028" => '\u2028',
        "\u2029" => '\u2029',
        ">" => '\u003e',
        "<" => '\u003c',
        "&" => '\u0026',
      }.freeze
      UTF8_HTML_ENTITIES = UTF8_ESCAPED_CHARS.except("\u2028", "\u2029").freeze
      UTF8_JS_SEPARATORS = UTF8_ESCAPED_CHARS.slice("\u2028", "\u2029").freeze

      # String#tr accepts a Hash as of Ruby 4.1 (ruby/ruby#18647). Checked
      # directly, since development builds report 4.1.0 before they have it.
      TR_ESCAPE_SUPPORTED = begin
        "a".tr({ "a" => "b" }) == "b"
      rescue ArgumentError, TypeError
        false
      end

      class JSONGemEncoder # :nodoc:
        attr_reader :options

        def initialize(options = nil)
          @options = options.dup.freeze || {}.freeze
        end

        # Encode the given object into a JSON string
        def encode(value)
          unless options.empty?
            value = value.as_json(options.dup.freeze)
          end
          json = stringify(jsonify(value))

          return json unless @options.fetch(:escape, true)

          escape!(json)
        end

        private
          if TR_ESCAPE_SUPPORTED
            def escape!(json)
              if @options.fetch(:escape_html_entities, Encoding.escape_html_entities_in_json)
                if Encoding.escape_js_separators_in_json
                  json.tr!(UTF8_ESCAPED_CHARS)
                else
                  json.tr!(UTF8_HTML_ENTITIES)
                end
              elsif Encoding.escape_js_separators_in_json
                json.tr!(UTF8_JS_SEPARATORS)
              end
              json
            end
          else
            def escape!(json)
              json.force_encoding(::Encoding::BINARY)
              if @options.fetch(:escape_html_entities, Encoding.escape_html_entities_in_json)
                if Encoding.escape_js_separators_in_json
                  json.gsub!(FULL_ESCAPE_REGEX, ESCAPED_CHARS)
                else
                  json.gsub!(HTML_ENTITIES_REGEX, ESCAPED_CHARS)
                end
              elsif Encoding.escape_js_separators_in_json
                json.gsub!(JS_SEPARATORS_REGEX, ESCAPED_CHARS)
              end
              json.force_encoding(::Encoding::UTF_8)
            end
          end

          # Convert an object into a "JSON-ready" representation composed of
          # primitives like Hash, Array, String, Symbol, Numeric,
          # and `true`/`false`/`nil`.
          # Recursively calls #as_json to the object to recursively build a
          # fully JSON-ready object.
          #
          # This allows developers to implement #as_json without having to
          # worry about what base types of objects they are allowed to return
          # or having to remember to call #as_json recursively.
          #
          # Note: the `options` hash passed to `object.to_json` is only passed
          # to `object.as_json`, not any of this method's recursive `#as_json`
          # calls.
          def jsonify(value)
            case value
            when String, Integer, Symbol, nil, true, false
              value
            when Numeric
              value.as_json
            when Hash
              result = {}
              value.each do |k, v|
                k = k.to_s unless Symbol === k || String === k
                result[k] = jsonify(v)
              end
              result
            when Array
              value.map { |v| jsonify(v) }
            else
              if defined?(::JSON::Fragment) && ::JSON::Fragment === value
                value
              else
                jsonify value.as_json
              end
            end
          end

          # Encode a "jsonified" Ruby data structure using the JSON gem
          def stringify(jsonified)
            ::JSON.generate(jsonified)
          end
      end

      # ruby/json 2.14.x yields non-String keys but doesn't let us know it's a key
      if defined?(::JSON::Coder) && Gem::Version.new(::JSON::VERSION) >= Gem::Version.new("2.15.2")
        class JSONGemCoderEncoder # :nodoc:
          JSON_NATIVE_TYPES = [Hash, Array, Float, String, Symbol, Integer, NilClass, TrueClass, FalseClass, ::JSON::Fragment].freeze
          CODER = ::JSON::Coder.new(&ActiveSupport::Ractors.shareable_proc { |value, is_key|
            # Serialize non-String/Symbol keys via #to_s based on the key's own type,
            # mirroring the legacy `jsonify` encoder. (#as_json is intentionally not
            # consulted here: Time#as_json returns an ISO8601 String, yet the key must
            # still be emitted via #to_s for backward compatibility.)
            if is_key
              # Keep compatibility by calling to_s on non-String keys
              if Symbol === value
                next value
              else
                next value.to_s
              end
            end

            json_value = value.as_json

            # Handle objects returning self from as_json
            if json_value.equal?(value)
              next ::JSON::Fragment.new(::JSON.generate(json_value))
            end
            # Times and dates, the most common values here, return a String
            next json_value if json_value.instance_of?(String)

            # Handle objects not returning JSON-native types from as_json
            count = 5
            until JSON_NATIVE_TYPES.include?(json_value.class)
              raise SystemStackError if count == 0
              json_value = json_value.as_json
              count -= 1
            end
            json_value
          }).freeze

          def initialize(options = nil)
            if options
              options = options.dup
              @escape = options.delete(:escape) { true }
              @options = options.freeze
            else
              @escape = true
              @options = {}.freeze
            end
          end

          # Encode the given object into a JSON string
          def encode(value)
            value = value.as_json(@options) unless @options.empty?

            json = CODER.dump(value)

            return json unless @escape

            escape!(json)
          end

          private
            if TR_ESCAPE_SUPPORTED
              def escape!(json)
                if @options.fetch(:escape_html_entities, Encoding.escape_html_entities_in_json)
                  if Encoding.escape_js_separators_in_json
                    json.tr!(UTF8_ESCAPED_CHARS)
                  else
                    json.tr!(UTF8_HTML_ENTITIES)
                  end
                elsif Encoding.escape_js_separators_in_json
                  json.tr!(UTF8_JS_SEPARATORS)
                end
                json
              end
            else
              def escape!(json)
                json.force_encoding(::Encoding::BINARY)
                if @options.fetch(:escape_html_entities, Encoding.escape_html_entities_in_json)
                  if Encoding.escape_js_separators_in_json
                    json.gsub!(FULL_ESCAPE_REGEX, ESCAPED_CHARS)
                  else
                    json.gsub!(HTML_ENTITIES_REGEX, ESCAPED_CHARS)
                  end
                elsif Encoding.escape_js_separators_in_json
                  json.gsub!(JS_SEPARATORS_REGEX, ESCAPED_CHARS)
                end
                json.force_encoding(::Encoding::UTF_8)
              end
            end
        end
      end

      class << self
        # If true, use ISO 8601 format for dates and times. Otherwise, fall back
        # to the Active Support legacy format.
        attr_accessor :use_standard_json_time_format

        # If true, encode >, <, & as escaped unicode sequences (e.g. > as \u003e)
        # as a safety measure.
        attr_accessor :escape_html_entities_in_json

        # If true, encode LINE SEPARATOR (U+2028) and PARAGRAPH SEPARATOR (U+2029)
        # as escaped unicode sequences ('\u2028' and '\u2029').
        # Historically these characters were not valid inside JavaScript strings
        # but that changed in ECMAScript 2019. As such it's no longer a concern in
        # modern browsers: https://caniuse.com/mdn-javascript_builtins_json_json_superset.
        attr_accessor :escape_js_separators_in_json

        # Sets the precision of encoded time values.
        # Defaults to 3 (equivalent to millisecond precision)
        attr_accessor :time_precision

        # Sets the encoder used by \Rails to encode Ruby objects into JSON strings
        # in `Object#to_json` and `ActiveSupport::JSON.encode`.
        attr_reader :json_encoder

        def json_encoder=(encoder)
          @json_encoder = encoder
          @encoder_without_options = encoder.new.freeze
          @encoder_without_escape = encoder.new(escape: false).freeze
        end

        def encode_without_options(value) # :nodoc:
          @encoder_without_options.encode(value)
        end

        def encode_without_escape(value) # :nodoc:
          @encoder_without_escape.encode(value)
        end
      end

      self.use_standard_json_time_format = true
      self.escape_html_entities_in_json  = true
      self.escape_js_separators_in_json = true
      self.json_encoder =
        if defined?(JSONGemCoderEncoder)
          JSONGemCoderEncoder
        else
          JSONGemEncoder
        end
      self.time_precision = 3
    end
  end
end
