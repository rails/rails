# frozen_string_literal: true

require_relative "abstract_unit"
require "active_support/encrypted_configuration"

class EncryptedConfigurationTest < ActiveSupport::TestCase
  setup do
    @original_env_rails_master_key = ENV["RAILS_MASTER_KEY"]
    ENV["RAILS_MASTER_KEY"] = nil

    @tmpdir = Dir.mktmpdir("config-")
    @credentials_config_path = File.join(@tmpdir, "credentials.yml.enc")

    @credentials_key_path = File.join(@tmpdir, "master.key")
    File.write(@credentials_key_path, ActiveSupport::EncryptedConfiguration.generate_key)

    @credentials = new_credentials
  end

  teardown do
    FileUtils.rm_rf @tmpdir

    ENV["RAILS_MASTER_KEY"] = @original_env_rails_master_key
  end

  test "reading configuration by env key" do
    FileUtils.rm_rf @credentials_key_path

    ENV["RAILS_MASTER_KEY"] = ActiveSupport::EncryptedConfiguration.generate_key
    @credentials.write({ something: { good: true, bad: false } }.to_yaml)

    assert @credentials[:something][:good]
    assert_not @credentials.dig(:something, :bad)
    assert_nil @credentials.fetch(:nothing, nil)
  end

  test "reading configuration by key file" do
    @credentials.write({ something: { good: true, bad: false, nested: { foo: "bar" } } }.to_yaml)

    assert @credentials.something[:good]
    assert_not @credentials.something[:bad]
    assert @credentials.something.good
    assert_not @credentials.something.bad
    assert_equal "bar", @credentials.dig(:something, :nested, :foo)
    assert_equal "bar", @credentials.something.nested.foo
    assert_equal [:something], @credentials.keys
    assert_equal [:good, :bad, :nested], @credentials.something.keys
    assert_equal ({ good: true, bad: false, nested: { foo: "bar" } }), @credentials.something
  end

  test "reading comment-only configuration" do
    @credentials.write("# comment")

    assert_equal({}, @credentials.config)
  end

  test "writing with element assignment and reading with element reference" do
    @credentials[:foo] = 42
    assert_equal 42, @credentials[:foo]
  end

  test "writing with dynamic accessor and reading with element reference" do
    @credentials.foo = 42
    assert_equal 42, @credentials[:foo]
  end

  test "change configuration by key file" do
    @credentials.write({ something: { good: true } }.to_yaml)
    @credentials.change do |config_file|
      config = YAML.load(config_file.read)
      config_file.write config.merge(new: "things").to_yaml
    end

    assert @credentials.something[:good]
    assert_equal "things", @credentials[:new]
  end

  test "raises helpful error when loading invalid content" do
    @credentials.write("key: value\nbad")

    assert_raise(ActiveSupport::EncryptedConfiguration::InvalidContentError) do
      @credentials.config
    end
  end

  test "raises helpful error when validating invalid content" do
    @credentials.write("key: value\nbad")

    assert_raise(ActiveSupport::EncryptedConfiguration::InvalidContentError) do
      @credentials.validate!
    end
  end

  test "raises helpful error when loading invalid content with unsupported keys" do
    @credentials.write("42: value")

    assert_raise(ActiveSupport::EncryptedConfiguration::InvalidKeyError, match: /Key '42' is invalid, it must respond to '#to_sym' from configuration in '#{@credentials_config_path}'./) do
      @credentials.config
    end

    @credentials.write("42.0: value")
    assert_raise(ActiveSupport::EncryptedConfiguration::InvalidKeyError, match: /Key '42.0' is invalid, it must respond to '#to_sym' from configuration in '#{@credentials_config_path}'./) do
      @credentials.config
    end

    @credentials.write("Off: value")
    assert_raise(ActiveSupport::EncryptedConfiguration::InvalidKeyError, match: /Key 'false' is invalid, it must respond to '#to_sym' from configuration in '#{@credentials_config_path}'./) do
      @credentials.config
    end
  end

  test "raises helpful error when validating invalid content with unsupported keys" do
    @credentials.write("42: value")

    assert_raise(ActiveSupport::EncryptedConfiguration::InvalidKeyError, match: /Key '42' is invalid, it must respond to '#to_sym' from configuration in '#{@credentials_config_path}'./) do
      @credentials.validate!
    end

    @credentials.write("42.0: value")
    assert_raise(ActiveSupport::EncryptedConfiguration::InvalidKeyError, match: /Key '42.0' is invalid, it must respond to '#to_sym' from configuration in '#{@credentials_config_path}'./) do
      @credentials.validate!
    end

    @credentials.write("Off: value")
    assert_raise(ActiveSupport::EncryptedConfiguration::InvalidKeyError, match: /Key 'false' is invalid, it must respond to '#to_sym' from configuration in '#{@credentials_config_path}'./) do
      @credentials.validate!
    end
  end

  test "raises InvalidKeyLengthError when the key has the wrong length" do
    @credentials.write({ something: { good: true } }.to_yaml)
    File.write(@credentials_key_path, File.read(@credentials_key_path).chop)

    assert_raise(ActiveSupport::EncryptedFile::InvalidKeyLengthError) { new_credentials.config }
  end

  test "decryption error names the key source the encryptor was built with" do
    @credentials.write({ something: { good: true } }.to_yaml)
    original_key = File.read(@credentials_key_path)
    File.write(@credentials_key_path, ActiveSupport::EncryptedConfiguration.generate_key)
    credentials = new_credentials

    assert_raise(ActiveSupport::EncryptedConfiguration::DecryptionError, match: "Couldn't decrypt #{@credentials_config_path} with #{@credentials_key_path}. Perhaps you passed the wrong key?") { credentials.config }

    ENV["RAILS_MASTER_KEY"] = ActiveSupport::EncryptedConfiguration.generate_key
    assert_raise(ActiveSupport::EncryptedConfiguration::DecryptionError, match: "with #{@credentials_key_path}.") { credentials.config }

    File.write(@credentials_key_path, original_key)
    assert_raise(ActiveSupport::EncryptedConfiguration::DecryptionError, match: "Couldn't decrypt #{@credentials_config_path} with ENV['RAILS_MASTER_KEY']. Perhaps you passed the wrong key?") { new_credentials.config }
  end

  test "decryption error omits an unknown key source" do
    error = ActiveSupport::EncryptedConfiguration::DecryptionError.new(@credentials_config_path)
    assert_equal "Couldn't decrypt #{@credentials_config_path}. Perhaps you passed the wrong key?", error.message
  end

  test "key_source remains available as a dynamic accessor" do
    @credentials.write({ key_source: "custom" }.to_yaml)

    assert_equal "custom", new_credentials.method(:key_source).call
  end

  test "raises key error when accessing config via bang method" do
    assert_raise(KeyError) { @credentials.something! }
  end

  test "inspect does not show unencrypted attributes but shows keys" do
    secret = "something secret"
    @credentials.write({ secret: secret }.to_yaml)
    @credentials.config

    assert_no_match(/#{secret}/, @credentials.inspect)
    assert_match(/keys=\[:secret\]/, @credentials.inspect)
    assert_match(/\A#<ActiveSupport::EncryptedConfiguration:0x[0-9a-f]+ keys=\[.*\]>\z/, @credentials.inspect)
  end

  test "require key" do
    @credentials.write({ one: "1" }.to_yaml)
    assert_equal "1", @credentials.require(:one)
  end

  test "require multiword key" do
    @credentials.write({ one_more: "1" }.to_yaml)
    assert_equal "1", @credentials.require(:one_more)
  end

  test "require missing key raises key error" do
    assert_raise(KeyError, match: "Missing key: [:gone]") do
      @credentials.require(:gone)
    end
  end

  test "require false key does not raise key error" do
    @credentials.write({ one: false }.to_yaml)
    assert_false @credentials.require(:one)
  end

  test "require missing multiword key raises key error" do
    assert_raise(KeyError, match: "Missing key: [:gone, :missing]") do
      @credentials.require(:gone, :missing)
    end
  end

  test "optional missing key returns nil" do
    assert_nil @credentials.option(:two_is_not_here)
  end

  test "optional missing multiword key returns nil" do
    assert_nil @credentials.option(:two_is_not_here, :nor_here)
  end

  test "optional missing key with default value returns default" do
    assert_equal "there", @credentials.option(:two_is_not_here, default: "there")
  end

  test "optional missing key with default block returns default" do
    assert_equal "there", @credentials.option(:two_is_not_here, default: -> { "there" })
  end

  test "optional false key with default block can return false without triggering default" do
    @credentials.write({ bool: false }.to_yaml)
    called = false
    assert_false @credentials.option(:bool, default: -> { called = true; "there" })
    assert_false called
  end

  test "optional missing key with default block returning false returns false" do
    assert_false @credentials.option(:missing, default: -> { false })
  end

  test "optional missing key with default block returning nil returns nil" do
    assert_nil @credentials.option(:missing, default: -> { nil })
  end

  private
    def new_credentials
      ActiveSupport::EncryptedConfiguration.new(
        config_path: @credentials_config_path, key_path: @credentials_key_path,
        env_key: "RAILS_MASTER_KEY", raise_if_missing_key: true
      )
    end
end
