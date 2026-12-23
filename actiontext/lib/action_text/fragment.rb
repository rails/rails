# frozen_string_literal: true

module ActionText
  class Fragment
    class << self
      def wrap(fragment_or_html)
        case fragment_or_html
        when self
          fragment_or_html
        when Nokogiri::XML::DocumentFragment # base class for all fragments
          new(fragment_or_html)
        else
          from_html(fragment_or_html)
        end
      end

      def from_html(html)
        new(ActionText::HtmlConversion.fragment_for_html(html.to_s.strip))
      end
    end

    TAG_OR_ATTRIBUTE_SELECTOR = /\A(?:([a-z][\w-]*)|\[([a-z][\w-]*)\])\z/

    # Whether XPath can match a tag in any namespace by name, as CSS does. Nokogiri's own libxml2 can.
    WILDCARD_NAMESPACES = begin
      Nokogiri::HTML::DocumentFragment.parse("<a></a>").xpath("descendant::*:a").any?
    rescue Nokogiri::XML::XPath::SyntaxError
      false
    end
    private_constant :TAG_OR_ATTRIBUTE_SELECTOR, :WILDCARD_NAMESPACES

    attr_reader :source

    delegate :deconstruct, to: "source.elements"

    #: (Nokogiri::XML::DocumentFragment) -> void
    def initialize(source)
      @source = source
    end

    def find_all(selector)
      if WILDCARD_NAMESPACES && TAG_OR_ATTRIBUTE_SELECTOR =~ selector &&
          source.is_a?(Nokogiri::XML::DocumentFragment) && source.document.html?
        # One query for the whole tree. DocumentFragment#css runs two for each top-level node.
        source.xpath("descendant::#{$1 ? "*:#{$1}" : "*[@#{$2}]"}")
      else
        source.css(selector)
      end
    end

    def update
      yield source = self.source.dup
      self.class.new(source)
    end

    # Shares the source when nothing matches: copying the tree costs more than searching it.
    def replace(selector)
      return self.class.new(source) if find_all(selector).empty?

      update do |source|
        self.class.new(source).find_all(selector).each do |node|
          replacement_node = yield(node)
          node.replace(replacement_node.to_s) if node != replacement_node
        end
      end
    end

    def to_plain_text
      @plain_text ||= PlainTextConversion.node_to_plain_text(source)
    end

    # NOTE: this does not canonicalize, so it is not safe for untrusted content. See the
    # note on ActionText::MarkdownConversion.node_to_markdown.
    def to_markdown
      @markdown ||= MarkdownConversion.node_to_markdown(source)
    end

    def to_html
      @html ||= HtmlConversion.node_to_html(source)
    end

    def to_s
      to_html
    end
  end
end
