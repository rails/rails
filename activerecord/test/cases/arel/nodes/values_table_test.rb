# frozen_string_literal: true

require_relative "../helper"

module Arel
  module Nodes
    class ValuesTableTest < Arel::Test
      test "equality is equal with equal ivars" do
        array = [
          ValuesTable.new("owners", [ "id" ], [ [ 1 ] ]),
          ValuesTable.new("owners", [ "id" ], [ [ 1 ] ])
        ]

        assert_equal 1, array.uniq.size
      end

      test "equality is not equal with unequal ivars" do
        array = [
          ValuesTable.new("owners", [ "id" ], [ [ 1 ] ]),
          ValuesTable.new("owners", [ "id" ], [ [ 2 ] ])
        ]

        assert_equal 2, array.uniq.size
      end
    end
  end
end
