# frozen_string_literal: true

require "abstract_unit"

module ActionDispatch
  module Journey
    module GTG
      class TestBuilder < ActiveSupport::TestCase
        def test_following_states_multi
          table = tt ["a|a"]
          assert_equal 1, table.move([0, nil], "a", "a", 0, true).each_slice(2).count
        end

        def test_following_states_multi_regexp
          table = tt [":a|b"]
          assert_equal 1, table.move([0, nil], "fooo", "fooo", 0, true).each_slice(2).count
          assert_equal 2, table.move([0, nil], "b", "b", 0, true).each_slice(2).count
        end

        def test_multi_path
          table = tt ["/:a/d", "/b/c"]

          [
            [1, "/"],
            [2, "b"],
            [2, "/"],
            [1, "c"],
          ].inject([0, nil]) { |state, (exp, sym)|
            new = table.move(state, sym, sym, 0, sym != "/")
            assert_equal exp, new.each_slice(2).count
            new
          }
        end

        def test_match_data_ambiguous
          table = tt %w{
            /articles(.:format)
            /articles/new(.:format)
            /articles/:id/edit(.:format)
            /articles/:id(.:format)
          }

          sim = Simulator.new table

          memos = sim.memos "/articles/new"
          assert_equal 2, memos.length
        end

        ##
        # Identical Routes may have different restrictions.
        def test_match_same_paths
          table = tt %w{
            /articles/new(.:format)
            /articles/new(.:format)
          }

          sim = Simulator.new table

          memos = sim.memos "/articles/new"
          assert_equal 2, memos.length
        end

        def test_catchall
          table = tt %w{
            /
            /*unmatched_route
          }

          sim = Simulator.new table

          # matches just the /*unmatched_route
          memos = sim.memos "/test"
          assert_equal 1, memos.length

          # matches just the /
          memos = sim.memos "/"
          assert_equal 1, memos.length
        end

        def test_optional_groups_share_accepting_states
          root = ast ["/search(/a)(/b)(/c)"]
          memo = root.children.first.memo
          table = Builder.new(root).transition_table
          sim = Simulator.new table

          # One accepting state for /search and one for each possible last group.
          assert_equal 4, table.accepting_states.size
          assert_equal [memo], sim.memos("/search/b")
          assert_equal [memo], sim.memos("/search/a/b")
          assert_equal [memo], sim.memos("/search/c")
          assert_equal [memo], sim.memos("/search/a/b/c")
          assert_empty sim.memos("/search/c/a") { [] }
        end

        def test_optional_prefix_shares_transitions_and_preserves_route_order
          root = ast ["(/:locale)/posts/:id/edit", "(/:locale)/posts/:id/edit"]
          table = Builder.new(root).transition_table
          sim = Simulator.new table

          assert_equal 1, table.transitions.count { |_, sym, _| sym == "edit" }
          assert_equal root.children.map(&:memo), sim.memos("/posts/1/edit")
          assert_equal root.children.map(&:memo), sim.memos("/en/posts/1/edit")
        end

        def test_same_following_positions_can_accept_different_routes
          root = ast ["(/a)/b(/c)", "/a/b", "/b"]
          shared, with_a, without_a = root.children.map(&:memo)
          sim = Simulator.new Builder.new(root).transition_table

          assert_equal [shared, with_a], sim.memos("/a/b")
          assert_equal [shared, without_a], sim.memos("/b")
          assert_equal [shared], sim.memos("/a/b/c")
          assert_equal [shared], sim.memos("/b/c")
        end

        private
          def ast(strings)
            parser = Journey::Parser.new
            asts   = strings.map { |string|
              memo = Object.new
              ast  = parser.parse string
              ast.each { |n| n.memo = memo }
              ast
            }
            Nodes::Or.new asts
          end

          def tt(strings)
            Builder.new(ast(strings)).transition_table
          end
      end
    end
  end
end
