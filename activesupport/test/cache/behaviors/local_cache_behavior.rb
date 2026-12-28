# frozen_string_literal: true

module LocalCacheBehavior
  def test_instrumentation_with_local_cache
    key = SecureRandom.uuid
    events = capture_notifications("cache_write.active_support") do
      @cache.write(key, SecureRandom.uuid)
    end
    assert_equal @cache.class.name, events[0].payload[:store]

    @cache.with_local_cache do
      events = capture_notifications("cache_read.active_support") do
        @cache.read(key)
        @cache.read(key)
      end

      expected = [@cache.class.name, @cache.send(:local_cache).class.name]
      assert_equal expected, events.map { |p| p.payload[:store] }
    end
  end

  def test_local_writes_are_persistent_on_the_remote_cache
    key = SecureRandom.uuid
    value = SecureRandom.alphanumeric
    retval = @cache.with_local_cache do
      @cache.write(key, value)
    end
    assert retval
    assert_equal value, @cache.read(key)
  end

  def test_clear_also_clears_local_cache
    key = SecureRandom.uuid
    @cache.with_local_cache do
      @cache.write(key, SecureRandom.alphanumeric)
      @cache.clear
      assert_nil @cache.read(key)
    end

    assert_nil @cache.read(key)
  end

  def test_clear_with_nil_options
    key = SecureRandom.uuid
    @cache.with_local_cache do
      @cache.write(key, SecureRandom.alphanumeric)
      @cache.clear(nil)
      assert_nil @cache.read(key)
    end

    assert_nil @cache.read(key)
  end

  def test_cleanup_clears_local_cache_but_not_remote_cache
    begin
      @cache.cleanup
    rescue NotImplementedError
      pass
      return # Not implementing cleanup is valid
    end

    key = SecureRandom.uuid
    value = SecureRandom.alphanumeric
    other_value = SecureRandom.alphanumeric

    @cache.with_local_cache do
      @cache.write(key, value)
      assert_equal value, @cache.read(key)

      @cache.send(:use_temporary_local_cache, nil) { @cache.write(key, other_value) }
      assert_equal value, @cache.read(key)

      @cache.cleanup
      assert_equal other_value, @cache.read(key)
    end
  end

  def test_local_cache_of_write
    key = SecureRandom.uuid
    value = SecureRandom.alphanumeric
    @cache.with_local_cache do
      @cache.write(key, value)
      @peek.delete(key)
      assert_equal value, @cache.read(key)
    end
  end

  def test_local_cache_of_write_multi
    key = SecureRandom.uuid
    value = SecureRandom.alphanumeric
    @cache.with_local_cache do
      @cache.write(key, SecureRandom.alphanumeric)
      @cache.write_multi(key => value)
      assert_equal value, @cache.read(key)
    end
  end

  def test_local_cache_of_write_multi_stores_values_locally
    key = SecureRandom.uuid
    value = SecureRandom.alphanumeric
    @cache.with_local_cache do
      @cache.write_multi(key => value)
      @peek.delete(key)
      assert_equal value, @cache.read(key)
      assert_equal({ key => value }, @cache.read_multi(key))
    end
  end

  def test_local_cache_of_read_multi_stores_remote_values_locally
    key = SecureRandom.uuid
    value = SecureRandom.alphanumeric
    @peek.write(key, value)
    @cache.with_local_cache do
      assert_equal({ key => value }, @cache.read_multi(key))
      @peek.delete(key)
      assert_equal value, @cache.read(key)
      assert_equal({ key => value }, @cache.read_multi(key))
    end
  end

  def test_local_cache_of_read_multi_records_misses
    key = SecureRandom.uuid
    @cache.with_local_cache do
      assert_equal({}, @cache.read_multi(key))
      @peek.write(key, SecureRandom.alphanumeric)
      assert_equal({}, @cache.read_multi(key))
      assert_nil @cache.read(key)
    end
  end

  def test_local_cache_of_fetch_multi_stores_values_locally
    hit_key = SecureRandom.uuid
    miss_key = SecureRandom.uuid
    @peek.write(hit_key, "hit")
    @cache.with_local_cache do
      @cache.fetch_multi(hit_key, miss_key) { "yielded" }
      @peek.delete_multi([hit_key, miss_key])
      assert_equal({ hit_key => "hit", miss_key => "yielded" }, @cache.read_multi(hit_key, miss_key))
    end
  end

  def test_local_cache_of_delete_multi
    key = SecureRandom.uuid
    @cache.with_local_cache do
      @cache.write(key, SecureRandom.alphanumeric)
      @cache.delete_multi([key])
      assert_nil @cache.read(key)
    end
  end

  def test_local_cache_of_read_returns_a_copy_of_the_entry
    key = SecureRandom.alphanumeric.to_sym
    value = SecureRandom.alphanumeric
    @cache.with_local_cache do
      @cache.write(key, type: value)
      local_value = @cache.read(key)
      assert_equal(value, local_value.delete(:type))
      assert_equal({ type: value }, @cache.read(key))
    end
  end

  def test_local_cache_of_read
    key = SecureRandom.uuid
    value = SecureRandom.alphanumeric
    @cache.write(key, value)
    @cache.with_local_cache do
      assert_equal value, @cache.read(key)
    end
  end

  def test_local_cache_of_read_nil
    key = SecureRandom.uuid
    value = SecureRandom.alphanumeric
    @cache.with_local_cache do
      assert_nil @cache.read(key)
      @cache.send(:use_temporary_local_cache, nil) { @cache.write(key, value) }
      assert_nil @cache.read(key)
    end
  end

  def test_local_cache_fetch
    key = SecureRandom.uuid
    value = SecureRandom.alphanumeric
    @cache.with_local_cache do
      @cache.send(:local_cache).write_entry(key, value)
      assert_equal value, @cache.send(:local_cache).fetch_entry(key)
    end
  end

  def test_local_cache_fetch_on_miss
    key = SecureRandom.uuid
    @cache.with_local_cache do
      assert_false @cache.exist?(key)
      value = @cache.fetch(key) { "fetch-yielded" }
      assert_equal "fetch-yielded", value

      assert_equal "fetch-yielded", @peek.read(key)
    end
  end

  def test_local_cache_of_write_nil
    key = SecureRandom.uuid
    value = SecureRandom.alphanumeric
    @cache.with_local_cache do
      assert @cache.write(key, nil)
      assert_nil @cache.read(key)
      @peek.write(key, value)
      assert_nil @cache.read(key)
    end
  end

  def test_local_cache_of_write_with_unless_exist
    key = SecureRandom.uuid
    value = SecureRandom.alphanumeric
    @cache.with_local_cache do
      @cache.write(key, value)
      @cache.write(key, SecureRandom.alphanumeric, unless_exist: true)
      assert_equal @peek.read(key), @cache.read(key)
    end
  end

  def test_local_cache_of_delete
    key = SecureRandom.uuid
    @cache.with_local_cache do
      @cache.write(key, SecureRandom.alphanumeric)
      @cache.delete(key)
      assert_nil @cache.read(key)
    end
  end

  def test_local_cache_of_delete_matched
    begin
      @cache.delete_matched("*")
    rescue NotImplementedError
      return # Not implementing delete_matched is valid
    end

    prefix = SecureRandom.alphanumeric
    key = "#{prefix}#{SecureRandom.uuid}"
    other_key = "#{prefix}#{SecureRandom.uuid}"
    third_key = SecureRandom.uuid
    value = SecureRandom.alphanumeric
    @cache.with_local_cache do
      @cache.write(key, SecureRandom.alphanumeric)
      @cache.write(other_key, SecureRandom.alphanumeric)
      @cache.write(third_key, value)
      @cache.delete_matched("#{prefix}*")
      assert_false @cache.exist?(key)
      assert_false @cache.exist?(other_key)
      assert_equal value, @cache.read(third_key)
    end
  end

  def test_local_cache_of_exist
    key = SecureRandom.uuid
    @cache.with_local_cache do
      @cache.write(key, SecureRandom.alphanumeric)
      @peek.delete(key)
      assert_true @cache.exist?(key)
    end
  end

  def test_local_cache_of_increment
    key = SecureRandom.uuid
    @cache.with_local_cache do
      @cache.write(key, 1, raw: true)
      @peek.write(key, 2, raw: true)

      @cache.increment(key)

      expected = @peek.read(key, raw: true)
      assert_equal 3, Integer(expected)
      assert_equal expected, @cache.read(key, raw: true)
    end
  end

  def test_local_cache_of_increment_miss
    key = SecureRandom.uuid
    @cache.with_local_cache do
      @cache.write(key, 5, raw: true)
      @peek.delete(key)

      @cache.increment(key)

      expected = @peek.read(key, raw: true)
      assert_equal 1, Integer(expected)
      assert_equal expected, @cache.read(key, raw: true)
    end
  end

  def test_local_cache_of_increment_multi
    key = SecureRandom.uuid
    missing = SecureRandom.uuid
    @cache.with_local_cache do
      @cache.write(key, 1, raw: true)
      @peek.write(key, 2, raw: true)
      assert_nil @cache.read(missing, raw: true)

      assert_equal({ key => 4, missing => 3 }, @cache.increment_multi(key => 2, missing => 3))

      assert_equal 4, Integer(@peek.read(key, raw: true))
      assert_equal @peek.read(key, raw: true), @cache.read(key, raw: true)
      assert_equal @peek.read(missing, raw: true), @cache.read(missing, raw: true)
    end
  end

  def test_local_cache_of_decrement_multi
    key = SecureRandom.uuid
    @cache.with_local_cache do
      @cache.write(key, 1, raw: true)
      @peek.write(key, 5, raw: true)

      assert_equal({ key => 3 }, @cache.decrement_multi(key => 2))

      assert_equal 3, Integer(@peek.read(key, raw: true))
      assert_equal @peek.read(key, raw: true), @cache.read(key, raw: true)
    end
  end

  def test_local_cache_of_read_multi_after_increment_multi_and_decrement_multi
    key = SecureRandom.uuid
    other_key = SecureRandom.uuid
    @cache.with_local_cache do
      @cache.increment_multi(key => 2, other_key => 5)
      @cache.decrement_multi(other_key => 1)
      @peek.delete_multi([key, other_key])

      values = @cache.read_multi(key, other_key, raw: true)
      assert_equal [2, 4], values.values_at(key, other_key).map { |value| Integer(value) }
    end
  end

  def test_local_cache_of_decrement
    key = SecureRandom.uuid
    @cache.with_local_cache do
      @cache.write(key, 1, raw: true)
      @peek.write(key, 3, raw: true)

      @cache.decrement(key)

      expected = @peek.read(key, raw: true)
      assert_equal 2, Integer(expected)
      assert_equal expected, @cache.read(key, raw: true)
    end
  end

  def test_local_cache_of_decrement_miss
    key = SecureRandom.uuid
    @cache.with_local_cache do
      @cache.write(key, 5, raw: true)
      @peek.delete(key)

      @cache.decrement(key)

      expected = @peek.read(key, raw: true)
      unless expected == "0" # Memcached doesn't go negative
        assert_equal(-1, Integer(expected))
      end
      assert_equal expected, @cache.read(key, raw: true)
    end
  end

  def test_local_cache_of_fetch_multi
    existing_key = SecureRandom.uuid
    known_missing_key = SecureRandom.uuid
    unknown_key = SecureRandom.uuid

    @cache.with_local_cache do
      @cache.fetch(existing_key) { "exist" }
      assert_false @cache.exist?(known_missing_key)

      results = @cache.fetch_multi(known_missing_key, existing_key, unknown_key) { "fetch-yielded" }
      expected = {
        known_missing_key => "fetch-yielded",
        existing_key => "exist",
        unknown_key => "fetch-yielded",
      }
      assert_equal(expected, results)

      results = @peek.read_multi(known_missing_key, existing_key, unknown_key)
      assert_equal expected, results
    end
  end

  def test_local_cache_of_fetch_multi_with_forced_cache_miss
    cached_key = SecureRandom.uuid
    other_key = SecureRandom.uuid

    @cache.with_local_cache do
      @cache.write(cached_key, "cached")

      results = @cache.fetch_multi(cached_key, other_key, force: true) { "forced" }
      expected = { cached_key => "forced", other_key => "forced" }
      assert_equal expected, results

      assert_equal expected, @cache.read_multi(cached_key, other_key)
      assert_equal expected, @peek.read_multi(cached_key, other_key)
    end
  end

  def test_local_cache_of_fetch_multi_preserves_order
    first_key = SecureRandom.uuid
    cached_key = SecureRandom.uuid
    last_key = SecureRandom.uuid

    @cache.with_local_cache do
      # Seed the local cache so that only the middle key is a local hit.
      @cache.write(cached_key, "cached")
      @peek.delete(cached_key)

      results = @cache.fetch_multi(first_key, cached_key, last_key) { |key| "yielded-#{key}" }

      assert_equal [first_key, cached_key, last_key], results.keys
      assert_equal "cached", results[cached_key]
    end
  end

  def test_local_cache_of_read_multi_preserves_order
    first_key = SecureRandom.uuid
    cached_key = SecureRandom.uuid
    last_key = SecureRandom.uuid

    @peek.write(first_key, "1", raw: true)
    @peek.write(last_key, "3", raw: true)

    @cache.with_local_cache do
      # Seed the local cache so that only the middle key is a local hit.
      @cache.write(cached_key, "2", raw: true)

      results = @cache.read_multi(first_key, cached_key, last_key, raw: true)

      assert_equal [first_key, cached_key, last_key], results.keys
      assert_equal ["1", "2", "3"], results.values
    end
  end

  def test_local_cache_of_read_multi
    key = SecureRandom.uuid
    value = SecureRandom.alphanumeric
    other_key = SecureRandom.uuid
    other_value = SecureRandom.alphanumeric
    @cache.with_local_cache do
      @cache.write(key, value, raw: true)
      @peek.write(other_key, other_value, raw: true)
      values = @cache.read_multi(key, other_key, raw: true)
      assert_equal value, @cache.read(key, raw: true)
      assert_equal other_value, @cache.read(other_key, raw: true)
      assert_equal value, values[key]
      assert_equal other_value, values[other_key]
    end
  end

  def test_local_cache_of_read_multi_with_expiry
    key = SecureRandom.uuid
    value = SecureRandom.alphanumeric
    @cache.with_local_cache do
      time = Time.now
      @cache.write(key, value, expires_in: 60)
      assert_equal value, @cache.read_multi(key)[key]
      Time.stub(:now, time + 61) do
        assert_nil @cache.read_multi(key)[key]
      end
    end
  end

  def test_local_cache_of_read_multi_with_versions
    model = Struct.new(:to_param, :cache_version)

    @cache.with_local_cache do
      thing = model.new(1, 1)
      key = ["foo", thing]

      @cache.write(key, "contents")

      assert_equal "contents", @cache.read(key)
      assert_equal "contents", @cache.read_multi(key)[key]

      thing.cache_version = "002"
      assert_nil @cache.read(key)
      assert_nil @cache.read_multi(key)[key]
    end
  end

  def test_local_cache_of_read_multi_prioritizes_local_entries
    key = "key#{rand}"
    @cache.with_local_cache do
      @cache.write(key, "foo")
      @cache.send(:use_temporary_local_cache, nil) { @cache.write(key, "bar") }

      assert_equal({ key => "foo" }, @cache.read_multi(key))
    end
  end

  def test_initial_object_mutation_after_write
    key = SecureRandom.uuid
    @cache.with_local_cache do
      initial = +"bar"
      @cache.write(key, initial)
      initial << "baz"
      assert_equal "bar", @cache.read(key)
    end
  end

  def test_initial_object_mutation_after_fetch
    key = SecureRandom.uuid
    @cache.with_local_cache do
      initial = +"bar"
      @cache.fetch(key) { initial }
      initial << "baz"
      assert_equal "bar", @cache.read(key)
      assert_equal "bar", @cache.fetch(key)
    end
  end

  def test_middleware
    key = SecureRandom.uuid
    value = SecureRandom.alphanumeric
    app = lambda { |env|
      result = @cache.write(key, value)
      assert_equal value, @cache.read(key) # make sure 'foo' was written
      assert result
      [200, {}, []]
    }
    app = @cache.middleware.new(app)
    app.call({})
  end

  def test_local_race_condition_protection
    key = SecureRandom.uuid
    value = SecureRandom.alphanumeric
    other_value = SecureRandom.alphanumeric
    @cache.with_local_cache do
      time = Time.now
      @cache.write(key, value, expires_in: 60)
      Time.stub(:now, time + 61) do
        result = @cache.fetch(key, race_condition_ttl: 10) do
          assert_equal value, @cache.read(key)
          other_value
        end
        assert_equal other_value, result
      end
    end
  end

  def test_local_cache_should_read_and_write_false
    key = SecureRandom.uuid
    @cache.with_local_cache do
      assert @cache.write(key, false)
      assert_false @cache.read(key)
    end
  end

  def test_local_cache_should_deserialize_entries_on_multi_get
    keys = Array.new(5) { SecureRandom.uuid }
    values = keys.index_with(true)
    @cache.with_local_cache do
      @cache.write_multi(values)
      assert_equal values, @cache.read_multi(*keys)
    end
  end
end
