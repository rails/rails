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
          start   = root.firstpos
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
                memos&.flatten&.each { |memo| dtrans.add_memo(to, memo) }
                pending << following << to unless following.empty?
              end

              dtrans[from, to] = sym
            end
          end

          dtrans
        end

        private
          def build_followpos
            table = Hash.new(EMPTY_ARRAY).compare_by_identity
            @ast.each do |n|
              if Nodes::Cat === n
                following = n.right.firstpos
                n.left.lastpos.each { |i| table[i] += following }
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
