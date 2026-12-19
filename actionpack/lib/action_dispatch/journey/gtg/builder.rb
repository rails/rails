# frozen_string_literal: true

require "action_dispatch/journey/gtg/transition_table"

module ActionDispatch
  module Journey # :nodoc:
    module GTG # :nodoc:
      class Builder # :nodoc:
        DUMMY_END_NODE = Nodes::Dummy.new

        attr_reader :root, :ast

        def initialize(root)
          @root      = root
          @ast       = Nodes::Cat.new root, DUMMY_END_NODE
          @followpos = build_followpos
        end

        def transition_table
          dtrans  = TransitionTable.new
          start   = firstpos(root)
          states  = { start => 0 }
          pending = [start, 0]

          until pending.empty?
            positions = pending.shift
            from = pending.shift

            positions.group_by { |pos| symbol(pos) }.each do |sym, matching|
              following = matching.flat_map { |pos| @followpos[pos] }
              following.uniq!
              next if following.empty?

              # Different paths can lead to the same positions but accept
              # different routes. Keep the memos in their original order.
              if following.delete(DUMMY_END_NODE)
                memos = []
                matching.each do |pos|
                  memos << pos.memo if @followpos[pos].include?(DUMMY_END_NODE)
                end
                key = [following, memos.map(&:object_id)]
              else
                key = following
              end

              unless to = states[key]
                to = states[key] = states.size
                memos&.each { |memo| dtrans.add_memo(to, memo) }
                pending << following << to unless following.empty?
              end

              dtrans[from, to] = sym
            end
          end

          dtrans
        end

        def nullable?(node)
          case node
          when Nodes::Group
            true
          when Nodes::Star
            # the default star regex is /(.+)/ which is NOT nullable but since different
            # constraints can be provided we must actually check if this is the case or not.
            node.regexp.match?("")
          when Nodes::Or
            node.children.any? { |c| nullable?(c) }
          when Nodes::Cat
            nullable?(node.left) && nullable?(node.right)
          when Nodes::Terminal
            !node.left
          when Nodes::Unary
            nullable?(node.left)
          else
            raise ArgumentError, "unknown nullable: %s" % node.class.name
          end
        end

        def firstpos(node)
          case node
          when Nodes::Star
            firstpos(node.left)
          when Nodes::Cat
            if nullable?(node.left)
              firstpos(node.left) | firstpos(node.right)
            else
              firstpos(node.left)
            end
          when Nodes::Or
            node.children.flat_map { |c| firstpos(c) }.tap(&:uniq!)
          when Nodes::Unary
            firstpos(node.left)
          when Nodes::Terminal
            nullable?(node) ? [] : [node]
          else
            raise ArgumentError, "unknown firstpos: %s" % node.class.name
          end
        end

        def lastpos(node)
          case node
          when Nodes::Star
            lastpos(node.left)
          when Nodes::Or
            node.children.flat_map { |c| lastpos(c) }.tap(&:uniq!)
          when Nodes::Cat
            if nullable?(node.right)
              lastpos(node.left) | lastpos(node.right)
            else
              lastpos(node.right)
            end
          when Nodes::Terminal
            nullable?(node) ? [] : [node]
          when Nodes::Unary
            lastpos(node.left)
          else
            raise ArgumentError, "unknown lastpos: %s" % node.class.name
          end
        end

        private
          def build_followpos
            table = Hash.new(EMPTY_ARRAY).compare_by_identity
            @ast.each do |n|
              case n
              when Nodes::Cat
                following = firstpos(n.right)
                lastpos(n.left).each { |i| table[i] += following }
              end
            end
            table
          end

          def symbol(edge)
            edge.symbol? ? edge.regexp : edge.left
          end
      end
    end
  end
end
