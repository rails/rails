# frozen_string_literal: true

require "cases/encryption/helper"
require "models/book_encrypted"

class ActiveRecord::Encryption::ExtendedDeterministicQueriesTest < ActiveRecord::EncryptionTestCase
  setup do
    ActiveRecord::Encryption.config.support_unencrypted_data = true
  end

  test "Finds records when data is unencrypted" do
    UnencryptedBook.create!(name: "Dune")
    assert EncryptedBook.find_by(name: "Dune") # core
    assert EncryptedBook.where("id > 0").find_by(name: "Dune") # relation
  end

  test "Finds records when data is encrypted" do
    EncryptedBook.create!(name: "Dune")
    assert EncryptedBook.find_by(name: "Dune") # core
    assert EncryptedBook.where("id > 0").find_by(name: "Dune") # relation
  end

  test "Works well with downcased attributes" do
    EncryptedBookWithDowncaseName.create! name: "Dune"
    assert EncryptedBookWithDowncaseName.find_by(name: "DUNE")
  end

  test "Works well with string attribute names" do
    UnencryptedBook.create! "name" => "Dune"
    assert EncryptedBook.find_by("name" => "Dune")
  end

  test "find_or_create_by works" do
    EncryptedBook.find_or_create_by!(name: "Dune")
    assert EncryptedBook.find_by(name: "Dune")

    EncryptedBook.find_or_create_by!(name: "Dune")
    assert EncryptedBook.find_by(name: "Dune")
  end

  test "does not mutate arguments" do
    props = { name: "Dune" }

    assert_equal "Dune", EncryptedBook.find_or_initialize_by(props).name
    assert_equal "Dune", props[:name]
  end

  test "where(...).first_or_create works" do
    EncryptedBook.where(name: "Dune").first_or_create
    assert EncryptedBook.exists?(name: "Dune")
  end

  test "exists?(...) works" do
    EncryptedBook.create! name: "Dune"
    assert EncryptedBook.exists?(name: "Dune")
  end

  test "Finds records by a serialized attribute" do
    klass = Class.new(ActiveRecord::Base) do
      self.table_name = "encrypted_books"
      encrypts :format, deterministic: true
      serialize :format, coder: YAML
    end

    book = klass.create!(format: "audiobook")
    assert_equal book, klass.find_by(format: "audiobook") # core
    assert_equal book, klass.where("id > 0").find_by(format: "audiobook") # relation
  end

  test "If support_unencrypted_data is opted out at the attribute level, cannot find unencrypted data" do
    UnencryptedBook.create! name: "Dune"
    assert_nil EncryptedBookWithUnencryptedDataOptedOut.find_by(name: "Dune") # core
    assert_nil EncryptedBookWithUnencryptedDataOptedOut.where("id > 0").find_by(name: "Dune") # relation
  end

  test "If support_unencrypted_data is opted out at the attribute level, can find encrypted data" do
    EncryptedBook.create! name: "Dune"
    assert EncryptedBookWithUnencryptedDataOptedOut.find_by(name: "Dune") # core
    assert EncryptedBookWithUnencryptedDataOptedOut.where("id > 0").find_by(name: "Dune") # relation
  end

  test "If support_unencrypted_data is opted in at the attribute level, can find unencrypted data" do
    UnencryptedBook.create! name: "Dune"
    assert EncryptedBookWithUnencryptedDataOptedIn.find_by(name: "Dune") # core
    assert EncryptedBookWithUnencryptedDataOptedIn.where("id > 0").find_by(name: "Dune") # relation
  end

  test "If support_unencrypted_data is opted in at the attribute level, can find encrypted data" do
    EncryptedBook.create! name: "Dune"
    assert EncryptedBookWithUnencryptedDataOptedIn.find_by(name: "Dune") # core
    assert EncryptedBookWithUnencryptedDataOptedIn.where("id > 0").find_by(name: "Dune") # relation
  end

  test "if support_unencrypted_data config is disabled, but support_unencrypted_data is opted in at an attribute level, can find unencrypted data" do
    ActiveRecord::Encryption.config.with(support_unencrypted_data: false) do
      UnencryptedBook.create! name: "Dune"
      assert EncryptedBookWithUnencryptedDataOptedIn.find_by(name: "Dune") # core
      assert EncryptedBookWithUnencryptedDataOptedIn.where("id > 0").find_by(name: "Dune") # relation
    end
  end

  test "if support_unencrypted_data config is disabled, but support_unencrypted_data is opted in at an attribute level, can find encrypted data" do
    ActiveRecord::Encryption.config.with(support_unencrypted_data: false) do
      EncryptedBook.create! name: "Dune"
      assert EncryptedBookWithUnencryptedDataOptedIn.find_by(name: "Dune") # core
      assert EncryptedBookWithUnencryptedDataOptedIn.where("id > 0").find_by(name: "Dune") # relation
    end
  end

  test "Finds unencrypted records when normalizes is declared before encrypts" do
    UnencryptedBook.create!(name: "dune")
    assert EncryptedBookWithNormalizedName.find_by(name: "DUNE") # core
    assert EncryptedBookWithNormalizedName.where("id > 0").find_by(name: "DUNE") # relation
  end

  test "Finds unencrypted records when normalizes is declared after encrypts" do
    UnencryptedBook.create!(name: "dune")
    assert EncryptedBookWithNormalizedNameReversed.find_by(name: "DUNE") # core
    assert EncryptedBookWithNormalizedNameReversed.where("id > 0").find_by(name: "DUNE") # relation
  end

  test "Finds encrypted records with normalizes and encrypts" do
    EncryptedBookWithNormalizedName.create!(name: "DUNE")
    assert EncryptedBookWithNormalizedName.find_by(name: "dune") # core
    assert EncryptedBookWithNormalizedName.where("id > 0").find_by(name: "dune") # relation
  end

  test "exists? works with normalizes and encrypts" do
    EncryptedBookWithNormalizedName.create!(name: "DUNE")
    assert EncryptedBookWithNormalizedName.exists?(name: "Dune")
  end

  test "find_or_create_by works with normalizes and encrypts" do
    EncryptedBookWithNormalizedName.find_or_create_by!(name: "DUNE")
    assert EncryptedBookWithNormalizedName.find_by(name: "dune")

    EncryptedBookWithNormalizedName.find_or_create_by!(name: "Dune")
    assert_equal 1, EncryptedBookWithNormalizedName.where(name: "dune").count
  end
end
