# frozen_string_literal: true

require "pathname"
require "active_support"
require "rails/command/helpers/editor"
require "rails/command/environment_argument"

module Rails
  module Command
    class CredentialsCommand < Rails::Command::Base # :nodoc:
      include Helpers::Editor
      include EnvironmentArgument

      require_relative "credentials_command/diffing"
      include Diffing

      desc "edit", "Open the decrypted credentials in `$VISUAL` or `$EDITOR` for editing"
      def edit
        load_environment_config!
        load_generators

        if environment_specified?
          @content_path = "config/credentials/#{environment}.yml.enc" unless config.overridden?(:content_path)
          @key_path = "config/credentials/#{environment}.key" unless config.overridden?(:key_path)
        end

        ensure_encryption_key_has_been_added
        ensure_credentials_have_been_added
        ensure_diffing_driver_is_configured

        change_credentials_in_system_editor
      rescue ActiveSupport::EncryptedFile::InvalidKeyLengthError => error
        say_error error.message
        exit 1
      end

      desc "show", "Show the decrypted credentials"
      def show
        load_environment_config!

        say credentials.read.presence || missing_credentials!
      rescue ActiveSupport::EncryptedFile::InvalidKeyLengthError => error
        say_error error.message
        exit 1
      end

      desc "rekey", "Re-encrypt existing credentials with the primary key"
      def rekey
        load_environment_config!

        if credentials.rekey
          say "Re-encrypted '#{content_path}' with the primary key."
        else
          say "'#{content_path}' is already encrypted with the primary key."
        end
      rescue ActiveSupport::EncryptedFile::MissingContentError
        missing_credentials!
      rescue ActiveSupport::MessageEncryptor::InvalidMessage
        say_error "Couldn't decrypt '#{content_path}'. Check the keys in RAILS_MASTER_KEY or '#{key_path}'."
        exit 1
      rescue ActiveSupport::EncryptedFile::MissingKeyError, ActiveSupport::EncryptedFile::InvalidKeyLengthError, SystemCallError => error
        say_error error.message
        exit 1
      end

      desc "diff", "Enroll/disenroll in decrypted diffs of credentials using git"
      option :enroll, type: :boolean, default: false,
        desc: "Enroll project in credentials file diffing with `git diff`"
      option :disenroll, type: :boolean, default: false,
        desc: "Disenroll project from credentials file diffing"
      def diff(content_path = nil)
        if @content_path = content_path
          self.environment = extract_environment_from_path(content_path)
          load_environment_config!

          say credentials.read.presence || credentials.content_path.read
        else
          disenroll_project_from_credentials_diffing if options[:disenroll]
          enroll_project_in_credentials_diffing if options[:enroll]
        end
      rescue ActiveSupport::EncryptedConfiguration::DecryptionError, ActiveSupport::EncryptedFile::InvalidKeyLengthError
        say credentials.content_path.read
      end

      desc "fetch PATH", "Fetch a value in the decrypted credentials"
      def fetch(path)
        load_environment_config!

        if (yaml = credentials.read)
          begin
            value = YAML.load(yaml)
            value = path.split(".").inject(value) do |doc, key|
              doc.fetch(key)
            end
            say value.to_s
          rescue KeyError, NoMethodError
            say_error "Invalid or missing credential path: #{path}"
            exit 1
          end
        else
          missing_credentials!
        end
      rescue ActiveSupport::EncryptedFile::InvalidKeyLengthError => error
        say_error error.message
        exit 1
      end

      desc "keys", "List the paths of the keys in the decrypted credentials, without their values"
      def keys
        load_environment_config!

        if credentials.read.present?
          say key_paths(credentials.config).join("\n")
        else
          missing_credentials!
        end
      rescue ActiveSupport::EncryptedFile::InvalidKeyLengthError => error
        say_error error.message
        exit 1
      end

      private
        def key_paths(hash, prefix = nil)
          hash.flat_map do |key, value|
            path = prefix ? "#{prefix}.#{key}" : key.to_s
            value.is_a?(Hash) ? key_paths(value, path) : path
          end
        end

        def config
          Rails.application.config.credentials
        end

        def content_path
          @content_path ||= relative_path(config.content_path)
        end

        def key_path
          @key_path ||= relative_path(config.key_path)
        end

        def credentials
          @credentials ||= Rails.application.encrypted(content_path, key_path: key_path)
        end

        def ensure_encryption_key_has_been_added
          return if credentials.key?

          require "rails/generators/rails/encryption_key_file/encryption_key_file_generator"

          encryption_key_file_generator = Rails::Generators::EncryptionKeyFileGenerator.new
          encryption_key_file_generator.add_key_file(key_path)
        end

        def ensure_credentials_have_been_added
          require "rails/generators/rails/credentials/credentials_generator"

          Rails::Generators::CredentialsGenerator.new(
            [content_path, key_path],
            skip_secret_key_base: environment_specified? && %w[development test].include?(environment),
            quiet: true
          ).invoke_all
        end

        def change_credentials_in_system_editor
          using_system_editor do
            say "Editing #{content_path}..."
            credentials.change { |tmp_path| system_editor(tmp_path) }
            say "File encrypted and saved."
            warn_if_credentials_are_invalid
          end
        rescue ActiveSupport::EncryptedFile::MissingKeyError, ActiveSupport::EncryptedConfiguration::DecryptionError => error
          say error.message
        end

        def warn_if_credentials_are_invalid
          credentials.validate!
        rescue ActiveSupport::EncryptedConfiguration::InvalidContentError => error
          say "WARNING: #{error.message}", :red
          say ""
          say "Your application will not be able to load '#{content_path}' until the error has been fixed.", :red
        end

        def missing_credentials!
          if !credentials.key?
            say_error "Missing '#{key_path}' to decrypt credentials. See `#{executable(:help)}`."
          else
            say_error "File '#{content_path}' does not exist. Use `#{executable(:edit)}` to change that."
          end
          exit 1
        end

        def relative_path(path)
          Rails.root.join(path).relative_path_from(Rails.root).to_s
        end

        def extract_environment_from_path(path)
          available_environments.find { |env| path.end_with?("#{env}.yml.enc") } || extract_custom_environment(path)
        end

        def extract_custom_environment(path)
          path =~ %r{config/credentials/(.+)\.yml\.enc} && $1
        end
    end
  end
end
