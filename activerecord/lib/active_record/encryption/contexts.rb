# frozen_string_literal: true

module ActiveRecord
  module Encryption
    # ActiveRecord::Encryption uses encryption contexts to configure the different entities used to
    # encrypt/decrypt at a given moment in time.
    #
    # By default, the library uses a default encryption context. This is the Context that gets configured
    # initially via `config.active_record.encryption` options. Library users can define nested encryption contexts
    # when running blocks of code.
    #
    # See Context.
    module Contexts
      extend ActiveSupport::Concern

      included do
        # Not a class variable, since those can't be read on non-main Ractors.
        singleton_class.attr_accessor :default_context
        self.default_context = Context.new
        thread_mattr_accessor :custom_contexts
      end

      class_methods do
        # Configures a custom encryption context to use when running the provided block of code.
        #
        # It supports overriding all the properties defined in `Context`.
        #
        # Example:
        #
        # ```
        # ActiveRecord::Encryption.with_encryption_context(encryptor: ActiveRecord::Encryption::NullEncryptor.new) do
        #   ...
        # end
        # ```
        #
        # Encryption contexts can be nested. Nested contexts inherit properties
        # from the outer custom context, and properties passed to the inner block
        # override the inherited ones.
        #
        # Properties set with `with_encryption_context` take precedence over
        # attribute-level encryption options such as `encryptor:`, `compress:`,
        # `compressor:`, `key_provider:`, and `key:`.
        def with_encryption_context(properties)
          self.custom_contexts ||= []
          self.custom_contexts << build_custom_context(properties)

          yield
        ensure
          self.custom_contexts.pop
        end

        # Runs the provided block in an encryption context where encryption is disabled:
        #
        # * Reading encrypted content will return its ciphertexts.
        # * Writing encrypted content will write its clear text.
        def without_encryption(&block)
          with_encryption_context encryptor: ActiveRecord::Encryption::NullEncryptor.new, &block
        end

        # Runs the provided block in an encryption context where:
        #
        # * Reading encrypted content will return its ciphertext.
        # * Writing encrypted content will fail.
        def protecting_encrypted_data(&block)
          with_encryption_context encryptor: ActiveRecord::Encryption::EncryptingOnlyEncryptor.new, frozen_encryption: true, &block
        end

        # Returns the current context. By default it will return the current context.
        #
        #: () -> ActiveRecord::Encryption::Context
        def context
          self.current_custom_context || self.default_context
        end

        def current_custom_context
          self.custom_contexts&.last
        end

        def reset_default_context
          self.default_context = Context.new
        end

        private
          def build_custom_context(properties)
            context = (current_custom_context || default_context).dup

            properties.each do |key, value|
              context.public_send("#{key}=", value)
              context.mark_overridden(key)
            end

            context
          end
      end
    end
  end
end
