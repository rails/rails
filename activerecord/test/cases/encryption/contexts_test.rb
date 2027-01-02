# frozen_string_literal: true

require "cases/encryption/helper"
require "models/author_encrypted"
require "models/book_encrypted"
require "models/post_encrypted"

class ActiveRecord::Encryption::ContextsTest < ActiveRecord::EncryptionTestCase
  fixtures :posts, :authors

  setup do
    ActiveRecord::Encryption.config.support_unencrypted_data = true

    @post = EncryptedPost.create!(title: "Some encrypted post title", body: "Some body")
    @title_cleartext = @post.title
    @title_ciphertext = @post.ciphertext_for(:title)
  end

  test ".with_encryption_context lets you override properties" do
    ActiveRecord::Encryption.with_encryption_context(encryptor: ActiveRecord::Encryption::NullEncryptor.new) do
      assert_equal @title_ciphertext, @post.reload.title

      @post.update!(title: "Some new title")
    end

    assert_equal "Some new title", @post.title_before_type_cast
  end

  test ".with_encryption_context will restore previous context properties when there is an error" do
    ActiveRecord::Encryption.with_encryption_context(encryptor: ActiveRecord::Encryption::NullEncryptor.new) do
      raise "Some error"
    end
  rescue
    assert_encrypted_attribute @post.reload, :title, @title_cleartext
  end

  test ".with_encryption_context can be nested multiple times" do
    ActiveRecord::Encryption.with_encryption_context(encryptor: encryptor_1 = ActiveRecord::Encryption::NullEncryptor.new) do
      assert_equal encryptor_1, ActiveRecord::Encryption.encryptor

      ActiveRecord::Encryption.with_encryption_context(encryptor: encryptor_2 = ActiveRecord::Encryption::NullEncryptor.new) do
        assert_equal encryptor_2, ActiveRecord::Encryption.encryptor

        ActiveRecord::Encryption.with_encryption_context(encryptor: encryptor_3 = ActiveRecord::Encryption::NullEncryptor.new) do
          assert_equal encryptor_3, ActiveRecord::Encryption.encryptor
        end

        assert_equal encryptor_2, ActiveRecord::Encryption.encryptor
      end

      assert_equal encryptor_1, ActiveRecord::Encryption.encryptor
    end
  end

  test ".without_encryption won't decrypt or encrypt data automatically" do
    ActiveRecord::Encryption.without_encryption do
      assert_equal @title_ciphertext, @post.reload.title

      @post.update!(title: "Some new title")
    end

    assert_not_encrypted_attribute @post, :title, "Some new title"
  end

  test ".without_encryption doesn't raise on binary encoded data" do
    assert_nothing_raised do
      ActiveRecord::Encryption.without_encryption do
        EncryptedBook.create!(name: "Dune".encode(Encoding::BINARY))
      end
    end
  end

  test ".protecting_encrypted_data don't decrypt attributes automatically" do
    ActiveRecord::Encryption.protecting_encrypted_data do
      assert_equal @title_ciphertext, @post.reload.title
    end
  end

  test ".protecting_encrypted_data allows db-queries on deterministic attributes" do
    book = EncryptedBook.create! name: "Dune"

    ActiveRecord::Encryption.protecting_encrypted_data do
      assert_equal book, EncryptedBook.find_by(name: "Dune")
    end
  end

  test "can't encrypt or decrypt in protected mode" do
    ActiveRecord::Encryption.protecting_encrypted_data do
      assert_raises ActiveRecord::Encryption::Errors::Configuration do
        @post.encrypt
      end

      assert_raises ActiveRecord::Encryption::Errors::Configuration do
        @post.decrypt
      end
    end
  end

  test ".protecting_encrypted_data will raise a validation error when modifying encrypting attributes" do
    ActiveRecord::Encryption.protecting_encrypted_data do
      assert_raises ActiveRecord::RecordInvalid do
        @post.update!(title: "Some new title")
      end
    end
  end

  test ".with_encryption_context nested blocks inherit outer properties" do
    encryptor = ActiveRecord::Encryption::NullEncryptor.new
    key_generator = ActiveRecord::Encryption::KeyGenerator.new
    key_provider = ActiveRecord::Encryption::DerivedSecretKeyProvider.new("a nested context secret")

    ActiveRecord::Encryption.with_encryption_context(encryptor: encryptor) do
      ActiveRecord::Encryption.with_encryption_context(key_generator: key_generator) do
        assert_equal encryptor, ActiveRecord::Encryption.encryptor
        assert_equal key_generator, ActiveRecord::Encryption.key_generator

        ActiveRecord::Encryption.with_encryption_context(key_provider: key_provider) do
          assert_equal encryptor, ActiveRecord::Encryption.encryptor
          assert_equal key_generator, ActiveRecord::Encryption.key_generator
          assert_equal key_provider, ActiveRecord::Encryption.key_provider
        end
      end
    end
  end

  test ".with_encryption_context inner properties override outer properties" do
    outer_encryptor = ActiveRecord::Encryption::NullEncryptor.new
    inner_encryptor = ActiveRecord::Encryption::NullEncryptor.new

    ActiveRecord::Encryption.with_encryption_context(encryptor: outer_encryptor) do
      ActiveRecord::Encryption.with_encryption_context(encryptor: inner_encryptor) do
        assert_equal inner_encryptor, ActiveRecord::Encryption.encryptor
      end

      assert_equal outer_encryptor, ActiveRecord::Encryption.encryptor
    end
  end

  test ".with_encryption_context overrides attribute-level key_provider" do
    ActiveRecord::Encryption.config.support_unencrypted_data = false
    context_key_provider = ActiveRecord::Encryption::DerivedSecretKeyProvider.new("context override secret")
    post = nil

    ActiveRecord::Encryption.with_encryption_context(key_provider: context_key_provider) do
      post = EncryptedPost.create!(title: "Some title", body: "body encrypted with the context key provider")
      assert_equal "body encrypted with the context key provider", post.body
    end

    post.reload
    assert_raises ActiveRecord::Encryption::Errors::Decryption do
      post.body
    end

    ActiveRecord::Encryption.with_encryption_context(key_provider: context_key_provider) do
      assert_equal "body encrypted with the context key provider", post.reload.body
    end
  end

  test ".with_encryption_context overrides attribute-level key" do
    ActiveRecord::Encryption.config.support_unencrypted_data = false
    context_key_provider = ActiveRecord::Encryption::DerivedSecretKeyProvider.new("context override secret")
    author = nil

    ActiveRecord::Encryption.with_encryption_context(key_provider: context_key_provider) do
      author = EncryptedAuthorWithKey.create!(name: "author encrypted with the context key provider")
      assert_equal "author encrypted with the context key provider", author.name
    end

    author.reload
    assert_raises ActiveRecord::Encryption::Errors::Decryption do
      author.name
    end

    ActiveRecord::Encryption.with_encryption_context(key_provider: context_key_provider) do
      assert_equal "author encrypted with the context key provider", author.reload.name
    end
  end

  test ".with_encryption_context overrides attribute-level encryptor" do
    post = EncryptedPostWithCustomEncryptor.create!(title: "title", body: "body")
    custom_encryptor = ActiveRecord::Encryption::Encryptor.new

    ActiveRecord::Encryption.with_encryption_context(encryptor: custom_encryptor) do
      post.update!(title: "title encrypted with the context encryptor")
    end

    ciphertext = ActiveRecord::Encryption.without_encryption { post.reload.title }
    assert_equal "title encrypted with the context encryptor", custom_encryptor.decrypt(ciphertext)
    assert_not_equal "custom:title encrypted with the context encryptor", ciphertext
  end

  test ".with_encryption_context overrides attribute-level compress: false" do
    post_body = "a" * (ActiveRecord::Encryption::Encryptor::THRESHOLD_TO_JUSTIFY_COMPRESSION + 1)
    post = EncryptedPostWithoutCompression.create!(title: "title", body: post_body)

    message = ActiveRecord::Encryption.message_serializer.load(post.ciphertext_for(:body))
    assert_nil message.headers.compressed

    ActiveRecord::Encryption.with_encryption_context(encryptor: ActiveRecord::Encryption::Encryptor.new(compress: true)) do
      post.update!(body: "b" * (ActiveRecord::Encryption::Encryptor::THRESHOLD_TO_JUSTIFY_COMPRESSION + 1))
    end

    message = ActiveRecord::Encryption.message_serializer.load(post.ciphertext_for(:body))
    assert message.headers.compressed
  end

  test ".with_encryption_context overrides attribute-level compressor" do
    uncompressed_name = "a" * (ActiveRecord::Encryption::Encryptor::THRESHOLD_TO_JUSTIFY_COMPRESSION + 1)
    book = EncryptedBookWithCustomCompressor.create!(name: uncompressed_name)
    default_encryptor = ActiveRecord::Encryption::Encryptor.new
    attribute_encryptor = book.class.type_for_attribute(:name).scheme.to_h[:encryptor]

    assert_equal "[compressed] #{uncompressed_name}", attribute_encryptor.decrypt(book.ciphertext_for(:name))

    overridden_name = "b" * (ActiveRecord::Encryption::Encryptor::THRESHOLD_TO_JUSTIFY_COMPRESSION + 1)
    overridden_book = nil
    ActiveRecord::Encryption.with_encryption_context(encryptor: default_encryptor) do
      overridden_book = EncryptedBookWithCustomCompressor.create!(name: overridden_name)
    end

    assert_equal overridden_name, default_encryptor.decrypt(overridden_book.ciphertext_for(:name))
  end

  test ".without_encryption works when the attribute uses compress: false" do
    post = EncryptedPostWithoutCompression.create!(title: "title", body: "Some body")
    body_ciphertext = post.ciphertext_for(:body)

    ActiveRecord::Encryption.without_encryption do
      assert_equal body_ciphertext, post.reload.body

      post.update!(body: "Some new body")
    end

    assert_not_encrypted_attribute post, :body, "Some new body"
  end

  test ".without_encryption works when the attribute uses a custom compressor" do
    book = EncryptedBookWithCustomCompressor.create!(name: "Dune")
    name_ciphertext = book.ciphertext_for(:name)

    ActiveRecord::Encryption.without_encryption do
      assert_equal name_ciphertext, book.reload.name

      book.update!(name: "Hyperion")
    end

    assert_not_encrypted_attribute book, :name, "Hyperion"
  end

  test ".without_encryption works when the attribute uses a custom encryptor" do
    post = EncryptedPostWithCustomEncryptor.create!(title: "Some encrypted post title", body: "Some body")
    title_ciphertext = post.ciphertext_for(:title)

    ActiveRecord::Encryption.without_encryption do
      assert_equal title_ciphertext, post.reload.title

      post.update!(title: "Some new title")
    end

    assert_not_encrypted_attribute post, :title, "Some new title"
  end

  test ".without_encryption works when the attribute uses a custom key_provider" do
    post = EncryptedPost.create!(title: "Some title", body: "Some body")
    body_ciphertext = post.ciphertext_for(:body)

    ActiveRecord::Encryption.without_encryption do
      assert_equal body_ciphertext, post.reload.body

      post.update!(body: "Some new body")
    end

    assert_not_encrypted_attribute post, :body, "Some new body"
  end

  test ".without_encryption works when the attribute uses a custom key" do
    author = EncryptedAuthorWithKey.create!(name: "Jane")
    name_ciphertext = author.ciphertext_for(:name)

    ActiveRecord::Encryption.without_encryption do
      assert_equal name_ciphertext, author.reload.name

      author.update!(name: "John")
    end

    assert_not_encrypted_attribute author, :name, "John"
  end

  test ".protecting_encrypted_data works when the attribute uses compress: false" do
    post = EncryptedPostWithoutCompression.create!(title: "title", body: "foo")
    body_ciphertext = post.ciphertext_for(:body)

    ActiveRecord::Encryption.protecting_encrypted_data do
      assert_equal body_ciphertext, post.reload.body

      assert_raises ActiveRecord::RecordInvalid do
        post.update!(body: "Some new body")
      end
    end
  end

  test ".protecting_encrypted_data works when the attribute uses a custom compressor" do
    book = EncryptedBookWithCustomCompressor.create!(name: "Dune")
    name_ciphertext = book.ciphertext_for(:name)

    ActiveRecord::Encryption.protecting_encrypted_data do
      assert_equal name_ciphertext, book.reload.name

      assert_raises ActiveRecord::RecordInvalid do
        book.update!(name: "Hyperion")
      end
    end
  end

  test ".protecting_encrypted_data works when the attribute uses a custom encryptor" do
    post = EncryptedPostWithCustomEncryptor.create!(title: "foo", body: "bar")
    title_ciphertext = post.ciphertext_for(:title)

    ActiveRecord::Encryption.protecting_encrypted_data do
      assert_equal title_ciphertext, post.reload.title

      assert_raises ActiveRecord::RecordInvalid do
        post.update!(title: "Some new title")
      end
    end
  end

  test ".protecting_encrypted_data works when the attribute uses a custom key_provider" do
    post = EncryptedPost.create!(title: "foo", body: "bar")
    body_ciphertext = post.ciphertext_for(:body)

    ActiveRecord::Encryption.protecting_encrypted_data do
      assert_equal body_ciphertext, post.reload.body

      assert_raises ActiveRecord::RecordInvalid do
        post.update!(body: "Some new body")
      end
    end
  end

  test ".protecting_encrypted_data works when the attribute uses a custom key" do
    author = EncryptedAuthorWithKey.create!(name: "Jane")
    name_ciphertext = author.ciphertext_for(:name)

    ActiveRecord::Encryption.protecting_encrypted_data do
      assert_equal name_ciphertext, author.reload.name

      assert_raises ActiveRecord::RecordInvalid do
        author.update!(name: "John")
      end
    end
  end

  test "attribute-level key_provider is used outside with_encryption_context" do
    ActiveRecord::Encryption.config.support_unencrypted_data = false
    post = EncryptedPost.create!(title: "Some title", body: "Some body")
    original_keys = post.class.type_for_attribute(:body).key_provider.keys

    post.class.type_for_attribute(:body).key_provider.keys = [ ActiveRecord::Encryption::Key.derive_from("other custom attribute secret") ]

    assert_raises ActiveRecord::Encryption::Errors::Decryption do
      post.reload.body
    end
  ensure
    post.class.type_for_attribute(:body).key_provider.keys = original_keys
  end

  test "attribute-level key is used outside with_encryption_context" do
    ActiveRecord::Encryption.config.support_unencrypted_data = false
    author = EncryptedAuthorWithKey.create!(name: "Jane")
    assert_equal "Jane", author.reload.name

    ActiveRecord::Encryption.with_encryption_context(key_provider: ActiveRecord::Encryption::DerivedSecretKeyProvider.new("a different 256 bits key for now")) do
      author.reload
      assert_raises ActiveRecord::Encryption::Errors::Decryption do
        author.name
      end
    end

    assert_equal "Jane", author.reload.name
  end

  test "deterministic encryption still uses the deterministic key provider outside with_encryption_context" do
    book = EncryptedBook.create!(name: "Dune")
    ciphertext = book.ciphertext_for(:name)

    book.reload
    assert_equal "Dune", book.name
    assert_equal ciphertext, EncryptedBook.new(name: "Dune").ciphertext_for(:name)
    assert_equal book, EncryptedBook.find_by(name: "Dune")
  end

  test "previous schemes still decrypt data outside with_encryption_context" do
    ActiveRecord::Encryption.config.support_unencrypted_data = false

    author = EncryptedAuthor.create!(name: "david")
    old_type = EncryptedAuthor.type_for_attribute(:name).previous_types.first
    value_encrypted_with_old_type = old_type.serialize("dhh")

    ActiveRecord::Encryption.without_encryption do
      author.update!(name: value_encrypted_with_old_type)
    end

    assert_equal "dhh", author.reload.name
  end

  test "with_encryption_context key_provider overrides deterministic encryption" do
    ActiveRecord::Encryption.config.support_unencrypted_data = false
    context_key_provider = ActiveRecord::Encryption::DerivedSecretKeyProvider.new("context override secret")
    book = nil

    ActiveRecord::Encryption.with_encryption_context(key_provider: context_key_provider) do
      book = EncryptedBook.create!(name: "Hyperion")
      assert_equal "Hyperion", book.name
    end

    book.reload
    assert_raises ActiveRecord::Encryption::Errors::Decryption do
      book.name
    end

    ActiveRecord::Encryption.with_encryption_context(key_provider: context_key_provider) do
      assert_equal "Hyperion", book.reload.name
    end
  end
end

class EncryptedPostWithoutCompression < Post
  self.table_name = "posts"

  encrypts :title
  encrypts :body, compress: false
end

class EncryptedPostWithCustomEncryptor < Post
  self.table_name = "posts"

  encrypts :title, encryptor: Class.new {
    def encrypt(clean_text, key_provider: nil, cipher_options: {})
      "custom:#{clean_text}"
    end

    def decrypt(encrypted_text, key_provider: nil, cipher_options: {})
      encrypted_text.to_s.delete_prefix("custom:")
    end

    def encrypted?(text)
      text.to_s.start_with?("custom:")
    end

    def binary?
      false
    end
  }.new
  encrypts :body
end
