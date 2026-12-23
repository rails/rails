# frozen_string_literal: true

require "test_helper"

class ActionText::FragmentTest < ActiveSupport::TestCase
  HTML = <<~HTML.strip
    <p id="1" class="x">a <b id="2">b</b></p>text<div id="3"><p id="4">c</p><div id="5"><p id="6" class="x">d</p></div></div><p id="7">e</p><svg id="8" class="x"><foo-bar id="9">f</foo-bar></svg><foo-bar id="10"></foo-bar>
  HTML

  test "find_all finds the same nodes in the same order as a search of each top-level node" do
    fragment = ActionText::Fragment.from_html(HTML)

    [ "p", "b", "P", "[class]", "p[class]", "p[class=x]", "[id=6]", "foo-bar", "none", "div > p", "p, b", "p:first-child", "div:has(p)", :p ].each do |selector|
      assert_equal fragment.source.css(selector.to_s).to_a, fragment.find_all(selector).to_a, selector.inspect
    end
  end

  test "find_all with an empty fragment and with an element" do
    assert_empty ActionText::Fragment.from_html("").find_all("p")

    element = ActionText::Fragment.from_html(HTML).source.at_css("div")
    assert_equal %w[ 4 6 ], ActionText::Fragment.new(element).find_all("p").map { |node| node["id"] }
  end

  test "replace leaves the original as it was" do
    fragment = ActionText::Fragment.from_html(HTML)

    assert_equal HTML, fragment.replace("i") { "x" }.to_html
    assert_equal HTML.sub('<b id="2">b</b>', "x"), fragment.replace("b") { "x" }.to_html
    assert_equal HTML, fragment.to_html
  end

  test "replace doesn't reuse HTML made before the source changed" do
    fragment = ActionText::Fragment.from_html("<p>a</p>")
    fragment.to_html
    fragment.source.at_css("p").content = "b"

    assert_equal "<p>b</p>", fragment.replace("i") { "x" }.to_html
  end

  test "content doesn't share a tree that it was given" do
    source = ActionText::Fragment.from_html("<p>a</p>").source
    contents = [ source, ActionText::Fragment.new(source) ].map { |tree| ActionText::Content.new(tree) }
    source.at_css("p").content = "b"

    assert_equal [ "<p>a</p>" ] * 2, contents.map(&:to_html)
  end

  test "an editor that changes its fragment in place doesn't change the content" do
    editor = Class.new(ActionText::Editor) do
      def as_editable(fragment)
        fragment.source.css("p").each { |node| node["class"] = "editable" }
        fragment
      end
    end.new
    content = ActionText::Content.new("<p>a</p>")
    previous, ActionText::RichText.editor = ActionText::RichText.editor, editor

    assert_equal '<p class="editable">a</p>', content.to_editor_html
    assert_equal "<p>a</p>", content.to_html
  ensure
    ActionText::RichText.editor = previous
  end
end
