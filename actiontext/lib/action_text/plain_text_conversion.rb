# frozen_string_literal: true

module ActionText
  module PlainTextConversion
    extend self

    def node_to_plain_text(node)
      list_item_positions = {}
      BottomUpReducer.new(node).reduce do |n, child_values|
        plain_text_for_node(n, child_values, list_item_positions)
      end.then(&method(:remove_trailing_newlines))
    end

    private
      def plain_text_for_node(node, child_values, list_item_positions)
        method = plain_text_method_for_node(node)
        if method == :plain_text_for_li_node
          plain_text_for_li_node(node, child_values, list_item_positions)
        elsif respond_to?(method, true)
          send(method, node, child_values)
        else
          plain_text_for_child_values(child_values)
        end
      end

      def plain_text_method_for_node(node)
        :"plain_text_for_#{node.name}_node"
      end

      def plain_text_for_child_values(child_values)
        child_values.join
      end

      def plain_text_for_unsupported_node(node, _child_values)
        ""
      end

      %i[ script style].each do |element|
        alias_method :"plain_text_for_#{element}_node", :plain_text_for_unsupported_node
      end

      def plain_text_for_block(node, child_values)
        "#{remove_trailing_newlines(plain_text_for_child_values(child_values))}\n\n"
      end

      %i[ h1 h2 h3 h4 h5 h6 p pre ].each do |element|
        alias_method :"plain_text_for_#{element}_node", :plain_text_for_block
      end

      def plain_text_for_list(node, child_values)
        "#{break_if_nested_list(node, plain_text_for_block(node, child_values))}"
      end

      %i[ ul ol ].each do |element|
        alias_method :"plain_text_for_#{element}_node", :plain_text_for_list
      end

      def plain_text_for_br_node(node, _child_values)
        "\n"
      end

      def plain_text_for_text_node(node, _child_values)
        remove_trailing_newlines(node.text)
      end

      def plain_text_for_div_node(node, child_values)
        "#{remove_trailing_newlines(plain_text_for_child_values(child_values))}\n"
      end

      def plain_text_for_figcaption_node(node, child_values)
        "[#{remove_trailing_newlines(plain_text_for_child_values(child_values))}]"
      end

      def plain_text_for_blockquote_node(node, child_values)
        text = plain_text_for_block(node, child_values)
        return "“”" if text.blank?

        text = text.dup
        text.insert(text.rindex(/\S/) + 1, "”")
        text.insert(text.index(/\S/), "“")
        text
      end

      def plain_text_for_li_node(node, child_values, list_item_positions)
        bullet = bullet_for_li_node(node, list_item_positions)
        text = remove_trailing_newlines(plain_text_for_child_values(child_values))
        indentation = indentation_for_li_node(node)

        "#{indentation}#{bullet} #{text}\n"
      end

      def remove_trailing_newlines(text)
        text.chomp("")
      end

      def bullet_for_li_node(node, list_item_positions)
        if list_node_name_for_li_node(node) == "ol"
          "#{position_for_li_node(node, list_item_positions)}."
        else
          "•"
        end
      end

      def position_for_li_node(node, list_item_positions)
        unless list_item_positions.key?(node)
          preceding_sibling_elements_count = 0
          node.parent.children.each do |sibling|
            list_item_positions[sibling] = preceding_sibling_elements_count + 1 if sibling.name == "li"
            preceding_sibling_elements_count += 1 if sibling.element?
          end
        end

        list_item_positions[node]
      end

      def list_node_name_for_li_node(node)
        list_node_names_for_node(node).first
      end

      def indentation_for_li_node(node)
        depth = list_node_depth_for_node(node)
        if depth > 1
          "  " * (depth - 1)
        end
      end

      def list_node_depth_for_node(node)
        list_node_names_for_node(node).size
      end

      def list_node_names_for_node(node)
        names = []
        while (node = node.parent) && !node.document?
          name = node.name
          names << name if name == "ul" || name == "ol"
        end
        names
      end

      def break_if_nested_list(node, text)
        if list_node_depth_for_node(node) > 0
          "\n#{text}"
        else
          text
        end
      end
  end
end
