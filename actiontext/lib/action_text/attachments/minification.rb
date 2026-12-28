# frozen_string_literal: true

module ActionText
  module Attachments
    module Minification
      extend ActiveSupport::Concern

      class_methods do
        def fragment_by_minifying_attachments(content)
          Fragment.wrap(content).replace(ActionText::Attachment.tag_name) do |node|
            node.inner_html = ""
            # The preview URL is generated for each edit, so it's never stored.
            node.delete("preview-url")
            node
          end
        end
      end
    end
  end
end
