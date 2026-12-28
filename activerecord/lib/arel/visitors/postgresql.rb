# frozen_string_literal: true

module Arel # :nodoc: all
  module Visitors
    class PostgreSQL < Arel::Visitors::ToSql
      LOCK_CLAUSES = {
        update: "FOR UPDATE",
        no_key_update: "FOR NO KEY UPDATE",
        share: "FOR SHARE",
        key_share: "FOR KEY SHARE",
      }.freeze

      private
        def visit_Arel_Nodes_UpdateStatement(o, collector)
          collector.retryable = false
          o = prepare_update_statement(o)

          collector << "UPDATE "

          # UPDATE with JOIN is in the form of:
          #
          #   UPDATE t1 AS __active_record_update_alias
          #   SET ..
          #   FROM t1 JOIN t2 ON t2.join_id = t1.join_id ..
          #   WHERE t1.id = __active_record_update_alias.id AND ..
          if has_join_sources?(o)
            collector = visit o.relation.left, collector
            collect_nodes_for o.values, collector, " SET "
            collector << " FROM "
            collector = inject_join o.relation.right, collector, " "
          else
            collector = visit o.relation, collector
            collect_nodes_for o.values, collector, " SET "
          end

          collect_nodes_for o.wheres, collector, " WHERE ", " AND "
          collect_nodes_for o.orders, collector, " ORDER BY "
          maybe_visit o.limit, collector
          maybe_visit o.comment, collector

          if o.returning.empty?
            collector
          else
            collector << " RETURNING "
            visit o.returning, collector
          end
        end

        # In the simple case, PostgreSQL allows us to place FROM or JOINs directly into the UPDATE
        # query. However, this does not allow for LIMIT, OFFSET and ORDER. To support
        # these, we must use a subquery.
        def prepare_update_statement(o)
          if o.key && has_join_sources?(o) && !has_group_by_and_having?(o) && !has_limit_or_offset_or_orders?(o)
            prepare_update_statement_with_self_join(o)
          else
            super
          end
        end

        def visit_Arel_Nodes_Matches(o, collector)
          op = o.case_sensitive ? " LIKE " : " ILIKE "
          collector = infix_value o, collector, op
          if o.escape
            collector << " ESCAPE "
            visit o.escape, collector
          else
            collector
          end
        end

        def visit_Arel_Nodes_DoesNotMatch(o, collector)
          op = o.case_sensitive ? " NOT LIKE " : " NOT ILIKE "
          collector = infix_value o, collector, op
          if o.escape
            collector << " ESCAPE "
            visit o.escape, collector
          else
            collector
          end
        end

        def visit_Arel_Nodes_Regexp(o, collector)
          op = o.case_sensitive ? " ~ " : " ~* "
          infix_value o, collector, op
        end

        def visit_Arel_Nodes_NotRegexp(o, collector)
          op = o.case_sensitive ? " !~ " : " !~* "
          infix_value o, collector, op
        end

        def emulate_distinct_on?(o)
          false
        end

        def visit_Arel_Nodes_DistinctOn(o, collector)
          collector << "DISTINCT ON ( "
          visit(o.expr, collector) << " )"
        end

        def visit_Arel_Nodes_GroupingElement(o, collector)
          collector << "( "
          visit(o.expr, collector) << " )"
        end

        def visit_Arel_Nodes_Cube(o, collector)
          collector << "CUBE"
          grouping_array_or_grouping_element o, collector
        end

        def visit_Arel_Nodes_RollUp(o, collector)
          collector << "ROLLUP"
          grouping_array_or_grouping_element o, collector
        end

        def visit_Arel_Nodes_GroupingSet(o, collector)
          collector << "GROUPING SETS"
          grouping_array_or_grouping_element o, collector
        end

        def visit_Arel_Nodes_IsNotDistinctFrom(o, collector)
          collector = visit o.left, collector
          collector << " IS NOT DISTINCT FROM "
          visit o.right, collector
        end

        def visit_Arel_Nodes_IsDistinctFrom(o, collector)
          collector = visit o.left, collector
          collector << " IS DISTINCT FROM "
          visit o.right, collector
        end

        # Opt-in via Arel.array_bind: compile a homogeneous IN/NOT IN predicate
        # as +col = ANY($1)+ / +col <> ALL($1)+, binding the whole list as a
        # single array parameter instead of expanding every value into
        # +IN (1, 2, ..., N)+.
        #
        # This keeps the SQL text a constant size regardless of how many values
        # are matched. The single bind is sent over the wire even when prepared
        # statements are disabled (see
        # Arel::Collectors::SubstituteBinds#add_bind_param).
        #
        # Ordinary +where(col: array)+ queries use +HomogeneousIn+ and fall back
        # to the default +IN (...)+ expansion. A +HomogeneousArrayBind+ never
        # carries +nil+ values or fewer than two elements
        # (PredicateBuilder::ArrayBindHandler splits those off beforehand), so
        # the +ANY+/+ALL+ NULL-handling caveats do not apply here.
        #
        # Unlike expanded +IN ($1, $2, ..., $N)+, this form always has one
        # placeholder, so it remains preparable for plan-cache reuse.
        def visit_Arel_Nodes_HomogeneousArrayBind(o, collector)
          bind = @connection.build_homogeneous_in_bind(o.attribute, o.values)
          return visit_Arel_Nodes_HomogeneousIn(o, collector) if bind.nil?

          visit o.left, collector

          if o.type == :in
            collector << " = ANY("
          else
            collector << " <> ALL("
          end

          collector.add_bind_param(bind, &bind_block)

          collector << ")"
        end

        # Placeholders for the first binds of a query, rather than a new String for every
        # bind of every query compiled.
        BIND_PLACEHOLDERS = Array.new(256) { |i| -"$#{i}" }.freeze
        BIND_BLOCK = ActiveSupport::Ractors.shareable_proc { |i| BIND_PLACEHOLDERS[i] || "$#{i}" }
        private_constant :BIND_PLACEHOLDERS, :BIND_BLOCK

        def bind_block; BIND_BLOCK; end

        # Utilized by GroupingSet, Cube & RollUp visitors to
        # handle grouping aggregation semantics
        def grouping_array_or_grouping_element(o, collector)
          if o.expr.is_a? Array
            collector << "( "
            visit o.expr, collector
            collector << " )"
          else
            visit o.expr, collector
          end
        end
    end
  end
end
