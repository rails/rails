# frozen_string_literal: true

require "pathname"
require "tempfile"
require "active_support/core_ext/file/atomic"
require "active_support/message_encryptor"
require "active_support/inspect_backport"

module ActiveSupport
  class EncryptedFile
    class MissingContentError < RuntimeError
      #: (Pathname) -> void
      def initialize(content_path)
        super "Missing encrypted content file in #{content_path}."
      end
    end

    class MissingKeyError < RuntimeError
      #: (key_path: Pathname, env_key: String) -> void
      def initialize(key_path:, env_key:)
        super \
          "Missing encryption key to decrypt file with. " +
          "Ask your team for your master key and write it to #{key_path} or put it in the ENV['#{env_key}']."
      end
    end

    class InvalidKeyLengthError < RuntimeError
      def initialize
        super "Encryption key must be exactly #{EncryptedFile.expected_key_length} characters."
      end
    end

    CIPHER = "aes-128-gcm"

    def self.generate_key
      SecureRandom.hex(ActiveSupport::MessageEncryptor.key_len(CIPHER))
    end

    def self.expected_key_length # :nodoc:
      @expected_key_length ||= generate_key.length
    end


    attr_reader :content_path, :key_path, :env_key, :raise_if_missing_key

    #: (content_path: Pathname | String, key_path: Pathname | String, env_key: String, raise_if_missing_key: boolish) -> void
    def initialize(content_path:, key_path:, env_key:, raise_if_missing_key:)
      @content_path = Pathname.new(content_path).yield_self { |path| path.symlink? ? path.realpath : path }
      @key_path = Pathname.new(key_path)
      @env_key, @raise_if_missing_key = env_key, raise_if_missing_key
      @encryptor_key_source = nil
    end

    # Returns the encryption key, first trying the environment variable
    # specified by `env_key`, then trying the key file specified by `key_path`.
    # If `raise_if_missing_key` is true, raises MissingKeyError if the
    # environment variable is not set and the key file does not exist.
    #
    #: () -> String?
    def key
      read_env_key || read_key_file || handle_missing_key
    end

    # Returns truthy if #key is truthy. Returns falsy otherwise. Unlike #key,
    # does not raise MissingKeyError when `raise_if_missing_key` is true.
    def key?
      read_env_key || read_key_file
    end

    # Reads the file and returns the decrypted content.
    #
    # Raises:
    #
    # - MissingKeyError if the key is missing and `raise_if_missing_key` is true.
    # - MissingContentError if the encrypted file does not exist or otherwise
    #   if the key is missing.
    # - InvalidKeyLengthError if the key does not have the expected length.
    # - ActiveSupport::MessageEncryptor::InvalidMessage if the content cannot be
    #   decrypted or verified.
    #
    #: () -> String
    def read
      decrypt read_encrypted_content
    end

    def write(contents)
      IO.binwrite "#{content_path}.tmp", encrypt(contents)
      FileUtils.mv "#{content_path}.tmp", content_path
    end

    def change(&block)
      writing read, &block
    end

    def rekey # :nodoc:
      rotated = false
      contents = decrypt(read_encrypted_content, on_rotation: -> { rotated = true })
      return false unless rotated

      ciphertext = encrypt(contents)
      File.atomic_write(content_path) { |file| file.write(ciphertext) }
      true
    end

    ActiveSupport::InspectBackport.apply(self)


    private
      def instance_variables_to_inspect
        [:@content_path, :@key_path].freeze
      end

      def read_encrypted_content
        if !key.nil? && content_path.exist?
          content_path.binread.strip
        else
          raise MissingContentError, content_path
        end
      end

      def writing(contents)
        Tempfile.create(["", "-" + content_path.basename.to_s.chomp(".enc")]) do |tmp_file|
          tmp_path = Pathname.new(tmp_file)
          tmp_path.binwrite contents

          yield tmp_path

          updated_contents = tmp_path.binread

          write(updated_contents) if updated_contents != contents
        end
      end


      def encrypt(contents)
        encryptor.encrypt_and_sign contents
      end

      def decrypt(contents, **options)
        encryptor.decrypt_and_verify(contents, **options)
      end

      def encryptor
        @encryptor ||= begin
          @encryptor_key_source = read_env_key ? "ENV['#{env_key}']" : key_path
          primary_key, *rotated_keys = encryption_keys
          encryptor = ActiveSupport::MessageEncryptor.new(primary_key, cipher: CIPHER, serializer: Marshal)
          rotated_keys.each { |rotated_key| encryptor.rotate(rotated_key) }
          encryptor
        end
      end


      def read_env_key
        ENV[env_key].presence
      end

      def read_key_file
        @key_file_contents ||= (key_path.binread.strip if key_path.exist?)
      end

      def handle_missing_key
        raise MissingKeyError.new(key_path: key_path, env_key: env_key) if raise_if_missing_key
      end

      def encryption_keys
        keys = key.to_s.split(",")

        if keys.empty? || keys.any? { |k| k.length != self.class.expected_key_length }
          raise InvalidKeyLengthError
        end

        keys.map { |k| [ k ].pack("H*") }
      end
  end
end
