# frozen_string_literal: true

module ActionText
  class AttachmentGallery
    include ActiveModel::Model

    TAG_NAME = "div"
    private_constant :TAG_NAME

    class << self
      def fragment_by_canonicalizing_attachment_galleries(content)
        fragment_by_replacing_attachment_gallery_nodes(content) do |node|
          "<#{TAG_NAME}>#{node.inner_html}</#{TAG_NAME}>"
        end
      end

      def fragment_by_replacing_attachment_gallery_nodes(content)
        fragment = Fragment.wrap(content)
        return Fragment.new(fragment.source) if find_attachment_gallery_nodes(fragment).empty?

        fragment.update do |source|
          find_attachment_gallery_nodes(source).each do |node|
            node.replace(yield(node).to_s)
          end
        end
      end

      def find_attachment_gallery_nodes(content)
        fragment = Fragment.wrap(content)
        return [] if fragment.find_all(ActionText::Attachment.tag_name).none? { |node| node["presentation"] == "gallery" }

        fragment.find_all(selector).select do |node|
          node.children.all? do |child|
            if child.text?
              /\A(\n|\ )*\z/.match?(child.text)
            else
              child.matches? attachment_selector
            end
          end
        end
      end

      def from_node(node, attachables_by_sgid = {})
        new(node, attachables_by_sgid)
      end

      def attachment_selector
        "#{ActionText::Attachment.tag_name}[presentation=gallery]"
      end

      def selector
        "#{TAG_NAME}:has(#{attachment_selector} + #{attachment_selector})"
      end
    end

    attr_reader :node

    #: (Nokogiri::XML::Element, ?Hash[String, top]) -> void
    def initialize(node, attachables_by_sgid = {})
      @node = node
      @attachables_by_sgid = attachables_by_sgid
    end

    def attachments
      @attachments ||= node.css(ActionText::AttachmentGallery.attachment_selector).map do |node|
        ActionText::Attachable.with_located_attachable(node, @attachables_by_sgid[node["sgid"]]) do
          ActionText::Attachment.from_node(node).with_full_attributes
        end
      end
    end

    def size
      attachments.size
    end

    def inspect
      "#<#{self.class.name} size=#{size.inspect}>"
    end
  end
end
