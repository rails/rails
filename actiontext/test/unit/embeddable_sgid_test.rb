# frozen_string_literal: true

require "test_helper"

class ActionText::EmbeddableSgidTest < ActiveSupport::TestCase
  setup do
    @blob = create_file_blob(filename: "racecar.jpg", content_type: "image/jpeg")
  end

  test "the sgid from rendered content does not embed the blob in another record" do
    victim = Message.create!(subject: "Private", content: attachment_html(@blob.attachable_sgid))

    [ victim.content.to_s, victim.content.body.to_html, victim.reload.content.to_s, victim.content.to_editor_html ].each do |html|
      attacker = Message.create!(subject: "Mine now", content: attachment_html(sgid_in(html)))

      assert_equal [ @blob ], attacker.content.body.attachables
      assert_empty attacker.reload.content.embeds
    end
  end

  test "saving content again does not turn a displayable sgid into an embeddable one" do
    message = Message.create!(subject: "Mine now", content: attachment_html(displayable_sgid))

    2.times do
      message = Message.find(message.id)
      message.update!(content: message.content.to_editor_html)
      assert_empty message.reload.content.embeds
    end
  end

  test "attachable_sgid embeds the blob and is not stored" do
    message = Message.create!(subject: "Greetings", content: attachment_html(@blob.attachable_sgid))

    assert_equal [ @blob ], message.reload.content.embeds.map(&:blob)
    assert_equal displayable_sgid, sgid_in(message.content.body.to_html)
  end

  test "blobs stay embedded when editing" do
    message = Message.create!(subject: "Greetings", content: attachment_html(@blob.attachable_sgid))
    added = create_file_blob(filename: "racecar.jpg", content_type: "image/jpeg")

    message = Message.find(message.id)
    message.update!(content: message.content.to_editor_html + attachment_html(added.attachable_sgid))

    assert_equal [ @blob, added ].to_set, message.reload.content.embeds.map(&:blob).to_set
  end

  test "attachable_sgid is preserved until the content is saved" do
    message = Message.new(subject: "Greetings", content: attachment_html(@blob.attachable_sgid))
    assert_predicate message, :valid?

    assert_equal @blob.attachable_sgid, sgid_in(message.content.to_editor_html)
    assert_equal displayable_sgid, sgid_in(message.content.to_s)
  end

  test "content that is not stored in a RichText renders with displayable sgids" do
    content = ActionText::Content.new(attachment_html(@blob.attachable_sgid) + attachment_html(@blob.attachable_sgid, presentation: "gallery"))

    assert_equal [ displayable_sgid ], content.to_s.scan(/sgid="([^"]+)"/).flatten.uniq
  end

  test "appending attachables repeatedly embeds all of the blobs" do
    other_blob = create_file_blob(filename: "racecar.jpg", content_type: "image/jpeg")
    content = ActionText::Content.new("Hello").append_attachables(@blob).append_attachables(other_blob)
    message = Message.create!(subject: "Greetings", content: content)

    assert_equal [ @blob, other_blob ].to_set, message.reload.content.embeds.map(&:blob).to_set
  end

  test "copying rich text embeds the same blobs" do
    original = Message.create!(subject: "Greetings", content: attachment_html(@blob.attachable_sgid)).reload

    copy = Message.create!(subject: "Copy", content: original.content)
    assert_equal [ @blob ], copy.reload.content.embeds.map(&:blob)

    duplicate = original.content.dup
    duplicate.update!(record: Message.create!(subject: "Duplicate"))
    assert_equal [ @blob ], duplicate.reload.embeds.map(&:blob)
  end

  test "copying rich text does not embed blobs which the original only refers to" do
    original = Message.create!(subject: "Mine now", content: attachment_html(displayable_sgid)).reload
    copy = Message.create!(subject: "Copy", content: original.content)

    assert_empty copy.reload.content.embeds
  end

  test "from_attachable_sgid accepts both sgids" do
    sgids = [ @blob.attachable_sgid, displayable_sgid ]
    assert_not_equal(*sgids)

    sgids.each { |sgid| assert_equal @blob, ActionText::Attachable.from_attachable_sgid(sgid) }
    assert_equal [ @blob, @blob ], ActionText::Attachable.from_attachable_sgid(sgids)
    assert_raises(ActiveRecord::RecordNotFound) { ActionText::Attachable.from_attachable_sgid("missing") }
    assert_raises(ActiveRecord::RecordNotFound) { Person.from_attachable_sgid(@blob.attachable_sgid) }
  end

  test "any sgid embeds the blob when embeddable sgids are not required" do
    embeddable_sgid = @blob.attachable_sgid

    ActionText.with(require_embeddable_sgid: false) do
      assert_equal displayable_sgid, @blob.attachable_sgid

      [ embeddable_sgid, displayable_sgid ].each do |sgid|
        message = Message.create!(subject: "Greetings", content: attachment_html(sgid))

        assert_equal [ @blob ], message.reload.content.embeds.map(&:blob)
        assert_equal displayable_sgid, sgid_in(message.content.body.to_html)
      end
    end
  end

  private
    def attachment_html(sgid, **attributes)
      ActionText::HtmlConversion.create_element("action-text-attachment", { sgid: sgid, **attributes }).to_html
    end

    def displayable_sgid
      @blob.to_sgid(expires_in: nil, for: ActionText::Attachable::LOCATOR_NAME).to_s
    end

    def sgid_in(html)
      CGI.unescapeHTML(html)[/sgid"?[=:]"([^"]+)"/, 1]
    end
end
