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

      test "collects lists of binds whose placeholder ignores the bind index" do
        collector = Collectors::SQLStringWithBinds.new
        collector.add_binds([1, 2, 3]) { "?" } << "; "
        collector.add_binds([4]) { "?" } << "; "
        collector.add_binds([]) { "?" } << "; "
        collector.add_bind(5) { |index| "$#{index}" }

        assert_equal ["?, ?, ?; ?; ; $5", [1, 2, 3, 4, 5]], collector.value
      end
    end
  end
end
