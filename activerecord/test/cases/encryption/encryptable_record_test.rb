# frozen_string_literal: true

require "cases/encryption/helper"
require "models/author_encrypted"
require "models/book_encrypted"
require "models/post_encrypted"
require "models/traffic_light_encrypted"

class ActiveRecord::Encryption::EncryptableRecordTest < ActiveRecord::EncryptionTestCase
  fixtures :encrypted_books, :posts

  skip_under_ractor_proxy :test_loading_records_with_encrypted_attributes_defined_on_columns_with_default_values

  test "encrypts the attribute seamlessly when creating and updating records" do
    post = EncryptedPost.create!(title: "The Starfleet is here!", body: "take cover!")
    assert_encrypted_attribute(post, :title, "The Starfleet is here!")

    post.update!(title: "The Klingons are coming!")
    assert_encrypted_attribute(post, :title, "The Klingons are coming!")

    post.title = "You sure?"
    post.save!
    assert_encrypted_attribute(post, :title, "You sure?")

    post[:title] = "The Klingons are leaving!"
    post.save!
    assert_encrypted_attribute(post, :title, "The Klingons are leaving!")
  end

  test "attribute is not accessible with the wrong key" do
    ActiveRecord::Encryption.config.support_unencrypted_data = false

    post = EncryptedPost.create!(title: "The Starfleet is here!", body: "take cover!")
    post.reload.tags_count # accessing regular attributes works
    assert_invalid_key_cant_read_attribute(post, :body)
  end

  test "swapping key_providers via with_encryption_context overrides attribute-level key_provider" do
    key_provider1 = ActiveRecord::Encryption::DerivedSecretKeyProvider.new(SecureRandom.base64(32))
    key_provider2 = ActiveRecord::Encryption::DerivedSecretKeyProvider.new(SecureRandom.base64(32))

    post1 = post2 = nil

    ActiveRecord::Encryption.with_encryption_context key_provider: key_provider1 do
      post1 = EncryptedPost.create!(title: "post1!", body: "first post!")
    end

    ActiveRecord::Encryption.with_encryption_context key_provider: key_provider2 do
      post2 = EncryptedPost.create!(title: "post2!", body: "second post!")
    end

    post1.reload
    assert_raises ActiveRecord::Encryption::Errors::Decryption do
      post1.body
    end

    post2.reload
    assert_raises ActiveRecord::Encryption::Errors::Decryption do
      post2.body
    end

    ActiveRecord::Encryption.with_encryption_context key_provider: key_provider1 do
      post1.reload
      assert_equal "first post!", post1.body

      post2.reload
      assert_raises ActiveRecord::Encryption::Errors::Decryption do
        post2.body
      end
    end

    ActiveRecord::Encryption.with_encryption_context key_provider: key_provider2 do
      post2.reload
      assert_equal "second post!", post2.body

      post1.reload
      assert_raises ActiveRecord::Encryption::Errors::Decryption do
        post1.body
      end
    end
  end

  test "swapping key_providers via with_encryption_context" do
    key_provider1 = ActiveRecord::Encryption::DerivedSecretKeyProvider.new(SecureRandom.base64(32))
    key_provider2 = ActiveRecord::Encryption::DerivedSecretKeyProvider.new(SecureRandom.base64(32))

    post1 = post2 = nil

    ActiveRecord::Encryption.with_encryption_context key_provider: key_provider1 do
      post1 = EncryptedPost.create!(title: "post1!", body: "first post!")
    end

    ActiveRecord::Encryption.with_encryption_context key_provider: key_provider2 do
      post2 = EncryptedPost.create!(title: "post2!", body: "second post!")
    end

    post1.reload
    assert_raises ActiveRecord::Encryption::Errors::Decryption do
      post1.title
    end

    post2.reload
    assert_raises ActiveRecord::Encryption::Errors::Decryption do
      post2.title
    end

    ActiveRecord::Encryption.with_encryption_context key_provider: key_provider1 do
      post1.reload
      assert_equal "post1!", post1.title

      post2.reload
      assert_raises ActiveRecord::Encryption::Errors::Decryption do
        post2.title
      end
    end

    ActiveRecord::Encryption.with_encryption_context key_provider: key_provider2 do
      post2.reload
      assert_equal "post2!", post2.title

      post1.reload
      assert_raises ActiveRecord::Encryption::Errors::Decryption do
        post1.title
      end
    end
  end

  test "ignores nil values" do
    assert_nil EncryptedBook.create!(name: nil).name
  end

  test "ignores empty values" do
    assert_equal "", EncryptedBook.create!(name: "").name
  end

  test "encrypts serialized attributes" do
    states = ["green", "red"]
    traffic_light = EncryptedTrafficLight.create!(state: states, long_state: states)
    assert_encrypted_attribute(traffic_light, :state, states)
  end

  test "encrypts serialized attributes where encrypts is declared first" do
    states = ["green", "red"]
    traffic_light = EncryptedFirstTrafficLight.create!(state: states, long_state: states)
    assert_encrypted_attribute(traffic_light, :state, states)
  end

  test "serializing an encrypted attribute again adds to its first serializer" do
    parent = Class.new(ActiveRecord::Base) do
      self.table_name = "encrypted_books"
      serialize :format, coder: JSON
      encrypts :format, deterministic: true
    end
    child = Class.new(parent) do
      serialize :format, coder: JSON
    end

    book = child.find(parent.create!(format: { "title" => "Dune" }.to_json).id)
    assert_equal({ "title" => "Dune" }, book.format)
    assert_equal book, child.find_by(format: { "title" => "Dune" })

    book.update!(format: { "title" => "Emma" })
    assert_equal({ "title" => "Emma" }.to_json, parent.find(book.id).format)
  end

  test "a serializer declared after encrypts is still replaced by a later one" do
    parent = Class.new(ActiveRecord::Base) do
      self.table_name = "encrypted_books"
      encrypts :format
    end
    child = Class.new(parent) do
      serialize :format, coder: YAML
      serialize :format, coder: JSON
    end

    assert_equal ["Dune"].to_json, parent.find(child.create!(format: ["Dune"]).id).format
  end

  test "encrypts a JSON column serialized as JSON after encrypts" do
    klass = Class.new(ActiveRecord::Base) do
      self.table_name = "encrypted_books"
      encrypts :metadata
      serialize :metadata, coder: JSON
    end

    assert_encrypted_attribute klass.create!(metadata: { "pages" => 412 }), :metadata, { "pages" => 412 }
  end

  test "queries an array as one value when serialize is declared after encrypts" do
    serialized_last = Class.new(ActiveRecord::Base) do
      self.table_name = "encrypted_books"
      encrypts :format, deterministic: true
      serialize :format, coder: YAML
    end
    serialized_first = Class.new(ActiveRecord::Base) do
      self.table_name = "encrypted_books"
      serialize :format, coder: YAML
      encrypts :format, deterministic: true
    end

    one, other = serialized_last.create!([{ format: "one" }, { format: ["one", "other"] }])
    assert_equal [other.id], serialized_last.where(format: ["one", "other"]).ids
    assert_equal [one.id], serialized_first.where(format: ["one", "other"]).ids
  end

  test "a query by an attribute serialized after encrypts keeps the value it was built with" do
    klass = Class.new(ActiveRecord::Base) do
      self.table_name = "encrypted_books"
      encrypts :format, deterministic: true
      serialize :format, coder: YAML
    end

    book, _ = klass.create!([{ format: ["one"] }, { format: ["other"] }])
    formats = [+"one"].freeze
    query = klass.where(format: formats)
    formats.first.replace("other")
    assert_equal [book.id], query.ids
  end

  test "queries an empty hash stored as NULL when serialize is declared after encrypts" do
    klass = Class.new(ActiveRecord::Base) do
      self.table_name = "encrypted_books"
      encrypts :format, deterministic: true
      serialize :format, type: Hash, coder: YAML
    end

    book = klass.create!(format: {})
    assert_equal [book.id], klass.where(id: book.id, format: {}).ids
  end

  test "reading a NULL serialized attribute doesn't mark the record changed, whichever is declared first" do
    [EncryptedTrafficLight, EncryptedFirstTrafficLight].each do |klass|
      traffic_light = klass.create!(long_state: ["green"]).reload

      assert_equal [], traffic_light.state, klass.name
      assert_not traffic_light.changed?, "#{klass.name} changes: #{traffic_light.changes}"

      traffic_light.state << "green"
      assert_predicate traffic_light, :state_changed?
      traffic_light.save!
      assert_equal ["green"], traffic_light.reload.state
    end
  end

  test "does not deserialize a cached NULL write with a custom type" do
    cast_type = Class.new(ActiveRecord::Type::String) do
      def deserialize(value)
        raise ArgumentError, "unexpected NULL" if value.nil?
        super
      end
    end.new

    klass = Class.new(ActiveRecord::Base) do
      self.table_name = "encrypted_books"
      attribute :name, cast_type, default: "Untitled"
      encrypts :name
    end

    book = klass.new(name: nil)
    2.times { assert_nil book.read_attribute_for_database(:name) }
  end

  test "does not mark a NULL attribute changed when a custom type reads it as a default" do
    cast_type = Class.new(ActiveRecord::Type::String) do
      include ActiveModel::Type::Helpers::Mutable

      def cast(value)
        value || []
      end

      def deserialize(value)
        value ? value.split(",") : []
      end

      def serialize(value)
        value.join(",") if value.present?
      end
    end.new

    klass = Class.new(ActiveRecord::Base) do
      self.table_name = "encrypted_books"
      attribute :name, cast_type
      encrypts :name
    end

    book = klass.create!
    klass.where(id: book.id).update_all("name = NULL")
    book.reload

    assert_equal [], book.name
    assert_not_predicate book, :changed?

    book.name << "Dune"
    assert_predicate book, :name_changed?
    book.save!
    assert_equal ["Dune"], book.reload.name
  end

  test "encrypts store attributes with accessors" do
    traffic_light = EncryptedTrafficLightWithStoreState.create!(color: "red", long_state: ["green", "red"])
    assert_equal "red", traffic_light.color
    assert_encrypted_attribute(traffic_light, :state, { "color" => "red" })
  end

  test "can configure a custom key provider on a per-record-class basis through the :key_provider option" do
    post = EncryptedPost.create!(title: "The Starfleet is here!", body: "take cover!")
    assert_encrypted_attribute(post, :body, "take cover!")
  end

  test "can configure a custom key on a per-record-class basis through the :key option" do
    author = EncryptedAuthorWithKey.create!(name: "Stephen King")
    assert_encrypted_attribute(author, :name, "Stephen King")
  end

  test "encrypts multiple attributes with different options at the same time" do
    post = EncryptedPost.create! \
      title: title = "The Starfleet is here!",
      body: body = "<p>the Starfleet is here, we are safe now!</p>"

    assert_encrypted_attribute(post, :title, title)
    assert_encrypted_attribute(post, :body, body)
  end

  test "encrypted_attributes returns the list of encrypted attributes in a model (each record class holds their own list)" do
    assert_equal Set.new([:title, :body]), EncryptedPost.encrypted_attributes
    assert_not_equal EncryptedAuthor.encrypted_attributes, EncryptedPost.encrypted_attributes
  end

  test "encrypts in a subclass doesn't add the attribute to its parent and siblings" do
    subclass = Class.new(EncryptedBook) do
      encrypts :logo
    end
    sibling = Class.new(EncryptedBook)

    assert_equal Set.new([:name, :logo]), subclass.encrypted_attributes
    assert_equal Set.new([:name]), EncryptedBook.encrypted_attributes
    assert_equal Set.new([:name]), sibling.encrypted_attributes
    assert_not sibling.new.encrypted_attribute?(:logo)
  end

  test "encrypts in a parent class reaches subclasses that already encrypt their own attributes" do
    parent = Class.new(Post) do
      def self.name = "EncryptedParentPost"
    end
    child = Class.new(parent) do
      def self.name = "EncryptedChildPost"
      encrypts :body
    end

    parent.encrypts :title

    assert_equal Set[:title], parent.encrypted_attributes
    assert_equal Set[:body, :title], child.encrypted_attributes
  end

  test "queries of a subclass with its own encrypted attributes are extended to what its parent encrypts afterwards" do
    ActiveRecord::Encryption.config.support_unencrypted_data = true
    parent = Class.new(ActiveRecord::Base) do
      self.table_name = "encrypted_books"
      def self.name = "Book"
    end
    child = Class.new(parent) { encrypts :format }

    parent.encrypts :name, deterministic: true

    ActiveRecord::Encryption.without_encryption { child.create!(name: "unencrypted") }
    assert child.exists?(name: "unencrypted")
  end

  test "deterministic_encrypted_attributes returns the list of deterministic encrypted attributes in a model (each record class holds their own list)" do
    assert_equal [:name], EncryptedBook.deterministic_encrypted_attributes
    assert_not_equal EncryptedPost.deterministic_encrypted_attributes, EncryptedBook.deterministic_encrypted_attributes
  end

  test "deterministic_encrypted_attributes is recomputed when encrypts is declared after it was read" do
    book_class = Class.new(ActiveRecord::Base) do
      self.table_name = "encrypted_books"
      def self.name = "Book"
      encrypts :name, deterministic: true
    end

    assert_equal [:name], book_class.deterministic_encrypted_attributes

    book_class.encrypts :format, deterministic: true
    assert_equal [:name, :format], book_class.deterministic_encrypted_attributes
  end

  test "deterministic_encrypted_attributes is recomputed in subclasses when encrypts is declared in the parent" do
    book_class = Class.new(ActiveRecord::Base) do
      self.table_name = "encrypted_books"
      def self.name = "Book"
      encrypts :name, deterministic: true
    end
    subclass = Class.new(book_class)

    assert_equal [:name], subclass.deterministic_encrypted_attributes

    book_class.encrypts :format, deterministic: true
    assert_equal [:name, :format], subclass.deterministic_encrypted_attributes
  end

  test "by default, encryption is not deterministic" do
    post_1 = EncryptedPost.create!(title: "the same title", body: "some body")
    post_2 = EncryptedPost.create!(title: "the same title", body: "some body")

    assert_not_equal post_1.ciphertext_for(:title), post_2.ciphertext_for(:title)
  end

  test "deterministic attributes can be searched with Active Record queries" do
    EncryptedBook.create!(name: "Dune")

    assert EncryptedBook.find_by(name: "Dune")
    assert_not EncryptedBook.find_by(name: "not Dune")

    assert_equal 1, EncryptedBook.where(name: "Dune").count
  end

  test "deterministic attributes can be ordered with in_order_of" do
    hyperion = EncryptedBook.create!(name: "Hyperion")
    solaris = EncryptedBook.create!(name: "Solaris")

    assert_equal [solaris, hyperion], EncryptedBook.in_order_of(:name, ["Solaris", "Hyperion"]).to_a
  end

  test "deterministic attributes can be created by passing deterministic: true" do
    book_1 = EncryptedBook.create!(name: "Dune")
    book_2 = EncryptedBook.create!(name: "Dune")

    assert_equal book_1.ciphertext_for(:name), book_2.ciphertext_for(:name)
  end

  test "deterministic ciphertexts remain constant" do
    # We need to make sure these don't change or existing apps will stop working
    ciphertext = "{\"p\":\"DIohhw==\",\"h\":{\"iv\":\"wEPaDcJP3VNIxaiz\",\"at\":\"X7+2xvvcu1k1if6Dy28Esw==\"}}"
    book = UnencryptedBook.create name: ciphertext

    book = EncryptedBook.find(book.id)
    assert_equal "Dune", book.name
  end

  test "encrypts the attributes of an unencrypted record that becomes an encrypted one" do
    book = UnencryptedBook.create!(name: "Dune").becomes(EncryptedBook)
    book.update!(name: "Children of Dune")

    assert_encrypted_attribute(book, :name, "Children of Dune")
  end

  test "encryption errors when saving records will raise the error and don't save anything" do
    assert_no_changes -> { BookThatWillFailToEncryptName.count } do
      assert_raises ActiveRecord::Encryption::Errors::Encryption do
        BookThatWillFailToEncryptName.create!(name: "Dune")
      end
    end
  end

  test "can work with pre-encryption nil values" do
    ActiveRecord::Encryption.config.support_unencrypted_data = true
    book = ActiveRecord::Encryption.without_encryption { EncryptedBook.create!(name: nil) }
    assert_nil book.name
  end

  test "can work with pre-encryption empty values" do
    ActiveRecord::Encryption.config.support_unencrypted_data = true
    book = ActiveRecord::Encryption.without_encryption { EncryptedBook.create!(name: "") }
    assert_equal "", book.name
  end

  test "can't modify encrypted attributes when frozen_encryption is true" do
    post = EncryptedPost.create!(title: "The Starfleet is here!", body: "take cover!")
    post.title = "Some new title"
    assert_predicate post, :valid?

    ActiveRecord::Encryption.with_encryption_context frozen_encryption: true do
      assert_not post.valid?
    end
  end

  test "can only save unencrypted attributes when frozen encryption is true" do
    book = encrypted_books(:awdr)

    ActiveRecord::Encryption.with_encryption_context frozen_encryption: true do
      book.update! updated_at: Time.now
    end

    ActiveRecord::Encryption.with_encryption_context frozen_encryption: true do
      assert_raises ActiveRecord::RecordInvalid do
        book.update! name: "Some new title"
      end
    end
  end

  test "won't change the encoding of strings" do
    author_name = "Jorge"
    encoding = author_name.encoding
    author = EncryptedAuthor.create!(name: author_name)
    assert_equal encoding, author.reload.name.encoding
  end

  test "by default, it's case sensitive" do
    EncryptedBook.create!(name: "Dune")
    assert EncryptedBook.find_by(name: "Dune")
    assert_not EncryptedBook.find_by(name: "dune")
  end

  test "when using downcase: true it ignores case since everything will be downcase" do
    EncryptedBookWithDowncaseName.create!(name: "Dune")
    assert EncryptedBookWithDowncaseName.find_by(name: "Dune")
    assert EncryptedBookWithDowncaseName.find_by(name: "dune")
    assert EncryptedBookWithDowncaseName.find_by(name: "DUNE")
  end

  test "when downcase: true it creates content downcased" do
    EncryptedBookWithDowncaseName.create!(name: "Dune")
    assert EncryptedBookWithDowncaseName.find_by_name("dune")
  end

  test "when ignore_case: true, it ignores case in queries but keep it when reading the attribute" do
    EncryptedBookThatIgnoresCase.create!(name: "Dune")
    book = EncryptedBookThatIgnoresCase.find_by_name("dune")
    assert book
    assert_equal "Dune", book.name
  end

  test "when ignore_case: true, it keeps both the attribute and the _original counterpart encrypted" do
    book = EncryptedBookThatIgnoresCase.create!(name: "Dune")
    assert_encrypted_attribute book, :name, "Dune"
    assert_encrypted_attribute book, :original_name, "Dune"
  end

  test "when ignore_case: true, it lets you update attributes normally" do
    book = EncryptedBookThatIgnoresCase.create!(name: "Dune")
    book.update!(name: "Dune II")
    assert_equal "Dune II", book.name
  end

  test "when ignore_case: true, it returns the stored value when the original is stale or missing" do
    book = EncryptedBookThatIgnoresCase.create!(name: "Dune")
    book.update_column(:name, "Foundation")
    assert_equal "foundation", book.reload.name

    book.update_column(:original_name, nil)
    assert_equal "foundation", book.reload.name
  end

  test "when ignore_case: true, it compares the original the same way the stored value is downcased" do
    book = EncryptedBookThatIgnoresCase.create!(name: "STRASSE")
    # Equal under Unicode case folding, but not when downcased.
    book.update_column(:name, "Straße")

    assert_equal "straße", book.reload.name
  end

  test "when ignore_case: true, it returns nil when the stored value is nil" do
    book = EncryptedBookThatIgnoresCase.create!(name: "Dune")
    book.update_column(:name, nil)

    assert_nil book.reload.name
  end

  test "when ignore_case: true, it keeps the original case of a normalized attribute" do
    normalized_class = Class.new(EncryptedBookThatIgnoresCase) do
      normalizes :name, with: ->(name) { name.strip }
    end

    book = normalized_class.create!(name: " Dune ")
    assert_equal " Dune ", book.name
    assert_equal " Dune ", book.reload.name

    book.update_column(:name, " Foundation ")
    assert_equal "foundation", book.reload.name
  end

  test "when ignore_case: true, it returns the actual value when not encrypted" do
    ActiveRecord::Encryption.config.support_unencrypted_data = true

    book = create_unencrypted_book_ignoring_case name: "Dune"
    assert_equal "Dune", book.name
  end

  test "when ignore_case: true, users can override accessors and call super" do
    overriding_class = Class.new(EncryptedBookThatIgnoresCase) do
      self.table_name = "books"

      def name
        "#{super}-overridden"
      end
    end

    overriding_class.create!(name: "Dune")
    book = overriding_class.find_by_name("dune")
    assert book
    assert_equal "Dune-overridden", book.reload.name
  end

  test "reading a not encrypted value will raise a Decryption error when :support_unencrypted_data is false" do
    ActiveRecord::Encryption.config.support_unencrypted_data = false

    book = ActiveRecord::Encryption.without_encryption do
      EncryptedBookThatIgnoresCase.create!(name: "dune")
    end

    assert_raises(ActiveRecord::Encryption::Errors::Decryption) do
      book.name
    end
  end

  test "reading a not encrypted value won't raise a Decryption error when :support_unencrypted_data is true" do
    ActiveRecord::Encryption.config.support_unencrypted_data = true

    author = ActiveRecord::Encryption.without_encryption do
      EncryptedAuthor.create!(name: "Stephen King")
    end

    assert_equal "Stephen King", author.name
  end

  # Only run for adapters that add a default string limit when not provided (MySQL, 255)
  if author_name_limit = EncryptedAuthor.columns_hash["name"].limit
    # No column limits in SQLite
    test "validate column sizes" do
      assert_predicate EncryptedAuthor.new(name: "jorge"), :valid?
      assert_not EncryptedAuthor.new(name: "a" * (author_name_limit + 1)).valid?
      author = EncryptedAuthor.create(name: "a" * (author_name_limit + 1))
      assert_not author.valid?
    end
  end

  test "track previous changes properly for encrypted attributes" do
    ActiveRecord::Encryption.config.support_unencrypted_data = true

    book = EncryptedBook.create!(name: "Dune")
    book.update!(created_at: 1.hour.ago)
    assert_not book.name_previously_changed?

    book.update!(name: "A new title!")
    assert_predicate book, :name_previously_changed?
  end

  test "forces UTF-8 encoding for deterministic attributes by default" do
    book = EncryptedBook.create!(name: "Dune".encode("ASCII-8BIT"))
    assert_equal Encoding::UTF_8, book.reload.name.encoding
  end

  test "forces encoding for deterministic attributes based on the configured option" do
    ActiveRecord::Encryption.config.forced_encoding_for_deterministic_encryption = Encoding::US_ASCII

    book = EncryptedBook.create!(name: "Dune".encode("ASCII-8BIT"))
    assert_equal Encoding::US_ASCII, book.reload.name.encoding
  end

  test "forced encoding for deterministic attributes will replace invalid characters" do
    book = EncryptedBook.create!(name: "Hello \x93\xfa".b)
    assert_equal "Hello ��", book.reload.name
  end

  test "forced encoding for deterministic attributes can be disabled" do
    ActiveRecord::Encryption.config.forced_encoding_for_deterministic_encryption = nil

    book = EncryptedBook.create!(name: "Dune".encode("US-ASCII"))
    assert_equal Encoding::US_ASCII, book.reload.name.encoding
  end

  test "support encrypted attributes defined on columns with default values" do
    book = EncryptedBook.create!
    assert_encrypted_attribute(book, :name, "<untitled>")
  end

  test "loading records with encrypted attributes defined on columns with default values" do
    skip unless supports_insert_on_duplicate_update?

    EncryptedBook.insert({ format: "ebook" })
    book = EncryptedBook.last
    assert_equal "<untitled>", book.name
  end

  test "can dump and load records that use encryption" do
    book = EncryptedBook.create!
    assert_equal book, Marshal.load(Marshal.dump(book))
  end

  test "supports decrypting data encrypted non deterministically with SHA1 when digest class is SHA256" do
    ActiveRecord::Encryption.configure \
      primary_key: "the primary key",
      deterministic_key: "the deterministic key",
      key_derivation_salt: "the salt",
      support_sha1_for_non_deterministic_encryption: true

    key_provider_sha1 = build_derived_key_provider_with OpenSSL::Digest::SHA1
    key_provider_sha256 = build_derived_key_provider_with OpenSSL::Digest::SHA256

    encrypted_post_class_sha_1 = Class.new(Post) do
      self.table_name = "posts"
      encrypts :title, key_provider: key_provider_sha1
    end
    encrypted_post_class_sha_1.create! title: "Post 1", body: "The post body", type: nil

    encrypted_post_class_sha_256 = Class.new(Post) do
      self.table_name = "posts"
      encrypts :title, key_provider: key_provider_sha256
    end

    assert_equal "Post 1", encrypted_post_class_sha_256.last.title
  end

  test "encryption schemes are resolved when used, not when declared" do
    OtherEncryptedPost = Class.new(Post) do
      self.table_name = "posts"
      encrypts :title
    end

    ActiveRecord::Encryption.configure \
      primary_key: "the primary key",
      deterministic_key: "the deterministic key",
      key_derivation_salt: "the salt",
      support_sha1_for_non_deterministic_encryption: true

    assert_predicate OtherEncryptedPost.type_for_attribute(:title).scheme.previous_schemes, :one?
  end

  test "binary data can be encrypted" do
    all_bytes = (0..255).map(&:chr).join
    assert_equal all_bytes, EncryptedBookWithBinary.create!(logo: all_bytes).logo
    assert_nil EncryptedBookWithBinary.create!(logo: nil).logo
    assert_equal "", EncryptedBookWithBinary.create!(logo: "").logo
  end

  test "binary data can be encrypted uncompressed" do
    low_bytes = (0..127).map(&:chr).join
    high_bytes = (128..255).map(&:chr).join
    assert_encrypted_attribute EncryptedBookWithBinary.create!(logo: low_bytes), :logo, low_bytes
    assert_encrypted_attribute EncryptedBookWithBinary.create!(logo: high_bytes), :logo, high_bytes
  end

  test "serialized binary data can be encrypted" do
    json_bytes = (32..127).map(&:chr)
    assert_encrypted_attribute EncryptedBookWithSerializedFirstBinary.create!(logo: json_bytes), :logo, json_bytes
    assert_encrypted_attribute EncryptedBookWithSerializedSecondBinary.create!(logo: json_bytes), :logo, json_bytes
  end

  test "can compress data with custom compressor" do
    name = "a" * 141
    assert EncryptedBookWithCustomCompressor.create!(name: name).name.start_with?("[compressed]")
  end

  test "type method returns cast type" do
    assert_equal :string, EncryptedBook.type_for_attribute(:name).type
    assert_equal :text, EncryptedPost.type_for_attribute(:body).type
  end

  test "encrypts normalized data" do
    assert_encrypted_attribute EncryptedBookNormalizedFirst.create!(name: "Book"), :name, "book"
    assert_encrypted_attribute EncryptedBookNormalizedSecond.create!(name: "Book"), :name, "book"
    assert_encrypted_attribute EncryptedBookNormalizedFirst.create!(logo: "Book"), :logo, "book"
    assert_encrypted_attribute EncryptedBookNormalizedSecond.create!(logo: "Book"), :logo, "book"
  end

  test "queries encrypted values normalized to nil" do
    klass = Class.new(EncryptedBook) do
      normalizes :name, with: ->(value) { value.presence }
    end
    unnamed = klass.create!(name: "")
    book = klass.create!(name: "Book")
    books = klass.where(id: [unnamed, book]).order(:id)

    assert_equal [unnamed, book], books.where(name: ["", "Book"]).to_a
    assert_equal [unnamed], books.where(name: [""]).to_a
  end

  test "queries values normalized to nil in an attribute encrypted twice" do
    klass = Class.new(ActiveRecord::Base) do
      self.table_name = "encrypted_books"
      normalizes :format, with: ->(value) { value.presence }
      encrypts :format, deterministic: true
      encrypts :format, deterministic: true
    end
    blank = klass.create!(format: "")
    book = klass.create!(format: "ebook")
    books = klass.where(id: [blank, book]).order(:id)

    assert_equal [blank], books.where(format: "").to_a
    assert_equal [blank, book], books.where(format: ["", "ebook"]).to_a
  end

  test "tuples of normalized encrypted values are encrypted when the query runs" do
    klass = Class.new(EncryptedBook) do
      normalizes :name, with: ->(value) { value.strip }
    end
    books = ["Dune", "Emma"].map { |name| klass.create!(name: name) }
    tuples = books.map { |book| [book.id, book.name] }

    one, all = ActiveRecord::Encryption.without_encryption do
      [klass.where([:id, :name] => tuples.first(1)), klass.where([:id, :name] => tuples)]
    end

    assert_equal books.first(1), one.to_a
    assert_equal books, all.order(:id).to_a
  end

  test "encrypts attribute data" do
    assert_encrypted_attribute EncryptedBookAttribute.create!(name: "2024-01-01"), :name, Date.new(2024, 1, 1)
  end

  test "enum predicate methods work on encrypted attributes" do
    [EncryptedBookWithEnumFirst, EncryptedBookWithEnumSecond].each do |klass|
      book = klass.new(format: :hardcover)
      assert_predicate book, :hardcover?
      assert_not_predicate book, :paperback?

      book.save!
      assert_encrypted_attribute book, :format, "hardcover"

      book.reload
      assert_predicate book, :hardcover?
      assert_not_predicate book, :paperback?

      book.paperback!
      assert_predicate book.reload, :paperback?
      assert_not_predicate book, :hardcover?

      assert_equal [book], klass.paperback.where(id: book.id).to_a
      assert_empty klass.hardcover.where(id: book.id)
    end
  end

  test "enum predicate methods work on encrypted binary attributes" do
    [EncryptedBookWithBinaryEnumSecond, EncryptedBookWithNonDeterministicBinaryEnumSecond].each do |klass|
      book = klass.create!(logo: :hardcover)
      assert_predicate book, :hardcover?
      assert_not_predicate book, :paperback?

      book = klass.find(book.id)
      assert_equal "hardcover", book.logo
      assert_predicate book, :hardcover?
      assert_not_predicate book, :paperback?
    end
  end

  test "enum predicates do not encrypt or decrypt" do
    [[EncryptedBookWithEnumFirst, :format], [EncryptedBookWithEnumSecond, :format],
      [EncryptedBookWithBinaryEnumSecond, :logo], [EncryptedBookWithNonDeterministicBinaryEnumSecond, :logo]].each do |klass, attribute|
      new_book = klass.new(attribute => :hardcover)
      book = klass.create!(attribute => :hardcover).reload
      assert_equal "hardcover", book.public_send(attribute)

      ActiveRecord::Encryption.encryptor.stub(:encrypt, ->(*) { flunk "enum predicates must not encrypt" }) do
        ActiveRecord::Encryption.encryptor.stub(:decrypt, ->(*) { flunk "enum predicates must not decrypt a decoded value" }) do
          [new_book, book, book].each do |record|
            assert_predicate record, :hardcover?
            assert_not_predicate record, :paperback?
          end
        end
      end

      book.paperback!
      assert_encrypted_attribute book, attribute, "paperback"
    end
  end

  test "inherited predicates use the encrypted attribute's current enum mapping" do
    [EncryptedBookWithEnumFirst, EncryptedBookWithEnumSecond].each do |parent|
      child = Class.new(parent) do
        enum :format, { soft: "paperback", hard: "hardcover" }
      end

      book = child.create!(format: :hard).reload
      assert_predicate book, :hard?
      assert_predicate book, :hardcover?
      assert_not_predicate book, :soft?
      assert_not_predicate book, :paperback?
    end
  end

  test "encrypted enum predicates distinguish false and nil mapping values" do
    klass = Class.new(ActiveRecord::Base) do
      self.table_name = "encrypted_books"
      attribute :format, :boolean
      enum :format, { enabled: true, disabled: false, unspecified: nil }
      encrypts :format
    end

    book = klass.create!(format: :disabled).reload
    assert_predicate book, :disabled?
    assert_not_predicate book, :enabled?
    assert_not_predicate book, :unspecified?

    book.unspecified!
    assert_predicate book.reload, :unspecified?
    assert_not_predicate book, :disabled?
  end

  test "invalid enum values raise on encrypted attributes" do
    [EncryptedBookWithEnumFirst, EncryptedBookWithEnumSecond].each do |klass|
      assert_raises(ArgumentError) { klass.new(format: "bad") }
    end
  end

  test "enum values round trip on encrypted attributes with a previous deterministic scheme" do
    klass = Class.new(ActiveRecord::Base) do
      self.table_name = "encrypted_books"
      encrypts :format, deterministic: true, previous: { deterministic: true, key: "old key" }
      enum :format, { paperback: "P", hardcover: "H" }
    end

    book = klass.create!(format: :hardcover)
    assert_equal "hardcover", book.reload.format
    assert_predicate book, :hardcover?
    assert_equal [book], klass.hardcover.where(id: book.id).to_a
  end

  test "encrypting an enum after defining subclasses updates their predicates" do
    parent = Class.new(ActiveRecord::Base) do
      self.table_name = "encrypted_books"
      enum :format, { paperback: "P", hardcover: "H" }
    end
    child = Class.new(parent) do
      enum :format, { soft: "P", hard: "H" }
    end
    parent.encrypts :format, deterministic: true

    book = child.create!(format: :hard).reload
    assert_predicate book, :hard?
    assert_predicate book, :hardcover?
    assert_not_predicate book, :soft?
    assert_not_predicate book, :paperback?
  end

  test "encrypting an inherited enum does not change predicates on its parent" do
    parent = Class.new(ActiveRecord::Base) do
      self.table_name = "encrypted_books"
      enum :format, { paperback: "P", hardcover: "H" }
    end
    child = Class.new(parent) do
      encrypts :format, deterministic: true
    end

    assert_predicate parent.new(format: :hardcover), :hardcover?
    book = child.create!(format: :hardcover).reload
    assert_predicate book, :hardcover?
    assert_not_predicate book, :paperback?
  end

  test "encrypted enum predicates work through normalization" do
    klass = Class.new(ActiveRecord::Base) do
      self.table_name = "encrypted_books"
      enum :format, { paperback: "P", hardcover: "H" }, prefix: true
      encrypts :format, deterministic: true
      normalizes :format, with: ->(value) { value.strip.downcase }
    end

    book = klass.create!(format: " HARDCOVER ").reload
    assert_predicate book, :format_hardcover?
    assert_not_predicate book, :format_paperback?
  end

  test "encrypted enum predicates resolve attribute aliases" do
    klass = Class.new(ActiveRecord::Base) do
      self.table_name = "encrypted_books"
      alias_attribute :book_format, :format
      encrypts :format, deterministic: true
      enum :book_format, { paperback: "P", hardcover: "H" }
    end

    book = klass.create!(book_format: :hardcover).reload
    assert_predicate book, :hardcover?
    assert_not_predicate book, :paperback?
  end

  test "encryption wraps the enum whichever is declared first" do
    [EncryptedBookWithEnumFirst, EncryptedBookWithEnumSecond].each do |klass|
      type = klass.type_for_attribute(:format)
      assert_instance_of ActiveRecord::Encryption::EncryptedAttributeType, type
      assert_instance_of ActiveRecord::Enum::EnumType, type.cast_type
    end
  end

  test "encryption wraps a type redeclared after encrypts" do
    klass = Class.new(ActiveRecord::Base) do
      self.table_name = "encrypted_books"
      encrypts :name
      attribute :name, :string
    end

    book = klass.create!(name: "Dune")
    assert_encrypted_attribute(book, :name, "Dune")
  end

  test "encrypting a redeclared attribute again replaces the encryption of the parent" do
    parent = Class.new(ActiveRecord::Base) do
      self.table_name = "encrypted_books"
      encrypts :name
    end
    child = Class.new(parent) do
      attribute :name, :string
      encrypts :name, deterministic: true
    end

    # EncryptedBook encrypts only once, with the scheme of the child.
    book = child.find(EncryptedBook.create!(name: "Dune").id)
    assert_equal "Dune", book.name
    assert_equal book, child.find_by(name: "Dune")

    book.update!(name: "Emma")
    assert_equal "Emma", EncryptedBook.find(book.id).name
    assert_not_predicate parent.type_for_attribute(:name), :deterministic?
  end

  test "encrypting a redeclared attribute again keeps the other decorations" do
    klass = Class.new(ActiveRecord::Base) do
      self.table_name = "encrypted_books"
      encrypts :name
      has_json :name, staff: true, beta: false
      attribute :name, :json
      encrypts :name, deterministic: true
    end

    book = klass.create!(name: { beta: true })
    assert_equal({ "beta" => true, "staff" => true }, JSON.parse(EncryptedBook.find(book.id).name))
  end

  test "encrypting an attribute again without redeclaring it encrypts with each scheme" do
    klass = Class.new(EncryptedBook) do
      encrypts :name
    end

    type = klass.type_for_attribute(:name)
    assert_not_predicate type, :deterministic?
    assert_predicate type.cast_type, :deterministic?
    assert_equal "Dune", klass.create!(name: "Dune").reload.name
  end

  test "encryption methods work when encrypts is declared before enum" do
    book = EncryptedBookWithEnumSecond.create!(format: :hardcover)
    assert book.encrypted_attribute?(:format)
    assert_equal [:format], EncryptedBookWithEnumSecond.deterministic_encrypted_attributes
    assert_equal [book], EncryptedBookWithEnumSecond.where(format: :hardcover).to_a

    book.decrypt
    assert_equal "hardcover", UnencryptedBook.find(book.id).format
  end

  test "encrypted predicates recognize encryption declared through an alias" do
    klass = Class.new(ActiveRecord::Base) do
      self.table_name = "encrypted_books"
      alias_attribute :book_format, :format
      encrypts :book_format
      enum :format, { paperback: "P", hardcover: "H" }
    end

    book = klass.create!(format: :hardcover).reload
    assert_predicate book, :hardcover?
    assert_not_predicate book, :paperback?
  end

  test "encrypted predicates apply a serialized attribute's coder" do
    klass = Class.new(ActiveRecord::Base) do
      self.table_name = "encrypted_books"
      enum :format, { "true" => "Y", "false" => "N" }, prefix: true
      encrypts :format
      serialize :format, coder: JSON
    end

    book = klass.create!(format: true).reload
    assert_equal true, book.format
    assert_predicate book, :format_true?
    assert_not_predicate book, :format_false?
  end

  test "encrypted enum predicate overrides can call super" do
    klass = Class.new(ActiveRecord::Base) do
      self.table_name = "encrypted_books"
      enum :format, { hard: "H", soft: "S" }
      encrypts :format

      def hard?
        super
      end
    end

    assert_predicate klass.new(format: :hard), :hard?
  end

  test "encrypting a child preserves inherited predicate overrides that call super" do
    parent = Class.new(ActiveRecord::Base) do
      self.table_name = "encrypted_books"
      enum :format, { hard: "H", soft: "S" }
      attr_reader :predicate_calls

      def hard?
        @predicate_calls = (@predicate_calls || 0) + 1
        super
      end
    end
    child = Class.new(parent) { encrypts :format }
    book = child.new(format: :hard)

    assert_predicate book, :hard?
    assert_equal 1, book.predicate_calls
    assert_predicate parent.new(format: :hard), :hard?
  end

  test "encrypted enum predicates preserve non finite float equality" do
    [true, false].each do |enum_first|
      klass = Class.new(ActiveRecord::Base) do
        self.table_name = "encrypted_books"
        attribute :format, :float
        enum :format, { positive: Float::INFINITY, negative: -Float::INFINITY } if enum_first
        encrypts :format
        enum :format, { positive: Float::INFINITY, negative: -Float::INFINITY } unless enum_first
      end
      book = klass.new(format: :positive)

      ActiveRecord::Encryption.encryptor.stub(:encrypt, ->(*) { flunk "enum predicates must not encrypt" }) do
        assert_predicate book, :positive?
        assert_not_predicate book, :negative?
      end

      book.save!
      assert_predicate book.reload, :positive?
      book.negative!
      assert_predicate book.reload, :negative?
    end
  end

  test "encrypted predicates normalize legacy attribute values" do
    klass = Class.new(ActiveRecord::Base) do
      self.table_name = "encrypted_books"
      enum :format, { "OPEN" => "O", "open" => "P" }, prefix: true
      encrypts :format
    end
    book = klass.create!(format: "OPEN")
    klass.normalizes :format, with: ->(value) { value.downcase }
    book = klass.find(book.id)

    assert_equal "OPEN", book.format
    assert_predicate book, :format_open?
    assert_not_predicate book, :format_OPEN?
  end

  test "encrypted predicates preserve normalization inside the enum type" do
    klass = Class.new(ActiveRecord::Base) do
      self.table_name = "encrypted_books"
      normalizes :format, with: ->(value) { value.downcase }
      enum :format, { upper: "H", lower: "h" }, prefix: true
      encrypts :format
    end
    book = klass.create!(format: :upper).reload

    assert_equal "lower", book.format
    assert_nothing_raised do
      assert_predicate book, :format_lower?
      assert_not_predicate book, :format_upper?
    end
  end

  test "unmapped encrypted integer values deserialize without serializing out of range values" do
    klass = Class.new(ActiveRecord::Base) do
      self.table_name = "encrypted_books"
      attribute :format, :integer
      encrypts :format
      enum :format, { paperback: 0, hardcover: 1 }
    end
    book = klass.create!(format: :paperback)
    ciphertext = ActiveRecord::Encryption.encryptor.encrypt((2**40).to_s)
    UnencryptedBook.where(id: book.id).update_all(format: ciphertext)

    book.reload
    assert_nil book.format
    assert_not_predicate book, :paperback?
    assert_not_predicate book, :hardcover?
  end

  private
    def build_derived_key_provider_with(hash_digest_class)
      ActiveRecord::Encryption.with_encryption_context(key_generator: ActiveRecord::Encryption::KeyGenerator.new(hash_digest_class: hash_digest_class)) do
        ActiveRecord::Encryption::DerivedSecretKeyProvider.new(ActiveRecord::Encryption.config.primary_key)
      end
    end

    class FailingKeyProvider
      def decryption_key(message) end

      def encryption_key
        raise ActiveRecord::Encryption::Errors::Encryption
      end
    end

    class BookThatWillFailToEncryptName < UnencryptedBook
      self.table_name = "encrypted_books"

      encrypts :name, key_provider: FailingKeyProvider.new
    end
end
