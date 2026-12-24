# frozen_string_literal: true

require "yaml"
require "active_support/encrypted_file"
require "active_support/ordered_options"
require "active_support/core_ext/object/inclusion"
require "active_support/core_ext/hash/keys"
require "active_support/core_ext/module/delegation"

module ActiveSupport
  # Encrypted Configuration
  # =======================
  #
  # Provides convenience methods on top of EncryptedFile to access values stored
  # as encrypted YAML.
  #
  # Values can be accessed via `Hash` methods, such as `fetch` and `dig`, or via
  # dynamic accessor methods, similar to OrderedOptions.
  #
  # ```
  # my_config = ActiveSupport::EncryptedConfiguration.new(...)
  # my_config.read # => "some_secret: 123\nsome_namespace:\n  another_secret: 456"
  #
  # my_config[:some_secret]
  # # => 123
  # my_config.some_secret
  # # => 123
  # my_config.dig(:some_namespace, :another_secret)
  # # => 456
  # my_config.some_namespace.another_secret
  # # => 456
  # my_config.fetch(:foo)
  # # => KeyError
  # my_config.foo!
  # # => KeyError
  # ```
  #
  class EncryptedConfiguration < EncryptedFile
    class InvalidContentError < RuntimeError
      #: (Pathname) -> void
      def initialize(content_path)
        super "Invalid YAML in '#{content_path}'."
      end

      def message
        cause.is_a?(Psych::SyntaxError) ? "#{super}\n\n  #{cause.message}" : super
      end
    end

    class InvalidKeyError < RuntimeError
      #: (Pathname, top) -> void
      def initialize(content_path, key)
        super "Key '#{key}' is invalid, it must respond to '#to_sym' from configuration in '#{content_path}'."
      end
    end

    class DecryptionError < RuntimeError
      #: (Pathname, ?String | Pathname | nil) -> void
      def initialize(content_path, key_source = nil)
        super "Couldn't decrypt #{content_path}#{" with #{key_source}" if key_source}. Perhaps you passed the wrong key?"
      end
    end

    delegate_missing_to :options

    #: (config_path: String | Pathname, key_path: String | Pathname, env_key: String, raise_if_missing_key: boolish) -> void
    def initialize(config_path:, key_path:, env_key:, raise_if_missing_key:)
      super content_path: config_path, key_path: key_path,
        env_key: env_key, raise_if_missing_key: raise_if_missing_key
      @config = nil
      @options = nil
    end

    # Find singular or nested keys.
    # Raises `KeyError` if not found or nil.
    #
    # Given configuration:
    #
    # ```
    # db_port: null
    # database:
    #   host: "db.example.com"
    # ```
    #
    # Examples:
    #
    # ```
    # require(:database, :host) # => "db.example.com"
    # require(:missing)         # => KeyError
    # require(:db_port)         # => KeyError (nil values are treated as missing)
    # ```
    def require(*key)
      value = dig(*key)

      if !value.nil?
        value
      else
        raise KeyError, "Missing key: #{key.inspect}"
      end
    end

    # Find singular or nested keys.
    # Returns `nil` if the key isn't found.
    # If a `default` value is defined, it (or its callable value) will be returned on a missing key or nil value.
    #
    # Given configuration:
    #
    # ```
    # db_port: null
    # database:
    #   host: "db.example.com"
    # ```
    #
    # Examples:
    #
    # ```
    # option(:database, :host)               # => "db.example.com"
    # option(:missing)                       # => nil
    # option(:missing, default: "localhost")        # => "localhost"
    # option(:missing, default: -> { "localhost" }) # => "localhost"
    # option(:db_port, default: 5432)               # => 5432 (nil values use default)
    # ```
    def option(*key, default: nil)
      value = dig(*key)

      if !value.nil?
        value
      elsif default.respond_to?(:call)
        default.call
      else
        default
      end
    end

    # Reload the cached values in case any of them changed or new ones were added during runtime.
    #
    #: () -> void
    def reload
      @config = @options = nil
    end

    # Reads the file and returns the decrypted content. See EncryptedFile#read.
    #
    #: () -> String
    def read
      super
    rescue ActiveSupport::EncryptedFile::MissingContentError
      # Allow a config to be started without a file present
      ""
    rescue ActiveSupport::MessageEncryptor::InvalidMessage
      raise DecryptionError.new(content_path, @encryptor_key_source)
    end

    def validate! # :nodoc:
      deserialize(read).each_key do |key|
        key.to_sym
      rescue NoMethodError
        raise InvalidKeyError.new(content_path, key)
      end
    end

    # Returns the decrypted content as a Hash with symbolized keys.
    #
    # ```
    # my_config = ActiveSupport::EncryptedConfiguration.new(...)
    # my_config.read # => "some_secret: 123\nsome_namespace:\n  another_secret: 456"
    #
    # my_config.config
    # # => { some_secret: 123, some_namespace: { another_secret: 456 } }
    # ```
    #
    #: () -> Hash[Symbol, top]
    def config
      @config ||= deep_symbolize_keys(deserialize(read))
    end

    # Returns an array of symbolized keys from the decrypted configuration.
    #
    # ```
    # my_config = ActiveSupport::EncryptedConfiguration.new(...)
    # my_config.read # => "some_secret: 123\nsome_namespace:\n  another_secret: 456"
    #
    # my_config.keys
    # # => [:some_secret, :some_namespace]
    # ```
    #
    #: () -> Array[Symbol]
    def keys
      config.keys
    end

    def inspect # :nodoc:
      "#<#{self.class.name}:#{'%#016x' % (object_id << 1)} keys=#{keys.inspect}>"
    end

    private
      def deep_symbolize_keys(hash)
        hash.deep_transform_keys do |key|
          key.to_sym
        rescue NoMethodError
          raise InvalidKeyError.new(content_path, key)
        end
      end

      def deep_transform(hash)
        return hash unless hash.is_a?(Hash)

        h = ActiveSupport::OrderedOptions.new
        hash.each do |k, v|
          h[k] = deep_transform(v)
        end
        h
      end

      def options
        @options ||= deep_transform(config)
      end

      def deserialize(content)
        config = YAML.unsafe_load(content, filename: content_path)
        config.presence || {}
      rescue Psych::SyntaxError
        raise InvalidContentError.new(content_path)
      end
  end
end
