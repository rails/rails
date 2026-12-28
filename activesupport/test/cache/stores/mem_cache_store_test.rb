# frozen_string_literal: true

require_relative "../../abstract_unit"
require "active_support/cache"
require_relative "../behaviors"
require "dalli"

class MemCacheStoreTest < ActiveSupport::TestCase
  # Emulates a latency on Dalli's back-end for the key latency to facilitate
  # connection pool testing.
  class SlowDalliClient < Dalli::Client
    def get(key, options = {})
      if /latency/.match?(key)
        sleep 3
        super
      else
        super
      end
    end
  end

  if Dalli::VERSION >= "5."
    DALLI_PROTOCOL = Dalli::Protocol::Meta
    DALLI_PROTOCOL_NAME = :Meta
  else
    DALLI_PROTOCOL = Dalli::Protocol::Binary
    DALLI_PROTOCOL_NAME = :Binary
  end

  class UnavailableDalliServer < DALLI_PROTOCOL
    def alive? # before https://github.com/petergoldstein/dalli/pull/863
      false
    end

    def ensure_connected! # after https://github.com/petergoldstein/dalli/pull/863
      false
    end
  end

  if ENV["BUILDKITE"]
    MEMCACHE_UP = true
  else
    begin
      servers = ENV["MEMCACHE_SERVERS"] || "localhost:11211"
      ss = Dalli::Client.new(servers, serializer: Marshal).stats
      raise Dalli::DalliError unless ss[servers] || ss[servers + ":11211"]

      MEMCACHE_UP = true
    rescue Dalli::DalliError
      $stderr.puts "Skipping memcached tests. Start memcached and try again."
      MEMCACHE_UP = false
    end
  end

  def lookup_store(*addresses, **options)
    cache = ActiveSupport::Cache.lookup_store(:mem_cache_store, *addresses, { namespace: @namespace, pool: false, socket_timeout: 60 }.merge(options))
    (@_stores ||= []) << cache
    cache
  end

  parallelize(workers: 1)

  def setup
    skip "memcache server is not up" unless MEMCACHE_UP

    @namespace = "test-#{Random.rand(16**32).to_s(16)}"
    @cache = lookup_store(expires_in: 60)
    @peek = lookup_store
    @cache.logger = ActiveSupport::Logger.new(File::NULL)
  end

  def teardown
    @cache.clear
  end

  def after_teardown
    return unless defined?(@_stores) # because skipped test

    stores, @_stores = @_stores, []
    stores.each do |store|
      # Eagerly closing Dalli connection avoid file descriptor exhaustion.
      # Otherwise the test suite is flaky when ran repeatedly
      data = store.instance_variable_get(:@data)
      if data.is_a?(ActiveSupport::ConnectionPool)
        data.shutdown(&:close)
      else
        data.close
      end
    end
  end

  include CacheStoreBehavior
  include CacheStoreVersionBehavior
  include CacheStoreCoderBehavior
  include CacheStoreCompressionBehavior
  include CacheStoreSerializerBehavior
  include CacheStoreFormatVersionBehavior
  include LocalCacheBehavior
  include CacheIncrementDecrementBehavior
  include CacheInstrumentationBehavior
  include CacheLoggingBehavior
  include EncodedKeyCacheBehavior
  include ConnectionPoolBehavior
  include FailureSafetyBehavior
  include CacheStoreDeadlineBehavior

  test "validate pool arguments" do
    assert_raises TypeError do
      ActiveSupport::Cache::MemCacheStore.new(pool: { size: [] })
    end

    assert_raises TypeError do
      ActiveSupport::Cache::MemCacheStore.new(pool: { timeout: [] })
    end

    ActiveSupport::Cache::MemCacheStore.new(pool: { size: "12", timeout: "1.5" })
  end

  test "#stats raises if the deadline is exceeded while waiting for a connection" do
    cache = lookup_store(pool: { size: 1, timeout: 5 })
    checked_out = Queue.new
    release = Queue.new
    holder = Thread.new do
      cache.instance_variable_get(:@data).with do
        checked_out << true
        release.pop
      end
    end
    checked_out.pop

    executor = Class.new(ActiveSupport::Executor).set_temporary_name("MemCacheStoreTest##{name}")
    ActiveSupport.with(executor: executor) do
      executor.wrap(timeout: 0.1) do
        assert_raises(ActiveSupport::Deadline::Exceeded) { cache.stats }
      end
    end
  ensure
    release << true
    holder&.join
  end

  test "a Dalli error past the deadline raises rather than letting fetch run its block" do
    cache = lookup_store
    cache.instance_variable_get(:@data).define_singleton_method(:with) do |*, **|
      ActiveSupport.deadline.close
      raise Dalli::NetworkError, "timed out"
    end

    executor = Class.new(ActiveSupport::Executor).set_temporary_name("MemCacheStoreTest##{name}")
    ActiveSupport.with(executor: executor) do
      executor.wrap(timeout: 10) do
        assert_raises(ActiveSupport::Deadline::Exceeded) do
          cache.fetch("key") { flunk "fetch ran its block" }
        end
      end
    end
  end

  test "instantiating the store doesn't connect to Memcache" do
    ActiveSupport::Cache::MemCacheStore.new("memcached://localhost:1")
  end

  # Overrides test from LocalCacheBehavior in order to stub out the cache clear
  # and replace it with a delete.
  def test_clear_also_clears_local_cache
    key = SecureRandom.uuid
    cache = lookup_store(raw: true)
    stub_called = false

    client(cache).stub(:flush_all, -> { stub_called = true; client.delete("#{@namespace}:#{key}") }) do
      cache.with_local_cache do
        cache.write(key, SecureRandom.alphanumeric)
        cache.clear
        assert_nil cache.read(key)
      end
      assert_nil cache.read(key)
    end
    assert stub_called
  end

  def test_short_key_normalization
    short_key = "a" * 250
    assert_equal short_key, @cache.send(:normalize_key, short_key, { namespace: nil })
  end

  def test_long_key_normalization
    long_key = "b" * 251
    normalized_key = @cache.send(:normalize_key, long_key, { namespace: nil })
    assert_equal 250, normalized_key.size
    assert_match(/^b+:hash:/, normalized_key)
  end

  def test_namespaced_key_normalization
    short_key = "a" * 250
    normalized_key = @cache.send(:normalize_key, short_key, { namespace: "ns" })
    assert_equal 250, normalized_key.size
    assert_match(/^ns:a+:hash:/, normalized_key)
  end

  def test_multibyte_string_key_normalization
    multibyte_key = "c" * 100 + ["01F60F".to_i(16)].pack("U*") + "c" * 149
    assert_equal 250, multibyte_key.size
    assert_equal 253, multibyte_key.bytes.size
    normalized_key = @cache.send(:normalize_key, multibyte_key, { namespace: nil })
    assert_equal 250, normalized_key.bytes.size
    assert_match(/^c{100}%F0%9F%98%8Fc+:hash:[[:print:]]+$/, normalized_key)
  end

  def test_whole_key_digest_on_normalization
    key_one = "d" * 1000 + "a"
    key_two = "d" * 1000 + "b"
    normalized_one = @cache.send(:normalize_key, key_one, { namespace: nil })
    normalized_two = @cache.send(:normalize_key, key_two, { namespace: nil })

    assert_equal 250, normalized_one.bytes.size
    assert_equal 250, normalized_two.bytes.size
    assert_not_equal normalized_one, normalized_two
  end

  def test_raw_values
    cache = lookup_store(raw: true)
    cache.write("foo", 2)
    assert_equal "2", cache.read("foo")
  end

  def test_raw_read_entry_compression
    cache = lookup_store(raw: true)
    cache.write("foo", 2)

    assert_not_called_on_instance_of ActiveSupport::Cache::Entry, :compressed do
      cache.read("foo")
    end
  end

  def test_raw_values_with_marshal
    cache = lookup_store(raw: true)
    cache.write("foo", Marshal.dump([]))
    assert_equal Marshal.dump([]), cache.read("foo")
  end

  def test_local_cache_raw_values
    cache = lookup_store(raw: true)
    cache.with_local_cache do
      cache.write("foo", 2)
      assert_equal "2", cache.read("foo")
    end
  end

  def test_increment_unset_key
    assert_equal 1, @cache.increment("foo")
    assert_equal "1", @cache.read("foo", raw: true)
  end

  def test_write_expires_at
    cache = lookup_store(raw: true, namespace: nil)

    Time.stub(:now, Time.now) do
      assert_called_with client(cache), :set, ["key_with_expires_at", "bar", 30 * 60], namespace: nil, pool: false, raw: true, compress_threshold: 1024, expires_in: 1800.0, socket_timeout: 60 do
        cache.write("key_with_expires_at", "bar", expires_at: 30.minutes.from_now)
      end
    end
  end

  def test_write_with_unless_exist
    assert_true @cache.write("foo", 1)
    assert_false @cache.write("foo", 1, unless_exist: true)
  end

  def test_increment_expires_in
    cache = lookup_store(raw: true, namespace: nil)
    assert_called_with client(cache), :incr, [ "foo", 1, 60, 1 ] do
      cache.increment("foo", 1, expires_in: 60)
    end
  end

  def test_decrement_unset_key
    assert_equal 0, @cache.decrement("foo")
    assert_equal "0", @cache.read("foo", raw: true)
  end

  def test_decrement_expires_in
    cache = lookup_store(raw: true, namespace: nil)
    assert_called_with client(cache), :decr, [ "foo", 1, 60, 0 ] do
      cache.decrement("foo", 1, expires_in: 60)
    end
  end

  if Dalli::Client.method_defined?(:incr_multi)
    def test_increment_multi_calls_incr_multi_once
      cache = lookup_store(raw: true, namespace: nil)
      counters = { "foo" => 1, "bar" => 3 }

      assert_called_with client(cache), :incr_multi, [counters, 60, counters], returns: {} do
        cache.increment_multi(counters, expires_in: 60)
      end
    end

    def test_decrement_multi_calls_decr_multi_once
      cache = lookup_store(raw: true, namespace: nil)

      assert_called_with client(cache), :decr_multi, [{ "foo" => 1, "bar" => 3 }, 60, 0], returns: {} do
        cache.decrement_multi({ "foo" => 1, "bar" => 3 }, expires_in: 60)
      end
    end

    def test_increment_multi_with_a_non_numeric_counter
      @cache.write("bad", "not a number", raw: true)

      assert_equal({ "bad" => nil, "good" => 1, "other" => 2 }, @cache.increment_multi("bad" => 1, "good" => 1, "other" => 2))
    end
  end

  def test_dalli_cache_nils
    cache = lookup_store(cache_nils: false)
    cache.fetch("nil_foo") { nil }
    assert_equal "bar", cache.fetch("nil_foo") { "bar" }

    cache1 = lookup_store(cache_nils: true)
    cache1.fetch("not_nil_foo") { nil }
    assert_nil cache.fetch("not_nil_foo") { "bar" }
  end

  def test_local_cache_raw_values_with_marshal
    cache = lookup_store(raw: true)
    cache.with_local_cache do
      cache.write("foo", Marshal.dump([]))
      assert_equal Marshal.dump([]), cache.read("foo")
    end
  end

  def test_read_should_return_a_different_object_id_each_time_it_is_called
    @cache.write("foo", "bar")
    value = @cache.read("foo")
    assert_not_equal value.object_id, @cache.read("foo").object_id
    value << "bingo"
    assert_not_equal value, @cache.read("foo")
  end

  def test_no_compress_when_below_threshold
    cache = lookup_store(compress: true, compress_threshold: 10.kilobytes)
    val = random_string(2.kilobytes)
    compressed = Zlib::Deflate.deflate(val)

    assert_called(
      Zlib::Deflate,
      :deflate,
      "Memcached writes should not compress when below compress threshold.",
      times: 0,
      returns: compressed
    ) do
      cache.write("foo", val)
    end
  end

  def test_no_multiple_compress
    cache = lookup_store(compress: true)
    val = random_string(100.kilobytes)
    compressed = Zlib::Deflate.deflate(val)

    assert_called(
      Zlib,
      :deflate,
      "Memcached writes should not perform duplicate compression.",
      times: 1,
      returns: compressed
    ) do
      cache.write("foo", val)
    end
  end

  def test_no_multiple_compress_on_write_multi
    cache = lookup_store(compress: true)
    val = random_string(100.kilobytes)
    compressed = Zlib::Deflate.deflate(val)

    assert_called(
      Zlib,
      :deflate,
      "Memcached writes should not perform duplicate compression.",
      times: 1,
      returns: compressed
    ) do
      cache.write_multi("foo" => val)
    end
  end

  def test_write_multi_extends_expiry_for_race_condition_ttl
    skip "Dalli's set_multi is not available" unless Dalli::Client.method_defined?(:set_multi)
    cache = lookup_store(namespace: nil)

    assert_called_with client(cache), :set_multi, [Hash, 1 + 5.minutes, Hash] do
      cache.write_multi({ "foo" => "bar" }, expires_in: 1, race_condition_ttl: 1)
    end
  end

  def test_unless_exist_expires_when_configured
    cache = lookup_store(namespace: nil)

    assert_called_with client(cache), :add, ["foo", Object, 1], namespace: nil, pool: false, compress_threshold: 1024, expires_in: 1, socket_timeout: 60, unless_exist: true do
      cache.write("foo", "bar", expires_in: 1, unless_exist: true)
    end
  end

  def test_forwards_string_addresses_if_present
    expected_addresses = ["first", "second"]
    cache = lookup_store(expected_addresses)

    assert_equal expected_addresses, servers(cache)
  end

  def test_build_mem_cache
    client = ActiveSupport::Cache::MemCacheStore.build_mem_cache(pool: false)
    assert_kind_of Dalli::Client, client
    client.close

    client = ActiveSupport::Cache::MemCacheStore.build_mem_cache("localhost:11211", pool: false)
    assert_kind_of Dalli::Client, client
    assert_equal ["localhost:11211"], client.instance_variable_get(:@normalized_servers) || client.instance_variable_get(:@servers)
    client.close

    pool = ActiveSupport::Cache::MemCacheStore.build_mem_cache("localhost:11211", pool: { size: 2 })
    assert_kind_of ActiveSupport::ConnectionPool, pool
    pool.shutdown(&:close)
  end

  def test_pool_timeout_is_used_as_checkout_timeout
    cache = lookup_store(pool: { timeout: 2 })
    assert_equal 2.0, cache.instance_variable_get(:@checkout_timeout)
    assert_kind_of ActiveSupport::ConnectionPool, client(cache)

    cache = lookup_store(pool: false)
    assert_not cache.instance_variable_get(:@checkout_timeout)
  end

  def test_falls_back_to_localhost_if_no_address_provided_and_memcache_servers_undefined
    with_memcache_servers_environment_variable(nil) do
      cache = lookup_store

      assert_equal ["127.0.0.1:11211"], servers(cache)
    end
  end

  def test_falls_back_to_localhost_if_address_provided_as_nil
    with_memcache_servers_environment_variable(nil) do
      cache = lookup_store(nil)

      assert_equal ["127.0.0.1:11211"], servers(cache)
    end
  end

  def test_falls_back_to_localhost_if_no_address_provided_and_memcache_servers_defined
    with_memcache_servers_environment_variable("custom_host") do
      cache = lookup_store

      assert_equal ["custom_host"], servers(cache)
    end
  end

  def test_can_load_raw_values_from_dalli_store
    key = "test-with-value-the-way-the-dalli-store-did"

    @cache.instance_variable_get(:@data).with { |c| c.set(@cache.send(:normalize_key, key, nil), "value", 0, compress: false) }
    assert_nil @cache.read(key)
    assert_equal "value", @cache.fetch(key) { "value" }
  end

  def test_can_load_raw_falsey_values_from_dalli_store
    key = "test-with-false-value-the-way-the-dalli-store-did"

    @cache.instance_variable_get(:@data).with { |c| c.set(@cache.send(:normalize_key, key, nil), false, 0, compress: false) }
    assert_nil @cache.read(key)
    assert_false @cache.fetch(key) { false }
  end

  def test_can_load_raw_values_from_dalli_store_with_local_cache
    key = "test-with-value-the-way-the-dalli-store-did-with-local-cache"

    @cache.instance_variable_get(:@data).with { |c| c.set(@cache.send(:normalize_key, key, nil), "value", 0, compress: false) }
    @cache.with_local_cache do
      assert_nil @cache.read(key)
      assert_equal "value", @cache.fetch(key) { "value" }
    end
  end

  def test_can_load_raw_falsey_values_from_dalli_store_with_local_cache
    key = "test-with-false-value-the-way-the-dalli-store-did-with-local-cache"

    @cache.instance_variable_get(:@data).with { |c| c.set(@cache.send(:normalize_key, key, nil), false, 0, compress: false) }
    @cache.with_local_cache do
      assert_nil @cache.read(key)
      assert_false @cache.fetch(key) { false }
    end
  end

  def test_can_read_multi_entries_raw_values_from_dalli_store
    key = "test-with-nil-value-the-way-the-dalli-store-did"

    @cache.instance_variable_get(:@data).with { |c| c.set(@cache.send(:normalize_key, key, nil), nil, 0, compress: false) }
    assert_equal({}, @cache.send(:read_multi_entries, [key]))
  end

  def test_falls_back_to_default_value_when_client_raises_dalli_error
    cache = lookup_store
    client = cache.instance_variable_get(:@data)
    client.stub(:get_multi, lambda { |*_args| raise Dalli::DalliError.new("test error") }) do
      assert_equal({}, cache.read_multi("key1", "key2"))
    end
  end

  def test_falls_back_to_default_value_when_client_raises_connection_pool_timeout_error
    cache = lookup_store
    client = cache.instance_variable_get(:@data)
    client.stub(:get_multi, lambda { |*_args| raise ActiveSupport::ConnectionPool::TimeoutError.new("test error") }) do
      assert_equal({}, cache.read_multi("key1", "key2"))
    end
  end

  def test_falls_back_to_default_value_when_client_raises_connection_pool_error
    cache = lookup_store
    client = cache.instance_variable_get(:@data)
    client.stub(:get_multi, lambda { |*_args| raise ActiveSupport::ConnectionPool::Error.new("test error") }) do
      assert_equal({}, cache.read_multi("key1", "key2"))
    end
  end

  def test_pool_exhaustion_returns_a_miss_and_recovers
    cache = lookup_store(pool: { size: 1, timeout: 0 })
    cache.write("pool-key", "pool-value")
    pool = cache.instance_variable_get(:@data)
    ready = Queue.new
    release = Queue.new

    holder = Thread.new do
      pool.with do
        ready << true
        release.pop
      end
    end

    ready.pop
    assert_nil cache.read("pool-key")
    release << true
    holder.join
    assert_equal "pool-value", cache.read("pool-key")
  ensure
    release << true if release && holder&.alive?
    holder&.join
  end

  private
    def random_string(length)
      (0...length).map { (65 + rand(26)).chr }.join
    end

    def store
      [:mem_cache_store]
    end

    def emulating_latency(&block)
      stub_const(Dalli, :Client, SlowDalliClient, &block)
    end

    def emulating_unavailability
      stub_const(Dalli::Protocol, DALLI_PROTOCOL_NAME, UnavailableDalliServer) do
        yield ActiveSupport::Cache::MemCacheStore.new
      end
    end

    def servers(cache = @cache)
      if client(cache).instance_variable_defined?(:@normalized_servers)
        client(cache).instance_variable_get(:@normalized_servers)
      else
        client(cache).instance_variable_get(:@servers)
      end
    end

    def client(cache = @cache)
      cache.instance_variable_get(:@data)
    end

    def with_memcache_servers_environment_variable(value)
      original_value = ENV["MEMCACHE_SERVERS"]
      ENV["MEMCACHE_SERVERS"] = value
      yield
    ensure
      if original_value.nil?
        ENV.delete("MEMCACHE_SERVERS")
      else
        ENV["MEMCACHE_SERVERS"] = original_value
      end
    end
end
