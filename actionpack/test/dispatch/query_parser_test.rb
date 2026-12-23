# frozen_string_literal: true

require "abstract_unit"

class QueryParserTest < ActiveSupport::TestCase
  test "simple query string" do
    assert_equal [["foo", "bar"], ["baz", "quux"]], parsed_pairs("foo=bar&baz=quux")
  end

  test "query string with empty and missing values" do
    assert_equal [["foo", "bar"], ["empty", ""], ["missing", nil], ["baz", "quux"]], parsed_pairs("foo=bar&empty=&missing&baz=quux")
  end

  test "custom separator" do
    assert_equal [["foo", "bar"], ["baz", "quux"]], parsed_pairs("foo=bar;baz=quux", ";")
  end

  test "non-standard separator" do
    assert_equal [["foo", "bar"], ["baz", "quux"]], parsed_pairs("foo=bar/baz=quux", "/")
  end

  test "mixed separators" do
    assert_equal [["a", "aa"], ["b", "bb"], ["c", "cc"]], parsed_pairs("a=aa&b=bb;c=cc", "&;")
  end

  test "defaults to ampersand separator only" do
    assert_equal [["a", "aa"], ["b", "bb;c=cc"]], parsed_pairs("a=aa&b=bb;c=cc")
  end

  test "escaped keys and values" do
    assert_equal [["caf\u00E9 []", "a+b&c=\u00FC"], ["%", " "]], parsed_pairs("caf%C3%a9+%5B%5D=a%2Bb%26c%3D%C3%BC&%25=+")
  end

  test "spaces after a separator are skipped" do
    assert_equal [[" a", "1 "], ["b", " 2"]], parsed_pairs(" a=1 &  b= 2")
  end

  test "values are UTF-8 even when their bytes aren't" do
    (_, value), * = parsed_pairs("a=%FF".b)

    assert_equal Encoding::UTF_8, value.encoding
    assert_not_predicate value, :valid_encoding?
  end

  test "malformed escapes raise" do
    error = assert_raises(ArgumentError) { parsed_pairs("a=1&b=%zz") }
    assert_equal "invalid %-encoding (%zz)", error.message
  end

  private
    def parsed_pairs(query, separator = nil)
      ActionDispatch::QueryParser.each_pair(query, separator).to_a
    end
end
