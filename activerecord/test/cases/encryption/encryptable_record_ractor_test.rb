# frozen_string_literal: true

require "cases/encryption/helper"
require "active_support/testing/ractors_assertions"

if RUBY_VERSION >= "4.0"
  class ActiveRecord::Encryption::EncryptableRecordRactorTest < ActiveRecord::EncryptionTestCase
    include ActiveSupport::Testing::RactorsAssertions
    include ActiveSupport::Testing::Isolation

    self.use_transactional_tests = false

    setup do
      ActiveSupport::Ractors.unshareable_proc_action = :raise
      # Since Ruby 4.1, a GC in a forked process copies most of the heap shared with the parent.
      GC.disable

      # Copies drop the callbacks that were already compiled, which can't be shared.
      ActiveRecord::Base.__callbacks = Ractor.make_shareable(ActiveRecord::Base.__callbacks.transform_values(&:dup))
      Ractor.make_shareable(ActiveRecord.query_transformers)
      Ractor.make_shareable(ActiveRecord.schema_ignored_tables)
      ActiveSupport::Notifications.notifier_subscriptions = ActiveSupport::Notifications::Fanout::Registry.new

      # Isolated tests run in parallel on the same database.
      @table = "encrypted_ractor_books_#{Process.pid}"
      without_ractor_proxy do
        ActiveRecord::Base.lease_connection.create_table(@table, force: true) do |t|
          t.string :name, default: "<untitled>", limit: 1024
          t.string :original_name
          t.text :format
          t.binary :logo
        end
        ActiveRecord::Base.connection_handler.clear_active_connections!
      end
    end

    teardown do
      ActiveRecord::ConnectionAdapters::RactorConnectionHandler::Proxy.checkin_all_connections
      without_ractor_proxy { ActiveRecord::Base.lease_connection.drop_table(@table, if_exists: true) }
      # The parent class restores the configuration, so give it one that isn't frozen.
      ActiveRecord::Encryption.instance_variable_set(:@config, ActiveRecord::Encryption.config.dup)
      ActiveRecord::Encryption.reset_default_context
      ActiveRecord::Base.connection_handler.clear_active_connections!
    end

    test "queries, reads and writes" do
      model = book_class { encrypts :name, deterministic: true; encrypts :format }
      model.create!(name: "first", format: "pdf" * 100)

      result = on_shareable(model) do |m|
        found = m.find_by(name: "first")
        found.update!(name: "third")
        m.create!(name: "second", format: "epub")
        [m.where(name: "first").count, found.reload.name, found.format, m.last.format, found.ciphertext_for(:name)]
      end

      assert_equal [0, "third", "pdf" * 100, "epub"], result.first(4)
      assert_match(/\A{"p":/, result.last)
      assert_equal ["third", "second"], model.order(:id).map(&:name)
    end

    test "ignore_case" do
      model = book_class { encrypts :name, deterministic: true, ignore_case: true }

      assert_equal ["Dune", "Dune"], on_shareable(model) { |m| m.create!(name: "Dune"); [m.find_by(name: "dUNE").name, m.first.original_name] }
    end

    test "queries extended to unencrypted data" do
      ActiveRecord::Encryption.config.support_unencrypted_data = true
      model = book_class { encrypts :name, deterministic: true }
      # Give the connection back, since an in-memory database is only visible from the connection that created it.
      model.with_connection { |connection| connection.execute("INSERT INTO #{@table} (name) VALUES ('plain')") }

      result = on_shareable(model) do |m|
        m.create!(name: "encrypted")
        [m.where(name: "plain").count, m.find_by(name: "plain").name, m.exists?(name: "plain"),
          m.where(name: ["plain", "encrypted"]).count, m.where(name: "new").first_or_create!.name]
      end
      assert_equal [1, "plain", true, 2, "new"], result
    end

    test "previous schemes" do
      old_provider = ActiveRecord::Encryption::DerivedSecretKeyProvider.new("old global")
      ActiveRecord::Encryption.config.previous = [{ key_provider: old_provider }]
      book_class { encrypts :format, key: "old local" }.create!(format: "local")
      book_class { encrypts :format, key_provider: old_provider }.create!(format: "global")
      model = book_class { encrypts :format, previous: { key: "old local" } }

      assert_equal ["local", "global"], on_shareable(model) { |m| m.order(:id).map(&:format) }
    end

    {
      "a key" => -> { { key: "my key" } },
      "no compression" => -> { { compress: false } },
      "envelope encryption" => -> { { key_provider: ActiveRecord::Encryption::EnvelopeEncryptionKeyProvider.new } },
      "an encryptor" => -> { { encryptor: ActiveRecord::Encryption::NullEncryptor.new } }
    }.each do |name, options|
      test "encrypts with #{name}" do
        model = book_class { encrypts :format, **options.call }
        text = "a" * 500

        assert_equal text, on_shareable(model) { |m| m.create!(format: "a" * 500); m.last.format }
        assert_equal text, model.last.format
      end
    end

    test "defaults and serialized attributes, whose types aren't shared" do
      model = book_class do
        attribute :format, default: -> { "dynamic" }
        encrypts :format, :name
        serialize :logo, coder: JSON
        encrypts :logo
      end

      result = on_shareable(model) { |m| book = m.find(m.create!(logo: { "a" => 1 }).id); [book.format, book.name, book.logo] }
      assert_equal ["dynamic", "<untitled>", { "a" => 1 }], result
    end

    test "queries by an attribute serialized before and after encrypts" do
      model = book_class do
        serialize :format, coder: JSON
        encrypts :format, deterministic: true
        serialize :format, coder: JSON
      end
      model.create!(format: { "a" => 1 })

      assert_equal 1, on_shareable(model) { |m| m.where(format: { "a" => 1 }).count }
    end

    test "encrypt and decrypt" do
      ActiveRecord::Encryption.config.support_unencrypted_data = true
      model = book_class { encrypts :name, deterministic: true }
      model.create!(name: "text")

      result = on_shareable(model) do |m|
        book = m.first
        book.decrypt
        after_decrypt = book.reload.encrypted_attribute?(:name)
        book.encrypt
        [after_decrypt, book.reload.encrypted_attribute?(:name)]
      end
      assert_equal [false, true], result
      assert_equal "text", model.first.name
    end

    test "types and their keys are built once and shared" do
      model = book_class { encrypts :name, deterministic: true }
      model.load_schema

      assert_same model.type_for_attribute(:name), on_shareable(model) { |m| m.type_for_attribute(:name) }
    end

    test "a subclass and its parent" do
      parent = book_class { encrypts :name, deterministic: true }
      child = Class.new(parent) { encrypts :format }

      result = on_shareable(parent, child) do |parent, child|
        child.create!(name: "a", format: "b")
        [child.find_by(name: "a").format, parent.encrypted_attributes, child.encrypted_attributes, child.deterministic_encrypted_attributes]
      end
      assert_equal ["b", Set[:name], Set[:name, :format], [:name]], result
    end

    private
      def book_class(&block)
        table = @table
        Class.new(ActiveRecord::Base) do
          self.table_name = table
          self.inheritance_column = nil
          def self.name = "Book"
          instance_eval(&block)
        end
      end

      # Prepares what an application does when it boots, then runs the block on another Ractor.
      def on_shareable(*models, &block)
        models.each(&:define_attribute_methods)
        ActiveRecord::Encryption.make_shareable!
        on_ractor(*models, &block)
      end
  end
end
