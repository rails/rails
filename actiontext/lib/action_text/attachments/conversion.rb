# frozen_string_literal: true

require "active_support/core_ext/object/try"

module ActionText
  module Attachments
    module Conversion # :nodoc:
      extend ActiveSupport::Concern

      class_methods do
        def fragment_by_converting_editor_attachments(content)
          canonical_fragment = Fragment.wrap(content)

          RichText.editor.as_canonical(canonical_fragment)
        end
      end

      def to_editor_attachment
        dup.to_editor_attachment!
      end

      def to_editor_attachment! # :nodoc:
        if (content = editor_attachment_content)
          node["content"] = content
        end
        if (preview_url = attachable.try(:editor_preview_url))
          node["preview-url"] = preview_url
        end
        self
      end

      private
        def editor_attachment_content
          if partial_path = (
            attachable.try(:to_editor_content_attachment_partial_path) ||
            ActionText.deprecator.silence { attachable.try(:to_trix_content_attachment_partial_path) }
          )
            ActionText::Content.render(partial: partial_path, formats: :html, object: self, as: model_name.element, locals: { in_editor: true }, implicit_locals: [:in_editor])
          end
        end
    end
  end
end
