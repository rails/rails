# frozen_string_literal: true

require "application_system_test_case"

class ActionText::RichTextEditorTest < ApplicationSystemTestCase
  test "attaches and uploads image file" do
    image_file = file_fixture("racecar.jpg")

    visit new_message_url
    attach_file image_file do
      click_button "Attach Files"
    end
    within :rich_text_area do
      assert_selector :element, "img", src: %r{/rails/active_storage/blobs/redirect/.*/#{image_file.basename}\Z}
    end
    click_button "Create Message"

    within "#content" do
      assert_selector :element, "img", src: %r{/rails/active_storage/representations/redirect/.*/#{image_file.basename}\Z}
    end
  end

  test "dispatches direct-upload:-prefixed events when uploading a File" do
    image_file = file_fixture("racecar.jpg")

    visit new_message_url
    events = capture_direct_upload_events do
      attach_file image_file do
        click_button "Attach Files"
      end

      assert_selector :element, "img", src: %r{/rails/active_storage/blobs/redirect/.*/#{image_file.basename}\Z}
    end

    assert_equal 1, ActiveStorage::Blob.where(filename: image_file.basename.to_s).count
    assert_direct_upload_event events[0], "initialize"
    assert_direct_upload_event events[1], "start"
    assert_direct_upload_event events[2], "before-blob-request", xhr: "XMLHttpRequest"
    assert_direct_upload_event events[3], "before-storage-request", xhr: "XMLHttpRequest"
    assert_direct_upload_event events[4], "progress", progress: "Number"
    assert_direct_upload_event events[5], "success", blob: "Object", hiddenInput: "HTMLInputElement"
    assert_direct_upload_event events[6], "end"
  end

  test "dispatches direct-upload:success event after the hidden input stores the attachment" do
    image_file = file_fixture("racecar.jpg")

    visit new_message_url
    execute_script <<~JS
      addEventListener("direct-upload:success", ({ detail: { blob, hiddenInput } }) => {
        window.successEvent = {
          attachableSgid: blob.attachable_sgid,
          hiddenInputId: hiddenInput.id,
          hiddenInputValue: hiddenInput.value
        }
      }, { once: true })
    JS
    attach_file image_file do
      click_button "Attach Files"
    end
    assert_selector :element, "img", src: %r{/rails/active_storage/blobs/redirect/.*/#{image_file.basename}\Z}

    event = evaluate_script("window.successEvent")
    assert_equal find(:rich_text_area)["input"], event["hiddenInputId"]
    assert_includes event["hiddenInputValue"], event["attachableSgid"]
  end

  test "completes an upload for an attachment without setAttributes" do
    visit new_message_url
    events = capture_direct_upload_events do
      attributes = evaluate_async_script <<~JS, find(:rich_text_area)
        const [editor, done] = arguments
        import("@rails/actiontext").then(({ AttachmentUpload }) => {
          const file = new File(["hello"], "hello.txt", { type: "text/plain" })
          return new AttachmentUpload({}, editor, file).start()
        }).then(done).catch(error => done({ error: String(error) }))
      JS

      assert_nil attributes["error"]
      blob = ActiveStorage::Blob.find_by!(filename: "hello.txt")
      assert_equal blob.attachable_sgid, attributes["sgid"]
      assert_equal rails_service_blob_url(blob.signed_id, blob.filename), attributes["url"]
    end

    assert_direct_upload_event events[-2], "success", attachment: "Object", blob: "Object", hiddenInput: "HTMLInputElement"
    assert_direct_upload_event events[-1], "end", attachment: "Object"
  end

  test "dispatches direct-upload:error event when uploading fails" do
    image_file = file_fixture("racecar.jpg")

    visit new_message_url
    events = capture_direct_upload_events offline: true do
      accept_alert "Error creating Blob for \"#{image_file.basename}\". Status: 0" do
        attach_file image_file do
          click_button "Attach Files"
        end
      end

      assert_no_selector :element, "img", src: /#{image_file.basename}\Z/
    end

    assert_empty ActiveStorage::Blob.where(filename: image_file.basename.to_s)
    assert_direct_upload_event events.last, "error", error: "String"
  end

  def assert_direct_upload_event(event, name, target: find(:rich_text_area), **detail)
    detail.with_defaults!(id: "Number", file: "File", attachment: "ManagedAttachment")

    assert_equal({ type: "direct-upload:#{name}", target: target, detail: detail }, event)
  end

  def capture_direct_upload_events(offline: false, &block)
    event_names = %w[
      direct-upload:initialize
      direct-upload:start
      direct-upload:before-blob-request
      direct-upload:before-storage-request
      direct-upload:progress
      direct-upload:success
      direct-upload:error
      direct-upload:end
    ]
    execute_script <<~JS, *event_names
      window.capturedEvents = []

      for (const eventName of arguments) {
        addEventListener(eventName, ({ target, type, detail }) => {
          const serialized = {}

          for (const name in detail) {
            serialized[name] = detail[name].constructor.name
          }

          window.capturedEvents.push({ target, type, detail: serialized })
        }, { once: true })
      }
    JS

    while_offline(offline, &block)

    evaluate_script("window.capturedEvents").map(&:deep_symbolize_keys!)
  end

  def while_offline(value)
    page.driver.browser.network_conditions = { offline: value }
    yield
  ensure
    page.driver.browser.network_conditions = { offline: false }
  end
end
