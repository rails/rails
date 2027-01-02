# frozen_string_literal: true

require "test_helper"

class ActionText::ControllerRenderTest < ActionDispatch::IntegrationTest
  test "uses current request environment" do
    blob = create_file_blob(filename: "racecar.jpg", content_type: "image/jpeg")
    message = Message.create!(content: ActionText::Content.new.append_attachables(blob))

    host! "loocalhoost"
    get message_path(message)
    assert_select "#content img" do |imgs|
      imgs.each { |img| assert_match %r"//loocalhoost/", img["src"] }
    end
  end

  test "renders as HTML when the request format is not HTML" do
    blob = create_file_blob(filename: "racecar.jpg", content_type: "image/jpeg")
    message = Message.create!(content: ActionText::Content.new.append_attachables(blob))

    host! "loocalhoost"
    get message_path(message, format: :json)
    content = ActionText.html_document_fragment_class.parse(response.parsed_body["content"])
    assert_select content, "img:match('src', ?)", %r"//loocalhoost/.+/racecar"
  end

  test "renders Trix with content attachment as HTML when the request format is not HTML" do
    message_with_person_attachment = messages(:hello_alice)

    get edit_message_path(message_with_person_attachment, format: :json)

    form_html = response.parsed_body["form"]
    assert_match %r" class=\S+mentionable-person\b", form_html
  end

  test "renders an image attachment with its alt text" do
    blob = create_file_blob(filename: "racecar.jpg", content_type: "image/jpeg")
    message = Message.create!(content: ActionText::Content.new(
      %Q(<action-text-attachment sgid="#{blob.attachable_sgid}" alt="A racecar on a track"></action-text-attachment>)
    ))

    get message_path(message)
    assert_select "#content img:match('alt', ?)", "A racecar on a track"
  end

  test "renders an image attachment without an alt attribute when it has no alt text" do
    blob = create_file_blob(filename: "racecar.jpg", content_type: "image/jpeg")
    message = Message.create!(content: ActionText::Content.new.append_attachables(blob))

    get message_path(message)
    assert_select "#content img" do |imgs|
      imgs.each { |img| assert_nil img["alt"] }
    end
  end

  test "renders an image attachment with an empty alt attribute when alt is empty" do
    blob = create_file_blob(filename: "racecar.jpg", content_type: "image/jpeg")
    message = Message.create!(content: ActionText::Content.new(
      %Q(<action-text-attachment sgid="#{blob.attachable_sgid}" alt=""></action-text-attachment>)
    ))

    get message_path(message)
    assert_select "#content img" do |imgs|
      imgs.each { |img| assert_equal "", img["alt"] }
    end
  end

  test "editing a message preserves an image attachment's empty alt" do
    blob = create_file_blob(filename: "racecar.jpg", content_type: "image/jpeg")
    message = Message.create!(content: ActionText::Content.new(
      %Q(<action-text-attachment sgid="#{blob.attachable_sgid}" alt=""></action-text-attachment>)
    ))

    get edit_message_path(message)
    content = css_select('input[name="message[content]"]').first["value"]
    patch message_path(message), params: { message: { content: content } }
    assert_redirected_to message_path(message)

    follow_redirect!
    assert_select "#content img[alt='']"
  end

  test "renders a remote image attachment with its alt text" do
    message = Message.create!(content: ActionText::Content.new(
      '<action-text-attachment url="https://example.com/racecar.jpg" content-type="image/jpeg" alt="A racecar on a track"></action-text-attachment>'
    ))

    get message_path(message)
    assert_select "#content img:match('alt', ?)", "A racecar on a track"
  end

  test "renders a remote image attachment without an alt attribute when it has no alt text" do
    message = Message.create!(content: ActionText::Content.new(
      '<action-text-attachment url="https://example.com/racecar.jpg" content-type="image/jpeg"></action-text-attachment>'
    ))

    get message_path(message)
    assert_select "#content img" do |imgs|
      imgs.each { |img| assert_nil img["alt"] }
    end
  end

  test "renders a remote image attachment with an empty alt attribute when alt is empty" do
    message = Message.create!(content: ActionText::Content.new(
      '<action-text-attachment url="https://example.com/racecar.jpg" content-type="image/jpeg" alt=""></action-text-attachment>'
    ))

    get message_path(message)
    assert_select "#content img" do |imgs|
      imgs.each { |img| assert_equal "", img["alt"] }
    end
  end

  test "resolves partials when controller is namespaced" do
    blob = create_file_blob(filename: "racecar.jpg", content_type: "image/jpeg")
    message = Message.create!(content: ActionText::Content.new.append_attachables(blob))

    get admin_message_path(message)
    assert_select "#content-html .trix-content .attachment--jpg"
  end

  test "resolves ActionText::Attachable based on their to_attachable_partial_path" do
    alice = people(:alice)

    get messages_path

    assert_select ".mentioned-person", text: alice.name
  end

  test "resolves missing ActionText::Attachable based on their to_missing_attachable_partial_path" do
    alice = people(:alice)
    alice.destroy!

    get messages_path

    assert_select ".missing-attachable", text: "Missing person"
  end
end
