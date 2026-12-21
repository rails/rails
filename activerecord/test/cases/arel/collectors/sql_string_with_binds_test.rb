# frozen_string_literal: true

require_relative "../helper"
require "arel/collectors/sql_string_with_binds"

module Arel
  module Collectors
    class TestSqlStringWithBinds < Arel::Test
      test "collects SQL and binds in the same order" do
        collector = Collectors::SQLStringWithBinds.new
        placeholder = ->(index) { "$#{index}" }

        assert_same collector, collector << "VALUES ("
        assert_same collector, collector.add_bind("one", &placeholder)
        collector << ", "
        assert_same collector, collector.add_binds(["two", "three"], ->(bind) { bind.upcase }, &placeholder)
        collector << ", "
        assert_same collector, collector.add_binds(["four"], &placeholder)
        assert_same collector, collector << ")"

        assert_equal ["VALUES ($1, $2, $3, $4)", ["one", "TWO", "THREE", "four"]], collector.value
      end
    end
  end
end
