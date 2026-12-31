# frozen_string_literal: true

require_relative "../abstract_unit"
require "active_support/cache"

class CacheStoreNamespaceTest < ActiveSupport::TestCase
  def test_static_namespace
    cache = ActiveSupport::Cache.lookup_store(:memory_store, namespace: "tester")
    cache.write("foo", "bar")
    assert_equal "bar", cache.read("foo")
    assert_equal "bar", cache.instance_variable_get(:@data)["tester:foo"].value
  end

  def test_proc_namespace
    test_val = "tester"
    proc = lambda { test_val }
    cache = ActiveSupport::Cache.lookup_store(:memory_store, namespace: proc)
    cache.write("foo", "bar")
    assert_equal "bar", cache.read("foo")
    assert_equal "bar", cache.instance_variable_get(:@data)["tester:foo"].value
  end

  def test_delete_matched_key_start
    cache = ActiveSupport::Cache.lookup_store(:memory_store, namespace: "tester")
    cache.write("foo", "bar")
    cache.write("fu", "baz")
    cache.delete_matched(/^fo/)
    assert_false cache.exist?("foo")
    assert_true cache.exist?("fu")
  end

  def test_delete_matched_key_start_with_absolute_anchor
    each_namespaced_store(namespace: "tester") do |cache|
      cache.write("foo", "bar")
      cache.write("fu", "baz")
      cache.write("bar\nfoo", "qux")
      cache.write("foo", "other_val", namespace: "other")

      cache.delete_matched(/\Afo/)

      assert_false cache.exist?("foo")
      assert_true cache.exist?("fu")
      assert_true cache.exist?("bar\nfoo")
      assert_true cache.exist?("foo", namespace: "other")
    end
  end

  def test_delete_matched_with_callable_namespace_and_case_insensitive_pattern
    [ -> { "tester" }, -> { "tester" }.method(:call) ].each do |namespace|
      each_namespaced_store(namespace: namespace) do |cache|
        cache.write("foo", "bar")
        cache.write("fu", "baz")
        cache.write("foo", "upper", namespace: "TESTER")

        cache.delete_matched(/\AFO/i)

        assert_false cache.exist?("foo")
        assert_true cache.exist?("fu")
        assert_true cache.exist?("foo", namespace: "TESTER")
      end
    end
  end

  def test_delete_matched_with_alternation_and_extended_mode_patterns
    each_namespaced_store(namespace: "ns") do |cache|
      cache.write("foo", 1)
      cache.write("bar", 2)
      cache.write("xbar", 3)
      cache.write("bar", 4, namespace: "other")
      cache.write("xbar", 5, namespace: "other")

      cache.delete_matched(/\Afoo|bar/)

      assert_false cache.exist?("foo")
      assert_false cache.exist?("bar")
      assert_false cache.exist?("xbar")
      assert_true cache.exist?("bar", namespace: "other")
      assert_true cache.exist?("xbar", namespace: "other")

      cache.write("foo", 1)
      cache.write("bar", 2)
      cache.write("xbar", 3)

      cache.delete_matched(/\Afoo|\Abar/)

      assert_false cache.exist?("foo")
      assert_false cache.exist?("bar")
      assert_true cache.exist?("xbar")
      assert_true cache.exist?("bar", namespace: "other")

      cache.write("foo", 1)
      cache.write("foo", 3, namespace: "other")

      cache.delete_matched(/\Afoo # match foo/x)

      assert_false cache.exist?("foo")
      assert_true cache.exist?("xbar")
      assert_true cache.exist?("foo", namespace: "other")
    end
  end

  def test_delete_matched_instrumentation_includes_namespace
    each_namespaced_store(namespace: -> { "tester" }) do |cache|
      events = []
      callback = ->(*, payload) { events << payload }

      ActiveSupport::Notifications.subscribed(callback, "cache_delete_matched.active_support") do
        cache.delete_matched(/\Afo/)
        cache.delete_matched(/\Afo/, namespace: nil)
      end

      assert_equal [ "/\\Afo/", "/\\Afo/" ], events.map { |e| e[:key] }
      assert_equal "tester", events[0][:namespace]
      assert_not events[1].key?(:namespace)
    end
  end

  def test_delete_matched_key
    cache = ActiveSupport::Cache.lookup_store(:memory_store, namespace: "foo")
    cache.write("foo", "bar")
    cache.write("fu", "baz")
    cache.delete_matched(/OO/i)
    assert_false cache.exist?("foo")
    assert_true cache.exist?("fu")
  end

  private
    def each_namespaced_store(namespace:)
      Dir.mktmpdir do |dir|
        yield ActiveSupport::Cache.lookup_store(:memory_store, namespace: namespace)
        yield ActiveSupport::Cache.lookup_store(:file_store, dir, namespace: namespace)
      end
    end
end
