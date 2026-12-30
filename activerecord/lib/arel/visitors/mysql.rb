# frozen_string_literal: true

require "arel/nodes/sql_literal"

module Arel # :nodoc: all
  module Visitors
    class MySQL < Arel::Visitors::ToSql
      # LOCK IN SHARE MODE rather than FOR SHARE: identical semantics on
      # MySQL 8.0+, and it also works on MySQL 5.7 and MariaDB.
      LOCK_CLAUSES = {
        update: "FOR UPDATE",
        share: "LOCK IN SHARE MODE",
      }.freeze

      DUAL = Nodes::SqlLiteral.new("DUAL", retryable: true).freeze

      private
        def visit_Arel_Nodes_ValuesTable(o, collector)
          if supports_table_value_constructor?
            super
          else
            # The first `SELECT` names the columns and the rest follow it,
            # which works where the column alias list on a derived table
            # does not.
            collector << "("
            o.rows.each_with_index do |row, i|
              collector << " UNION ALL " unless i == 0
              collector << "SELECT "
              row.each_with_index do |value, k|
                collector << ", " unless k == 0
                collector = visit(value, collector)
                collector << " AS #{quote_column_name(o.columns[k])}" if i == 0
              end
            end
            collector << ") AS "
            collector << quote_table_name(o.name)
          end
        end

        # Naming a table value constructor's columns takes both the
        # constructor and the column alias list on a derived table. MySQL has
        # had the list since 8.0.1 and the constructor since 8.0.19; MariaDB
        # has had the constructor since 10.3.3 and the list only since 11.7.
        def supports_table_value_constructor?
          if @connection.mariadb?
            @connection.database_version >= "11.7"
          else
            @connection.database_version >= "8.0.19"
          end
        end

        # MySQL spells each row `ROW(...)`, which leaves the columns unnamed
        # (`column_0`, `column_1`, ...) until the alias names them. MariaDB
        # takes the rows bare, the way the generic visitor writes them.
        def values_table_rows(o, collector)
          return super if @connection.mariadb?

          o.rows.each_with_index do |row, i|
            collector << ", " unless i == 0
            collector << "ROW("
            row.each_with_index do |value, k|
              collector << ", " unless k == 0
              collector = visit(value, collector)
            end
            collector << ")"
          end
          collector
        end

        def visit_Arel_Nodes_Bin(o, collector)
          collector << "CAST("
          visit o.expr, collector
          collector << " AS BINARY)"
        end

        def visit_Arel_Nodes_UnqualifiedColumn(o, collector)
          visit o.expr, collector
        end

        ###
        # :'(
        # To retrieve all rows from a certain offset up to the end of the result set,
        # you can use some large number for the second parameter.
        # https://dev.mysql.com/doc/refman/en/select.html
        def visit_Arel_Nodes_SelectStatement(o, collector)
          if o.offset && !o.limit
            o.limit = Arel::Nodes::Limit.new(18446744073709551615)
          end
          super
        end

        def visit_Arel_Nodes_In(o, collector)
          super(nest_limited_subquery(o), collector)
        end

        def visit_Arel_Nodes_NotIn(o, collector)
          super(nest_limited_subquery(o), collector)
        end

        # MySQL takes no `LIMIT` in an `IN` subquery, but does in a derived table there.
        def nest_limited_subquery(o)
          subquery = o.right
          return o unless Nodes::SelectStatement === subquery && (subquery.limit || subquery.offset)

          records = Nodes::Grouping.new(subquery).as("limited_records")
          o.class.new(o.left, Arel::SelectManager.new(records).project(Arel.star).ast)
        end

        def visit_Arel_Nodes_OuterJoin(o, collector)
          super(hint_join(o), collector)
        end

        def hint_join(join)
          on = Nodes::On === join.right ? Nodes::On.new(hint_in_subqueries(join.right.expr)) : join.right
          join.class.new(hint_nested_joins(join.left), on)
        end

        # The inner joins nested in an outer join have the same problem. An outer join
        # nested there gets the hint when it is visited.
        def hint_nested_joins(node)
          return node unless Nodes::Grouping === node && Nodes::JoinSource === node.expr

          source = node.expr
          joins = source.right.map { |join| Nodes::InnerJoin === join ? hint_join(join) : join }
          Nodes::Grouping.new(Nodes::JoinSource.new(hint_nested_joins(source.left), joins))
        end

        # If MySQL materializes the semijoin for a subquery in the `ON` clause of an outer
        # join, it loses the conditions of the subquery: https://bugs.mysql.com/bug.php?id=113718
        # Without the semijoin, it can still materialize an `IN` subquery on its own. It cannot
        # do so for an `EXISTS`, which would get slow without an index, so that gets no hint.
        def hint_in_subqueries(node)
          case node
          when Nodes::And
            Nodes::And.new(node.children.map { |child| hint_in_subqueries(child) })
          when Nodes::Grouping
            Nodes::Grouping.new(hint_in_subqueries(node.expr))
          when Nodes::In
            Nodes::In.new(node.left, hint_no_semijoin(node.right))
          else
            node
          end
        end

        def hint_no_semijoin(subquery)
          # One with a limit is not turned into a semijoin.
          return subquery unless Nodes::SelectStatement === subquery && !subquery.limit && !subquery.offset
          return subquery unless @connection.supports_optimizer_hints?

          hints = subquery.cores.last.optimizer_hints&.expr || []
          return subquery if hints.any? { |hint| hint.match?(/SEMIJOIN/i) }

          subquery = subquery.clone
          subquery.cores.last.optimizer_hints = Nodes::OptimizerHints.new(hints + ["NO_SEMIJOIN()"])
          subquery
        end

        def emulate_distinct_on(o)
          unless @connection.supports_window_functions?
            raise NotImplementedError, "DISTINCT ON requires window functions, which this version of MySQL does not support"
          end
          super
        end

        def emulate_row_value_in?
          false
        end

        # `IN` may match nothing on a `time` column in a prepared statement, so
        # `collect_row_value_in` can't be used with one.
        def row_comparable?(condition)
          super && condition.children.none? { |node| node.right.type.type == :time }
        end

        # MySQL only uses an index for a list of rows if the index contains the
        # first column, so give it the values of the other columns as well. The
        # first column's would only use up `range_optimizer_max_mem_size` sooner.
        def collect_row_value_in(attributes, rows, collector)
          super
          attributes.zip(rows.transpose).drop(1).each do |attribute, values|
            collector << " AND "
            visit(attribute, collector) << " IN ("
            inject_join(values.uniq, collector, ", ") << ")"
          end
          collector
        end

        def visit_Arel_Nodes_SelectCore(o, collector)
          o.froms ||= DUAL
          super
        end

        def visit_Arel_Nodes_Concat(o, collector)
          collector << " CONCAT("
          visit o.left, collector
          collector << ", "
          visit o.right, collector
          collector << ") "
          collector
        end

        def visit_Arel_Nodes_IsNotDistinctFrom(o, collector)
          collector = visit o.left, collector
          collector << " <=> "
          visit o.right, collector
        end

        def visit_Arel_Nodes_IsDistinctFrom(o, collector)
          collector << "NOT "
          visit_Arel_Nodes_IsNotDistinctFrom o, collector
        end

        def visit_Arel_Nodes_Regexp(o, collector)
          infix_value o, collector, " REGEXP "
        end

        def visit_Arel_Nodes_NotRegexp(o, collector)
          infix_value o, collector, " NOT REGEXP "
        end

        def visit_Arel_Nodes_NullsFirst(o, collector)
          visit(o.expr.expr, collector) << " IS NOT NULL, "
          visit(o.expr, collector)
        end

        def visit_Arel_Nodes_NullsLast(o, collector)
          visit(o.expr.expr, collector) << " IS NULL, "
          visit(o.expr, collector)
        end

        def visit_Arel_Nodes_Cte(o, collector)
          collector << quote_table_name(o.name)
          collector << " AS "
          visit o.relation, collector
        end

        # In the simple case, MySQL allows us to place JOINs directly into the UPDATE
        # query. However, this does not allow for LIMIT, OFFSET and ORDER. To support
        # these, we must use a subquery.
        def prepare_update_statement(o)
          if o.offset || has_group_by_and_having?(o) ||
            has_join_sources?(o) && has_limit_or_offset_or_orders?(o)
            super
          else
            o
          end
        end
        alias :prepare_delete_statement :prepare_update_statement

        # MySQL doesn't automatically create a temporary table for use subquery, so we have
        # to give it some prompting in the form of a subsubquery.
        def build_subselect(key, o)
          subselect = super

          # Materialize subquery by adding distinct
          # to work with MySQL 5.7.6 which sets optimizer_switch='derived_merge=on'
          unless has_limit_or_offset_or_orders?(subselect)
            core = subselect.cores.last
            core.set_quantifier = Arel::SelectManager::DISTINCT
          end

          Nodes::SelectStatement.new.tap do |stmt|
            core = stmt.cores.last
            core.froms = Nodes::Grouping.new(subselect).as("__active_record_temp")
            core.projections = Array.wrap(key).map { |column| Arel.sql(quote_column_name(column.name), retryable: true) }
          end
        end
    end
  end
end
