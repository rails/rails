# frozen_string_literal: true

require "test_helper"

class ActionText::EditorPreviewTest < ActionDispatch::IntegrationTest
  class PDFPreviewer < ActiveStorage::Previewer
    def self.accept?(blob)
      blob.content_type == "application/pdf"
    end
  end

  class AudioTransformer < ActiveStorage::Transformers::Transformer
    def self.accept?(blob)
      blob.content_type.start_with?("audio/")
    end
  end

  FILE_URL = "http://www.example.com/file"

  test "edits a previewable attachment with the URL of its representation" do
    message = create_message(create_blob("report.pdf", "application/pdf"))
    attachment = edit(message)

    assert_match %r"\Ahttp://www.example.com/rails/active_storage/representations/redirect/.+/report\.pdf\z", attachment["url"]
    assert_equal true, attachment["previewable"]
  end

  test "edits a variable image that isn't a web image with the URL of its representation" do
    message = create_message(create_blob("racecar.heic", "image/heic"))

    assert_match %r"/rails/active_storage/representations/redirect/.+/racecar\.heic\z", edit(message)["url"]
  end

  test "edits a web image with its stored URL" do
    message = create_message(create_blob("racecar.jpg", "image/jpeg"))

    assert_equal FILE_URL, edit(message)["url"]
  end

  test "edits a web image with a custom previewer with its stored URL" do
    message = create_message(create_blob("racecar.jpg", "image/jpeg"))

    PDFPreviewer.stub(:accept?, true) do
      assert_equal FILE_URL, edit(message)["url"]
    end
  end

  test "edits a file with a custom transformer with its stored URL" do
    message = create_message(create_blob("audio.unknown", "audio/x-unknown"))

    ActiveStorage.with(transformers: [AudioTransformer]) do
      assert_equal FILE_URL, edit(message)["url"]
    end
  end

  test "edits a remote image with its stored URL" do
    message = Message.create!(content: %(<action-text-attachment content-type="image/png" url="#{FILE_URL}"></action-text-attachment>))

    assert_equal FILE_URL, edit(message)["url"]
  end

  test "uses the script name of the request and the proxy route" do
    message = create_message(create_blob("report.pdf", "application/pdf"))

    ActiveStorage.with(resolve_model_to_route: :rails_storage_proxy) do
      url = edit(message, env: { "SCRIPT_NAME" => "/app" })["url"]
      assert_match %r"\Ahttp://www.example.com/app/rails/active_storage/representations/proxy/", url
    end
  end

  test "keeps the URL of the file when the content is submitted" do
    message = create_message(create_blob("report.pdf", "application/pdf"))
    stored = message.content.body.to_html

    edit(message)
    update(message, "#{editor_value}<p>Edited</p>")

    assert_equal "#{stored}<p>Edited</p>", message.reload.content.body.to_html
  end

  test "keeps the URL of an attachment with a source set by the application" do
    attachment = { contentType: "image/png", url: FILE_URL, source: "clipboard" }
    content = ActionText::Content.new(%(<figure data-trix-attachment="#{ERB::Util.h(attachment.to_json)}"></figure>))

    assert_equal FILE_URL, content.attachments.first.node["url"]
  end

  test "does not store the preview URL of an attachment without a URL" do
    message = create_message(create_blob("report.pdf", "application/pdf"), url: nil)

    edit(message)
    update(message, "#{editor_value}<p>Edited</p>")

    assert_match "Edited", message.reload.content.to_plain_text
    attachment = message.reload.content.body.attachments.first
    assert_nil attachment.node["url"]
    assert_no_match "representations", message.content.body.to_html
  end

  test "does not store the preview URL when the editor submits canonical attachments" do
    blob = create_blob("report.pdf", "application/pdf")
    content = ActionText::Content.new(%(<action-text-attachment sgid="#{blob.attachable_sgid}" preview-url="/preview"></action-text-attachment>))

    assert_no_match "preview-url", content.to_html
  end

  test "does not load or generate the previews to render the form" do
    attachments = Array.new(2) { ActionText::Attachment.from_attachable(create_blob("report.pdf", "application/pdf")) }
    message = Message.create!(subject: "Greetings", content: attachments.join)

    assert_no_queries_match(/active_storage_attachments|INSERT/) { edit(message) }
  end

  test "has no preview URL without a rendering context" do
    message = create_message(create_blob("report.pdf", "application/pdf"))

    ActiveStorage.with(previewers: [PDFPreviewer]) do
      assert_no_match "representations", message.content.to_editor_html
    end
  end

  private
    def create_blob(filename, content_type)
      ActiveStorage::Blob.create_and_upload!(io: StringIO.new("content"), filename: filename, content_type: content_type, identify: false)
    end

    def create_message(blob, url: FILE_URL)
      attachment = ActionText::Attachment.from_attachable(blob, url: url)
      Message.create!(subject: "Greetings", content: attachment.to_html)
    end

    def edit(message, **options)
      ActiveStorage.with(previewers: [PDFPreviewer]) { get edit_message_path(message), **options }
      assert_response :success

      figure = ActionText.html_document_fragment_class.parse(editor_value).at_css("[data-trix-attachment]")
      JSON.parse(figure["data-trix-attachment"])
    end

    def update(message, content)
      patch message_path(message), params: { message: { content: content } }
      assert_redirected_to message_path(message)
    end

    def editor_value
      css_select("input[name='message[content]']").first["value"]
    end
end
