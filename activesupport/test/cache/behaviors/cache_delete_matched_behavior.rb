# frozen_string_literal: true

module CacheDeleteMatchedBehavior
  def test_delete_matched
    @cache.write("foo", "bar")
    @cache.write("fu", "baz")
    @cache.write("foo/bar", "baz")
    @cache.write("fu/baz", "bar")
    @cache.delete_matched(/oo/)
    assert_false @cache.exist?("foo")
    assert_true @cache.exist?("fu")
    assert_false @cache.exist?("foo/bar")
    assert_true @cache.exist?("fu/baz")
  end
end
