# frozen_string_literal: true

require "test_helper"

class ActionText::FragmentTest < ActiveSupport::TestCase
  test "find_all finds the same nodes as searching each top-level node" do
    fragment = ActionText::Fragment.from_html(<<~HTML)
      <p class="a">a <b>b</b></p>text<div><p>c</p><div><p class="a">d</p></div></div>
      <svg class="a"><foo-bar>e</foo-bar></svg><foo-bar></foo-bar>
    HTML

    [ "p", "b", "P", "foo-bar", "none", "[class]", "p[class]", "div > p", "p, b", "p:first-child" ].each do |selector|
      assert_equal fragment.source.css(selector).to_a, fragment.find_all(selector).to_a, selector
    end
  end

  test "find_all with an empty fragment and with an element" do
    assert_empty ActionText::Fragment.from_html("").find_all("p")

    div = ActionText::Fragment.from_html("<p>a</p><div><p>b</p></div>").source.at_css("div")
    assert_equal [ "b" ], ActionText::Fragment.new(div).find_all("p").map(&:text)
  end
end
