# frozen_string_literal: true

require_relative "../../abstract_unit"
require "active_support/cache"
require_relative "../behaviors"

class StoreTest < ActiveSupport::TestCase
  def lookup_store(options = {})
    ActiveSupport::Cache.lookup_store(:memory_store, options)
  end
end

class MemoryStoreTest < StoreTest
  include CacheStoreBehavior
  include CacheStoreVersionBehavior
  include CacheStoreCoderBehavior
  include CacheStoreCompressionBehavior
  include CacheStoreSerializerBehavior
  include CacheDeleteMatchedBehavior
  include CacheIncrementDecrementBehavior
  include CacheInstrumentationBehavior
  include CacheLoggingBehavior

  def setup
    @cache = lookup_store(expires_in: 60)
  end

  def test_increment_preserves_expiry
    @cache = lookup_store
    @cache.write("counter", 1, raw: true, expires_in: 30.seconds)
    assert_equal 1, @cache.read("counter", raw: true)

    Time.stub(:now, Time.now + 1.minute) do
      assert_nil @cache.read("counter", raw: true)
    end

    @cache.write("counter", 1, raw: true, expires_in: 30.seconds)
    @cache.increment("counter")
    assert_equal 2, @cache.read("counter", raw: true)
    Time.stub(:now, Time.now + 1.minute) do
      assert_nil @cache.read("counter", raw: true)
    end

    @cache.write("counter", 1, raw: true)
    @cache.increment("counter", expires_in: 30)
    assert_equal 2, @cache.read("counter", raw: true)
    Time.stub(:now, Time.now + 1.minute) do
      assert_nil @cache.read("counter2", raw: true)
    end
  end

  def test_cleanup_instrumentation
    size = 3
    size.times { |i| @cache.write(i.to_s, i) }

    assert_notification("cache_cleanup.active_support", size: size, store: @cache.class.name) do
      @cache.cleanup
    end
  end

  def test_cleanup_with_serialized_entries
    stores = [
      lookup_store(serializer: :marshal_7_1),
      with_format(7.0) { lookup_store(serializer: nil) },
      lookup_store(coder: Marshal),
    ]
    stores.each do |cache|
      cache.write("expired", "x", expires_in: 10.seconds)
      cache.write("fresh", "y")

      travel(20.seconds) { cache.cleanup }

      assert_false cache.delete("expired")
      assert_equal "y", cache.read("fresh")
    end
  end

  def test_cleanup_does_not_deserialize_stored_entries
    [lookup_store, lookup_store(coder: nil)].each do |cache|
      cache.write("expired", { a: 1 }, expires_in: 10.seconds)
      cache.write("compressed", "a" * 2000, compress: true, expires_in: 10.seconds)
      cache.write("fresh", "value")

      travel 20.seconds do
        assert_not_called(cache, :deserialize_entry) { cache.cleanup }
      end

      assert_false cache.delete("expired")
      assert_false cache.delete("compressed")
      assert_equal "value", cache.read("fresh")
    end
  end

  def test_cleanup_loads_entries_wrapped_by_a_custom_coder
    coder = Module.new do
      def self.dump(entry)
        ActiveSupport::Cache::Entry.new(Marshal.dump(entry))
      end

      def self.load(payload)
        Marshal.load(payload.value)
      end
    end
    cache = lookup_store(coder: coder)
    cache.write("expired", "value", expires_in: 10.seconds)

    travel(20.seconds) { cache.cleanup }

    assert_false cache.delete("expired")
  end

  def test_cleanup_keeps_an_entry_replaced_during_deserialization
    coder = SpyCoder.new
    cache = lookup_store(coder: coder)
    cache.write("key", "expired", expires_in: 10.seconds)

    replace = ->(payload) do
      cache.write("key", "fresh")
      Marshal.load(payload)
    end
    travel 20.seconds do
      coder.stub(:load, replace) { cache.cleanup }
    end

    assert_equal "fresh", cache.read("key")
  end

  def test_compressed_entries_are_accounted_for_without_decompression
    cache = lookup_store(compress: true)

    Zlib::Inflate.stub(:inflate, ->(*) { flunk "Unexpected decompression during size accounting" }) do
      [{ data: "a" * 2000 }, "b" * 4000].each do |value|
        cache.write("key", value)
        payload = Zlib.deflate(Marshal.dump(value))
        assert_equal cache.send(:cached_size, "key", payload), cache.instance_variable_get(:@cache_size)
      end

      assert_true cache.delete("key")
      assert_equal 0, cache.instance_variable_get(:@cache_size)
    end
  end

  def test_nil_coder_bypasses_mutation_safeguard
    @cache = lookup_store(coder: nil)
    value = {}
    @cache.write("key", value)

    assert_same value, @cache.read("key")
  end

  def test_write_with_unless_exist
    assert_true @cache.write(1, "aaaaaaaaaa")
    assert_false @cache.write(1, "aaaaaaaaaa", unless_exist: true)
    @cache.write(1, nil)
    assert_false @cache.write(1, "aaaaaaaaaa", unless_exist: true)
  end

  def test_namespaced_write_with_unless_exist
    namespaced_cache = lookup_store(expires_in: 60, namespace: "foo")

    assert_true namespaced_cache.write(1, "aaaaaaaaaa")
    assert_false namespaced_cache.write(1, "aaaaaaaaaa", unless_exist: true)
    namespaced_cache.write(1, nil)
    assert_false namespaced_cache.write(1, "aaaaaaaaaa", unless_exist: true)
  end

  def test_local_cache_with_anonymous_subclass
    cache = Class.new(ActiveSupport::Cache::MemoryStore).new

    cache.with_local_cache do
      cache.write("foo", "bar")
      assert_equal "bar", cache.read("foo")
    end
  end

  def test_local_cache_read_multi_sees_write_after_increment
    @cache.with_local_cache do
      @cache.increment("foo")
      @cache.write("foo", "bar")
      assert_equal({ "foo" => "bar" }, @cache.read_multi("foo"))
      assert_equal({ "foo" => "bar" }, @cache.fetch_multi("foo") { "baz" })
    end
  end

  def test_write_expired_value_with_unless_exist
    assert_true @cache.write(1, "aaaa", expires_in: 1.second)
    travel 2.seconds
    assert_true @cache.write(1, "bbbb", expires_in: 1.second, unless_exist: true)
  end

  def test_fetch_hit_reads_compressed_entry_value_once
    cache = lookup_store(compress: true, compress_threshold: 1)
    value = "compressible value " * 50
    cache.write("compressed_key", value)

    inflate_calls = 0
    original_inflate = Zlib::Inflate.method(:inflate)
    Zlib::Inflate.stub(:inflate, ->(data) { inflate_calls += 1; original_inflate.call(data) }) do
      assert_equal value, cache.fetch("compressed_key") { "fallback" }
    end

    assert_equal 1, inflate_calls
  end

  def test_read_deserialization_error_without_subscribers
    coder = Module.new do
      def self.dump(entry)
        entry
      end

      def self.load(_payload)
        entry = ActiveSupport::Cache::Entry.new("corrupted")
        entry.define_singleton_method(:value) { raise ActiveSupport::Cache::DeserializationError, "boom" }
        entry
      end
    end

    cache = lookup_store(coder: coder)
    cache.write("bad_key", "val")
    assert_nil cache.read("bad_key")
  end

  private
    def compression_always_disabled_by_default?
      true
    end
