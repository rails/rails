# frozen_string_literal: true

require_relative "abstract_unit"
require "openssl"
require "active_support/time"
require "active_support/json"
require "active_support/testing/ractors_assertions"
require_relative "messages/message_codec_tests"

class MessageEncryptorTest < ActiveSupport::TestCase
  include MessageCodecTests

  class JSONSerializer
    def dump(value)
      ActiveSupport::JSON.encode(value)
    end

    def load(value)
      ActiveSupport::JSON.decode(value)
    end
  end

  def setup
    @secret    = SecureRandom.random_bytes(32)
    @verifier  = ActiveSupport::MessageVerifier.new(@secret, serializer: ActiveSupport::MessageEncryptor::NullSerializer)
    @encryptor = ActiveSupport::MessageEncryptor.new(@secret)
    @data = { some: "data", now: Time.local(2010) }
  end

  def test_encrypting_twice_yields_differing_cipher_text
    first_message = @encryptor.encrypt_and_sign(@data).split("--").first
    second_message = @encryptor.encrypt_and_sign(@data).split("--").first
    assert_not_equal first_message, second_message
  end

  def test_messing_with_either_encrypted_values_causes_failure
    text, iv = @verifier.verify(@encryptor.encrypt_and_sign(@data)).split("--")
    assert_not_decrypted([iv, text] * "--")
    assert_not_decrypted([text, munge(iv)] * "--")
    assert_not_decrypted([munge(text), iv] * "--")
    assert_not_decrypted([munge(text), munge(iv)] * "--")
  end

  def test_messing_with_verified_values_causes_failures
    text, iv = @encryptor.encrypt_and_sign(@data).split("--")
    assert_not_verified([iv, text] * "--")
    assert_not_verified([text, munge(iv)] * "--")
    assert_not_verified([munge(text), iv] * "--")
    assert_not_verified([munge(text), munge(iv)] * "--")
  end

  def test_signed_round_tripping
    message = @encryptor.encrypt_and_sign(@data)
    assert_equal @data, @encryptor.decrypt_and_verify(message)
  end

  def test_backwards_compat_for_64_bytes_key
    # 64 bit key
    secret = ["3942b1bf81e622559ed509e3ff274a780784fe9e75b065866bd270438c74da822219de3156473cc27df1fd590e4baf68c95eeb537b6e4d4c5a10f41635b5597e"].pack("H*")
    # Encryptor with 32 bit key, 64 bit secret for verifier
    encryptor = ActiveSupport::MessageEncryptor.new(secret[0..31], secret)
    # Message generated with 64 bit key
    message = "eHdGeExnZEwvMSt3U3dKaFl1WFo0TjVvYzA0eGpjbm5WSkt5MXlsNzhpZ0ZnbWhBWFlQZTRwaXE1bVJCS2oxMDZhYVp2dVN3V0lNZUlWQ3c2eVhQbnhnVjFmeVVubmhRKzF3WnZyWHVNMDg9LS1HSisyakJVSFlPb05ISzRMaXRzcFdBPT0=--831a1d54a3cda8a0658dc668a03dedcbce13b5ca"
    assert_equal "data", encryptor.decrypt_and_verify(message)[:some]
  end

  def test_alternative_serialization_method
    prev = ActiveSupport.use_standard_json_time_format
    ActiveSupport.use_standard_json_time_format = true
    encryptor = ActiveSupport::MessageEncryptor.new(SecureRandom.random_bytes(32), SecureRandom.random_bytes(128), serializer: JSONSerializer.new)
    message = encryptor.encrypt_and_sign({ :foo => 123, "bar" => Time.utc(2010) })
    exp = { "foo" => 123, "bar" => "2010-01-01T00:00:00.000Z" }
    assert_equal exp, encryptor.decrypt_and_verify(message)
  ensure
    ActiveSupport.use_standard_json_time_format = prev
  end

  def test_message_obeys_strict_encoding
    bad_encoding_characters = "\n!@#"
    message, iv = @encryptor.encrypt_and_sign("This is a very \n\nhumble string" + bad_encoding_characters)

    assert_not_decrypted("#{::Base64.encode64 message.to_s}--#{::Base64.encode64 iv.to_s}")
    assert_not_verified("#{::Base64.encode64 message.to_s}--#{::Base64.encode64 iv.to_s}")

    assert_not_decrypted([iv,  message] * bad_encoding_characters)
    assert_not_verified([iv,  message] * bad_encoding_characters)
  end

  test "supports URL-safe encoding when using authenticated encryption" do
    encryptor = ActiveSupport::MessageEncryptor.new(@secret, url_safe: true, cipher: "aes-256-gcm")

    # Because encrypted data appears random, we cannot control whether it will
    # contain bytes that _would_ be encoded as non-URL-safe characters (i.e. "+"
    # or "/") if `url_safe: true` were broken.  Therefore, to make our test
    # falsifiable, we use a large string so that the encrypted data will almost
    # certainly contain such bytes.
    data = "x" * 10001
    message = encryptor.encrypt_and_sign(data)

    assert_equal data, encryptor.decrypt_and_verify(message)
    assert_equal message, URI.encode_www_form_component(message)
  end

  test "supports URL-safe encoding when using unauthenticated encryption" do
    encryptor = ActiveSupport::MessageEncryptor.new(@secret, url_safe: true, cipher: "aes-256-cbc")

    # When using unauthenticated encryption, messages are double encoded: once
    # when encrypting and once again when signing with a MessageVerifier.  The
    # 1st encode eliminates the possibility of a 6-bit aligned occurrence of
    # `0b111110` or `0b111111`, which the 2nd encode _would_ map to a
    # non-URL-safe character (i.e. "+" or "/") if `url_safe: true` were broken.
    # Therefore, to ensure our test is falsifiable, we also assert that the
    # message payload _would_ have padding characters (i.e. "=") if
    # `url_safe: true` were broken.
    data = 1
    message = encryptor.encrypt_and_sign(data)

    assert_equal data, encryptor.decrypt_and_verify(message)
    assert_equal message, URI.encode_www_form_component(message)
    assert_not_equal 0, message.rpartition("--").first.length % 4,
      "Unable to assert that the message payload is unpadded, because it does not require padding"
  end

  def test_aead_mode_encryption
    encryptor = ActiveSupport::MessageEncryptor.new(@secret, cipher: "aes-256-gcm")
    message = encryptor.encrypt_and_sign(@data)
    assert_equal @data, encryptor.decrypt_and_verify(message)
  end

  def test_aead_mode_with_hmac_cbc_cipher_text
    encryptor = ActiveSupport::MessageEncryptor.new(@secret, cipher: "aes-256-gcm")

    assert_aead_not_decrypted(encryptor, "eHdGeExnZEwvMSt3U3dKaFl1WFo0TjVvYzA0eGpjbm5WSkt5MXlsNzhpZ0ZnbWhBWFlQZTRwaXE1bVJCS2oxMDZhYVp2dVN3V0lNZUlWQ3c2eVhQbnhnVjFmeVVubmhRKzF3WnZyWHVNMDg9LS1HSisyakJVSFlPb05ISzRMaXRzcFdBPT0=--831a1d54a3cda8a0658dc668a03dedcbce13b5ca")
  end

  def test_messing_with_aead_values_causes_failures
    encryptor = ActiveSupport::MessageEncryptor.new(@secret, cipher: "aes-256-gcm")
    text, iv, auth_tag = encryptor.encrypt_and_sign(@data).split("--")
    assert_aead_not_decrypted(encryptor, [iv, text, auth_tag] * "--")
    assert_aead_not_decrypted(encryptor, [munge(text), iv, auth_tag] * "--")
    assert_aead_not_decrypted(encryptor, [text, munge(iv), auth_tag] * "--")
    assert_aead_not_decrypted(encryptor, [text, iv, munge(auth_tag)] * "--")
    assert_aead_not_decrypted(encryptor, [munge(text), munge(iv), munge(auth_tag)] * "--")
    assert_aead_not_decrypted(encryptor, [text, iv] * "--")
    assert_aead_not_decrypted(encryptor, [text, iv, auth_tag[0..-2]] * "--")
  end

  def test_backwards_compatibility_decrypt_previously_encrypted_messages_without_metadata
    secret = "\xB7\xF0\xBCW\xB1\x18`\xAB\xF0\x81\x10\xA4$\xF44\xEC\xA1\xDC\xC1\xDDD\xAF\xA9\xB8\x14\xCD\x18\x9A\x99 \x80)"
    encryptor = ActiveSupport::MessageEncryptor.new(secret, cipher: "aes-256-gcm")
    encrypted_message = "9cVnFs2O3lL9SPvIJuxBOLS51nDiBMw=--YNI5HAfHEmZ7VDpl--ddFJ6tXA0iH+XGcCgMINYQ=="

    assert_equal "Ruby on Rails", encryptor.decrypt_and_verify(encrypted_message)
  end

  def test_subclasses_use_the_default_cipher
    subclass = Class.new(ActiveSupport::MessageEncryptor)

    ActiveSupport::MessageEncryptor.with(use_authenticated_message_encryption: true) do
      assert_equal "aes-256-gcm", subclass.default_cipher
    end

    ActiveSupport::MessageEncryptor.with(use_authenticated_message_encryption: false) do
      assert_equal "aes-256-cbc", subclass.default_cipher
    end
  end

  def test_inspect_does_not_show_secrets
    encryptor = ActiveSupport::MessageEncryptor.new(@secret, cipher: "aes-256-gcm")
    assert_match(/\A#<ActiveSupport::MessageEncryptor:0x[0-9a-f]+>\z/, encryptor.inspect)
  end

  test "an encryptor frozen before its first decryption decrypts messages" do
    ["aes-256-gcm", "aes-256-cbc"].each do |cipher|
      message = ActiveSupport::MessageEncryptor.new(@secret, cipher: cipher).encrypt_and_sign("alice")
      encryptor = ActiveSupport::MessageEncryptor.new(@secret, cipher: cipher).freeze

      assert_equal "alice", encryptor.decrypt_and_verify(message), cipher
    end
  end

  test "an encryptor frozen after encrypting and decrypting still encrypts and decrypts" do
    ["aes-256-gcm", "aes-256-cbc"].each do |cipher|
      encryptor = ActiveSupport::MessageEncryptor.new(@secret, cipher: cipher)
      message = encryptor.encrypt_and_sign("alice")
      assert_equal "alice", encryptor.decrypt_and_verify(message), cipher

      encryptor.freeze
      assert_same encryptor, encryptor.freeze
      assert_equal "alice", encryptor.decrypt_and_verify(message), cipher
      assert_equal "bob", encryptor.decrypt_and_verify(encryptor.encrypt_and_sign("bob")), cipher
    end
  end

  test "duping a used encryptor works after freezing either copy" do
    ["aes-256-gcm", "aes-256-cbc"].each do |cipher|
      original = ActiveSupport::MessageEncryptor.new(@secret, cipher: cipher)
      message = original.encrypt_and_sign("alice")
      assert_equal "alice", original.decrypt_and_verify(message), cipher

      copy = original.dup
      original.freeze
      assert_equal "alice", copy.decrypt_and_verify(message), cipher
      assert_equal "bob", copy.decrypt_and_verify(copy.encrypt_and_sign("bob")), cipher

      second_copy = copy.dup
      second_copy.freeze
      assert_equal "charlie", copy.decrypt_and_verify(second_copy.encrypt_and_sign("charlie")), cipher
    end
  end

  test "a cloned encryptor and clone(freeze: true) encrypt and decrypt independently" do
    ["aes-256-gcm", "aes-256-cbc"].each do |cipher|
      original = ActiveSupport::MessageEncryptor.new(@secret, cipher: cipher)
      message = original.encrypt_and_sign("alice")
      assert_equal "alice", original.decrypt_and_verify(message), cipher

      copy = original.clone
      assert_equal "alice", copy.decrypt_and_verify(message), cipher
      assert_equal "bob", copy.decrypt_and_verify(copy.encrypt_and_sign("bob")), cipher

      frozen_copy = original.clone(freeze: true)
      assert_predicate frozen_copy, :frozen?
      assert_equal "alice", frozen_copy.decrypt_and_verify(message), cipher
      assert_equal "charlie", original.decrypt_and_verify(frozen_copy.encrypt_and_sign("charlie")), cipher
      assert_equal "dave", frozen_copy.decrypt_and_verify(original.encrypt_and_sign("dave")), cipher
    end
  end

  test "a short secret raises when encrypting or decrypting, not on initialize" do
    encryptor = ActiveSupport::MessageEncryptor.new("short", cipher: "aes-256-gcm")
    assert_raise(ArgumentError) { encryptor.encrypt_and_sign("alice") }

    valid_message = ActiveSupport::MessageEncryptor.new(@secret, cipher: "aes-256-gcm").encrypt_and_sign("alice")
    assert_raise(ArgumentError) { encryptor.decrypt_and_verify(valid_message) }
  end

  def test_invalid_base64_argument
    assert_not_decrypted("jrcc<!--esi-->rkls<!--esx-->tyx9")
  end

  private
    def make_codec(**options)
      ActiveSupport::MessageEncryptor.new(@secret, **options)
    end

    def assert_aead_not_decrypted(encryptor, value)
      assert_raise(ActiveSupport::MessageEncryptor::InvalidMessage) do
        encryptor.decrypt_and_verify(value)
      end
    end

    def assert_not_decrypted(value)
      assert_raise(ActiveSupport::MessageEncryptor::InvalidMessage) do
        @encryptor.decrypt_and_verify(@verifier.generate(value))
      end
    end

    def assert_not_verified(value)
      assert_raise(ActiveSupport::MessageEncryptor::InvalidMessage) do
        @encryptor.decrypt_and_verify(value)
      end
    end

    def secrets
      @secrets ||= Hash.new { |h, k| h[k] = SecureRandom.random_bytes(32) }
    end

    def munge(base64_string)
      bits = ::Base64.strict_decode64(base64_string)
      bits.reverse!
      ::Base64.strict_encode64(bits)
    end
end

class RactorMessageEncryptorTest < ActiveSupport::TestCase
  include ActiveSupport::Testing::RactorsAssertions

  setup do
    @secret = SecureRandom.random_bytes(32)
  end

  test "an encryptor shared across ractors decrypts messages" do
    ["aes-256-gcm", "aes-256-cbc"].each do |cipher|
      message = ActiveSupport::MessageEncryptor.new(@secret, cipher: cipher, serializer: JSON).encrypt_and_sign("alice")
      encryptor = ActiveSupport::MessageEncryptor.new(@secret, cipher: cipher, serializer: JSON)
      ActiveSupport::Ractors.make_shareable(encryptor)

      assert_equal "alice", on_ractor(encryptor, message) { |encryptor, message| encryptor.decrypt_and_verify(message) }, cipher
    end
  end

  test "an encryptor used before being shared across ractors encrypts and decrypts messages" do
    ["aes-256-gcm", "aes-256-cbc"].each do |cipher|
      encryptor = ActiveSupport::MessageEncryptor.new(@secret, cipher: cipher, serializer: JSON)
      message = encryptor.encrypt_and_sign("alice")
      assert_equal "alice", encryptor.decrypt_and_verify(message), cipher
      ActiveSupport::Ractors.make_shareable(encryptor)

      roundtripped = on_ractor(encryptor) { |encryptor| encryptor.encrypt_and_sign("bob") }
      assert_equal "bob", on_ractor(encryptor, roundtripped) { |encryptor, msg| encryptor.decrypt_and_verify(msg) }, cipher
      assert_equal "alice", on_ractor(encryptor, message) { |encryptor, msg| encryptor.decrypt_and_verify(msg) }, cipher
    end
  end

  test "a cloned and frozen encryptor used before copying can be shared across ractors" do
    ["aes-256-gcm", "aes-256-cbc"].each do |cipher|
      original = ActiveSupport::MessageEncryptor.new(@secret, cipher: cipher, serializer: JSON)
      message = original.encrypt_and_sign("alice")
      assert_equal "alice", original.decrypt_and_verify(message), cipher

      frozen_copy = original.clone(freeze: true)
      ActiveSupport::Ractors.make_shareable(frozen_copy)

      roundtripped = on_ractor(frozen_copy) { |encryptor| encryptor.encrypt_and_sign("bob") }
      assert_equal "bob", on_ractor(frozen_copy, roundtripped) { |encryptor, msg| encryptor.decrypt_and_verify(msg) }, cipher
      assert_equal "alice", on_ractor(frozen_copy, message) { |encryptor, msg| encryptor.decrypt_and_verify(msg) }, cipher
    end
  end
end
