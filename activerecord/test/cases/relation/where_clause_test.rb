# frozen_string_literal: true

require "cases/helper"
require "models/post"

class ActiveRecord::Relation
  class WhereClauseTest < ActiveRecord::TestCase
    test "+ combines two where clauses" do
      first_clause = WhereClause.new([table["id"].eq(bind_param(1))])
      second_clause = WhereClause.new([table["name"].eq(bind_param("Sean"))])
      combined = WhereClause.new(
        [table["id"].eq(bind_param(1)), table["name"].eq(bind_param("Sean"))],
      )

      assert_equal combined, first_clause + second_clause
    end

    test "+ is associative, but not commutative" do
      a = WhereClause.new([Arel.sql("a")])
      b = WhereClause.new([Arel.sql("b")])
      c = WhereClause.new([Arel.sql("c")])

      assert_equal a + (b + c), (a + b) + c
      assert_not_equal a + b, b + a
    end

    test "an empty where clause is the identity value for +" do
      clause = WhereClause.new([table["id"].eq(bind_param(1))])

      assert_equal clause, clause + WhereClause.empty
    end

    test "merge combines two where clauses" do
      a = WhereClause.new([table["id"].eq(1)])
      b = WhereClause.new([table["name"].eq("Sean")])
      expected = WhereClause.new([table["id"].eq(1), table["name"].eq("Sean")])

      assert_equal expected, a.merge(b)
    end

    test "merge keeps the right side, when two equality clauses reference the same column" do
      a = WhereClause.new([table["id"].eq(1), table["name"].eq("Sean")])
      b = WhereClause.new([table["name"].eq("Jim")])
      expected = WhereClause.new([table["id"].eq(1), table["name"].eq("Jim")])

      assert_equal expected, a.merge(b)
    end

    test "merge removes bind parameters matching overlapping equality clauses" do
      a = WhereClause.new(
        [table["id"].eq(bind_param(1)), table["name"].eq(bind_param("Sean"))],
      )
      b = WhereClause.new(
        [table["name"].eq(bind_param("Jim"))],
      )
      expected = WhereClause.new(
        [table["id"].eq(bind_param(1)), table["name"].eq(bind_param("Jim"))],
      )

      assert_equal expected, a.merge(b)
    end

    test "merge allows for columns with the same name from different tables" do
      table2 = Arel::Table.new(name: "table2")
      a = WhereClause.new(
        [table["id"].eq(bind_param(1)), table2["id"].eq(bind_param(2))],
      )
      b = WhereClause.new(
        [table["id"].eq(bind_param(3))],
      )
      expected = WhereClause.new(
        [table2["id"].eq(bind_param(2)), table["id"].eq(bind_param(3))],
      )

      assert_equal expected, a.merge(b)
    end

    test "merge with or/and correctly handles SQL literals and attributes" do
      a = WhereClause.new([
        table["id"].eq(1),
        Arel::Nodes::Grouping.new(Arel.sql("foo = bar"))
      ])
      b = (a + WhereClause.new([table["attr_1"].eq("val_1")])).or(
        WhereClause.new([table["attr_2"].eq("val_2")])
      )

      expected = WhereClause.new([
        table["id"].eq(1),
        Arel::Nodes::Grouping.new(Arel.sql("foo = bar")),
        Arel::Nodes::Grouping.new(
          Arel::Nodes::Or.new([
            Arel::Nodes::And.new([
              table["id"].eq(1),
              Arel::Nodes::Grouping.new(Arel.sql("foo = bar")),
              table["attr_1"].eq("val_1")
            ]),
            table["attr_2"].eq("val_2")
          ])
        )
      ])

      assert_equal expected, a.merge(b)
    end

    test "a clause knows if it is empty" do
      assert_empty WhereClause.empty
      assert_not_empty WhereClause.new([Arel.sql("anything")])
    end

    test "contradiction? recognizes empty IN and unboundable predicates through grouping" do
      unboundable = ActiveRecord::Relation::QueryAttribute.new("id", 2**100, ActiveRecord::Type::Integer.new)

      [table["id"].in([]), table["id"].eq(unboundable)].each do |predicate|
        assert_predicate WhereClause.new([predicate]), :contradiction?

        2.times do
          predicate = Arel::Nodes::Grouping.new(predicate)
          assert_predicate WhereClause.new([predicate]), :contradiction?
        end
      end
    end

    test "contradiction? does not mistake a grouped satisfiable alternative for a contradiction" do
      predicate = table["id"].in([]).or(table["id"].eq(1))

      assert_not_predicate WhereClause.new([Arel::Nodes::Grouping.new(predicate)]), :contradiction?
    end

    test "invert cannot handle nil" do
      where_clause = WhereClause.new([nil])

      assert_raises ArgumentError do
        where_clause.invert
      end
    end

    test "invert wraps the ast inside a NAND node" do
      original = WhereClause.new([
        table["id"].in([1, 2, 3]),
        table["id"].not_in([1, 2, 3]),
        table["id"].eq(1),
        table["id"].not_eq(2),
        table["id"].gt(1),
        table["id"].gteq(2),
        table["id"].lt(1),
        table["id"].lteq(2),
        table["id"].is_not_distinct_from(1),
        table["id"].is_distinct_from(2),
        Arel.sql("sql literal"),
      ])
      expected = WhereClause.new([
        Arel::Nodes::Not.new(
          Arel::Nodes::And.new([
            table["id"].in([1, 2, 3]),
            table["id"].not_in([1, 2, 3]),
            table["id"].eq(1),
            table["id"].not_eq(2),
            table["id"].gt(1),
            table["id"].gteq(2),
            table["id"].lt(1),
            table["id"].lteq(2),
            table["id"].is_not_distinct_from(1),
            table["id"].is_distinct_from(2),
            Arel::Nodes::Grouping.new(Arel.sql("sql literal")),
          ])
        )
      ])

      assert_equal expected, original.invert
    end

    test "except removes binary predicates referencing a given column" do
      where_clause = WhereClause.new([
        table["id"].in([1, 2, 3]),
        table["name"].eq(bind_param("Sean")),
        table["age"].gteq(bind_param(30)),
      ])
      expected = WhereClause.new([table["age"].gteq(bind_param(30))])

      assert_equal expected, where_clause.except("id", "name")
    end

    test "except jumps over unhandled binds (like with OR) correctly" do
      wcs = (0..9).map do |i|
        WhereClause.new([table["id#{i}"].eq(bind_param(i))])
      end

      wc = wcs[0] + wcs[1] + wcs[2].or(wcs[3]) + wcs[4] + wcs[5] + wcs[6].or(wcs[7]) + wcs[8] + wcs[9]

      expected = wcs[0] + wcs[2].or(wcs[3]) + wcs[5] + wcs[6].or(wcs[7]) + wcs[9]
      actual = wc.except("id1", "id2", "id4", "id7", "id8")

      assert_equal expected, actual
    end

    test "ast groups its predicates with AND" do
      predicates = [
        table["id"].in([1, 2, 3]),
        table["name"].eq(bind_param(nil)),
      ]
      where_clause = WhereClause.new(predicates)
      expected = Arel::Nodes::And.new(predicates)

      assert_equal expected, where_clause.ast
    end

    test "ast wraps any SQL literals in parenthesis" do
      random_object = Object.new
      where_clause = WhereClause.new([
        table["id"].in([1, 2, 3]),
        Arel.sql("foo = bar"),
        random_object,
      ])
      expected = Arel::Nodes::And.new([
        table["id"].in([1, 2, 3]),
        Arel::Nodes::Grouping.new(Arel.sql("foo = bar")),
        random_object,
      ])

      assert_equal expected, where_clause.ast
    end

    test "ast of a single predicate" do
      predicate = table["id"].in([1, 2, 3])

      assert_same predicate, WhereClause.new([predicate]).ast
      assert_equal Arel::Nodes::Grouping.new(Arel.sql("foo = bar")), WhereClause.new([Arel.sql("foo = bar")]).ast
      assert_equal Arel::Nodes::And.new([]), WhereClause.new([""]).ast
    end

    test "ast removes any empty strings" do
      where_clause = WhereClause.new([table["id"].in([1, 2, 3])])
      where_clause_with_empty = WhereClause.new([table["id"].in([1, 2, 3]), Arel.sql("")])

      assert_equal where_clause.ast, where_clause_with_empty.ast
    end

    test "or joins the two clauses using OR" do
      where_clause = WhereClause.new([table["id"].eq(bind_param(1))])
      other_clause = WhereClause.new([table["name"].eq(bind_param("Sean"))])
      expected_ast =
        Arel::Nodes::Grouping.new(
          Arel::Nodes::Or.new([table["id"].eq(bind_param(1)), table["name"].eq(bind_param("Sean"))])
        )

      assert_equal expected_ast.to_sql, where_clause.or(other_clause).ast.to_sql
    end

    test "or returns an empty where clause when either side is empty" do
      where_clause = WhereClause.new([table["id"].eq(bind_param(1))])

      assert_equal WhereClause.empty, where_clause.or(WhereClause.empty)
      assert_equal WhereClause.empty, WhereClause.empty.or(where_clause)
    end

    test "or places common conditions before the OR" do
      a = WhereClause.new(
        [table["id"].eq(bind_param(1)), table["name"].eq(bind_param("Sean"))],
      )
      b = WhereClause.new(
        [table["id"].eq(bind_param(1)), table["hair_color"].eq(bind_param("black"))],
      )

      common = WhereClause.new(
        [table["id"].eq(bind_param(1))],
      )

      or_clause = WhereClause.new([table["name"].eq(bind_param("Sean"))])
        .or(WhereClause.new([table["hair_color"].eq(bind_param("black"))]))

      assert_equal common + or_clause, a.or(b)
    end

    test "or can detect identical or as being a common condition" do
      common_or = WhereClause.new([table["name"].eq(bind_param("Sean"))])
        .or(WhereClause.new([table["hair_color"].eq(bind_param("black"))]))

      a = common_or + WhereClause.new([table["id"].eq(bind_param(1))])
      b = common_or + WhereClause.new([table["foo"].eq(bind_param("bar"))])

      new_or = WhereClause.new([table["id"].eq(bind_param(1))])
        .or(WhereClause.new([table["foo"].eq(bind_param("bar"))]))

      assert_equal common_or + new_or, a.or(b)
    end

    test "or will use only common conditions if one side only has common conditions" do
      only_common = WhereClause.new([
        table["id"].eq(bind_param(1)),
        Arel.sql("foo = bar"),
      ])

      common_with_extra = WhereClause.new([
        table["id"].eq(bind_param(1)),
        Arel.sql("foo = bar"),
        table["extra"].eq(bind_param("pluto")),
      ])

      assert_equal only_common, only_common.or(common_with_extra)
      assert_equal only_common, common_with_extra.or(only_common)
    end

    test "supports hash equality" do
      h = Hash.new(0)
      h[WhereClause.new([Arel.sql("a")])] += 1
      h[WhereClause.new([Arel.sql("a")])] += 1
      h[WhereClause.new([Arel.sql("b")])] += 1

      expected = {
        WhereClause.new([Arel.sql("a")]) => 2,
        WhereClause.new([Arel.sql("b")]) => 1
      }
      assert_equal expected, h
    end

    test "to_h for a table skips equalities on expressions" do
      where_clause = WhereClause.new([table["name"].lower.eq("sean"), table["id"].eq(1)])

      assert_equal({ "id" => 1 }, where_clause.to_h(table.name))
    end

    test "references_other_tables?" do
      other_table = Arel::Table.new(name: "other")

      assert_not WhereClause.empty.references_other_tables?(table)
      assert_not WhereClause.new([""]).references_other_tables?(table)
      assert_not WhereClause.new([table["id"].eq(bind_param(1))]).references_other_tables?(table)
      assert WhereClause.new([other_table["id"].eq(bind_param(1))]).references_other_tables?(table)
      assert WhereClause.new([table["id"].eq(bind_param(1)), Arel.sql("other.id = 1")]).references_other_tables?(table)
    end

    test "references_only? with columns of the table and values" do
      own = table["id"].eq(bind_param(1))

      [
        own,
        table["id"].eq(nil),
        table["id"].in([1, 2]),
        table["id"].between(1..2),
        table["id"].eq(table["parent_id"]),
        table["name"].lower.eq("a"),
        own.or(table["name"].matches("%a%")),
        own.and(table["id"].not_eq(2)).not,
      ].each do |node|
        assert WhereClause.new([node]).references_only?(table), "for #{node.to_sql}"
      end

      assert WhereClause.new([""]).references_only?(table)
      assert WhereClause.empty.references_only?(table)
    end

    test "references_only? with anything else" do
      other_table = Arel::Table.new(name: "other")
      subquery = other_table.project(other_table["id"])
      own = table["id"].eq(bind_param(1))

      [
        table["id"].eq(other_table["id"]),
        other_table["id"].eq(table["id"]),
        other_table["id"].eq(1),
        own.or(other_table["id"].eq(1)),
        table["id"].in([1, other_table["id"]]),
        table["name"].eq(other_table["name"].lower),
        Arel::Nodes::Between.new(table["id"], Arel::Nodes::And.new([other_table["min"], other_table["max"]])),
        Arel::Nodes::Case.new(table["id"]).when(1).then(other_table["id"]).eq(1),
        table.alias("aliased")["id"].eq(1),
        table["id"].in(subquery),
        table["id"].eq(Arel::Nodes::Grouping.new(subquery.ast)),
        subquery.exists,
        table["id"].eq(Arel.sql("other.id")),
        Arel::Nodes::NamedFunction.new("ABS", [Arel.sql("other.id")]).eq(1),
        Arel::Nodes::Grouping.new(Arel.sql("other.id = 1")),
      ].each do |node|
        assert_not WhereClause.new([node]).references_only?(table), "for #{node.to_sql}"
      end

      assert_not WhereClause.new(["other.id = 1"]).references_only?(table)
    end

    test "only_on keeps the conditions only on the table" do
      other = Arel::Table.new(name: "other")
      own = [
        table["id"].in([1, 2]),
        table["id"].not_eq(1),
        table["id"].between(1..2),
        table["id"].eq(1).or(table["id"].eq(nil))
      ]
      others = [
        other["id"].eq(1),
        table["id"].eq(other["id"]),
        table["id"].eq(1).or(other["id"].eq(1)),
        "table.id = 1"
      ]

      assert_equal WhereClause.new(own), WhereClause.new(own + others).only_on(table)
      assert_equal WhereClause.new(own), WhereClause.new([Arel::Nodes::And.new(own + others)]).only_on(table)
      assert_empty WhereClause.new(others).only_on(table)
    end

    test "references_other_tables? with a comparison with a column of another table" do
      other_table = Arel::Table.new(name: "other")
      outer_table = Arel::Table.new(name: "outer")

      own = table["id"].eq(bind_param(1))
      other = table["id"].eq(other_table["id"])

      [
        other,
        other_table["id"].eq(table["id"]),
        own.or(other),
        Arel::Nodes::Grouping.new(Arel::Nodes::And.new([own, other])),
        Arel::Nodes::Between.new(table["id"], Arel::Nodes::And.new([other_table["min"], other_table["max"]])),
        table["id"].eq(other_table["id"] + 1),
        table["name"].eq(other_table["name"].lower),
        other_table["name"].lower.eq(table["name"]),
      ].each do |node|
        assert WhereClause.new([node]).references_other_tables?(table, [outer_table]), "for #{node.to_sql}"
      end

      subquery = other_table.project(other_table["id"])

      [
        own,
        table["id"].eq(table["parent_id"]),
        table["id"].eq(outer_table["id"]),
        table["id"].in(subquery),
        table["id"].eq(Arel::Nodes::Grouping.new(subquery.ast)),
      ].each do |node|
        assert_not WhereClause.new([node]).references_other_tables?(table, [outer_table]), "for #{node.to_sql}"
      end
    end

    test "partition_by_table" do
      own = table["id"].eq(bind_param(1))
      other = Arel::Table.new(name: "other")["id"].eq(bind_param(2))

      where_clause = WhereClause.new([own])
      own_clause, others_clause = where_clause.partition_by_table(table)
      assert_same where_clause, own_clause
      assert_same WhereClause.empty, others_clause

      own_clause, others_clause = WhereClause.new([own, other]).partition_by_table(table)
      assert_equal WhereClause.new([own]), own_clause
      assert_equal WhereClause.new([other]), others_clause
    end

    test "replace_tables reads the columns from the given tables" do
      other = Post.arel_table
      aliased = other.alias("aliased")
      subquery = other.project(other["id"])

      clause = ->(o) do
        WhereClause.new([
          table["id"].eq(1),
          o["id"].eq(table["other_id"]),
          Arel::Nodes::HomogeneousIn.new([1, 2], o["id"], :in),
          o["id"].eq(1).or(o["id"].eq(nil).not),
          o["id"].count.gt(1),
          o["id"].in(subquery),
          Arel.sql("posts.id = 1"),
        ])
      end

      original = clause.(other)
      replaced = original.replace_tables("posts" => aliased)

      assert_equal clause.(aliased).ast.to_sql, replaced.ast.to_sql
      assert_equal clause.(other).ast.to_sql, original.ast.to_sql
      assert_same original, original.replace_tables({})
    end

    test "replace_tables keeps the comparison expression of a type" do
      type = Class.new(ActiveRecord::Type::String) do
        include ActiveRecord::Type::QueryPredicates

        def comparison_expression(expression)
          Arel::Nodes::NamedFunction.new("LOWER", [expression])
        end
      end.new

      other = Post.arel_table
      aliased = other.alias("aliased")

      clause = ->(o) do
        attribute = ActiveRecord::PredicateBuilder::ComparisonAttribute.new(o["title"], type)
        WhereClause.new([Post.predicate_builder.build(attribute, "Welcome")])
      end

      sql = clause.(other).replace_tables("posts" => aliased).ast.to_sql

      assert_match(/LOWER\(.aliased.\..title.\)/, sql)
      assert_equal clause.(aliased).ast.to_sql, sql
    end

    private
      def table
        Arel::Table.new(name: "table")
      end

      def bind_param(value)
        Arel::Nodes::BindParam.new(value)
      end
  end
end