end

class MemoryStorePruningTest < StoreTest
  def setup
    @record_size = ActiveSupport::Cache.lookup_store(:memory_store).send(:cached_size, 1, ActiveSupport::Cache::Entry.new("aaaaaaaaaa"))
    @cache = ActiveSupport::Cache.lookup_store(:memory_store, expires_in: 60, size: @record_size * 10 + 1)
  end

  def test_pruning
    assert_false @cache.pruning?

    subscriber = ->(*) { assert_true @cache.pruning? }
    ActiveSupport::Notifications.subscribed(subscriber, "cache_prune.active_support") do
      @cache.prune(0)
    end

    assert_false @cache.pruning?
  end

  def test_prune_at_target_size_keeps_live_entries
    @cache.write(1, "aaaaaaaaaa")

    assert_notification("cache_prune.active_support") do
      @cache.prune(@record_size)
    end

    assert_true @cache.exist?(1)
  end

  def test_prune_on_write_keeps_live_entries_when_cleanup_reaches_target_size
    cache = lookup_store(size: @record_size * 3)
    cache.write(1, "aaaaaaaaaa", expires_in: 10.seconds)
    cache.write(2, "bbbbbbbbbb", expires_in: 10.seconds)
    cache.write(3, "cccccccccc")

    travel 20.seconds
    assert_notification("cache_prune.active_support") do
      cache.write(4, "dddddddddd")
    end

    assert_true cache.exist?(3)
    assert_true cache.exist?(4)
  end

  def test_prune_size
    @cache.write(1, "aaaaaaaaaa") && sleep(0.001)
    @cache.write(2, "bbbbbbbbbb") && sleep(0.001)
    @cache.write(3, "cccccccccc") && sleep(0.001)
    @cache.write(4, "dddddddddd") && sleep(0.001)
    @cache.write(5, "eeeeeeeeee") && sleep(0.001)
    @cache.read(2) && sleep(0.001)
    @cache.read(4)
    @cache.prune(@record_size * 3)
    assert_true @cache.exist?(5)
    assert_true @cache.exist?(4)
    assert_false @cache.exist?(3), "no entry"
    assert_true @cache.exist?(2)
    assert_false @cache.exist?(1), "no entry"
  end

  def test_prune_size_on_write
    @cache.write(1, "aaaaaaaaaa") && sleep(0.001)
    @cache.write(2, "bbbbbbbbbb") && sleep(0.001)
    @cache.write(3, "cccccccccc") && sleep(0.001)
    @cache.write(4, "dddddddddd") && sleep(0.001)
    @cache.write(5, "eeeeeeeeee") && sleep(0.001)
    @cache.write(6, "ffffffffff") && sleep(0.001)
    @cache.write(7, "gggggggggg") && sleep(0.001)
    @cache.write(8, "hhhhhhhhhh") && sleep(0.001)
    @cache.write(9, "iiiiiiiiii") && sleep(0.001)
    @cache.write(10, "kkkkkkkkkk") && sleep(0.001)
    @cache.read(2) && sleep(0.001)
    @cache.read(4) && sleep(0.001)
    @cache.write(11, "llllllllll")
    assert_true @cache.exist?(11)
    assert_true @cache.exist?(10)
    assert_true @cache.exist?(9)
    assert_true @cache.exist?(8)
    assert_true @cache.exist?(7)
    assert_false @cache.exist?(6), "no entry"
    assert_false @cache.exist?(5), "no entry"
    assert_true @cache.exist?(4)
    assert_false @cache.exist?(3), "no entry"
    assert_true @cache.exist?(2)
    assert_false @cache.exist?(1), "no entry"
  end

  def test_prune_size_on_write_based_on_key_length
    @cache.write(1, "aaaaaaaaaa") && sleep(0.001)
    @cache.write(2, "bbbbbbbbbb") && sleep(0.001)
    @cache.write(3, "cccccccccc") && sleep(0.001)
    @cache.write(4, "dddddddddd") && sleep(0.001)
    @cache.write(5, "eeeeeeeeee") && sleep(0.001)
    @cache.write(6, "ffffffffff") && sleep(0.001)
    @cache.write(7, "gggggggggg") && sleep(0.001)
    @cache.write(8, "hhhhhhhhhh") && sleep(0.001)
    @cache.write(9, "iiiiiiiiii") && sleep(0.001)
    long_key = "*" * 2 * @record_size
    @cache.write(long_key, "llllllllll")
    assert_true @cache.exist?(long_key)
    assert_true @cache.exist?(9)
    assert_true @cache.exist?(8)
    assert_true @cache.exist?(7)
    assert_true @cache.exist?(6)
    assert_true @cache.exist?(5)
    assert_false @cache.exist?(4), "no entry"
    assert_false @cache.exist?(3), "no entry"
    assert_false @cache.exist?(2), "no entry"
    assert_false @cache.exist?(1), "no entry"
  end

  def test_pruning_is_capped_at_a_max_time
    def @cache.delete_entry(*args, **options)
      sleep(0.01)
      super
    end
    @cache.write(1, "aaaaaaaaaa") && sleep(0.001)
    @cache.write(2, "bbbbbbbbbb") && sleep(0.001)
    @cache.write(3, "cccccccccc") && sleep(0.001)
    @cache.write(4, "dddddddddd") && sleep(0.001)
    @cache.write(5, "eeeeeeeeee") && sleep(0.001)
    @cache.prune(30, 0.001)
    assert_true @cache.exist?(5)
    assert_true @cache.exist?(4)
    assert_true @cache.exist?(3)
    assert_true @cache.exist?(2)
    assert_false @cache.exist?(1)
  end

  def test_cache_not_mutated
    item = { "foo" => "bar" }
    key = "test_key"
    @cache.write(key, item)

    read_item = @cache.read(key)
    read_item["foo"] = "xyz"
    assert_equal item, @cache.read(key)
  end

  def test_cache_different_object_ids_hash
    item = { "foo" => "bar" }
    key = "test_key"
    @cache.write(key, item)

    read_item = @cache.read(key)
    assert_not_equal item.object_id, read_item.object_id
    assert_not_equal read_item.object_id, @cache.read(key).object_id
  end

  def test_cache_different_object_ids_string
    item = "my_string"
    key = "test_key"
    @cache.write(key, item)

    read_item = @cache.read(key)
    assert_not_equal item.object_id, read_item.object_id
    assert_not_equal read_item.object_id, @cache.read(key).object_id
  end

  def test_local_store_strategy
    @cache.with_local_cache do
      @cache.write("name", "value")
      assert_equal "value", @cache.read("name")
      @cache.delete("name")
      assert_nil @cache.read("name")
      @cache.write("name", "value")
    end
    assert_equal "value", @cache.read("name")
  end

  def test_local_store_repeated_reads
    @cache.with_local_cache do
      @cache.read("foo")
      assert_nil @cache.read("foo")

      @cache.read_multi("foo", "bar")
      assert_equal({}, @cache.read_multi("foo", "bar"))
    end
  end
end
