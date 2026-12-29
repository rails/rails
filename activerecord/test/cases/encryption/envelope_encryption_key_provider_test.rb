# frozen_string_literal: true

require "cases/encryption/helper"

class ActiveRecord::Encryption::EnvelopeEncryptionKeyProviderTest < ActiveRecord::EncryptionTestCase
  setup do
    @key_provider = ActiveRecord::Encryption::EnvelopeEncryptionKeyProvider.new
  end

  test "encryption_key returns random encryption keys" do
    keys = 5.times.collect { @key_provider.encryption_key }
    assert_equal 5, keys.group_by(&:secret).length
  end

  test "generate_random_encryption_key generates keys of 32 bytes" do
    assert_equal 32, @key_provider.encryption_key.secret.bytesize
  end

  test "generated random keys carry their secret encrypted with the primary key" do
    key = @key_provider.encryption_key
    encrypted_secret = key.public_tags.encrypted_data_key
    assert_equal key.secret, ActiveRecord::Encryption.cipher.decrypt(encrypted_secret, key: @key_provider.active_primary_key.secret)
  end

  test "decryption_key_for returns the decryption key for a message that was encrypted with a generated encryption key" do
    key = @key_provider.encryption_key
    encrypted_encoded_message = ActiveRecord::Encryption.encryptor.encrypt("some message", key_provider: ActiveRecord::Encryption::KeyProvider.new(key))
    encrypted_message = ActiveRecord::Encryption.message_serializer.load encrypted_encoded_message
    assert_equal key.secret, @key_provider.decryption_keys(encrypted_message).first.secret
  end

  test "work with multiple keys when config.store_key_references is false" do
    ActiveRecord::Encryption.config.primary_key = ["key 1", "key 2"]

    assert_encryptor_works_with @key_provider
  end

  test "work with multiple keys when config.store_key_references is true" do
    ActiveRecord::Encryption.config.primary_key = ["key 1", "key 2"]
    ActiveRecord::Encryption.config.store_key_references = true

    assert_encryptor_works_with @key_provider
  end

  test "decryption_keys raises a Decryption error when the message has no encrypted data key" do
    message = ActiveRecord::Encryption::Message.new(payload: "some encrypted data")

    assert_raises ActiveRecord::Encryption::Errors::Decryption do
      @key_provider.decryption_keys(message)
    end
  end

  test "reads data encrypted with a previous deterministic scheme" do
    ActiveRecord::Encryption.config.support_unencrypted_data = false
    key_provider = @key_provider
    book_class = Class.new(ActiveRecord::Base) do
      self.table_name = "encrypted_books"
      encrypts :name, key_provider: key_provider, previous: { deterministic: true }
    end

    book = book_class.create!(name: "Dune")
    ciphertext = book_class.type_for_attribute(:name).previous_types.first.serialize("Dune")
    book_class.where(id: book.id).update_all(["name = ?", ciphertext])

    assert_equal ciphertext, book.reload.ciphertext_for(:name)
    assert_equal "Dune", book.name
  end
end
