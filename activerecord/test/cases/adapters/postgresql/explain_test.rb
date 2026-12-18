# frozen_string_literal: true

require "cases/helper"
require "models/author"
require "models/post"

class PostgreSQLExplainTest < ActiveRecord::PostgreSQLTestCase
  fixtures :authors, :author_addresses

  def test_explain_for_one_query
    explain = Author.where(id: 1).explain.inspect
    assert_match %r(EXPLAIN SELECT "authors"\.\* FROM "authors" WHERE "authors"\."id" = (?:\$1 \[\["id", 1\]\]|1)), explain
    assert_match %(QUERY PLAN), explain
  end

  def test_explain_with_eager_loading
    explain = Author.where(id: 1).includes(:posts).explain.inspect
    assert_match %(QUERY PLAN), explain
    assert_match %r(EXPLAIN SELECT "authors"\.\* FROM "authors" WHERE "authors"\."id" = (?:\$1 \[\["id", 1\]\]|1)), explain
    assert_match %r(EXPLAIN SELECT "posts"\.\* FROM "posts" WHERE "posts"\."author_id" = (?:\$1 \[\["author_id", 1\]\]|1)), explain
  end

  def test_explain_with_options_as_symbols
    explain = Author.where(id: 1).explain(:analyze, :buffers).inspect
    assert_match %r(EXPLAIN \(ANALYZE, BUFFERS\) SELECT "authors"\.\* FROM "authors" WHERE "authors"\."id" = (?:\$1 \[\["id", 1\]\]|1)), explain
    assert_match %(QUERY PLAN), explain
  end

  def test_explain_with_options_as_strings
    explain = Author.where(id: 1).explain("VERBOSE", "ANALYZE", "FORMAT JSON").inspect
    assert_match %r(EXPLAIN \(VERBOSE, ANALYZE, FORMAT JSON\) SELECT "authors"\.\* FROM "authors" WHERE "authors"\."id" = (?:\$1 \[\["id", 1\]\]|1)), explain
    assert_match %(QUERY PLAN), explain
  end

  def test_explain_options_with_eager_loading
    explain = Author.where(id: 1).includes(:posts).explain(:analyze).inspect
    assert_match %(QUERY PLAN), explain
    assert_match %r(EXPLAIN \(ANALYZE\) SELECT "authors"\.\* FROM "authors" WHERE "authors"\."id" = (?:\$1 \[\["id", 1\]\]|1)), explain
    assert_match %r(EXPLAIN \(ANALYZE\) SELECT "posts"\.\* FROM "posts" WHERE "posts"\."author_id" = (?:\$1 \[\["author_id", 1\]\]|1)), explain
  end

  def test_explain_format_option
    explain = Author.all.explain(format: :json).inspect

    assert_match(/\{.*\}/m, explain)
  end

  if supports_explain_generic_plan? && ActiveRecord::Base.lease_connection.prepared_statements?
    def test_explain_generic_plan_leaves_parameters_in_the_plan
      [:generic_plan, "GENERIC_PLAN", { generic_plan: true }, "COSTS OFF, GENERIC_PLAN", [:generic_plan, :verbose]].each do |option|
        explain = Author.where(id: 1).explain(option).inspect

        assert_match %r(EXPLAIN \((?:COSTS OFF, )?GENERIC_PLAN(?: TRUE|, VERBOSE)?\) SELECT), explain
        assert_match %r((?:Index Cond|Filter): \((?:authors\.)?id = \$1\)), explain
      end
    end

    def test_explain_uses_bind_values_by_default
      explain = Author.where(id: 1).explain.inspect

      assert_includes explain, "(id = '1'::bigint)"
    end

    def test_explain_uses_bind_values_when_generic_plan_is_disabled
      [{ generic_plan: false }, { generic_plan: "off" }, "GENERIC_PLAN 0", "GENERIC_PLAN 'OFF'"].each do |option|
        explain = Author.where(id: 1).explain(option).inspect

        assert_includes explain, "EXPLAIN (GENERIC_PLAN "
        assert_includes explain, "(id = '1'::bigint)"
      end
    end

    def test_explain_generic_plan_with_double_quoted_boolean_values
      relation = Author.where(id: 1)

      assert_includes relation.explain('GENERIC_PLAN "TRUE"').inspect, "(id = $1)"
      assert_includes relation.explain('GENERIC_PLAN "ON"').inspect, "(id = $1)"
      assert_includes relation.explain('GENERIC_PLAN "OFF"').inspect, "(id = '1'::bigint)"
    end

    def test_explain_uses_the_last_generic_plan_option
      relation = Author.where(id: 1)

      assert_includes relation.explain(:generic_plan, generic_plan: false).inspect, "(id = '1'::bigint)"
      assert_includes relation.explain("GENERIC_PLAN OFF, GENERIC_PLAN").inspect, "(id = $1)"
    end

    def test_explain_generic_plan_keeps_bind_values_before_postgresql_16
      ActiveRecord::Base.lease_connection.stub(:database_version, 15_00_00) do
        explain = Author.where(id: 1).explain(:generic_plan).inspect

        assert_includes explain, "(id = '1'::bigint)"
      end
    end
  end
end
