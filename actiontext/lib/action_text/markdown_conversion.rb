# frozen_string_literal: true

require "uri"

module ActionText
  # # Action Text Markdown Conversion
  #
  # Converts an HTML fragment into a Markdown string. Used by `ActionText::Content#to_markdown`
  # and `ActionText::Fragment#to_markdown` to produce Markdown representations of rich text.
  #
  # Example: `<h1>Release Notes</h1>` => `# Release Notes`, a markdown heading.
  #
  # Note that this converter escapes text nodes so it won't render as markdown.
  #
  # Example: `<p># Release Notes</p>` => `\# Release Notes`, not a heading.
  module MarkdownConversion
    extend self

    RAW_MARKDOWN_TAG_NAME = "action-text-markdown" # :nodoc:

    # Converts a Nokogiri HTML `node` into a Markdown string.
    #
    # ```
    # node = Nokogiri::HTML4.fragment("<p>Hello <strong>world</strong></p>")
    # MarkdownConversion.node_to_markdown(node) # => "Hello **world**"
    # ```
    #
    # NOTE: text inside `<action-text-markdown>` elements is emitted without escaping, so this
    # method is not safe for untrusted content. Convert user-supplied markup through
    # ActionText::Content, which strips those elements while canonicalizing.
    #
    #: (Nokogiri::XML::Node) -> String
    def node_to_markdown(node)
      BottomUpReducer.new(node).reduce do |n, child_values|
        markdown_for_node(n, child_values)
      end.strip
    end

    # Returns a copy of `fragment` with `<action-text-markdown>` elements replaced by their
    # children, leaving the text to be escaped like any other.
    #
    # #render_attachment wraps already-rendered Markdown in that element so #node_to_markdown
    # emits it without escaping. Only Action Text may do that, so ActionText::Content unwraps
    # the element while canonicalizing: anything carrying it at that point came from outside
    # the framework.
    #
    #: (ActionText::Fragment) -> ActionText::Fragment
    def fragment_by_unwrapping_raw_markdown_tags(fragment)
      ActionText::Fragment.wrap(fragment).update do |source|
        source.css(RAW_MARKDOWN_TAG_NAME).each do |node|
          node.replace(node.children)
        end
      end
    end

    # Returns an element holding `attachment`'s Markdown, for `ActionText::Content#to_markdown` to
    # substitute in place of the attachment. #node_to_markdown emits the element's text verbatim
    # rather than escaping it as ordinary Markdown source.
    def render_attachment(attachment, attachment_links: false)
      ActionText::HtmlConversion.create_element(RAW_MARKDOWN_TAG_NAME).tap do |node|
        node.content = attachment.to_markdown(attachment_links: attachment_links)
      end
    end

    # Returns a Markdown link: `[title](url)`.
    #
    # Escapes metacharacters in `title`, and encodes characters in `url` that would break the link
    # syntax or that Markdown would decode, such as `\` and `&`.
    #
    # ```
    # MarkdownConversion.markdown_link("photo", "https://example.com/photo_(large).png")
    # # => "[photo](https://example.com/photo_%28large%29.png)"
    # ```
    #
    # Pass `image: true` to produce an image link (`![title](url)`).
    #
    # ```
    # MarkdownConversion.markdown_link("photo", "https://example.com/photo.png", image: true)
    # # => "![photo](https://example.com/photo.png)"
    # ```
    #
    # If the URI scheme is not allowed (per `Rails::HTML::Sanitizer.allowed_uri?`), returns the
    # escaped title wrapped in escaped brackets (`\[title\]`).
    #
    # ```
    # MarkdownConversion.markdown_link("click", "javascript:alert(1)")
    # # => "\\[click\\]"
    # ```
    def markdown_link(title, url, image: false)
      if Rails::HTML::Sanitizer.allowed_uri?(url)
        "#{"!" if image}[#{escape_markdown_text(title)}](#{encode_href(url)})"
      else
        "\\[#{escape_markdown_text(title)}\\]"
      end
    end

    # Backslash-escapes CommonMark metacharacters in `text` so they are treated
    # as literal characters by Markdown renderers.
    #
    # ```
    # MarkdownConversion.escape_markdown_text("**Important**")
    # # => "\\*\\*Important\\*\\*"
    # ```
    #
    #: (String) -> String
    def escape_markdown_text(text)
      normalize_line_endings(text).gsub(MARKDOWN_METACHARACTERS) { |c| "\\#{c}" }
    end

    private
      BOLD_TAGS = %w[b strong].freeze
      ITALIC_TAGS = %w[i em].freeze
      LIST_BULLET = /\A(-|\d+\.) /
      LIST_INDENT = "  "
      ENCODE_HREF_CHARS = /[() <>\\|\n\r\t]/
      # Block markers count at the start of a line indented by up to three spaces, so the anchor
      # below looks past a newline inside a text node and past that much leading whitespace.
      MARKDOWN_METACHARACTERS = /
        [\\`*_{}\[\]|~<>]         # metacharacters that should be escaped generally
        | ^[ ]{0,3}\K(?:
            \#(?=[\s\#]|\z)       # leading hash before space or another hash: ATX heading
          | =(?=[=\s]|\z)         # leading equals before space or another equals: setext heading
          | -                     # leading hyphen: list item, thematic break, or setext heading
          | \+(?=\s|\z)           # leading plus before space: list item
          | \d+\K[.)](?=\s|\z)    # leading "1." or "1)" with trailing space: ordered list item (only the dot or parenthesis is matched)
        )
      /x
      SKIP_ESCAPING_PARENTS = [ RAW_MARKDOWN_TAG_NAME, "code", "pre" ].freeze
      INLINE_ELEMENTS = [ RAW_MARKDOWN_TAG_NAME, *%w[
        a abbr b bdi bdo cite code data del dfn em i kbd mark q
        rp rt ruby s samp small span strong sub sup time u var
      ] ].freeze
      SINGLE_LINE_ANCESTORS = [ *INLINE_ELEMENTS, *%w[h1 h2 h3 h4 h5 h6 summary tr td th] ].freeze
      LEADING_PRETTY_PRINT_WHITESPACE = /\A\s*\n\s*/
      TRAILING_PRETTY_PRINT_WHITESPACE = /\s*\n\s*\z/
      private_constant :BOLD_TAGS, :ITALIC_TAGS, :LIST_BULLET, :LIST_INDENT, :ENCODE_HREF_CHARS,
        :MARKDOWN_METACHARACTERS, :SKIP_ESCAPING_PARENTS, :INLINE_ELEMENTS, :SINGLE_LINE_ANCESTORS,
        :LEADING_PRETTY_PRINT_WHITESPACE, :TRAILING_PRETTY_PRINT_WHITESPACE

      def markdown_for_node(node, child_values)
        if node.text?
          if node.content.blank? && !significant_whitespace?(node)
            ""
          elsif skip_markdown_escaping?(node)
            node.content
          else
            escape_markdown_text(strip_pretty_print_indentation(node))
          end
        elsif node.element?
          method_name = :"visit_#{node.name.tr("-", "_")}"
          if respond_to?(method_name, true)
            send(method_name, node, child_values)
          else
            visit__container(node, child_values)
          end
        else
          join_children(child_values)
        end
      end

      def visit_strong(node, child_values)
        inner = join_children(child_values)

        # lexxy redundantly wraps bold subtrees in `<b>`
        if ancestor_named?(node, BOLD_TAGS, max_depth: 4)
          inner
        else
          [ :bold, inner ]
        end
      end
      alias_method :visit_b, :visit_strong

      def visit_em(node, child_values)
        inner = join_children(child_values)

        # lexxy redundantly wraps emphasized subtrees in `<i>`
        if ancestor_named?(node, ITALIC_TAGS, max_depth: 4)
          inner
        else
          [ :italic, inner ]
        end
      end
      alias_method :visit_i, :visit_em

      def visit_s(_node, child_values)
        "~~#{join_children(child_values)}~~"
      end
      alias_method :visit_del, :visit_s

      def visit_code(node, child_values)
        inner = join_children(child_values)
        if node.parent&.name == "pre"
          inner
        else
          inline_code(inner, node)
        end
      end

      def visit_pre(node, child_values)
        inner = normalize_line_endings(join_children(child_values)).delete_prefix("\n").delete_suffix("\n")

        if single_line_context?(node)
          inline_code(inner, node)
        else
          fence = code_fence(inner)
          "#{fence}\n#{inner}\n#{fence}\n\n"
        end
      end

      def visit_p(_node, child_values)
        "#{join_children(child_values)}\n\n"
      end

      def visit__heading(_node, child_values, level)
        "#{"#" * level} #{join_children(child_values)}\n\n"
      end
      def visit_h1(node, child_values) = visit__heading(node, child_values, 1)
      def visit_h2(node, child_values) = visit__heading(node, child_values, 2)
      def visit_h3(node, child_values) = visit__heading(node, child_values, 3)
      def visit_h4(node, child_values) = visit__heading(node, child_values, 4)
      def visit_h5(node, child_values) = visit__heading(node, child_values, 5)
      def visit_h6(node, child_values) = visit__heading(node, child_values, 6)

      def visit_blockquote(_node, child_values)
        quoted = join_children(child_values).strip.lines.map { |line| "> #{line}" }.join
        "#{quoted}\n\n"
      end

      def visit_ul(node, child_values)
        items = list_item_lines(node, child_values, prefix: "- ")
        "#{items}\n\n"
      end

      def visit_ol(node, child_values)
        items = list_item_lines(node, child_values, prefix: ->(i) { "#{i + 1}. " })
        "#{items}\n\n"
      end

      def visit_a(node, child_values)
        inner = join_children(child_values)
        if (href = node["href"]) && Rails::HTML::Sanitizer.allowed_uri?(href)
          "[#{flatten_to_inline(inner)}](#{encode_href(href)})"
        else
          inner
        end
      end

      def flatten_to_inline(text)
        return text unless text.match?(/[\r\n]/)

        text.gsub(/[\r\n]+/, " ")
      end

      # Markdown ends a line at a bare CR, but String#lines and String#split("\n") do not, so a
      # CR inside a fence would slip past the indentation #format_list_item and #visit_blockquote
      # add to each line and land outside the block.
      def normalize_line_endings(text)
        text.gsub(/\r\n?/, "\n")
      end

      def visit_tr(node, child_values)
        # An empty row (e.g. `<tr></tr>`) renders as a header-less, separator-less
        # `|  |` line, so skip it the way empty `<li>` elements are skipped.
        return "" if node.element_children.empty?

        # lexxy does not emit `thead`, so we need to infer header rows from `tr` contents
        if node.element_children.all? { |cell| cell.name == "th" }
          visit__table_header_row(node, child_values)
        else
          "| #{table_row_cells(node, child_values).join(" | ")} |\n"
        end
      end

      def visit_summary(_node, child_values)
        "**#{join_children(child_values)}**\n\n"
      end

      def visit_br(_node, _child_values)
        "\n"
      end

      def visit_hr(_node, _child_values)
        "---\n\n"
      end

      # Attachment markdown is wrapped in <action-text-markdown> by Content#to_markdown so it passes
      # through without text escaping.
      #
      # The attachment was converted on its own, so a nested ContentAttachment's \`pre\` became a
      # fenced block without regard for where the attachment sits. In a single-line context the
      # fence would land mid-line and release the unescaped code, so collapse it into a code span
      # (escaping pipes in a table row, as #inline_code does). Elsewhere, multi-line Markdown has
      # to start its own block for the same reason.
      def visit_action_text_markdown(node, child_values)
        markdown = join_children(child_values)

        if single_line_context?(node)
          markdown = flatten_to_inline(markdown)
          markdown = markdown.gsub(/(?<!\\)\|/, "\\|") if node.ancestors.any? { |ancestor| ancestor.name == "tr" }
          markdown
        elsif markdown.match?(/[\r\n]/)
          "#{markdown}\n\n"
        else
          markdown
        end
      end

      # A container contributes no Markdown of its own, and neither does an element with no
      # visitor at all. #join_children reads a trailing blank line as "this value is a block"
      # and uses it to keep the next value off the same line, so a container holding a block
      # has to report one too. Flatten that away and a fence inside the container lands
      # mid-line, releasing the `pre` content #markdown_for_node emits unescaped.
      def visit__container(_node, child_values)
        inner = join_children(child_values)

        if child_values.any? { |value| block_value?(value) }
          "#{inner.rstrip}\n\n"
        else
          inner
        end
      end
      # Trix uses <div> as its default block element and represents newlines as <br> tags (see
      # piece_view.js and block_view.js in the Trix source). Unlike <p>, a div of inline content
      # adds no paragraph-separating newlines: its <br> children already provide the spacing.
      alias_method :visit_div, :visit__container
      alias_method :visit_li, :visit__container
      alias_method :visit_td, :visit__container
      alias_method :visit_th, :visit__container
      alias_method :visit_thead, :visit__container
      alias_method :visit_tbody, :visit__container

      def block_value?(value)
        stringify(value).end_with?("\n\n")
      end

      # Avoid including content from elements that aren't meaningful for markdown output
      def visit__unsupported(_node, _child_values)
        ""
      end
      alias_method :visit_script, :visit__unsupported
      alias_method :visit_style, :visit__unsupported

      def visit__table_header_row(node, child_values)
        cells = table_row_cells(node, child_values)
        row = "| #{cells.join(" | ")} |\n"
        separator = "| #{Array.new(cells.size, "---").join(" | ")} |\n"
        "#{row}#{separator}"
      end

      # A raw newline inside a Markdown table row ends the row, so flatten inline
      # breaks (e.g. `<br>`) to spaces to keep every cell on a single line.
      def table_row_cells(node, child_values)
        child_values_for_elements(node, child_values).map { |v| flatten_to_inline(stringify(v)).strip }
      end

      def list_item_lines(list_node, child_values, prefix:)
        element_values = child_values_for_elements(list_node, child_values)
        element_values.each_with_index.filter_map do |value, index|
          text = stringify(value)
          lines = text.split("\n").reject(&:blank?)
          next if lines.empty?

          bullet = prefix.respond_to?(:call) ? prefix.call(index) : prefix
          format_list_item(lines, bullet)
        end.join("\n")
      end

      # A list item's later lines have to be indented to the width of its marker. Indent them
      # less and the item ends there, which for a fenced code block means the fence closes
      # early and the rest of the `pre` content #markdown_for_node emits unescaped is released
      # as Markdown source. `- ` happens to be as wide as LIST_INDENT; `1. ` is not.
      def format_list_item(lines, bullet)
        first, *rest = lines
        leader = first.match?(LIST_BULLET) ? LIST_INDENT : bullet
        indent = " " * leader.length
        ([ leader + first ] + rest.map { |line| indent + line }).join("\n")
      end

      def join_children(child_values)
        merged = []

        child_values.each do |value|
          # Merge adjacent bold/italic runs which Lexxy emits
          if value.is_a?(Array) && (value[0] == :bold || value[0] == :italic)
            if merged.last.is_a?(Array) && merged.last[0] == value[0]
              merged.last[1] = merged.last[1] + code_span_separator(merged.last[1], value[1]) + value[1]
            else
              merged << [ value[0], value[1] ]
            end
          else
            merged << value
          end
        end

        parts = merged.map { |v| stringify(v) }
        result = +""
        parts.each do |part|
          # A block child has to begin its own block. Renderers disagree about whether a fence or
          # a list may interrupt a paragraph, and one that says no releases the content the fence
          # was holding, so separate with a blank line rather than a single newline.
          if !result.empty? && part.end_with?("\n\n")
            result << "\n" until result.end_with?("\n\n")
          end
          result << code_span_separator(result, part) << part
        end
        result
      end

      # When two code spans are adjacent, CommonMark reads their touching delimiters as one longer
      # backtick string that closes neither span, and then parses the code text, which #markdown_for_node
      # emits unescaped, as Markdown.
      def code_span_separator(left, right)
        left.end_with?("`") && right.start_with?("`") ? " " : ""
      end

      def child_values_for_elements(node, child_values)
        node.children.zip(child_values).filter_map do |child, value|
          value if child.element?
        end
      end

      def stringify(value)
        case value
        when Array
          case value[0]
          when :bold then wrap_emphasis(value[1], "**")
          when :italic then wrap_emphasis(value[1], "*")
          else value.join
          end
        else
          value.to_s
        end
      end

      # Make sure `<strong> hello </strong>` becomes ` **hello** ` and not `** hello **`
      # (the latter is not valid markdown).
      def wrap_emphasis(text, marker)
        leading = text[/\A\s*/]
        trailing = text[/\s*\z/]
        inner = text.strip
        "#{leading}#{marker}#{inner}#{marker}#{trailing}"
      end

      def code_fence(content)
        max_run = content.scan(/`{3,}/).map(&:length).max || 0
        "`" * [3, max_run + 1].max
      end

      # Two things break a code span's delimiter. A blank line closes the paragraph before the
      # closing backtick string arrives -- Markdown turns the line endings inside a code span
      # into spaces anyway, so collapse them and the span always closes. And a lone backtick
      # followed by whitespace does not open a span in every renderer (kramdown refuses it), so
      # widen the delimiter when the content leads with whitespace.
      #
      # In a table row, kramdown rebuilds a span that leads with whitespace with a single
      # backtick, so strip the whitespace. GFM ends a table cell at any unescaped pipe, even one
      # inside a code span, so escape pipes there.
      def inline_code(content, node)
        content = flatten_to_inline(content)
        if node.ancestors.any? { |ancestor| ancestor.name == "tr" }
          content = content.strip.gsub("|", "\\|")
        end
        max_run = content.scan(/`+/).map(&:length).max || 0
        fence = "`" * [content.match?(/\A\s/) ? 2 : 1, max_run + 1].max
        if content.start_with?("`") || content.end_with?("`")
          "#{fence} #{content} #{fence}"
        else
          "#{fence}#{content}#{fence}"
        end
      end

      def strip_pretty_print_indentation(node)
        content = node.content
        return content unless content.include?("\n")

        content
          .sub(LEADING_PRETTY_PRINT_WHITESPACE, inline_sibling?(node.previous_sibling) ? " " : "")
          .sub(TRAILING_PRETTY_PRINT_WHITESPACE, inline_sibling?(node.next_sibling) ? " " : "")
      end

      def significant_whitespace?(node)
        inline_sibling?(node.previous_sibling) &&
          inline_sibling?(node.next_sibling)
      end

      def inline_sibling?(sibling)
        sibling&.text? || sibling&.name&.in?(INLINE_ELEMENTS)
      end

      def ancestor_named?(node, names, max_depth:)
        current = node.parent
        max_depth.times do
          break unless current&.element?
          return true if current.name.in?(names)
          current = current.parent
        end
        false
      end

      def encode_href(href)
        URI::RFC2396_PARSER.escape(href, ENCODE_HREF_CHARS).gsub("&", "&amp;")
      end

      # A fenced code block opens only at the start of a line. A link, a heading, a summary
      # and a table row or cell each splice their descendants into a line they have already
      # begun, and Markdown cannot hold a block inside an inline element at all, so under
      # any of them the fence never opens and the `pre` content #markdown_for_node emits
      # unescaped is released as Markdown source. See SKIP_ESCAPING_PARENTS.
      def single_line_context?(node)
        node.ancestors.any? { |ancestor| ancestor.element? && ancestor.name.in?(SINGLE_LINE_ANCESTORS) }
      end

      def skip_markdown_escaping?(node)
        node.parent&.name.in?(SKIP_ESCAPING_PARENTS)
      end
  end
end
