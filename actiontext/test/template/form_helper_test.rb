# frozen_string_literal: true

require "test_helper"

class ActionText::FormHelperTest < ActionView::TestCase
  tests ActionText::TagHelper

  def form_with(*, **)
    @output_buffer = super
  end

  teardown do
    I18n.backend.reload!
  end

  setup do
    I18n.backend.store_translations("placeholder",
      activerecord: {
        attributes: {
          message: {
            title: "Story title"
          }
        }
      }
    )
  end

  test "#rich_textarea_tag helper" do
    message = Message.new

    concat rich_textarea_tag :content, message.content, { input: "trix_input_1" }

    assert_dom_equal(<<~HTML, output_buffer)
      <input type="hidden" name="content" id="trix_input_1" />
      <trix-editor input="trix_input_1" class="trix-content" data-direct-upload-url="http://test.host/rails/active_storage/direct_uploads" data-blob-url-template="http://test.host/rails/active_storage/blobs/redirect/:signed_id/:filename">
      </trix-editor>
    HTML
  end

  test "#rich_textarea_tag helper when the direct upload route is not drawn" do
    message = Message.new

    without_direct_upload_route do
      concat rich_textarea_tag :content, message.content, { input: "trix_input_1" }
    end

    assert_dom_equal(<<~HTML, output_buffer)
      <input type="hidden" name="content" id="trix_input_1" />
      <trix-editor input="trix_input_1" class="trix-content" data-blob-url-template="http://test.host/rails/active_storage/blobs/redirect/:signed_id/:filename">
      </trix-editor>
    HTML
  end

  test "#rich_textarea_tag helper with block" do
    concat(
      rich_textarea_tag(:content, nil, { input: "trix_input_1" }) do
        concat "<h1>hello world</h1>"
      end
    )

    assert_dom_equal(<<~HTML, output_buffer)
      <input type="hidden" name="content" id="trix_input_1" value="&lt;h1&gt;hello world&lt;/h1&gt;"/>
      <trix-editor input="trix_input_1" class="trix-content" data-direct-upload-url="http://test.host/rails/active_storage/direct_uploads" data-blob-url-template="http://test.host/rails/active_storage/blobs/redirect/:signed_id/:filename">
      </trix-editor>
    HTML
  end

  test "#rich_textarea helper" do
    concat rich_textarea :message, :content, input: "trix_input_1"

    assert_dom_equal(<<~HTML, output_buffer)
      <input type="hidden" name="message[content]" id="trix_input_1" />
      <trix-editor id="message_content" input="trix_input_1" class="trix-content" data-direct-upload-url="http://test.host/rails/active_storage/direct_uploads" data-blob-url-template="http://test.host/rails/active_storage/blobs/redirect/:signed_id/:filename">
      </trix-editor>
    HTML
  end

  test "#rich_textarea helper with block" do
    concat(
      rich_textarea(:message, :content, input: "trix_input_1") do
        concat "<h1>hello world</h1>"
      end
    )

    assert_dom_equal(<<~HTML, output_buffer)
      <input type="hidden" name="message[content]" id="trix_input_1" value="&lt;h1&gt;hello world&lt;/h1&gt;"/>
      <trix-editor id="message_content" input="trix_input_1" class="trix-content" data-direct-upload-url="http://test.host/rails/active_storage/direct_uploads" data-blob-url-template="http://test.host/rails/active_storage/blobs/redirect/:signed_id/:filename">
      </trix-editor>
    HTML
  end

  test "#rich_textarea helper renders the :value argument into the hidden field" do
    message = Message.new content: "<h1>hello world</h1>"

    concat rich_textarea :message, :title, value: message.content, input: "trix_input_1"

    assert_dom_equal(<<~HTML, output_buffer)
      <input type="hidden" name="message[title]" id="trix_input_1" value="&lt;h1&gt;hello world&lt;/h1&gt;" />
      <trix-editor id="message_title" input="trix_input_1" class="trix-content" data-direct-upload-url="http://test.host/rails/active_storage/direct_uploads" data-blob-url-template="http://test.host/rails/active_storage/blobs/redirect/:signed_id/:filename">
      </trix-editor>
    HTML
  end

  test "form with rich text area" do
    form_with model: Message.new, scope: :message do |form|
      form.rich_textarea :content
    end

    assert_dom_equal(<<~HTML, output_buffer)
      <form action="/messages" accept-charset="UTF-8" method="post">
        <input type="hidden" name="message[content]" id="message_content_trix_input_message" />
        <trix-editor id="message_content" input="message_content_trix_input_message" class="trix-content" data-direct-upload-url="http://test.host/rails/active_storage/direct_uploads" data-blob-url-template="http://test.host/rails/active_storage/blobs/redirect/:signed_id/:filename">
        </trix-editor>
      </form>
    HTML
  end

  test "form with rich text area when the direct upload route is not drawn" do
    without_direct_upload_route do
      form_with model: Message.new, scope: :message do |form|
        form.rich_textarea :content
      end
    end

    assert_dom_equal(<<~HTML, output_buffer)
      <form action="/messages" accept-charset="UTF-8" method="post">
        <input type="hidden" name="message[content]" id="message_content_trix_input_message" />
        <trix-editor id="message_content" input="message_content_trix_input_message" class="trix-content" data-blob-url-template="http://test.host/rails/active_storage/blobs/redirect/:signed_id/:filename">
        </trix-editor>
      </form>
    HTML
  end

  test "form with rich text area with block" do
    form_with model: Message.new do |form|
      form.rich_textarea :content do
        "<h1>hello world</h1>"
      end
    end

    assert_dom_equal(<<~HTML, output_buffer)
      <form action="/messages" accept-charset="UTF-8" method="post">
        <input type="hidden" name="message[content]" id="message_content_trix_input_message" value="&lt;h1&gt;hello world&lt;/h1&gt;"/>
        <trix-editor id="message_content" input="message_content_trix_input_message" class="trix-content" data-direct-upload-url="http://test.host/rails/active_storage/direct_uploads" data-blob-url-template="http://test.host/rails/active_storage/blobs/redirect/:signed_id/:filename">
        </trix-editor>
      </form>
    HTML
  end

  test "form with rich text area having class" do
    form_with model: Message.new, scope: :message do |form|
      form.rich_textarea :content, class: "custom-class"
    end

    assert_dom_equal(<<~HTML, output_buffer)
      <form action="/messages" accept-charset="UTF-8" method="post">
        <input type="hidden" name="message[content]" id="message_content_trix_input_message" />
        <trix-editor id="message_content" input="message_content_trix_input_message" class="custom-class" data-direct-upload-url="http://test.host/rails/active_storage/direct_uploads" data-blob-url-template="http://test.host/rails/active_storage/blobs/redirect/:signed_id/:filename">
        </trix-editor>
      </form>
    HTML
  end

  test "form with rich text area and error wrapper" do
    message = Message.new
    message.errors.add(:content, :blank)

    form_with model: message, scope: :message do |form|
      form.rich_textarea :content
    end

    assert_dom_equal(<<~HTML, output_buffer)
      <form action="/messages" accept-charset="UTF-8" method="post">
        <div class="field_with_errors">
          <input type="hidden" name="message[content]" id="message_content_trix_input_message" />
          <trix-editor id="message_content" input="message_content_trix_input_message" class="trix-content" data-direct-upload-url="http://test.host/rails/active_storage/direct_uploads" data-blob-url-template="http://test.host/rails/active_storage/blobs/redirect/:signed_id/:filename">
          </trix-editor>
        </div>
      </form>
    HTML
  end

  test "form with rich text area for non-attribute" do
    form_with model: Message.new, scope: :message do |form|
      form.rich_textarea :not_an_attribute
    end

    assert_dom_equal(<<~HTML, output_buffer)
      <form action="/messages" accept-charset="UTF-8" method="post">
        <input type="hidden" name="message[not_an_attribute]" id="message_not_an_attribute_trix_input_message" />
        <trix-editor id="message_not_an_attribute" input="message_not_an_attribute_trix_input_message" class="trix-content" data-direct-upload-url="http://test.host/rails/active_storage/direct_uploads" data-blob-url-template="http://test.host/rails/active_storage/blobs/redirect/:signed_id/:filename">
        </trix-editor>
      </form>
    HTML
  end

  test "modelless form with rich text area" do
    form_with url: "/messages", scope: :message do |form|
      form.rich_textarea :content, { input: "trix_input_2" }
    end

    assert_dom_equal(<<~HTML, output_buffer)
      <form action="/messages" accept-charset="UTF-8" method="post">
        <input type="hidden" name="message[content]" id="trix_input_2" />
        <trix-editor id="message_content" input="trix_input_2" class="trix-content" data-direct-upload-url="http://test.host/rails/active_storage/direct_uploads" data-blob-url-template="http://test.host/rails/active_storage/blobs/redirect/:signed_id/:filename">
        </trix-editor>
      </form>
    HTML
  end

  test "modelless form with rich text area with block" do
    form_with url: "/messages", scope: :message do |form|
      form.rich_textarea :content, input: "trix_input_1" do
        "<h1>hello world</h1>"
      end
    end

    assert_dom_equal(<<~HTML, output_buffer)
      <form action="/messages" accept-charset="UTF-8" method="post">
        <input type="hidden" name="message[content]" id="trix_input_1" value="&lt;h1&gt;hello world&lt;/h1&gt;" />
        <trix-editor id="message_content" input="trix_input_1" class="trix-content" data-direct-upload-url="http://test.host/rails/active_storage/direct_uploads" data-blob-url-template="http://test.host/rails/active_storage/blobs/redirect/:signed_id/:filename">
        </trix-editor>
      </form>
    HTML
  end

  test "rich text areas for the same attribute have their own inputs" do
    saved = messages(:hello_alice, :hello_world)

    form_with url: "/messages" do
      [*saved, nil, nil].each do |message|
        concat fields(:message, model: message) { |form| form.rich_textarea :content }
      end
    end

    form = Nokogiri::HTML5.fragment(output_buffer)
    input_ids = form.css("input[name='message[content]']").pluck("id")

    assert_equal saved.map { |message| "message_content_trix_input_message_#{message.id}" }, input_ids.first(2)
    assert_equal 4, input_ids.uniq.size
    assert_equal input_ids, form.css("trix-editor").pluck("input")
  end

  test "form with rich text area having placeholder without locale" do
    form_with model: Message.new, scope: :message do |form|
      form.rich_textarea :content, placeholder: true
    end

    assert_dom_equal(<<~HTML, output_buffer)
      <form action="/messages" accept-charset="UTF-8" method="post">
        <input type="hidden" name="message[content]" id="message_content_trix_input_message" />
        <trix-editor placeholder="Content" id="message_content" input="message_content_trix_input_message" class="trix-content" data-direct-upload-url="http://test.host/rails/active_storage/direct_uploads" data-blob-url-template="http://test.host/rails/active_storage/blobs/redirect/:signed_id/:filename">
        </trix-editor>
      </form>
    HTML
  end

  test "form with rich text area having placeholder with locale" do
    I18n.with_locale :placeholder do
      form_with model: Message.new, scope: :message do |form|
        form.rich_textarea :title, placeholder: true
      end
    end

    assert_dom_equal(<<~HTML, output_buffer)
      <form action="/messages" accept-charset="UTF-8" method="post">
        <input type="hidden" name="message[title]" id="message_title_trix_input_message" />
        <trix-editor placeholder="Story title" id="message_title" input="message_title_trix_input_message" class="trix-content" data-direct-upload-url="http://test.host/rails/active_storage/direct_uploads" data-blob-url-template="http://test.host/rails/active_storage/blobs/redirect/:signed_id/:filename">
        </trix-editor>
      </form>
    HTML
  end

  test "form with rich text area with value" do
    form_with model: Message.new, scope: :message do |form|
      form.rich_textarea :title, value: "<h1>hello world</h1>"
    end

    assert_dom_equal(<<~HTML, output_buffer)
      <form action="/messages" accept-charset="UTF-8" method="post">
        <input type="hidden" name="message[title]" id="message_title_trix_input_message" value="&lt;h1&gt;hello world&lt;/h1&gt;" />
        <trix-editor id="message_title" input="message_title_trix_input_message" class="trix-content" data-direct-upload-url="http://test.host/rails/active_storage/direct_uploads" data-blob-url-template="http://test.host/rails/active_storage/blobs/redirect/:signed_id/:filename">
        </trix-editor>
      </form>
    HTML
  end

  test "form with rich text area ignores block when value is present" do
    message = Message.new content: "<h1>existing content</h1>"

    form_with model: message, scope: :message do |form|
      form.rich_textarea :content do
        content_tag("custom-prompt", "hello world")
      end
    end

    assert_dom_equal(<<~HTML, output_buffer)
      <form action="/messages" accept-charset="UTF-8" method="post">
        <input type="hidden" name="message[content]" id="message_content_trix_input_message" value="&lt;h1&gt;existing content&lt;/h1&gt;"/>
        <trix-editor id="message_content" input="message_content_trix_input_message" class="trix-content" data-direct-upload-url="http://test.host/rails/active_storage/direct_uploads" data-blob-url-template="http://test.host/rails/active_storage/blobs/redirect/:signed_id/:filename">
        </trix-editor>
      </form>
    HTML
  end

  test "form with rich text area with form attribute" do
    form_with model: Message.new, scope: :message do |form|
      form.rich_textarea :title, form: "other_form"
    end

    assert_dom_equal(<<~HTML, output_buffer)
      <form action="/messages" accept-charset="UTF-8" method="post">
        <input type="hidden" name="message[title]" id="message_title_trix_input_message" form="other_form" />
        <trix-editor id="message_title" input="message_title_trix_input_message" class="trix-content" data-direct-upload-url="http://test.host/rails/active_storage/direct_uploads" data-blob-url-template="http://test.host/rails/active_storage/blobs/redirect/:signed_id/:filename">
        </trix-editor>
      </form>
    HTML
  end

  test "form with rich text area with data[direct_upload_url]" do
    form_with model: Message.new, scope: :message do |form|
      form.rich_textarea :content, data: { direct_upload_url: "http://test.host/direct_uploads" }
    end

    assert_dom_equal(<<~HTML, output_buffer)
      <form action="/messages" accept-charset="UTF-8" method="post">
        <input type="hidden" name="message[content]" id="message_content_trix_input_message" />
        <trix-editor id="message_content" input="message_content_trix_input_message" class="trix-content" data-direct-upload-url="http://test.host/direct_uploads" data-blob-url-template="http://test.host/rails/active_storage/blobs/redirect/:signed_id/:filename">
        </trix-editor>
      </form>
    HTML
  end

  test "form with rich text area with data[blob_url_template]" do
    form_with model: Message.new, scope: :message do |form|
      form.rich_textarea :content, data: { blob_url_template: "http://test.host/blobs/:signed_id/:filename" }
    end

    assert_dom_equal(<<~HTML, output_buffer)
      <form action="/messages" accept-charset="UTF-8" method="post">
        <input type="hidden" name="message[content]" id="message_content_trix_input_message" />
        <trix-editor id="message_content" input="message_content_trix_input_message" class="trix-content" data-direct-upload-url="http://test.host/rails/active_storage/direct_uploads" data-blob-url-template="http://test.host/blobs/:signed_id/:filename">
        </trix-editor>
      </form>
    HTML
  end
end
