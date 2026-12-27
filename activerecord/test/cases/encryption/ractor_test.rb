# frozen_string_literal: true

require "cases/encryption/helper"
require "active_support/testing/ractors_assertions"

if RUBY_VERSION >= "4.0"
  class ActiveRecord::Encryption::RactorTest < ActiveRecord::EncryptionTestCase
    include ActiveSupport::Testing::RactorsAssertions
    include ActiveSupport::Testing::Isolation

    teardown do
      # The parent class restores the configuration, so give it one that isn't frozen.
      ActiveRecord::Encryption.instance_variable_set(:@config, ActiveRecord::Encryption.config.dup)
      ActiveRecord::Encryption.reset_default_context
    end

    test "encrypts and decrypts" do
      encrypted = ActiveRecord::Encryption.encryptor.encrypt("from main")
      ActiveRecord::Encryption.make_shareable!

      decrypted, round_trip = on_ractor(encrypted) do |encrypted|
        encryptor = ActiveRecord::Encryption.encryptor
        [encryptor.decrypt(encrypted), encryptor.decrypt(encryptor.encrypt("from a Ractor " * 20))]
      end

      assert_equal "from main", decrypted
      assert_equal "from a Ractor " * 20, round_trip
    end

    test "encrypts deterministically to the same ciphertext as the main Ractor" do
      key_provider = ActiveRecord::Encryption::DeterministicKeyProvider.new("deterministic key")
      expected = ActiveRecord::Encryption.encryptor.encrypt("text", key_provider: key_provider, cipher_options: { deterministic: true })
      ActiveRecord::Encryption.make_shareable!

      actual = on_ractor(Ractor.make_shareable(key_provider)) do |key_provider|
        ActiveRecord::Encryption.encryptor.encrypt("text", key_provider: key_provider, cipher_options: { deterministic: true })
      end

      assert_equal expected, actual
    end

    test "envelope encryption" do
      key_provider = Ractor.make_shareable(ActiveRecord::Encryption::EnvelopeEncryptionKeyProvider.new)
      ActiveRecord::Encryption.make_shareable!

      encrypted = on_ractor(key_provider) { |key_provider| ActiveRecord::Encryption.encryptor.encrypt("text", key_provider: key_provider) }

      assert_equal "text", ActiveRecord::Encryption.encryptor.decrypt(encrypted, key_provider: key_provider)
    end

    test "encryption contexts don't leak out of the Ractor" do
      ActiveRecord::Encryption.make_shareable!

      actual = on_ractor do
        ActiveRecord::Encryption.without_encryption { ActiveRecord::Encryption.encryptor.encrypt("text") }
      end

      assert_equal "text", actual
      assert_not_equal "text", ActiveRecord::Encryption.encryptor.encrypt("text")
    end

    test "make_shareable! doesn't require the keys to be configured" do
      ActiveRecord::Encryption.config.primary_key = nil
      ActiveRecord::Encryption.config.key_derivation_salt = nil
      ActiveRecord::Encryption.reset_default_context

      assert_nothing_raised { ActiveRecord::Encryption.make_shareable! }
      assert_raises(ActiveRecord::Encryption::Errors::Configuration) { ActiveRecord::Encryption.config.primary_key }
    end
  end
end
