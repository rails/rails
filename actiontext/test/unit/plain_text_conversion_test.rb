# frozen_string_literal: true

require "test_helper"

class ActionText::PlainTextConversionTest < ActiveSupport::TestCase
  test "<p> tags are separated by two new lines" do
    assert_converted_to(
      "Hello world!\n\nHow are you?",
      "<p>Hello world!</p><p>How are you?</p>"
    )
  end

  test "<blockquote> tags are separated by two new lines" do
    assert_converted_to(
      "“Hello world!”\n\n“How are you?”",
      "<blockquote>Hello world!</blockquote><blockquote>How are you?</blockquote>"
    )
  end

  test "<blockquote> tag with whitespace" do
    assert_converted_to(
      "   “Hello world!” ",
      "<blockquote>   Hello world! </blockquote>"
    )
  end

  test "<blockquote> tag with only whitespace" do
    assert_converted_to(
      "“”",
      "<blockquote> </blockquote>"
    )
  end

  test "<ol> tags are separated by two new lines" do
    assert_converted_to(
      "Hello world!\n\n1. list1\n\n1. list2\n\nHow are you?",
      "<p>Hello world!</p><ol><li>list1</li></ol><ol><li>list2</li></ol><p>How are you?</p>"
    )
  end

  test "<ul> tags are separated by two new lines" do
    assert_converted_to(
      "Hello world!\n\n• list1\n\n• list2\n\nHow are you?",
      "<p>Hello world!</p><ul><li>list1</li></ul><ul><li>list2</li></ul><p>How are you?</p>"
    )
  end

  test "<h1> tags are separated by two new lines" do
    assert_converted_to(
      "Hello world!\n\nHow are you?",
      "<h1>Hello world!</h1><div>How are you?</div>"
    )
  end

  test "<h2> through <h6> tags are separated by two new lines" do
    (2..6).each do |level|
      assert_converted_to(
        "Hello world!\n\nHow are you?",
        "<h#{level}>Hello world!</h#{level}><div>How are you?</div>"
      )
    end
  end

  test "<pre> tags are separated by two new lines and keep their line breaks" do
    assert_converted_to(
      "Run this:\n\nbin/setup\n  bin/dev\n\nThen visit the app.",
      "<p>Run this:</p><pre>bin/setup\n  bin/dev</pre><p>Then visit the app.</p>"
    )
  end

  test "<li> tags are separated by one new line" do
    assert_converted_to(
      "• one\n• two\n• three",
      "<ul><li>one</li><li>two</li><li>three</li></ul>"
    )
  end

  test "<li> tags without a parent list" do
    assert_converted_to(
      "• one\n• two\n• three",
      "<li>one</li><li>two</li><li>three</li>"
    )
  end

  test "basic nested <ul> tags are indented" do
    assert_converted_to(
      "• Item 1\n  • Item 2",
      "<ul><li>Item 1<ul><li>Item 2</li></ul></li></ul>"
    )
  end

  test "basic nested <ol> tags are indented" do
    assert_converted_to(
      "1. Item 1\n  1. Item 2",
      "<ol><li>Item 1<ol><li>Item 2</li></ol></li></ol>"
    )
  end

  test "<ol> items are numbered in order" do
    items = 1..120

    assert_converted_to(
      items.map { |n| "#{n}. Item #{n}" }.join("\n"),
      "<ol>#{items.map { |n| "<li>Item #{n}</li>" }.join}</ol>"
    )
  end

  test "<ol> items are numbered by position among their sibling elements" do
    assert_converted_to(
      "1. a\nx\n\n3. b\n\n  • u\n\n5. c",
      "<ol><li>a</li><p>x</p><li>b</li><ul><li>u</li></ul><li>c</li></ol>"
    )
  end

  test "<ol> numbering ignores text, whitespace, and comment siblings" do
    fragment = Nokogiri::HTML5::DocumentFragment.parse(
      "<ol>\n<!-- first -->before<li>one</li>\n<!-- second -->between<li>two</li></ol>"
    )

    assert_equal "before1. one\nbetween2. two", ActionText::PlainTextConversion.node_to_plain_text(fragment)
  end

  test "<li> inside a non-list parent is numbered among that parent's element children" do
    fragment = Nokogiri::HTML5::DocumentFragment.parse(
      "<ol><li>outer</li><div><span>prefix</span><li>inner one</li><li>inner two</li></div></ol>"
    )

    assert_equal "1. outer\nprefix2. inner one\n3. inner two", ActionText::PlainTextConversion.node_to_plain_text(fragment)
  end

  test "an attached <li> retains its sibling position when converted on its own" do
    fragment = Nokogiri::HTML5::DocumentFragment.parse("<ol><li>one</li><span>other</span><li>two</li></ol>")
    item = fragment.css("li").last

    assert_equal "3. two", ActionText::PlainTextConversion.node_to_plain_text(item)
  end

  test "<ol> items are renumbered when the same document is converted again" do
    fragment = Nokogiri::HTML5::DocumentFragment.parse("<ol><li>one</li><li>two</li></ol>")
    assert_equal "1. one\n2. two", ActionText::PlainTextConversion.node_to_plain_text(fragment)

    fragment.at_css("ol").prepend_child("<li>zero</li>")
    assert_equal "1. zero\n2. one\n3. two", ActionText::PlainTextConversion.node_to_plain_text(fragment)
  end

  test "complex nested / mixed list tags are indented" do
    assert_converted_to(
      "• Item 0\n• Item 1\n  • Item A\n    1. Item i\n    2. Item ii\n  • Item B\n    • Item i\n• Item 2",
      "<ul><li>Item 0</li><li>Item 1<ul><li>Item A<ol><li>Item i</li><li>Item ii</li></ol></li><li>Item B<ul><li>Item i</li></ul></li></ul></li><li>Item 2</li></ul>"
    )
  end

  test "<br> tags are separated by one new line" do
    assert_converted_to(
      "Hello world!\none\ntwo\nthree",
      "<p>Hello world!<br>one<br>two<br>three</p>"
    )
  end

  test "<div> tags are separated by one new line" do
    assert_converted_to(
      "Hello world!\nHow are you?",
      "<div>Hello world!</div><div>How are you?</div>"
    )
  end

  test "<figcaption> tags are converted to their plain-text representation" do
    assert_converted_to(
      "Hello world! [A condor in the mountain]",
      "Hello world! <figcaption>A condor in the mountain</figcaption>"
    )
  end

  test "<action-text-attachment> tags are converted to their plain-text representation" do
    assert_converted_to(
      "Hello world! [Cat]",
      'Hello world! <action-text-attachment url="http://example.com/cat.jpg" content-type="image" caption="Cat"></action-text-attachment>'
    )
  end

  test "deeply nested tags are converted" do
    assert_converted_to(
      "Hello world!\nHow are you?",
      ActionText::Fragment.wrap("<div>Hello world!</div><div></div>").tap do |fragment|
        node = fragment.source.children.last
        10_000.times do
          child = node.clone
          child.parent = node
          node = child
        end
        node.inner_html = "How are you?"
      end
    )
  end

  test "preserves non-linebreak whitespace after text" do
    assert_converted_to(
      "Hello world!",
      "<div><strong>Hello </strong>world!</div>"
    )
  end

  test "preserves trailing linebreaks after text" do
    assert_converted_to(
      "Hello\nHow are you?",
      "<strong>Hello<br></strong>How are you?"
    )
  end

  test "script tags are ignored" do
    assert_converted_to(
      "Hello world!",
      <<~HTML
        <script type="javascript">
          console.log("message");
        </script>
        <div><strong>Hello </strong>world!</div>
      HTML
    )
  end

  test "style tags are ignored" do
    assert_converted_to(
      "Hello world!",
      <<~HTML
        <style type="text/css">
          body { color: red; }
        </style>
        <div><strong>Hello </strong>world!</div>
      HTML
    )
  end

  private
    def assert_converted_to(plain_text, html)
      assert_equal plain_text, ActionText::Content.new(html).to_plain_text
    end
end
