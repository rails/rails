# frozen_string_literal: true

require "test_helper"

class ActionText::AttachmentTest < ActiveSupport::TestCase
  include Rails::Dom::Testing::Assertions::DomAssertions

  test "from_attachable" do
    attachment = ActionText::Attachment.from_attachable(attachable, caption: "Captioned")
    assert_equal attachable, attachment.attachable
    assert_equal "Captioned", attachment.caption
  end

  test "from_attachable with alt" do
    attachment = ActionText::Attachment.from_attachable(attachable, alt: "A racecar on a track")
    assert_equal "A racecar on a track", attachment.alt
  end

  test "from_attachable with empty alt" do
    attachment = ActionText::Attachment.from_attachable(attachable, alt: "")
    assert_equal "", attachment.alt
  end

  test "from_attributes with empty alt and nil alt" do
    empty_alt = ActionText::Attachment.from_attributes(url: "https://example.com/racecar.jpg", content_type: "image/jpeg", alt: "")
    assert_equal "", empty_alt.alt

    nil_alt = ActionText::Attachment.from_attributes(url: "https://example.com/racecar.jpg", content_type: "image/jpeg", alt: nil)
    assert_nil nil_alt.alt
  end

  test "alt is nil when unset" do
    assert_nil ActionText::Attachment.from_attachable(attachable).alt
  end

  test "alt and caption are independent" do
    attachment = ActionText::Attachment.from_attachable(attachable, alt: "A racecar on a track", caption: "Vroom vroom")
    assert_equal "A racecar on a track", attachment.alt
    assert_equal "Vroom vroom", attachment.caption
  end

  test "alt survives being rebuilt with full attributes" do
    attachment = attachment_from_html(%Q(<action-text-attachment sgid="#{attachable.attachable_sgid}" alt="A racecar on a track"></action-text-attachment>))
    assert_equal "A racecar on a track", attachment.with_full_attributes.alt
  end

  test "empty alt survives being rebuilt with full attributes" do
    attachment = attachment_from_html(%Q(<action-text-attachment sgid="#{attachable.attachable_sgid}" alt=""></action-text-attachment>))
    assert_equal "", attachment.with_full_attributes.alt
  end

  test "proxies missing methods to attachable" do
    attachable.instance_eval { def proxied; "proxied"; end }
    attachment = ActionText::Attachment.from_attachable(attachable)
    assert_equal "proxied", attachment.proxied
  end

  test "proxies #to_param to attachable" do
    attachment = ActionText::Attachment.from_attachable(attachable)
    assert_equal attachable.to_param, attachment.to_param
  end

  test "cache_key_with_version differs for attachments of the same attachable with different content" do
    one = ActionText::Attachment.from_attachable(attachable, caption: "One")
    two = ActionText::Attachment.from_attachable(attachable, caption: "Two")

    assert_not_equal one.cache_key_with_version, two.cache_key_with_version
  end

  test "cache_key_with_version includes the attachable's cache version" do
    person = Person.create! name: "Javan"
    attachment = ActionText::Attachment.from_attachable(person)

    assert_equal "#{attachment.cache_key}-#{person.cache_version}", attachment.cache_key_with_version
  end

  test "converts to TrixAttachment" do
    attachment = attachment_from_html(%Q(<action-text-attachment sgid="#{attachable.attachable_sgid}" caption="Captioned"></action-text-attachment>))

    trix_attachment = assert_deprecated(ActionText.deprecator) { attachment.to_trix_attachment }
    assert_kind_of ActionText::TrixAttachment, trix_attachment

    assert_equal attachable.attachable_sgid, trix_attachment.attributes["sgid"]
    assert_equal attachable.attachable_content_type, trix_attachment.attributes["contentType"]
    assert_equal attachable.filename.to_s, trix_attachment.attributes["filename"]
    assert_equal attachable.byte_size, trix_attachment.attributes["filesize"]
    assert_equal "Captioned", trix_attachment.attributes["caption"]

    assert_nil ActionText.deprecator.silence { attachable.to_trix_content_attachment_partial_path }
    assert_nil attachable.to_editor_content_attachment_partial_path
    assert_nil trix_attachment.attributes["content"]
  end

  test "converts to TrixAttachment with content" do
    attachable = Person.create! name: "Javan"
    attachment = attachment_from_html(%Q(<action-text-attachment sgid="#{attachable.attachable_sgid}"></action-text-attachment>))

    trix_attachment = assert_deprecated(ActionText.deprecator) { attachment.to_trix_attachment }
    assert_kind_of ActionText::TrixAttachment, trix_attachment

    assert_equal attachable.attachable_sgid, trix_attachment.attributes["sgid"]
    assert_equal attachable.attachable_content_type, trix_attachment.attributes["contentType"]

    assert_not_nil ActionText.deprecator.silence { attachable.to_trix_content_attachment_partial_path }
    assert_not_nil attachable.to_editor_content_attachment_partial_path
    assert_not_nil trix_attachment.attributes["content"]
  end

  test "converts to plain text" do
    assert_equal "[Vroom vroom]", ActionText::Attachment.from_attachable(attachable, caption: "Vroom vroom").to_plain_text
    assert_equal "[racecar.jpg]", ActionText::Attachment.from_attachable(attachable).to_plain_text
  end

  test "converts HTML content attachment" do
    attachment = attachment_from_html('<action-text-attachment content-type="text/html" content="abc"></action-text-attachment>')
    attachable = attachment.attachable

    assert_kind_of ActionText::Attachables::ContentAttachment, attachable
    assert_equal "text/html", attachable.content_type
    assert_equal "abc", attachable.content

    trix_attachment = assert_deprecated(ActionText.deprecator) { attachment.to_trix_attachment }
    assert_kind_of ActionText::TrixAttachment, trix_attachment

    assert_equal "text/html", trix_attachment.attributes["contentType"]
    assert_equal "abc", trix_attachment.attributes["content"]
  end

  test "renders content attachment" do
    html = '<action-text-attachment content-type="text/html" content="&lt;p&gt;abc&lt;/p&gt;"></action-text-attachment>'
    attachment = attachment_from_html(html)
    attachable = attachment.attachable

    ActionText::Content.with_renderer MessagesController.renderer do
      assert_equal "<p>abc</p>", attachable.to_html.strip
    end
  end

  test "to_trix_html sanitizes action-text HTML content attachment" do
    attachment = ActionText::Content.new("<action-text-attachment content-type=\"text/html\" content=\"<img src=. onerror='alert(location)' />\"></action-text-attachment>")
    attachment_to_trix_html = assert_deprecated(ActionText.deprecator) { attachment.to_trix_html }

    assert_dom_equal "<figure data-trix-attachment=\"{&quot;contentType&quot;:&quot;text/html&quot;,&quot;content&quot;:&quot;<img src=\\&quot;.\\&quot;>&quot;}\"></figure>", attachment_to_trix_html
  end

  test "defaults trix partial to model partial" do
    attachable = Page.create! title: "Homepage"
    assert_equal "pages/page", assert_deprecated(ActionText.deprecator) { attachable.to_trix_content_attachment_partial_path }
    assert_equal "pages/page", attachable.to_editor_content_attachment_partial_path
  end

  test "inspect shows attachable" do
    attachment = ActionText::Attachment.from_attachable(attachable)

    assert_match(/\A#<ActionText::Attachment:0x[0-9a-f]+ @attachable=/, attachment.inspect)
  end

  private
    def attachment_from_html(html)
      ActionText::Content.new(html).attachments.first
    end

    def attachable
      @attachment ||= create_file_blob(filename: "racecar.jpg", content_type: "image/jpeg")
    end
end
