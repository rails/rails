# frozen_string_literal: true

require "test_helper"

class ActionText::ContentTest < ActiveSupport::TestCase
  include Rails::Dom::Testing::Assertions::DomAssertions

  test "equality" do
    html = "<div>test</div>"
    content = content_from_html(html)
    assert_equal content, content_from_html(html)
    assert_not_equal content, html
  end

  test "marshal serialization" do
    content = content_from_html("Hello!")
    assert_equal content, Marshal.load(Marshal.dump(content))
  end

  test "roundtrips HTML without additional newlines" do
    html = "<div>a<br></div>"
    content = content_from_html(html)
    assert_equal html, content.to_html
  end

  test "extracts links" do
    html = '<a href="http://example.com/1">1</a><br><a href="http://example.com/1">1</a>'
    content = content_from_html(html)
    assert_equal ["http://example.com/1"], content.links
  end

  test "extracts attachables" do
    attachable = create_file_blob(filename: "racecar.jpg", content_type: "image/jpeg")
    html = %Q(<action-text-attachment sgid="#{attachable.attachable_sgid}" caption="Captioned"></action-text-attachment>)

    content = content_from_html(html)
    assert_equal 1, content.attachments.size

    attachment = content.attachments.first
    assert_equal "Captioned", attachment.caption
    assert_equal attachable, attachment.attachable
  end

  test "extracts attachables in bulk with one query per model class" do
    blobs = 4.times.map { create_file_blob(filename: "racecar.jpg", content_type: "image/jpeg") }
    html = blobs.map { |blob| %Q(<action-text-attachment sgid="#{blob.attachable_sgid}"></action-text-attachment>) }.join

    content = ActionText::Content.new(html)
    assert_queries_count(1) do
      assert_equal blobs, content.attachables
    end
  end

  test "resolves attachables once per content instance across renders" do
    blobs = 4.times.map { create_file_blob(filename: "racecar.jpg", content_type: "image/jpeg") }
    html = blobs.map { |blob| %Q(<action-text-attachment sgid="#{blob.attachable_sgid}"></action-text-attachment>) }.join

    content = ActionText::Content.new(html)
    assert_queries_count(1) do
      content.to_plain_text
    end
    assert_queries_count(0) do
      content.to_plain_text
      content.attachables
    end
  end

  test "locates gallery attachables in bulk and once across rendering" do
    blobs = 3.times.map { create_file_blob(filename: "racecar.jpg", content_type: "image/jpeg") }
    html = "<div>#{blobs.map { |blob| %Q(<action-text-attachment sgid="#{blob.attachable_sgid}" presentation="gallery"></action-text-attachment>) }.join}</div>"

    content = ActionText::Content.new(html)
    assert_queries_count(1) do
      assert_equal blobs, content.gallery_attachments.map(&:attachable)

      rendered = content.render_attachments(&:node)
      rendered.render_attachment_galleries { |gallery| gallery.attachments.map(&:attachable) }
    end
  end

  test "extracts attachables in bulk from more than one GlobalID app" do
    external_attachable = Struct.new(:id) do
      include GlobalID::Identification
      include ActionText::Attachable
    end
    stub_const(Object, :ExternalAttachable, external_attachable, exists: false) do
      GlobalID::Locator.use(:external) { |gid, _options| ExternalAttachable.new(gid.model_id) }

      blob = create_file_blob(filename: "racecar.jpg", content_type: "image/jpeg")
      external = ExternalAttachable.new("1")
      sgids = [ blob.attachable_sgid, SignedGlobalID.create(external, app: "external", for: ActionText::Attachable::LOCATOR_NAME) ]
      html = sgids.map { |sgid| %Q(<action-text-attachment sgid="#{sgid}"></action-text-attachment>) }.join

      assert_equal [ blob, external ], ActionText::Content.new(html).attachables
      assert_equal [ external, blob ], ActionText::Content.new(sgids.reverse.map { |sgid| %Q(<action-text-attachment sgid="#{sgid}"></action-text-attachment>) }.join).attachables
    end
  ensure
    GlobalID::Locator.instance_variable_get(:@locators).delete("external")
  end

  test "extracts attachables when some cannot be located" do
    first = create_file_blob(filename: "racecar.jpg", content_type: "image/jpeg")
    destroyed = create_file_blob(filename: "racecar.jpg", content_type: "image/jpeg")
    last = create_file_blob(filename: "racecar.jpg", content_type: "image/jpeg")
    html = [ first, destroyed, last ].map { |blob| %Q(<action-text-attachment sgid="#{blob.attachable_sgid}"></action-text-attachment>) }.join
    destroyed.destroy!

    attachables = content_from_html(html).attachables

    assert_equal first, attachables.first
    assert_kind_of ActionText::Attachables::MissingAttachable, attachables.second
    assert_equal last, attachables.third
  end

  test "renders attachments the bulk lookup didn't locate through Attachment.from_node" do
    blob = create_file_blob(filename: "racecar.jpg", content_type: "image/jpeg")
    from_node = ActionText::Attachment.method(:from_node)
    content = content_from_html('<action-text-attachment content-type="application/vnd.example"></action-text-attachment>')

    attachables = []
    ActionText::Attachment.stub(:from_node, ->(node, attachable = nil) { from_node.(node, attachable || blob) }) do
      content.render_attachments { |attachment| attachables << attachment.attachable; attachment.node }
    end

    assert_equal [ blob ], attachables
  end

  test "an Attachable.from_node override sees attachables the bulk lookup located" do
    blobs = 2.times.map { create_file_blob(filename: "racecar.jpg", content_type: "image/jpeg") }
    html = "<div>#{blobs.map { |blob| %Q(<action-text-attachment sgid="#{blob.attachable_sgid}" presentation="gallery"></action-text-attachment>) }.join}</div>"
    hide = ->(node) { ActionText::Attachables::MissingAttachable.new(node["sgid"]) }

    ActionText::Attachable.stub(:from_node, hide) do
      content = ActionText::Content.new(html)
      rendered = []
      content.render_attachments { |attachment| rendered << attachment.attachable; attachment.node }

      [ content.attachables, content.attachments.map(&:attachable), rendered, content.gallery_attachments.map(&:attachable) ].each do |attachables|
        assert_equal 2, attachables.size
        assert attachables.all?(ActionText::Attachables::MissingAttachable)
      end
    end
  end

  test "an Attachment.from_node override picks the attachable for attachments the bulk lookup located" do
    blobs = 2.times.map { create_file_blob(filename: "racecar.jpg", content_type: "image/jpeg") }
    html = "<div>#{blobs.map { |blob| %Q(<action-text-attachment sgid="#{blob.attachable_sgid}" presentation="gallery"></action-text-attachment>) }.join}</div>"
    from_node = ActionText::Attachment.method(:from_node)
    hide = ->(node, attachable = nil) { from_node.(node, attachable || ActionText::Attachables::MissingAttachable.new(node["sgid"])) }

    ActionText::Attachment.stub(:from_node, hide) do
      content = ActionText::Content.new(html)
      rendered = []
      content.render_attachments { |attachment| rendered << attachment.attachable; attachment.node }

      [ content.attachments.map(&:attachable), rendered, content.gallery_attachments.map(&:attachable) ].each do |attachables|
        assert_equal 2, attachables.size
        assert attachables.all?(ActionText::Attachables::MissingAttachable)
      end
    end
  end

  test "Attachable.from_node returns the attachables the bulk lookup located without another query" do
    blobs = 2.times.map { create_file_blob(filename: "racecar.jpg", content_type: "image/jpeg") }
    html = blobs.map { |blob| %Q(<action-text-attachment sgid="#{blob.attachable_sgid}"></action-text-attachment>) }.join
    from_node = ActionText::Attachable.method(:from_node)
    returned = []

    ActionText::Attachable.stub(:from_node, ->(node) { from_node.(node).tap { |attachable| returned << attachable } }) do
      assert_queries_count(1) do
        assert_equal blobs, ActionText::Content.new(html).attachables
      end
    end

    assert_equal blobs, returned
  end

  test "a from_node call in the block given to render_attachments locates the attachable again" do
    person = Person.create! name: "Before"
    html = %Q(<action-text-attachment sgid="#{person.attachable_sgid}"></action-text-attachment>)

    names = []
    ActionText::Content.new(html).render_attachments(with_full_attributes: false) do |attachment|
      person.update!(name: "After")
      names << attachment.attachable.name << ActionText::Attachable.from_node(attachment.node).name
      attachment.node
    end

    assert_equal [ "Before", "After" ], names
  end

  test "a from_node call after an Attachment.from_node override raises locates the attachable again" do
    person = Person.create! name: "Before"
    html = %Q(<action-text-attachment sgid="#{person.attachable_sgid}"></action-text-attachment>)
    raised_for = nil

    ActionText::Attachment.stub(:from_node, ->(node, *) { raised_for = node; raise "hidden" }) do
      assert_raises(RuntimeError) { ActionText::Content.new(html).attachments }
    end

    person.update!(name: "After")
    assert_equal "After", ActionText::Attachable.from_node(raised_for).name
  end

  test "an Attachable.from_node override that reads another Content gets the attachable the bulk lookup located" do
    person, nested_person = Person.create!(name: "Before"), Person.create!(name: "Nested")
    html = %Q(<action-text-attachment sgid="#{person.attachable_sgid}"></action-text-attachment>)
    nested_html = %Q(<action-text-attachment sgid="#{nested_person.attachable_sgid}"></action-text-attachment>)
    from_node = ActionText::Attachable.method(:from_node)
    outer_node = nested_attachables = nil
    read_nested = ->(node) do
      outer_node ||= node
      if node.equal?(outer_node)
        nested_attachables = ActionText::Content.new(nested_html).attachables
        person.update!(name: "After")
      end
      from_node.(node)
    end

    ActionText::Attachable.stub(:from_node, read_nested) do
      assert_equal [ "Before" ], ActionText::Content.new(html).attachables.map(&:name)
    end

    assert_equal [ nested_person ], nested_attachables
  end

  test "a from_node call for another node with the same sgid locates the attachable again" do
    person = Person.create! name: "Before"
    html = %Q(<action-text-attachment sgid="#{person.attachable_sgid}"></action-text-attachment>)
    other_node = ActionText::Content.new(html).fragment.find_all(ActionText::Attachment.tag_name).first
    from_node = ActionText::Attachment.method(:from_node)
    names = []
    locate_other_node = ->(node, *args) do
      person.update!(name: "After")
      names << ActionText::Attachable.from_node(other_node).name
      from_node.(node, *args)
    end

    ActionText::Attachment.stub(:from_node, locate_other_node) do
      assert_equal [ "Before" ], ActionText::Content.new(html).attachments.map { |attachment| attachment.attachable.name }
    end

    assert_equal [ "After", "After" ], names
  end

  test "an Attachment.from_node override that replaces the node's sgid gets the attachable for the new sgid" do
    person, replacement = Person.create!(name: "Original"), Person.create!(name: "Replacement")
    html = %Q(<action-text-attachment sgid="#{person.attachable_sgid}"></action-text-attachment>)
    from_node = ActionText::Attachment.method(:from_node)
    replace_sgid = ->(node, *args) do
      node["sgid"] = replacement.attachable_sgid
      from_node.(node, *args)
    end

    ActionText::Attachment.stub(:from_node, replace_sgid) do
      assert_equal [ replacement ], ActionText::Content.new(html).attachments.map(&:attachable)
    end
  end

  test "renders attachments without an sgid before looking up the others" do
    person = Person.create! name: "Before"
    html = %Q(<action-text-attachment content-type="image" url="http://example.com/cat.jpg"></action-text-attachment><action-text-attachment sgid="#{person.attachable_sgid}"></action-text-attachment>)

    names = []
    ActionText::Content.new(html).render_attachments do |attachment|
      person.update!(name: "After") if names.empty?
      names << attachment.attachable.try(:name)
      attachment.node
    end

    assert_equal [ nil, "After" ], names
  end

  test "extracts remote image attachables" do
    html = '<action-text-attachment content-type="image" url="http://example.com/cat.jpg" width="100" height="100" caption="Captioned"></action-text-attachment>'

    content = content_from_html(html)
    assert_equal 1, content.attachments.size

    attachment = content.attachments.first
    assert_equal "Captioned", attachment.caption

    attachable = attachment.attachable
    assert_kind_of ActionText::Attachables::RemoteImage, attachable
    assert_equal "http://example.com/cat.jpg", attachable.url
    assert_equal "100", attachable.width
    assert_equal "100", attachable.height
  end

  test "treats image attachments with non-URL paths as missing" do
    html = '<action-text-attachment content-type="image/*" url="image.png" width="100" height="100"></action-text-attachment>'

    content = content_from_html(html)
    assert_equal 1, content.attachments.size

    attachable = content.attachments.first.attachable
    assert_kind_of ActionText::Attachables::MissingAttachable, attachable
  end

  test "identifies destroyed attachables as missing" do
    file = create_file_blob(filename: "racecar.jpg", content_type: "image/jpeg")
    html = %Q(<action-text-attachment sgid="#{file.attachable_sgid}"></action-text-attachment>)
    file.destroy!
    content = content_from_html(html)
    assert_equal 1, content.attachments.size

    attachable = content.attachments.first.attachable
    assert_kind_of ActionText::Attachables::MissingAttachable, attachable
    assert_equal file.class, attachable.model
    assert_equal ActionText::Attachables::MissingAttachable::DEFAULT_PARTIAL_PATH, attachable.to_partial_path
  end

  test "extracts missing attachables" do
    html = '<action-text-attachment sgid="missing"></action-text-attachment>'
    content = content_from_html(html)
    assert_equal 1, content.attachments.size

    attachable = content.attachments.first.attachable
    assert_kind_of ActionText::Attachables::MissingAttachable, attachable
    assert_nil attachable.model
  end

  test "converts missing attachables to plain text" do
    file = create_file_blob(filename: "racecar.jpg", content_type: "image/jpeg")
    html = %Q(<action-text-attachment sgid="#{file.attachable_sgid}"></action-text-attachment>)
    file.destroy!
    content = content_from_html(html)

    assert_equal "☒", content.to_plain_text
  end

  test "converts Trix-formatted attachments" do
    html = %Q(<figure data-trix-attachment='{"sgid":"123","contentType":"text/plain","width":100,"height":100}' data-trix-attributes='{"caption":"Captioned"}'></figure>)
    content = content_from_html(html)
    assert_equal 1, content.attachments.size
    assert_equal '<action-text-attachment sgid="123" content-type="text/plain" width="100" height="100" caption="Captioned"></action-text-attachment>', content.to_html
  end

  test "converts Trix-formatted attachments with custom tag name" do
    with_attachment_tag_name("arbitrary-tag") do
      html = %Q(<figure data-trix-attachment='{"sgid":"123","contentType":"text/plain","width":100,"height":100}' data-trix-attributes='{"caption":"Captioned"}'></figure>)
      content = content_from_html(html)
      assert_equal 1, content.attachments.size
      assert_equal '<arbitrary-tag sgid="123" content-type="text/plain" width="100" height="100" caption="Captioned"></arbitrary-tag>', content.to_html
    end
  end

  test "ignores Trix-formatted attachments with malformed JSON" do
    html = %Q(<div data-trix-attachment='{"sgid":"garbage...'></div>)
    content = content_from_html(html)
    assert_equal 0, content.attachments.size
  end

  test "minifies attachment markup" do
    html = '<action-text-attachment sgid="123"><div>HTML</div></action-text-attachment>'
    assert_equal '<action-text-attachment sgid="123"></action-text-attachment>', content_from_html(html).to_html
  end

  test "canonicalizes attachment gallery markup" do
    attachment_html = '<action-text-attachment sgid="1" presentation="gallery"></action-text-attachment><action-text-attachment sgid="2" presentation="gallery"></action-text-attachment>'
    html = %Q(<div class="attachment-gallery attachment-gallery--2">#{attachment_html}</div>)
    assert_equal "<div>#{attachment_html}</div>", content_from_html(html).to_html
  end

  test "canonicalizes attachment gallery markup with whitespace" do
    attachment_html = %Q(\n  <action-text-attachment sgid="1" presentation="gallery"></action-text-attachment>\n  <action-text-attachment sgid="2" presentation="gallery"></action-text-attachment>\n)
    html = %Q(<div class="attachment-gallery attachment-gallery--2">#{attachment_html}</div>)
    assert_equal "<div>#{attachment_html}</div>", content_from_html(html).to_html
  end

  test "canonicalizes nested attachment gallery markup" do
    attachment_html = '<action-text-attachment sgid="1" presentation="gallery"></action-text-attachment><action-text-attachment sgid="2" presentation="gallery"></action-text-attachment>'
    html = %Q(<blockquote><div class="attachment-gallery attachment-gallery--2">#{attachment_html}</div></blockquote>)
    assert_equal "<blockquote><div>#{attachment_html}</div></blockquote>", content_from_html(html).to_html
  end

  test "renders with layout when ApplicationController is not defined" do
    html = "<h1>Hello world</h1>"
    rendered = content_from_html(html).to_rendered_html_with_layout

    assert_includes rendered, html
    assert_match %r/\A#{Regexp.escape '<div class="trix-content">'}/, rendered
    assert_not defined?(::ApplicationController)
  end

  test "renders via render_in" do
    html = "<h1>Hello world</h1>"
    rendered = content_from_html(html).render_in(ActionController::Base.new.view_context)

    assert_includes rendered, html
    assert_match %r/\A#{Regexp.escape '<div class="trix-content">'}/, rendered
  end

  test "render_in passes locals through to attachment partials" do
    alice = people(:alice)
    html = %Q(<action-text-attachment sgid="#{alice.attachable_sgid}"></action-text-attachment>)

    ActionText::Content.with_renderer MessagesController.renderer do
      rendered = content_from_html(html).render_in(ActionController::Base.new.view_context, locals: { role: "admin" })
      assert_includes rendered, "Alice (admin)"
    end
  end

  test "does basic sanitization" do
    html = "<div onclick='action()'>safe<script>unsafe</script></div>"
    rendered = content_from_html(html).to_rendered_html_with_layout

    assert_not_includes rendered, "<script>"
    assert_not_includes rendered, "action"
  end

  test "does custom tag sanitization" do
    old_tags = ActionText::ContentHelper.allowed_tags
    old_attrs = ActionText::ContentHelper.allowed_attributes
    ActionText::ContentHelper.allowed_tags = ["div"] # not 'span'
    ActionText::ContentHelper.allowed_attributes = ["size"] # not 'class'

    html = "<div size='large' class='high'>safe<span>unsafe</span></div>"
    rendered = content_from_html(html).to_rendered_html_with_layout

    assert_includes rendered, "<div"
    assert_not_includes rendered, "<span"
    assert_includes rendered, "large"
    assert_not_includes rendered, "high"
  ensure
    ActionText::ContentHelper.allowed_tags = old_tags
    ActionText::ContentHelper.allowed_attributes = old_attrs
  end

  test "extra_allowed_tags permits additional tags on top of defaults" do
    html = "<div>safe<s>strikethrough</s></div>"

    rendered_without_extra = content_from_html(html).to_rendered_html_with_layout
    assert_not_includes rendered_without_extra, "<s>"

    with_extra_allowed_tags(["s"]) do
      rendered_with_extra = content_from_html(html).to_rendered_html_with_layout
      assert_includes rendered_with_extra, "<s>"
    end
  end

  test "extra_allowed_attributes permits additional attributes on top of defaults" do
    html = "<div data-custom='value' onclick='bad()'>safe</div>"

    rendered_without_extra = content_from_html(html).to_rendered_html_with_layout
    assert_not_includes rendered_without_extra, "data-custom"

    with_extra_allowed_attributes(["data-custom"]) do
      rendered_with_extra = content_from_html(html).to_rendered_html_with_layout
      assert_includes rendered_with_extra, "data-custom"
      assert_not_includes rendered_with_extra, "onclick"
    end
  end

  test "extra_allowed_tags are also added when allowed_tags is explicitly set" do
    with_extra_allowed_tags(["s"]) do
      old_tags = ActionText::ContentHelper.allowed_tags
      ActionText::ContentHelper.allowed_tags = ["div"]

      html = "<div>safe<s>extra</s></div>"
      rendered = content_from_html(html).to_rendered_html_with_layout

      assert_includes rendered, "<div"
      assert_includes rendered, "<s>"
    ensure
      ActionText::ContentHelper.allowed_tags = old_tags
    end
  end

  test "extra_allowed_attributes are also added when allowed_attributes is explicitly set" do
    with_extra_allowed_attributes(["data-custom"]) do
      old_attrs = ActionText::ContentHelper.allowed_attributes
      ActionText::ContentHelper.allowed_attributes = ["class"]

      html = "<div class='foo' data-custom='bar'>safe</div>"
      rendered = content_from_html(html).to_rendered_html_with_layout

      assert_includes rendered, "class"
      assert_includes rendered, "data-custom"
    ensure
      ActionText::ContentHelper.allowed_attributes = old_attrs
    end
  end

  test "sanitizes attachment markup for Trix" do
    html = '<action-text-attachment content="<img src=\&quot;.\&quot; onerror=alert>"></action-text-attachment>'
    trix_html = '<figure data-trix-attachment="{&quot;content&quot;:&quot;<img src=\\&quot;\\\\%22.\\\\%22\\&quot;>&quot;}"></figure>'
    content_to_trix_html = assert_deprecated(ActionText.deprecator) { content_from_html(html).to_trix_html }
    assert_dom_equal trix_html, content_to_trix_html.strip
  end

  test "removes content attribute if it's value is empty" do
    html = '<action-text-attachment sgid="123" content=""></action-text-attachment>'
    trix_html = '<figure data-trix-attachment="{&quot;sgid&quot;:&quot;123&quot;}"></figure>'
    content_to_trix_html = assert_deprecated(ActionText.deprecator) { content_from_html(html).to_trix_html }
    assert_equal trix_html, content_to_trix_html.strip
  end

  test "removes content attribute if it's value is empty after sanitization" do
    html = '<action-text-attachment sgid="123" content="<script></script>"></action-text-attachment>'
    trix_html = '<figure data-trix-attachment="{&quot;sgid&quot;:&quot;123&quot;}"></figure>'
    content_to_trix_html = assert_deprecated(ActionText.deprecator) { content_from_html(html).to_trix_html }
    assert_equal trix_html, content_to_trix_html.strip
  end

  test "does not add missing content attribute" do
    html = '<action-text-attachment sgid="123"></action-text-attachment>'
    trix_html = '<figure data-trix-attachment="{&quot;sgid&quot;:&quot;123&quot;}"></figure>'
    content_to_trix_html = assert_deprecated(ActionText.deprecator) { content_from_html(html).to_trix_html }
    assert_equal trix_html, content_to_trix_html.strip
  end

  test "renders with layout when in a new thread" do
    html = "<h1>Hello world</h1>"
    rendered = nil
    Thread.new { rendered = content_from_html(html).to_rendered_html_with_layout }.join

    assert_includes rendered, html
    assert_match %r/\A#{Regexp.escape '<div class="trix-content">'}/, rendered
  end

  test "replace certain nodes" do
    html = <<~HTML
      <div>
        <p>replace me</p>
        <p>ignore me</p>
      </div>
    HTML

    expected_html = <<~HTML
      <div>
        <p>replaced</p>
        <p>ignore me</p>
      </div>
    HTML

    content = content_from_html(html)
    replaced_fragment = content.fragment.replace("p") do |node|
      if node.text =~ /replace me/
        "<p>replaced</p>"
      else
        node
      end
    end

    assert_equal expected_html.strip, replaced_fragment.to_html
  end

  test "delegates pattern matching to Nokogiri" do
    content = ActionText::Content.new <<~HTML
      <h1 id="hello-world">Hello, world</h1>

      <div>The body</div>
    HTML

    content => [h1, div]

    assert_pattern { h1 => { name: "h1", content: "Hello, world", attributes: [{ name: "id", value: "hello-world" }] } }
    refute_pattern { h1 => { name: "h1", content: "Goodbye, world" } }
    assert_pattern { div => { content: "The body" } }
  end

  private
    def content_from_html(html)
      ActionText::Content.new(html).tap do |content|
        assert_nothing_raised { content.to_s }
      end
    end

    def with_attachment_tag_name(tag_name)
      previous_tag_name = ActionText::Attachment.tag_name
      ActionText::Attachment.tag_name = tag_name

      yield
    ensure
      ActionText::Attachment.tag_name = previous_tag_name
    end

    def with_extra_allowed_tags(tags)
      previous = ActionText::ContentHelper.extra_allowed_tags
      ActionText::ContentHelper.extra_allowed_tags = tags
      yield
    ensure
      ActionText::ContentHelper.extra_allowed_tags = previous
    end

    def with_extra_allowed_attributes(attributes)
      previous = ActionText::ContentHelper.extra_allowed_attributes
      ActionText::ContentHelper.extra_allowed_attributes = attributes
      yield
    ensure
      ActionText::ContentHelper.extra_allowed_attributes = previous
    end
end
