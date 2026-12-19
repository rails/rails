# frozen_string_literal: true

require "cases/encryption/helper"
require "models/book"

class ActiveRecord::Encryption::SchemeTest < ActiveRecord::EncryptionTestCase
  test "validates config options when using encrypted attributes" do
    assert_invalid_declaration deterministic: false, ignore_case: true
    assert_invalid_declaration key: "1234", key_provider: ActiveRecord::Encryption::DerivedSecretKeyProvider.new("my secret")
    assert_invalid_declaration compress: false, compressor: Zlib
    assert_invalid_declaration compressor: Zlib, encryptor: ActiveRecord::Encryption::Encryptor.new

    assert_valid_declaration deterministic: true
    assert_valid_declaration key: "1234"
    assert_valid_declaration key_provider: ActiveRecord::Encryption::DerivedSecretKeyProvider.new("my secret")
  end

  test "should create an encryptor well when compressor is given" do
    MyCompressor = Class.new do
      def self.deflate(data)
        "deflated #{data}"
      end

      def self.inflate(data)
        data.sub("deflated ", "")
      end
    end

    type = declare_encrypts_with compressor: MyCompressor

    assert_equal MyCompressor, type.scheme.to_h[:encryptor].compressor
  end

  test "should create an encryptor well when compress is false" do
    type = declare_encrypts_with compress: false

    assert_not type.scheme.to_h[:encryptor].compress?
  end

  test "attribute-level key_provider is used when no encryption context overrides it" do
    key_provider = ActiveRecord::Encryption::DerivedSecretKeyProvider.new("attribute secret")
    type = declare_encrypts_with key_provider: key_provider

    assert_equal key_provider, type.scheme.key_provider
  end

  test "attribute-level key is used when no encryption context overrides it" do
    type = declare_encrypts_with key: "attribute secret"

    assert_kind_of ActiveRecord::Encryption::DerivedSecretKeyProvider, type.scheme.key_provider
  end

  test "deterministic attributes use the deterministic key provider when no encryption context overrides it" do
    type = declare_encrypts_with deterministic: true

    assert_kind_of ActiveRecord::Encryption::DeterministicKeyProvider, type.scheme.key_provider
  end

  test "with_encryption_context key_provider overrides attribute-level key_provider" do
    attribute_key_provider = ActiveRecord::Encryption::DerivedSecretKeyProvider.new("attribute secret")
    context_key_provider = ActiveRecord::Encryption::DerivedSecretKeyProvider.new("context secret")
    type = declare_encrypts_with key_provider: attribute_key_provider

    ActiveRecord::Encryption.with_encryption_context(key_provider: context_key_provider) do
      assert_equal context_key_provider, type.scheme.key_provider
    end

    assert_equal attribute_key_provider, type.scheme.key_provider
  end

  test "with_encryption_context key_provider overrides attribute-level key" do
    context_key_provider = ActiveRecord::Encryption::DerivedSecretKeyProvider.new("context secret")
    type = declare_encrypts_with key: "attribute secret"

    ActiveRecord::Encryption.with_encryption_context(key_provider: context_key_provider) do
      assert_equal context_key_provider, type.scheme.key_provider
    end
  end

  test "with_encryption_context without key_provider keeps attribute-level key_provider" do
    attribute_key_provider = ActiveRecord::Encryption::DerivedSecretKeyProvider.new("attribute secret")
    type = declare_encrypts_with key_provider: attribute_key_provider

    ActiveRecord::Encryption.with_encryption_context(encryptor: ActiveRecord::Encryption::NullEncryptor.new) do
      assert_equal attribute_key_provider, type.scheme.key_provider
    end
  end

  private
    def assert_invalid_declaration(**options)
      assert_raises ActiveRecord::Encryption::Errors::Configuration do
        declare_encrypts_with(options)
      end
    end

    def assert_valid_declaration(**options)
      assert_nothing_raised do
        declare_encrypts_with(options)
      end
    end

    def declare_encrypts_with(options)
      Class.new(Book) do
        encrypts :name, **options
      end.type_for_attribute(:name)
    end
end
