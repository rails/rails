# frozen_string_literal: true

module CacheIncrementDecrementBehavior
  def test_increment
    key = SecureRandom.uuid
    @cache.write(key, 1, raw: true)
    assert_equal 1, @cache.read(key, raw: true).to_i
    assert_equal 2, @cache.increment(key)
    assert_equal 2, @cache.read(key, raw: true).to_i
    assert_equal 3, @cache.increment(key)
    assert_equal 3, @cache.read(key, raw: true).to_i

    missing = @cache.increment(SecureRandom.alphanumeric)
    assert_equal 1, missing
    missing = @cache.increment(SecureRandom.alphanumeric, 100)
    assert_equal 100, missing
  end

  def test_decrement
    key = SecureRandom.uuid
    @cache.write(key, 3, raw: true)
    assert_equal 3, @cache.read(key, raw: true).to_i
    assert_equal 2, @cache.decrement(key)
    assert_equal 2, @cache.read(key, raw: true).to_i
    assert_equal 1, @cache.decrement(key)
    assert_equal 1, @cache.read(key, raw: true).to_i

    missing = @cache.decrement(SecureRandom.alphanumeric)
    assert_equal @cache.is_a?(ActiveSupport::Cache::MemCacheStore) ? 0 : -1, missing
    missing = @cache.decrement(SecureRandom.alphanumeric, 100)
    assert_equal @cache.is_a?(ActiveSupport::Cache::MemCacheStore) ? 0 : -100, missing
  end

  def test_read_counter_and_write_counter
    key = SecureRandom.uuid
    @cache.write_counter(key, 1)
    assert_equal 1, @cache.read(key, raw: true).to_i

    assert_equal 1, @cache.read_counter(key)
    assert_equal 2, @cache.increment(key)
    assert_equal 2, @cache.read_counter(key)

    assert_nil @cache.read_counter(SecureRandom.alphanumeric)
  end

  def test_ttl_isnt_updated
    key = SecureRandom.uuid

    assert_equal 1, @cache.increment(key, expires_in: 1)
    assert_equal 2, @cache.increment(key, expires_in: 5000)

    # having to sleep two seconds in a test is bad, but we're testing
    # a wide range of backends with different TTL mechanisms, most without
    # subsecond granularity, so this is the only reliable way.
    sleep 2

    assert_nil @cache.read(key, raw: true)
  end

  def test_increment_multi
    existing = SecureRandom.uuid
    missing = SecureRandom.uuid
    @cache.write(existing, 5, raw: true)

    assert_equal({ existing => 7, missing => 3 }, @cache.increment_multi(existing => 2, missing => 3))
    assert_equal 7, @cache.read_counter(existing)
    assert_equal 3, @cache.read_counter(missing)
    assert_equal({ existing => 8, missing => 4 }, @cache.increment_multi(existing => 1, missing => 1))
  end

  def test_decrement_multi
    existing = SecureRandom.uuid
    missing = SecureRandom.uuid
    @cache.write(existing, 5, raw: true)

    expected_missing = @cache.is_a?(ActiveSupport::Cache::MemCacheStore) ? 0 : -3
    assert_equal({ existing => 3, missing => expected_missing }, @cache.decrement_multi(existing => 2, missing => 3))
    assert_equal 3, @cache.read_counter(existing)
    assert_equal expected_missing, @cache.read_counter(missing)
  end

  def test_increment_multi_and_decrement_multi_with_no_counters
    assert_equal({}, @cache.increment_multi({}))
    assert_equal({}, @cache.decrement_multi({}))
  end

  def test_increment_multi_only_sets_ttl_on_new_counters
    existing = SecureRandom.uuid
    created = SecureRandom.uuid

    assert_equal({ existing => 1 }, @cache.increment_multi({ existing => 1 }, expires_in: 1))
    assert_equal({ existing => 2, created => 1 }, @cache.increment_multi({ existing => 1, created => 1 }, expires_in: 5000))

    # See test_ttl_isnt_updated for why this sleeps two seconds.
    sleep 2

    assert_nil @cache.read(existing, raw: true)
    assert_equal 1, @cache.read_counter(created)
  end
end
