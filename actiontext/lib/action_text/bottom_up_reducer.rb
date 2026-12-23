# frozen_string_literal: true

module ActionText
  class BottomUpReducer # :nodoc:
    def initialize(node)
      @node = node
    end

    # Each node comes right after its children, so their values are the last ones.
    def reduce
      values = []
      traverse_bottom_up(@node) do |node, children_count|
        values << yield(node, values.pop(children_count))
      end
      values.last
    end

    private
      def traverse_bottom_up(node)
        call_stack, processing_stack = [ node ], []

        while node = call_stack.pop
          children = node.text? ? [] : node.children.to_a
          processing_stack.push(node, children.size)
          call_stack.concat children
        end

        until processing_stack.empty?
          node, children_count = processing_stack.pop(2)
          yield node, children_count
        end
      end
  end
end
