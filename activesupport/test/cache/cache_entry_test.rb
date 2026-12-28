# frozen_string_literal: true

require_relative "../abstract_unit"
require "active_support/cache"

class CacheEntryTest < ActiveSupport::TestCase
  def test_expired
    entry = ActiveSupport::Cache::Entry.new("value")
    assert_not entry.expired?, "entry not expired"
    entry = ActiveSupport::Cache::Entry.new("value", expires_in: 60)
    assert_not entry.expired?, "entry not expired"
    Time.stub(:now, Time.at(entry.expires_at + 1)) do
      assert_predicate entry, :expired?, "entry is expired"
    end
  end

  def test_initialize_with_expires_at
    entry = ActiveSupport::Cache::Entry.new("value", expires_in: 60)
    clone = ActiveSupport::Cache::Entry.new("value", expires_at: entry.expires_at)
    assert_equal entry.expires_at, clone.expires_at
  end

  def test_bytesize_of_uncompressed_entry
    assert_equal 0, ActiveSupport::Cache::Entry.new(nil).bytesize
    assert_equal 2, ActiveSupport::Cache::Entry.new("é").bytesize
    assert_equal Marshal.dump({ a: 1 }).bytesize, ActiveSupport::Cache::Entry.new({ a: 1 }).bytesize
  end

  def test_bytesize_measures_the_compressed_payload_without_reading_the_value
    ["a" * 2000, { data: "a" * 2000 }].each do |value|
      payload = Zlib.deflate(Marshal.dump(value))
      entry = ActiveSupport::Cache::Entry.new(payload, compressed: true)

      assert_not_called(entry, :value) do
        assert_equal payload.bytesize, entry.bytesize
      end
    end
  end
end
