# frozen_string_literal: true

module ActionText
  # # Action Text RichText
  #
  # The RichText record holds the content produced by the Trix editor in a
  # serialized `body` attribute. It also holds all the references to the embedded
  # files, which are stored using Active Storage. This record is then associated
  # with the Active Record model the application desires to have rich text content
  # using the `has_rich_text` class method.
  #
  #     class Message < ActiveRecord::Base
  #       has_rich_text :content
  #     end
  #
  #     message = Message.create!(content: "<h1>Funny times!</h1>")
  #     message.content #=> #<ActionText::RichText....
  #     message.content.to_s # => "<h1>Funny times!</h1>"
  #     message.content.to_plain_text # => "Funny times!"
  #
  #     message = Message.create!(content: "<div onclick='action()'>safe<script>unsafe</script></div>")
  #     message.content #=> #<ActionText::RichText....
  #     message.content.to_s # => "<div>safeunsafe</div>"
  #     message.content.to_plain_text # => "safeunsafe"
  class RichText < Record
    ##
    # :method: to_s
    #
    # Safely transforms RichText into an HTML String.
    #
    #     message = Message.create!(content: "<h1>Funny times!</h1>")
    #     message.content.to_s # => "<h1>Funny times!</h1>"
    #
    #     message = Message.create!(content: "<div onclick='action()'>safe<script>unsafe</script></div>")
    #     message.content.to_s # => "<div>safeunsafe</div>"

    cattr_accessor :editors, instance_accessor: false, default: {}.freeze
    cattr_accessor :editor, instance_accessor: false

    serialize :body, coder: ActionText::Content
    delegate :to_s, :nil?, to: :body

    ##
    # :method: record
    #
    # Returns the associated record.
    belongs_to :record, polymorphic: true, touch: true

    ##
    # :method: embeds
    #
    # Returns the ActiveStorage::Attachment records from the embedded files.
    #
    # Attached ActiveStorage::Blob records are extracted from the `body`
    # in a {before_validation}[rdoc-ref:ActiveModel::Validations::Callbacks::ClassMethods#before_validation] callback.
    has_many_attached :embeds

    before_validation do
      self.embeds = blobs_to_embed if body.present?
    end

    # Has to wait until validation passes, since a form that gets re-rendered must still contain
    # the SGIDs which allow embedding
    before_save do
      self.body = body.with_displayable_sgids if body_changed? && body
    end

    def initialize_dup(other) # :nodoc:
      super
      @copied_from = other
    end

    def body=(body) # :nodoc:
      @copied_from = body.is_a?(RichText) ? body : nil
      super
    end

    def render_in(view_context, ...)
      body&.render_in(view_context, ...).to_s
    end

    # Returns a plain-text version of the markup contained by the `body` attribute,
    # with tags removed but HTML entities encoded.
    #
    #     message = Message.create!(content: "<h1>Funny times!</h1>")
    #     message.content.to_plain_text # => "Funny times!"
    #
    # NOTE: that the returned string is not HTML safe and should not be rendered in
    # browsers without additional sanitization.
    #
    #     message = Message.create!(content: "&lt;script&gt;alert()&lt;/script&gt;")
    #     message.content.to_plain_text # => "<script>alert()</script>"
    #
    #: () -> String
    def to_plain_text
      body&.to_plain_text.to_s
    end

    # Returns a Markdown version of the markup contained by the `body` attribute.
    #
    #     message = Message.create!(content: "<h1>Funny times!</h1>")
    #     message.content.to_markdown # => "# Funny times!"
    #
    #     message = Message.create!(content: "<p>Hello <strong>world</strong></p>")
    #     message.content.to_markdown # => "Hello **world**"
    #
    # When +attachment_links+ is true, ActiveStorage blob attachments generate Markdown links with
    # URLs. This requires a rendering context (e.g., controller or mailer action) and will raise if
    # URL generation fails.
    #
    # NOTE: The returned string is not HTML safe and should not be rendered in
    # browsers without additional sanitization.
    #
    # NOTE: Links with unsafe protocols like `javascript:` are stripped from the returned
    # Markdown on a best-effort basis. Markdown renderers do not all parse Markdown the same way,
    # so HTML rendered from the Markdown should not be displayed in browsers without additional
    # sanitization.
    def to_markdown(attachment_links: false)
      body&.to_markdown(attachment_links: attachment_links).to_s
    end

    # Returns the `body` attribute in a format that makes it editable in the Trix
    # editor. Previews of attachments are rendered inline.
    #
    #     content = "<h1>Funny Times!</h1><figure data-trix-attachment='{\"sgid\":\"..."\}'></figure>"
    #     message = Message.create!(content: content)
    #     message.content.to_trix_html # =>
    #     # <div class="trix-content">
    #     #   <h1>Funny times!</h1>
    #     #   <figure data-trix-attachment='{\"sgid\":\"..."\}'>
    #     #      <img src="http://example.org/rails/active_storage/.../funny.jpg">
    #     #   </figure>
    #     # </div>
    def to_trix_html
      to_editor_html
    end
    deprecate to_trix_html: :to_editor_html, deprecator: ActionText.deprecator

    # Returns the `body` attribute in a format that makes it editable in the
    # editor. Previews of attachments are rendered inline.
    #
    #     content = "<h1>Funny Times!</h1><figure data-action-text-attachment='{\"sgid\":\"..."\}'></figure>"
    #     message = Message.create!(content: content)
    #     message.content.to_editor_html # =>
    #     # <div class="trix-content">
    #     #   <h1>Funny times!</h1>
    #     #   <figure data-action-text-attachment='{\"sgid\":\"..."\}'>
    #     #      <img src="http://example.org/rails/active_storage/.../funny.jpg">
    #     #   </figure>
    #     # </div>
    #
    #: () -> String?
    def to_editor_html
      body&.to_editor_html
    end

    delegate :blank?, :empty?, :present?, to: :to_plain_text

    protected
      def embedded_blob_ids
        (embeds_attachments + embeds.attachments).map(&:blob_id)
      end

    private
      def blobs_to_embed
        blobs = body.attachables.grep(ActiveStorage::Blob).uniq
        return blobs unless ActionText.require_embeddable_sgid

        # The SGID in rendered content is visible to every reader, so it only works for what is embedded already
        referenced_blobs = blobs - body.embeddable_blobs
        return blobs if referenced_blobs.empty?

        allowed_ids = embedded_blob_ids
        allowed_ids += @copied_from.embedded_blob_ids if @copied_from
        blobs - referenced_blobs.reject { |blob| allowed_ids.include?(blob.id) }
      end
  end
end

ActiveSupport.run_load_hooks :action_text_rich_text, ActionText::RichText
