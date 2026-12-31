# frozen_string_literal: true

module ActionText
  # # Action Text Content
  #
  # The `ActionText::Content` class wraps an HTML fragment to add support for
  # parsing, rendering and serialization. It can be used to extract links and
  # attachments, convert the fragment to plain text, or serialize the fragment to
  # the database.
  #
  # The ActionText::RichText record serializes the `body` attribute as
  # `ActionText::Content`.
  #
  #     class Message < ActiveRecord::Base
  #       has_rich_text :content
  #     end
  #
  #     message = Message.create!(content: "<h1>Funny times!</h1>")
  #     body = message.content.body # => #<ActionText::Content "<div class=\"trix-conte...">
  #     body.to_s # => "<h1>Funny times!</h1>"
  #     body.to_plain_text # => "Funny times!"
  class Content
    include Rendering, Serialization, ContentHelper

    attr_reader :fragment

    delegate :deconstruct, to: :fragment
    delegate :blank?, :empty?, :html_safe, :present?, to: :to_html # Delegating to to_html to avoid including the layout

    class << self
      def fragment_by_canonicalizing_content(content)
        fragment = ActionText::Attachment.fragment_by_canonicalizing_attachments(content)
        fragment = ActionText::AttachmentGallery.fragment_by_canonicalizing_attachment_galleries(fragment)
        fragment = ActionText::MarkdownConversion.fragment_by_unwrapping_raw_markdown_tags(fragment)
        fragment
      end
    end

    #: (?(String | ActionText::Fragment)?, ?Hash[Symbol, top]) -> void
    def initialize(content = nil, options = {})
      options.with_defaults! canonicalize: true

      if options[:canonicalize]
        @fragment = self.class.fragment_by_canonicalizing_content(content)
      else
        @fragment = ActionText::Fragment.wrap(content)
      end
    end

    # Extracts links from the HTML fragment:
    #
    #     html = '<a href="http://example.com/">Example</a>'
    #     content = ActionText::Content.new(html)
    #     content.links # => ["http://example.com/"]
    #
    #: () -> Array[String]
    def links
      @links ||= fragment.find_all("a[href]").map { |a| a["href"] }.uniq
    end

    # Extracts ActionText::Attachment objects from the HTML fragment:
    #
    #     attachable = ActiveStorage::Blob.first
    #     html = %Q(<action-text-attachment sgid="#{attachable.attachable_sgid}" caption="Captioned"></action-text-attachment>)
    #     content = ActionText::Content.new(html)
    #     content.attachments # => [#<ActionText::Attachment attachable=#<ActiveStorage::Blob...
    #
    #: () -> Array[ActionText::Attachment]
    def attachments
      @attachments ||= attachment_nodes.map do |node|
        with_located_attachable(node) { attachment_for_node(node) }
      end
    end

    def attachment_galleries
      @attachment_galleries ||= attachment_gallery_nodes.map do |node|
        attachment_gallery_for_node(node)
      end
    end

    def gallery_attachments
      @gallery_attachments ||= attachment_galleries.flat_map(&:attachments)
    end

    # Extracts ActionText::Attachable objects from the HTML fragment:
    #
    #     attachable = ActiveStorage::Blob.first
    #     html = %Q(<action-text-attachment sgid="#{attachable.attachable_sgid}" caption="Captioned"></action-text-attachment>)
    #     content = ActionText::Content.new(html)
    #     content.attachables # => [attachable]
    #
    #: () -> Array[ActionText::Attachable | ActionText::Attachables::ContentAttachment | ActionText::Attachables::RemoteImage | ActionText::Attachables::MissingAttachable]
    def attachables
      @attachables ||= attachment_nodes.map do |node|
        with_located_attachable(node) { ActionText::Attachable.from_node(node) }
      end
    end

    # Returns the blobs which are referenced using an SGID that allows embedding them.
    def embeddable_blobs # :nodoc:
      attachment_nodes.zip(attachables).filter_map do |node, attachable|
        attachable if attachable.is_a?(ActiveStorage::Blob) && ActionText::Attachable.embeddable_sgid?(node["sgid"])
      end.uniq
    end

    def with_displayable_sgids # :nodoc:
      return self if attachment_nodes.none? { |node| ActionText::Attachable.embeddable_sgid?(node["sgid"]) }

      content = fragment.replace(ActionText::Attachment.tag_name) do |node|
        node["sgid"] = ActionText::Attachable.displayable_sgid(node["sgid"]) if node["sgid"]
        node
      end
      self.class.new(content, canonicalize: false)
    end

    def append_attachables(attachables)
      attachments = ActionText::Attachment.from_attachables(attachables)
      self.class.new([to_s_with_embeddable_sgids.presence, *attachments].compact.join("\n"))
    end

    def render_attachments(**options, &block)
      content = fragment.replace(ActionText::Attachment.tag_name) do |node|
        if node.key?("content")
          sanitized_content = sanitize_content_attachment(node.remove_attribute("content").to_s)
          node["content"] = sanitized_content if sanitized_content.present?
        end
        block.call(with_located_attachable(node) { attachment_for_node(node, **options) })
      end
      self.class.new(content, canonicalize: false).tap { |rendered| rendered.attachables_by_sgid = attachables_by_sgid }
    end

    def render_attachment_galleries(&block)
      content = ActionText::AttachmentGallery.fragment_by_replacing_attachment_gallery_nodes(fragment) do |node|
        block.call(attachment_gallery_for_node(node))
      end
      self.class.new(content, canonicalize: false)
    end

    # Returns a plain-text version of the markup contained by the content, with tags
    # removed but HTML entities encoded.
    #
    #     content = ActionText::Content.new("<h1>Funny times!</h1>")
    #     content.to_plain_text # => "Funny times!"
    #
    #     content = ActionText::Content.new("<div onclick='action()'>safe<script>unsafe</script></div>")
    #     content.to_plain_text # => "safe"
    #
    # NOTE: that the returned string is not HTML safe and should not be rendered in
    # browsers without additional sanitization.
    #
    #     content = ActionText::Content.new("&lt;script&gt;alert()&lt;/script&gt;")
    #     content.to_plain_text # => "<script>alert()</script>"
    #     ActionText::ContentHelper.sanitizer.sanitize(content.to_plain_text) # => ""
    #
    #: () -> String
    def to_plain_text
      render_attachments(with_full_attributes: false, &:to_plain_text).fragment.to_plain_text
    end

    # Returns a Markdown version of the markup contained by the content.
    #
    #     content = ActionText::Content.new("<h1>Funny times!</h1>")
    #     content.to_markdown # => "# Funny times!"
    #
    #     content = ActionText::Content.new("<p>Hello <strong>world</strong></p>")
    #     content.to_markdown # => "Hello **world**"
    #
    # When `attachment_links` is true, ActiveStorage blob attachments generate Markdown links with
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
      render_attachments(with_full_attributes: false) { |attachment|
        ActionText::MarkdownConversion.render_attachment(attachment, attachment_links: attachment_links)
      }.fragment.to_markdown
    end

    def to_trix_html
      to_editor_html
    end
    deprecate :to_trix_html, deprecator: ActionText.deprecator

    def to_editor_html # :nodoc:
      canonical_content = render_attachments(&:to_editor_attachment)
      canonical_fragment = Fragment.wrap(canonical_content.fragment)

      RichText.editor.as_editable(canonical_fragment).to_html
    end

    def to_html
      fragment.to_html
    end

    def to_rendered_html_with_layout(locals: {})
      render layout: "action_text/contents/content", partial: to_partial_path, formats: :html, locals: locals.merge(content: self)
    end

    def to_partial_path
      "action_text/contents/content"
    end

    # Safely transforms Content into an HTML String.
    #
    #     content = ActionText::Content.new("<h1>Funny times!</h1>")
    #     content.to_s # => "<h1>Funny times!</h1>"
    #
    #     content = ActionText::Content.new("<div onclick='action()'>safe<script>unsafe</script></div>")
    #     content.to_s # => "<div>safeunsafe</div>"
    #
    #: () -> String
    def to_s
      to_rendered_html_with_layout
    end

    # Safely transforms Content into an HTML String, passing any +locals+ through to the partials used to render attachments.
    #
    #     @post.body.render_in(view_context, locals: { turbo_frame: "_top" }
    #
    # In a view, locals can be passed the same way as when rendering a partial:
    #
    #     <%= render @post.body, turbo_frame: "_top" %>
    #
    # Attachment partials can then read them from +local_assigns+:
    #
    #     <%# app/views/users/_user.html.erb %>
    #     <%= link_to user.name, user, data: { turbo_frame: local_assigns[:turbo_frame] } %>
    def render_in(view_context, locals: {}, **options)
      to_rendered_html_with_layout(locals: locals)
    end

    def as_json(*)
      to_html
    end

    def inspect
      "#<#{self.class.name} #{to_html.truncate(25).inspect}>"
    end

    def ==(other)
      if self.class == other.class
        to_html == other.to_html
      elsif other.is_a?(self.class)
        to_s == other.to_s
      end
    end

    protected
      attr_writer :attachables_by_sgid

    private
      # Rendering makes the SGIDs displayable, but content which is still being composed has to stay embeddable
      def to_s_with_embeddable_sgids
        attachment_nodes.filter_map { |node| node["sgid"] }.uniq.reduce(to_s) do |html, sgid|
          html.gsub(ActionText::Attachable.displayable_sgid(sgid), sgid)
        end
      end

      def attachment_nodes
        @attachment_nodes ||= fragment.find_all(ActionText::Attachment.tag_name)
      end

      def attachment_gallery_nodes
        @attachment_gallery_nodes ||= ActionText::AttachmentGallery.find_attachment_gallery_nodes(fragment)
      end

      def attachment_for_node(node, with_full_attributes: true)
        attachment = ActionText::Attachment.from_node(node)
        with_full_attributes ? attachment.with_full_attributes : attachment
      end

      def with_located_attachable(node, &block)
        sgid = node["sgid"]
        attachable = attachables_by_sgid[sgid] if sgid.present?
        ActionText::Attachable.with_located_attachable(node, attachable, &block)
      end

      def attachables_by_sgid
        @attachables_by_sgid ||= ActionText::Attachable.from_attachable_sgids(
          attachment_nodes.filter_map { |node| node["sgid"].presence }
        )
      end

      def attachment_gallery_for_node(node)
        ActionText::AttachmentGallery.from_node(node, attachables_by_sgid)
      end
  end
end

ActiveSupport.run_load_hooks :action_text_content, ActionText::Content
