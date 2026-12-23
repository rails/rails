# frozen_string_literal: true

module ActionText
  class Editor::TrixEditor < Editor # :nodoc:
    def as_canonical(editable_fragment)
      editable_fragment.replace(TrixAttachment::SELECTOR, &method(:from_trix_attachment))
    end

    def as_editable(canonical_fragment)
      canonical_fragment.replace(Attachment.tag_name, &method(:to_trix_attachment))
    end

    def editor_tag(...)
      Tag.new(editor_name, ...)
    end

    private
      def to_trix_attachment(node)
        attachment_attributes = node.attributes.transform_values(&:value)

        # Trix displays the url, so the URL of the file travels as fileurl until the content is submitted.
        if (preview_url = attachment_attributes.delete("preview-url"))
          attachment_attributes.update("url" => preview_url, "fileurl" => attachment_attributes["url"])
        end

        TrixAttachment.from_attributes(attachment_attributes)
      end

      def from_trix_attachment(node)
        trix_attachment = TrixAttachment.new(node)
        attachment_attributes = trix_attachment.attributes

        if (file_url = attachment_attributes["fileurl"])
          attachment_attributes = attachment_attributes.merge("url" => file_url.presence)
        end

        Attachment.from_attributes(attachment_attributes)
      end
  end

  class Editor::TrixEditor::Tag < Editor::Tag # :nodoc:
    def render_in(view_context, ...)
      name = options.delete(:name)
      form = options.delete(:form)
      value = options.delete(:value)
      value = view_context.capture(&@block) if @block && value.nil?

      options[:class] ||= "#{editor_name}-content"
      options[:input] ||= options[:id] ?
        "#{options[:id]}_#{editor_name}_input_#{name.to_s.gsub(/\[.*\]/, "")}" :
        "#{editor_name}_input_#{self.class.id += 1}"
      input_tag = view_context.hidden_field_tag(name, value, id: options[:input], form: form)

      input_tag + view_context.content_tag(element_name, nil, options)
    end
  end
end
