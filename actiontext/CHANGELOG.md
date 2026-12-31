*   Add `config.action_text.require_embeddable_sgid` to stop blobs from being embedded using the `sgid` found
    in rendered rich text.

    Everyone who could read rich text could take the `sgid` of an attachment from its HTML and embed the blob in
    a record of their own, which also prevented the blob from being purged. With this setting the blob's
    `attachable_sgid` has a separate purpose, and gets replaced with a displayable one when rich text is saved.
    Blobs that the rich text already embeds stay embedded.

    Enabled with `load_defaults 8.2`.

    Fixes #61297.

    *Julik Tarkhanov*

*   Show previews of videos, PDFs, and images like HEIC when editing rich text.

    Trix displayed these attachments as broken images, because it used the URL
    of the original file as the image. Editors now receive the URL of an image
    representation in the `preview-url` attribute of the attachment. It's only
    used for editing, the stored content keeps the URL of the original file.

    Fixes #38027.

    *Abhay Nikam*, *Rafael Mendonça França*

*   Focus the rich-text area after filling it in with `fill_in_rich_textarea`.

    *Sean Doyle*

*   Separate `<pre>` blocks from the text that follows them in `to_plain_text`.

    Previously, `<pre>bin/dev</pre><p>Then visit the app.</p>` was converted to
    `"bin/devThen visit the app."`.

    *Chris Oliver*

*   Dispatch `direct-upload:success` with `blob` and `hiddenInput`

    The `direct-upload:success` event is dispatched on the `<trix-editor>` before
    `direct-upload:end`. The `blob` is the response from
    `ActiveStorage::DirectUploadsController#create`. The `hiddenInput` is the
    editor's `<input type="hidden">` element, whose value already includes the
    uploaded attachment when the event is dispatched.

    *Sean Doyle*

*   Support rendering ActionText with locals

        <%= render @post.body, turbo_frame: :_top %>

    Attachment partials can then read them from `local_assigns`:

        <%# app/views/users/_user.html.erb %>
        <%= link_to user.name, user, data: { turbo_frame: local_assigns[:turbo_frame] } %>

    *Chris Oliver*

*   Locate attachables in bulk when extracting or rendering rich text content

    `ActionText::Content` previously resolved each attachment's SGID with an
    individual query, so rendering content with N attachments cost N queries.
    Attachables, gallery attachments included, are now located in bulk, one
    query per model class, memoised per content instance. This also fixes
    quadratic query growth when saving rich text with many attachments, where
    each attachment's `record` presence validation re-renders the body.

    *Olly Headey*

*   Add alternative text to Action Text attachments.

    Attachments could only be described by their caption, which is always shown
    alongside the attachment. An image could not be described for people using a
    screen reader without that description also appearing on the page, and the
    default blob partial rendered images with no `alt` attribute at all.

    Attachments now accept an `alt` attribute, exposed as `ActionText::Attachment#alt`
    and rendered as the image's alternative text. It is independent of the caption,
    so an attachment may have either, both, or neither.

        ActionText::Attachment.from_attachable(blob, alt: "A racecar on a track")

    Images with no alternative text are unchanged and still render without an
    `alt` attribute, since Action Text does not infer descriptions.

    *Olly Headey*

*   Dispatch all Active Storage `direct-upload:`-prefixed events

    Add support for `direct-upload:before-blob-request` and `direct-upload:before-storage-request`.

    Add `id` and `file` properties for parity with Active Storage.

    *Sean Doyle*

*   Support block children in editor elements alongside value.

    Blocks were introduced in #55827, but only as an alternative to the value
    argument: the block was captured and used as the initial editor content,
    making it either value OR block — not both.

    The block semantics are now changed so that blocks render as DOM children of
    the editor element instead. Value and block are now independent: value flows
    into the editor's content binding (the hidden input for Trix, the value
    attribute for custom editors), while the block renders as inner DOM children
    — useful for embedding custom elements such as prompt menus or toolbar
    extensions.

    This enables other editors like Lexxy to use the block form for configuration
    — injecting child elements into the editor tag — while the rich text value is
    preserved separately.

    Trix preserves the original block-as-initial-value contract by capturing the
    block in `TrixEditor::Tag#render_in` when no value is present, keeping its
    hidden input populated as before.

    *Jorge Manrubia*

*   Render `MissingAttachable` as "☒" in plain text.

    Previously, `Content#to_plain_text` would replace a `MissingAttachable` with a blank string.
    Now it renders the same "☒" character used in the HTML representation.

    *Mike Dalessio*

*   Add `to_markdown` to Action Text, mirroring `to_plain_text`.

    Converts rich text content to Markdown, supporting headings, bold, italic,
    strikethrough, inline code, code blocks, blockquotes, ordered and unordered
    lists, links, tables, and attachments. Custom attachment representations can be
    provided by implementing `attachable_markdown_representation` on the
    attachable model.

        message = Message.create!(content: "<h1>Hello</h1><p>This is <strong>bold</strong></p>")
        message.content.to_markdown # => "# Hello\n\nThis is **bold**"

    The `<action-text-markdown>` element is reserved for Action Text's own use and is
    removed from rich text content, so Markdown typed inside one is escaped like any
    other text.

    *Mike Dalessio*

*   Make `ActionText::Attachable#read_attribute_for_serialization` public.

    *Sally Hall*

*   Install generator now detects which JS package manager to use when
    installing javascript dependencies for the editor.

    *David Lowenfels*

*   Deprecate Trix-specific classes, modules, and methods

    * `ActionText::Attachable#to_trix_content_attachment_partial_path`. Override
      `#to_editor_content_attachment_partial_path` instead.
    * `ActionText::Attachments::TrixConversion`
    * `ActionText::Content#to_trix_html`.
    * `ActionText::RichText#to_trix_html`.
    * `ActionText::TrixAttachment`

    *Sean Doyle*

*   Validate `RemoteImage` URLs at creation time.

    `RemoteImage.from_node` now validates the URL before creating a `RemoteImage` object, using the
    same regex that `AssetUrlHelper` uses during rendering. URLs like "image.png" that would
    previously have been passed to the asset pipeline and raised a `ActionView::Template::Error` are
    rejected early, and gracefully fail by resulting in a `MissingAttachable`.

    *Mike Dalessio*

Please check [8-1-stable](https://github.com/rails/rails/blob/8-1-stable/actiontext/CHANGELOG.md) for previous changes.
