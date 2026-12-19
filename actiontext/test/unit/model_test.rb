# frozen_string_literal: true

require "test_helper"

class ActionText::ModelTest < ActiveSupport::TestCase
  include QueryHelpers

  test "html conversion" do
    message = Message.new(subject: "Greetings", content: "<h1>Hello world</h1>")
    assert_equal %Q(<div class="trix-content">\n  <h1>Hello world</h1>\n</div>\n), "#{message.content}"
  end

  test "rendering via render_in" do
    alice = people(:alice)
    html = %Q(<action-text-attachment sgid="#{alice.attachable_sgid}"></action-text-attachment>)
    message = Message.new(subject: "Greetings", content: html)
    view_context = ActionController::Base.new.view_context

    ActionText::Content.with_renderer MessagesController.renderer do
      rendered = view_context.render(message.content, role: "admin")
      assert_includes rendered, "Alice (admin)"
      assert_predicate rendered, :html_safe?
    end
  end

  test "rendering via render_in when body is nil" do
    message = Message.create!(subject: "Greetings")
    view_context = ActionController::Base.new.view_context

    assert_equal "", message.content.render_in(view_context)
    assert_equal "", view_context.render(message.content)
    assert_equal "", view_context.render(message.content, role: "admin")
  end

  test "plain text conversion" do
    message = Message.new(subject: "Greetings", content: "<h1>Hello world</h1>")
    assert_equal "Hello world", message.content.to_plain_text
  end

  test "without content" do
    assert_difference("ActionText::RichText.count" => 0) do
      message = Message.create!(subject: "Greetings")
      assert_true message.content.nil?
      assert_predicate message.content, :blank?
      assert_predicate message.content, :empty?
      assert_not message.content?
      assert_not message.content.present?
    end
  end

  test "with blank content" do
    assert_difference("ActionText::RichText.count" => 1) do
      message = Message.create!(subject: "Greetings", content: "")
      assert_not message.content.nil?
      assert_predicate message.content, :blank?
      assert_predicate message.content, :empty?
      assert_not message.content?
      assert_not message.content.present?
    end
  end

  test "embed extraction" do
    blob = create_file_blob(filename: "racecar.jpg", content_type: "image/jpeg")
    message = Message.create!(subject: "Greetings", content: ActionText::Content.new("Hello world").append_attachables(blob))
    assert_equal "racecar.jpg", message.content.embeds.first.filename.to_s
  end

  test "embed extraction only extracts file attachments" do
    remote_image_html = '<action-text-attachment content-type="image" url="http://example.com/cat.jpg"></action-text-attachment>'
    blob = create_file_blob(filename: "racecar.jpg", content_type: "image/jpeg")
    content = ActionText::Content.new(remote_image_html).append_attachables(blob)
    message = Message.create!(subject: "Greetings", content: content)
    assert_equal [ActionText::Attachables::RemoteImage, ActiveStorage::Blob], message.content.body.attachables.map(&:class)
    assert_equal [ActiveStorage::Attachment], message.content.embeds.map(&:class)
  end

  test "embed extraction deduplicates file attachments" do
    blob = create_file_blob(filename: "racecar.jpg", content_type: "image/jpeg")
    content = ActionText::Content.new("Hello world").append_attachables([ blob, blob ])

    assert_nothing_raised do
      Message.create!(subject: "Greetings", content: content)
    end
  end

  test "embed extraction occurs before validation" do
    blob = create_file_blob(filename: "racecar.jpg", content_type: "image/jpeg")
    content = ActionText::Content.new.append_attachables(blob)
    message = Message.build(subject: "Greetings", content: content)

    assert_changes -> { message.content.embeds.empty? }, from: true, to: false do
      message.content.validate
    end

    embeds = message.content.embeds
    assert_kind_of ActiveStorage::Attached::Many, embeds
    assert_kind_of ActiveStorage::Attachment, embeds.first
    assert_equal blob, embeds.first.blob
  end

  test "saving content" do
    message = Message.create!(subject: "Greetings", content: "<h1>Hello world</h1>")
    assert_equal "Hello world", message.content.to_plain_text
  end

  test "duplicating content" do
    message = Message.create!(subject: "Greetings", content: "<b>Hello!</b>")
    other_message = Message.create!(subject: "Greetings", content: message.content)

    assert_equal message.content.body.to_html, other_message.content.body.to_html
  end

  test "saving body" do
    message = Message.create(subject: "Greetings", body: "<h1>Hello world</h1>")
    assert_equal "Hello world", message.body.to_plain_text
  end

  test "saving content via nested attributes" do
    message = Message.create! subject: "Greetings", content: "<h1>Hello world</h1>",
      review_attributes: { author_name: "Marcia", content: "Nice work!" }
    assert_equal "Nice work!", message.review.content.to_plain_text
  end

  test "updating content via nested attributes" do
    message = Message.create! subject: "Greetings", content: "<h1>Hello world</h1>",
      review_attributes: { author_name: "Marcia", content: "Nice work!" }

    message.update! review_attributes: { id: message.review.id, content: "Great work!" }
    assert_equal "Great work!", message.review.reload.content.to_plain_text
  end

  test "building content lazily on existing record" do
    message = Message.create!(subject: "Greetings")

    assert_no_difference -> { ActionText::RichText.count } do
      assert_kind_of ActionText::RichText, message.content
    end
  end

  test "eager loading" do
    Message.create!(subject: "Subject", content: "<h1>Content</h1>")

    message = assert_queries_count(2) { Message.with_rich_text_content.last }
    assert_no_queries do
      assert_equal "Content", message.content.to_plain_text
    end
  end

  test "eager loading all rich text" do
    2.times do
      Message.create!(subject: "Subject", content: "<h1>Content</h1>", body: "<h2>Body</h2>")
    end

    message = assert_queries_count(3) do
      # 3 queries:
      # messages x 1
      # action texts (content) x 1
      # action texts (body) x 1
      Message.with_all_rich_text.to_a.last
    end

    assert_no_queries do
      assert_equal "Content", message.content.to_plain_text
      assert_equal "Body", message.body.to_plain_text
    end
  end

  test "with blank content and store_if_blank: false" do
    assert_difference("ActionText::RichText.count" => 0) do
      message = MessageWithoutBlanks.create!(subject: "Greetings", content: "")
      assert_true message.content.nil?
      assert_predicate message.content, :blank?
      assert_predicate message.content, :empty?
      assert_not message.content?
      assert_not message.content.present?
    end
  end

  test "if allowing blanks, updates rich text record on edit" do
    message = Message.create!(subject: "Greetings", content: "content")
    assert_difference("ActionText::RichText.count" => 0) do
      message.update(content: "")
    end
  end

  test "if disallowing blanks, deletes rich text record on edit" do
    message = MessageWithoutBlanks.create!(subject: "Greetings", content: "content")
    assert_difference("ActionText::RichText.count" => -1) do
      message.update(content: "")
    end
  end

  test "if disallowing blanks, keeps rich text record when content is set again before saving" do
    message = MessageWithoutBlanks.create!(subject: "Greetings", content: "content")
    message.content = ""
    message.content = "second thoughts"

    assert_no_changes "ActionText::RichText.count" do
      message.save!
    end
    assert_equal "second thoughts", message.reload.content.to_plain_text
  end

  test "if disallowing blanks, does not store rich text record when content is set and cleared before saving" do
    message = MessageWithoutBlanks.new(subject: "Greetings", content: "content")
    message.content = ""

    assert_no_changes "ActionText::RichText.count" do
      message.save!
    end
    assert_not message.reload.content?
  end

  test "if disallowing blanks, does not store rich text record when content is set and cleared with nil before saving" do
    message = MessageWithoutBlanks.new(subject: "Greetings", content: "content")
    message.content = nil

    assert_no_difference -> { ActionText::RichText.count } do
      message.save!
    end
  end

  test "if disallowing blanks, deletes rich text record on edit when rich text validates presence of body" do
    message = MessageWithoutBlanks.create!(subject: "Greetings", content: "content")
    # Validate this record only, so that the validation doesn't leak into other tests.
    message.content.singleton_class.validates :body, presence: true

    assert_difference -> { ActionText::RichText.count }, -1 do
      message.update!(content: "")
    end
  end

  test "if disallowing blanks, subclass can redeclare the attribute to allow blanks" do
    message = MessageWithoutBlanksRedeclaredWithBlanks.create!(subject: "Greetings", content: "content")

    assert_no_difference -> { ActionText::RichText.count } do
      message.update!(content: "")
    end
  end

  test "if disallowing blanks, deletes rich text record on edit with false" do
    message = MessageWithoutBlanks.create!(subject: "Greetings", content: "content")

    assert_difference -> { ActionText::RichText.count }, -1 do
      message.update!(content: false)
    end
  end

  test "if disallowing blanks, deletes rich text record on edit with an empty array" do
    message = MessageWithoutBlanks.create!(subject: "Greetings", content: "content")

    assert_difference -> { ActionText::RichText.count }, -1 do
      message.update!(content: [])
    end
  end

  test "if disallowing blanks, deletes rich text record on edit with blank rich text from another record" do
    message = MessageWithoutBlanks.create!(subject: "Greetings", content: "content")
    other_message = Message.create!(subject: "Greetings", content: "<div><br></div>")
    assert_predicate other_message.content, :blank?

    assert_difference -> { ActionText::RichText.count }, -1 do
      message.update!(content: other_message.content)
    end
  end

  test "if disallowing blanks, stores rich text record when content is set after saving blank content" do
    message = MessageWithoutBlanks.create!(subject: "Greetings", content: "")

    assert_difference -> { ActionText::RichText.count }, 1 do
      message.update!(content: "content")
    end
  end

  test "if disallowing blanks, can still validate presence" do
    message1 = MessageWithoutBlanksWithContentValidation.new(subject: "Greetings", content: "")
    assert_not_predicate message1, :valid?
    message1.content = "content"
    assert_predicate message1, :valid?

    message2 = MessageWithoutBlanksWithContentValidation.new(subject: "Greetings", content: "content")
    assert_predicate message2, :valid?
    message2.content = ""
    assert_not_predicate message2, :valid?
  end
end
