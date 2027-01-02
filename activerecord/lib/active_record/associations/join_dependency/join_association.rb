# frozen_string_literal: true

require "active_record/associations/join_dependency/join_part"

module ActiveRecord
  module Associations
    class JoinDependency # :nodoc:
      class JoinAssociation < JoinPart # :nodoc:
        include RowNumbering
        include SourcePicking

        attr_reader :reflection, :tables
        attr_accessor :table

        def initialize(reflection, children)
          super(reflection.klass, children)

          @reflection = reflection
        end

        def match?(other)
          return true if self == other
          super && reflection == other.reflection
        end

        def join_constraints(foreign_table, foreign_klass, join_type, alias_tracker)
          joins = []
          chain = []

          reflection_chain = reflection.chain
          reflection_chain.each_with_index do |reflection, index|
            table, terminated = yield reflection, reflection_chain.drop(index)
            @table ||= table

            if terminated
              foreign_table, foreign_klass = table, reflection.klass
              break
            end

            chain << [reflection, table]
          end

          owner_table, owner_klass = foreign_table, foreign_klass

          # The chain starts with the target table, but we want to end with it here (makes
          # more sense in this context), so we reverse. The index is kept so that a
          # link can look at the one the chain is about to join next.
          reused_join = reused_constraints = nesting_join = nil
          outer_orders = alias_tracker.orders.dup

          (chain.length - 1).downto(0) do |index|
            reflection, table = chain[index]
            klass = reflection.klass

            scope = reflection.join_scope(table, foreign_table, foreign_klass)

            if scope.distinct_on_values.any?
              raise ArgumentError, "Cannot join or eager load the association '#{reflection.name}', its scope uses distinct_on. Use preload instead."
            end

            applies = applied_limits(reflection, index, chain.length, scope)
            # The source picks a record for each record in between, not each owner.
            reader = applies == :source ? reflection.innermost_source_reflection : reflection
            partition = partition_join(scope, alias_tracker, applies, reader, own: index.zero?)

            # The source association picks its records for each record in
            # between, which the join around reads one row of: its subquery is
            # correlated to that row, and the chain goes on being joined outside.
            in_between = partition && applies == :source

            # A subquery's own `FROM` hides the table outside it, so the scope
            # reads its table unaliased there, the way its own SQL names it,
            # unless that would hide the owner's table it is correlated to.
            scope_table = table
            if partition && table.name != klass.table_name && owner_table.name != klass.table_name &&
                !joins_table?(joins, klass.table_name)
              scope_table = klass.arel_table
              scope = reflection.join_scope(scope_table, foreign_table, foreign_klass)
            end

            # A link picks its records among all of them, and the join around
            # the subquery keeps the ones of the `source_type`.
            source_type = nil
            if partition && index > 0
              type_clause = reflection.source_type_clause(table)
              unless type_clause.empty?
                scope = reflection.without_source_type.join_scope(scope_table, foreign_table, foreign_klass)
                source_type = type_clause.ast
              end
            end

            # A `has_one` reads one of the records its scope orders, which the
            # subquery picks with a `LIMIT` of its own, an `offset` and all. A
            # source reads it for each record in between.
            if partition
              scope.limit!(1) if reader.has_one?
            end

            # A link of the chain reads one record of its owner's, which the
            # join cannot say: a query of its own matches the one it reads.
            match_one_record(scope, reflection, table, foreign_table, foreign_klass) if index > 0 && !partition

            unless scope.references_values.empty?
              associations = scope.eager_load_values | scope.includes_values

              unless associations.empty?
                scope.joins! scope.construct_join_dependency(associations, Arel::Nodes::OuterJoin)
              end
            end

            # The fallback order picks the rows the `LIMIT` keeps, in the subquery.
            if partition && (fallback_order = reflection.options[:fallback_order]).present?
              scope = scope.fallback_order(fallback_order)
            end

            # A plain join takes only the scope's `ON` clause, so a `lock` of its
            # own never reached the query. Leave it behind here too, rather than
            # start locking rows the same query did not lock before.
            scope = scope.except(:lock) if partition && scope.lock_value

            # Build the scope with a copy of the aliases, and keep the copy only
            # if its joins are used below. Otherwise the tables of the unused
            # joins would make later joins of the same tables use an alias.
            aliases = alias_tracker.aliases
            outer_tables = nil
            unless scope.joins_values.empty? && scope.left_outer_joins_values.empty?
              aliases = aliases.dup
              outer_tables = [owner_table, *chain.drop(index + 1).map(&:last)]
            end

            # The predicates not on this table, such as the ones on the tables of
            # the joins of the scope, are appended to the last of those joins.
            # A `LATERAL` subquery takes the scope whole, so they stay in it.
            scope.where_clause, others = scope.where_clause.partition_by_table(table, outer_tables) unless partition

            if index > 0 && !partition && !others.empty? && picks_records?(scope, others, chain, index)
              inner = reflection.merged_join_scope(klass.arel_table, foreign_klass, klass.predicate_builder)
              picked = reflection.key_value(table).in(picked_keys(inner, reflection.key_columns))
              scope = scope.except(:joins, :left_outer_joins)
              scope.where_clause += Relation::WhereClause.new([picked])
              others = Relation::WhereClause.empty
              aliases = alias_tracker.aliases
            end

            # A join reads every column of the table it stands in for, so a
            # subquery in its place projects those, leaving a `select` that
            # names nothing else behind the way a join leaves it.
            scope = scope.except(:select) if partition && scope.selected_columns
            scope.drop_global_optimizer_hints! if partition

            # The query around the subquery cannot read the numbers of the links in it.
            alias_tracker.orders.replace(outer_orders) if partition && !in_between

            if partition == :lateral
              # The chain's links are joined to the owner's table, outside this
              # subquery: take them in, to correlate the whole chain to the owner.
              # One that keeps rows without a link drops them here all the same.
              scope = scope.joins(*joins) unless joins.empty? || in_between

              # A subquery that reads one table outside it has the names of the
              # others to itself, which SQL of the scope's own may use.
              aliases = Hash.new(0).merge!(foreign_table.name => 1) if joins.empty? || in_between

              # An `ON` clause cannot express a `LIMIT`/`OFFSET` per owner. Run
              # the whole scope once per row of the foreign table instead,
              # correlated on the join keys, so its `ORDER BY` picks the rows.
              ast = scope.arel(aliases).ast

              # A join does not keep the order a subquery of its own reads in,
              # so the rows it picks are numbered for the query around it.
              if number_lateral_rows?(scope, ast)
                number = table["__row_number"]
                window = Arel::Nodes::Window.new
                window.orders = ast.orders
                ast.cores.first.projections << window.row_number(number.name)
                alias_tracker.orders << number.asc
              end

              joins = [] unless in_between
              joins << join_type.new(
                Arel::Nodes::TableAlias.new(Arel::Nodes::Lateral.new(ast), table.name),
                Arel::Nodes::On.new(source_type || Arel::Nodes::True.new)
              )
            elsif partition
              # A subquery of its own cannot read the owner's table, so the
              # predicates that tie the rows to it go in the `ON` clause, where
              # the table goes by the name the join gives it rather than its own.
              if index.zero? && chain.length > 1 && !in_between
                # The chain's last link ties it to the owner: that tie numbers
                # the rows, and the scope's own tie takes the `ON` it leaves.
                within = reflection.join_correlation(scope_table, foreign_table, foreign_klass) if chain.length == 2
                scope.where_clause -= Relation::WhereClause.new(within) if within

                inside = untie_from_owner(joins, chain.last, owner_table, owner_klass, within)
                scope = scope.joins(*joins)
                owners = inside.each_index.map { |i| table["__row_owner_#{i}"] }
                outside = inside.each_with_index.map { |tie, i| owners[i].eq(tie.right) }
              else
                inside = reflection.join_correlation(scope_table, foreign_table, foreign_klass)
                outside = reflection.join_correlation(table, foreign_table, foreign_klass)
                scope.where_clause -= Relation::WhereClause.new(inside)
                owners = nil
              end

              number = table["__row_number"]
              numbered = number_rows(scope, inside.map(&:left), number.name, owners)

              # A join does not keep the order a subquery of its own reads in,
              # so the query around it orders by the numbers, where more than
              # one of an owner's rows can come back.
              alias_tracker.orders << number.asc unless scope.limit_value == 1

              joins = [] unless in_between
              joins << join_type.new(
                Arel::Nodes::TableAlias.new(Arel::Nodes::Grouping.new(numbered), table.name),
                Arel::Nodes::On.new(Arel::Nodes::And.new(outside + number_range(number, scope) + [*source_type]))
              )
            else
              # Only the predicates in `others` carry the scope's joins along, so a
              # scope that contributes none joins nothing twice to begin with.
              reusable = reusable_table(scope, others, klass, chain[index - 1]) if index > 0 && !others.empty?
              if reusable
                aliases[reusable.name] = 0
                join_first(scope, klass, chain[index - 1].first.source_reflection)
              end

              tables = {}
              arel = scope.arel(aliases, tables)
              nodes = arel.constraints.first

              constrained_join = nil

              if reused_join && nesting_join
                # The join to reuse is nested, where its `ON` cannot read the tables
                # outside, so the predicates it lacks go on the outer one.
                own_join = reused_join
                constrained_join = nesting_join
                on = own_join.right.expr
                matched = Relation::WhereClause.new(on.is_a?(Arel::Nodes::And) ? on.children : [on])
                own_constraints = scope.where_clause - matched
                append_constraints(constrained_join, [own_constraints.ast]) unless own_constraints.empty?
                reused_join = nil
              elsif reused_join
                # The previous link's scope already joined this table, with only the
                # foreign key pair in its `ON`. Replace it with this link's own join
                # scope, which also carries its scope, type condition and default scope.
                own_join = reused_join
                own_join.right.expr = nodes
                append_constraints(own_join, reused_constraints) if reused_constraints
                reused_join = reused_constraints = nil
              else
                own_join = join_type.new(table, Arel::Nodes::On.new(nodes))
                joins << own_join
              end

              constrained_join ||= own_join
              nesting_join = nil

              unless others.empty?
                join_sources = arel.join_sources
                # Of the links that read the same table, the conditions are on the last one joined.
                links = chain.drop(index + 1).reverse.to_h { |link, link_table| [link.klass.table_name, link_table] }
                others = others.replace_tables(links.merge(tables).except(klass.table_name))
                tables.each { |name, joined_table| alias_tracker.add_table(name, joined_table) }
                alias_tracker.aliases.replace(aliases) unless aliases.equal?(alias_tracker.aliases)

                if reusable
                  reused_index = join_sources.index do |join|
                    Arel::Table === join.left && join.left.name == reusable.name
                  end
                  reused_join = join_sources[reused_index] if reused_index

                  # `joins` leaves out the owners without a record, even if the scope has an outer join.
                  if reused_join.is_a?(Arel::Nodes::OuterJoin) && join_type == Arel::Nodes::InnerJoin
                    reused_join = join_sources[reused_index] = join_type.new(reused_join.left, reused_join.right)
                  end
                end

                nested = nest_joins?(join_type, scope, join_sources, outer_tables)
                if nested && filter_joined_rows?(join_type, scope, alias_tracker)
                  # Nested joins are slow here, so give each table only the rows that the joins
                  # after it have a row for. MySQL can return wrong rows for such an `EXISTS`:
                  # https://bugs.mysql.com/bug.php?id=113718
                  own_filter, *filters = joined_row_filters(join_sources, others)
                  append_constraints(constrained_join, [own_filter])
                  join_sources = join_sources.zip(filters).map do |join, filter|
                    join_type.new(join.left, Arel::Nodes::On.new(Arel::Nodes::And.new([join.right.expr, filter])))
                  end
                  joins.concat join_sources
                  if reused_join
                    reused_join, reused_constraints = join_sources[reused_index], [filters[reused_index]]
                  end
                elsif nested
                  # An outer join keeps the rows its `ON` does not match, so filter the
                  # joined rows instead.
                  source = Arel::Nodes::JoinSource.new(own_join.left, join_sources)
                  own_join.left = Arel::Nodes::Grouping.new(source)
                  append_constraints(constrained_join, [others.ast])
                  nesting_join = constrained_join if reused_join
                else
                  joins.concat join_sources

                  if reused_join && reused_join.equal?(join_sources.last)
                    # The next link replaces the `ON` clause of the join it claims,
                    # so the predicates have to be put back there afterwards.
                    reused_constraints = [others.ast]
                  else
                    # Otherwise they go on the last of the scope's joins, the only one
                    # that has every table the scope joins in scope, or on this link's.
                    # That join may be one the scope was given and reuses, so copy it.
                    constrained_join = joins[-1] = joins.last.clone if join_sources.any?
                    append_constraints(constrained_join, [others.ast])
                  end
                end
              end
            end

            # The current table in this iteration becomes the foreign table in the next
            foreign_table, foreign_klass = table, klass
          end

          joins
        end

        # Columns on the associated table used to detect a match in an outer join.
        def destination_key(parent_klass)
          first, adjacent = reflection.chain
          first.association_route_for_join(adjacent&.klass || parent_klass, destination_class: base_klass).destination_key
        end

        def readonly?
          return @readonly if defined?(@readonly)

          @readonly = reflection.scope && reflection.scope_for(base_klass.unscoped).readonly_value
        end

        def strict_loading?
          return @strict_loading if defined?(@strict_loading)

          @strict_loading = reflection.scope && reflection.scope_for(base_klass.unscoped).strict_loading_value
        end

        private
          def picks_records?(scope, others, chain, index)
            reflection, _ = chain[index]
            return false if reflection.key_columns.empty? || reflection.limits_per_record?
            return false if reusable_table(scope, others, reflection.klass, chain[index - 1])

            names = AliasTracker.joined_names(scope.spawn.arel.join_sources)
            klasses = chain.map { |link, _| link.klass }
            return false unless klasses.any? { |klass| names.include?(klass.table_name) }

            # The links that are joined after this one, whose conditions read both tables.
            clauses = chain.first(index).each_with_index.map do |(link, _), i|
              link_scope = link.merged_join_scope(link.klass.arel_table, klasses[i + 1], link.klass.predicate_builder)
              link_scope.where_clause + Relation::WhereClause.new(link_scope.effective_order_values)
            end
            ambiguous_columns?(names, klasses, clauses) && !orders_by_joins?(scope, names)
          end

          # The table allocated for the link the chain is about to join next, when
          # the scope joins the very association that link joins. Claiming it joins
          # the table once, under its own name, instead of twice under an alias.
          def reusable_table(scope, where_clause, klass, next_link)
            # A `LATERAL` subquery takes the scope whole, joins and all, so a chain
            # that may build one has no join of a scope's to reuse out here.
            return if reflection.limits_per_record?

            next_reflection, next_table = next_link

            # Nor does one whose source picks its records, which joins a subquery.
            return if next_reflection.limits_records_of_next_link?

            # A table the chain already had to alias is not the scope's to claim.
            return unless Arel::Table === next_table

            # `AssociationReflection#source_reflection` returns itself, so a next
            # link that isn't a through association is covered here too.
            source_reflection = next_reflection.source_reflection
            return unless source_reflection

            values = scope.joins_values + scope.left_outer_joins_values
            values += scope.eager_load_values | scope.includes_values unless scope.references_values.empty?
            values = values.select { |value| joins_association?(value, klass, source_reflection) }
            return if values.empty? || read_by_alias?(scope, where_clause, source_reflection)

            # A join nested under a collection can be of another record in it, so its
            # conditions are not the ones of the records that the next link joins.
            if source_reflection.collection? && values.any? { |value| nests_joins?(value, klass, source_reflection) }
              return unless where_clause.may_reference_tables?([source_reflection.table_name, source_reflection.name.to_s])
            end

            next_table
          end

          # The first association to join a table takes its name, which the join to
          # reuse needs. Joins given as is stay in front of the associations, and an
          # outer join where it is, as it would turn into an inner one.
          def join_first(scope, klass, reflection)
            return unless scope.joins_values.any? { |value| joins_association?(value, klass, reflection) }

            position = scope.joins_values.index { |value| value.is_a?(Symbol) || value.is_a?(Hash) }
            scope.joins_values = scope.joins_values.dup.insert(position, reflection.name)
          end

          # Whether the conditions read the join by the alias that it takes if its
          # table is joined already, or is the one of the scope.
          def read_by_alias?(scope, where_clause, reflection)
            table_name = scope.model.table_name
            name = reflection.alias_candidate(table_name)
            return false unless where_clause.may_reference_tables?([name])

            aliases = Hash.new(0).merge!(table_name => 1)
            AliasTracker.unnest_joins(scope.spawn.arel(aliases).join_sources).any? do |join|
              join.left.name == name if join.left.respond_to?(:name)
            end
          end

          # Whether a `joins` value names this association. `joins` flattens arrays
          # into the top level of the value, so a name is given either on its own
          # or as a `Hash` key; the names nested under a key are on another class.
          def joins_association?(value, klass, reflection)
            case value
            when Symbol
              klass._reflect_on_association(value) == reflection
            when Hash
              value.any? { |name, _nested| Symbol === name && klass._reflect_on_association(name) == reflection }
            else
              false
            end
          end

          def nests_joins?(value, klass, reflection)
            value.is_a?(Hash) && value.any? do |name, nested|
              nested.present? && joins_association?(name, klass, reflection)
            end
          end

          # Whether a join already built reads a table of this name, which the
          # subquery takes in, and so cannot read under that name itself.
          def joins_table?(joins, name)
            AliasTracker.unnest_joins(joins).any? { |join| join.left.name == name if join.left.respond_to?(:name) }
          end

          # Whether the scope's joins have to be nested in the join of its table for
          # the predicates on their tables to filter it, as an outer join needs, or
          # for its inner joins to keep the owners without a record.
          def nest_joins?(join_type, scope, join_sources, outer_tables)
            return false if join_sources.empty?
            return false unless join_type == Arel::Nodes::OuterJoin ||
              join_sources.any? { |join| outer_join?(join) } || !takes_constraints?(join_sources.last)

            # Only the tables nested along are in reach there. The joins built for
            # associations read no other, but the ones given as is may.
            names = outer_tables.map(&:name)
            scope.joins_values.none? { |value| may_reference_tables?(value, names) }
          end

          # A join given as is may not be tied to the tables before it, or may hold
          # several joins in one SQL string.
          def filter_joined_rows?(join_type, scope, alias_tracker)
            join_type == Arel::Nodes::OuterJoin && alias_tracker.materializes_nested_joins? &&
              !reflection.limits_per_record? &&
              scope.joins_values.none? { |value| value.is_a?(String) || value.is_a?(Arel::Nodes::Join) }
          end

          # The conditions for the association's table and for the table of each join.
          def joined_row_filters(joins, where_clause)
            joins.each_index.map { |index| joined_row_exists(joins.drop(index), where_clause) } << where_clause.ast
          end

          def joined_row_exists(joins, where_clause)
            first = joins.first
            if first.is_a?(Arel::Nodes::OuterJoin)
              # The table to the left of this join is outside the subquery. Put a single
              # row in its place, for the outer join to keep when nothing matches.
              subquery = Arel::SelectManager.new(Arel.sql("(SELECT 1) one_row", retryable: true, preparable: true))
            else
              # An inner join keeps only the rows that match, so read its table in the
              # `FROM` clause, with its `ON` conditions in the `WHERE` clause.
              subquery = Arel::SelectManager.new(first.left).where(first.right.expr)
              joins = joins.drop(1)
            end
            subquery.join_sources.concat(joins)
            subquery.project(Arel.sql("1", retryable: true, preparable: true)).where(where_clause.ast).exists
          end

          def outer_join?(join)
            case join
            when Arel::Nodes::OuterJoin, Arel::Nodes::FullOuterJoin, Arel::Nodes::RightOuterJoin
              true
            when Arel::Nodes::StringJoin
              /\b(?:LEFT|RIGHT|FULL)\b/i.match?(join.string)
            end
          end

          # Whether predicates can be added to the `ON` of the join with an `AND`. SQL
          # may hold several joins, and an `OR` anywhere in it counts as one in an `ON`.
          def takes_constraints?(join)
            return join.right unless join.is_a?(Arel::Nodes::StringJoin)

            join.string.scan(/\bJOIN\b/i).size == join.string.scan(/\bON\b/i).size &&
              !join.string.match?(/\bX?OR\b|\|\|/i)
          end

          def may_reference_tables?(join, names)
            case join
            when Arel::Nodes::StringJoin
              may_reference_tables?(join.string, names)
            when String
              names.any? { |name| Relation::WhereClause.names_table?(join, name) }
            when Arel::Nodes::Join
              return true if Arel::Nodes::TableAlias === join.left && Arel::Nodes::Lateral === join.left.relation

              join.right && Relation::WhereClause.new([join.right]).may_reference_tables?(names)
            end
          end

          # Running the scope once per owner takes a `LATERAL` subquery it can
          # be put in whole. Without one, a window function can number each
          # owner's rows for the join to pick from. Without either the join
          # drops its `LIMIT` as before.
          def partition_join(scope, alias_tracker, applies, reader, own:)
            picks_one = (own || applies == :source) && picks_one_record?(reader, scope)
            return unless scope.has_limit_or_offset? || picks_one

            # A query of ours that opted out: the limit is applied where the
            # records it picks for are loaded.
            return unless alias_tracker.limits_per_record?

            # A `limit` of a link of the chain, or of its source, is merged in
            # here, but loading the association leaves what is left behind too.
            unless applies
              if reflection.limits_per_record?
                association = "#{reflection.active_record.name}##{reflection.name}"
                Associations.warn_scope_limits_ignored("the limit of #{association} is on a link of its chain")
              end
              return
            end

            return :lateral if alias_tracker.supports_lateral_joins?
            return :row_number if row_number_join?(scope, alias_tracker)

            Associations.warn_scope_limits_ignored(
              "#{base_klass.with_connection(&:adapter_name)} has no LATERAL subquery to apply it with"
            )
            nil
          end

          # Which records the limit merged in here picks for, if any: the
          # association's own and the chain's last link pick for the owners, and
          # the source of any link for each record in between. The limit of a link
          # further in, which is not its source's, reaches neither.
          def applied_limits(link, index, length, scope)
            if index.zero?
              if reflection.limits_per_record? && (!reflection.through_reflection? || own_limits?)
                :own
              elsif reflection.source_limits_own_records?
                :source
              elsif reflection.limits_per_record? && reflection.has_one? && !scope.has_limit_or_offset?
                # An order picks the one record of the chain it reads for the owner.
                :own
              end
            elsif link.limits_records_of_next_link?
              # Another association can have joined the links after it already.
              :source
            elsif index == length - 1 && link.limits_per_record?
              :own
            end
          end

          # The record a `has_one` link reads, matched by a query of its own:
          # the join around it stands for every record its owner has.
          def match_one_record(scope, reflection, table, foreign_table, foreign_klass)
            return unless reflection.reads_one_record?

            keys = reflection.key_columns
            return if keys.empty?

            inner_table = reflection.klass.arel_table.alias("#{table.name}_one")
            inner = reflection.without_source_type.join_scope(inner_table, foreign_table, foreign_klass)
            return unless picks_one_record?(reflection, inner)

            # The owner's table is out of reach where this goes in a subquery
            # of its own, so the keys it is read by are taken off the row.
            tie = reflection.join_correlation(inner_table, foreign_table, foreign_klass)
            inner.where_clause -= Relation::WhereClause.new(tie)
            reflection.association_route_for_join(foreign_klass).each_match do |_origin_column, destination_column|
              inner.where!(inner_table[destination_column].eq(table[destination_column]))
            end

            # MySQL takes no `LIMIT` in an `IN` subquery, where one row is
            # read: the key is matched to it as the one value it is.
            inner = inner.reselect(keys.map { |key| inner_table[key] }).limit(1)
            inner.drop_global_optimizer_hints!
            # Keep the scope's joins from hiding the outer table.
            aliases = Hash.new(0).merge!(table.name => 1)
            scope.where!(reflection.key_value(table).eq(Arel::Nodes::Grouping.new(inner.arel(aliases).ast)))
          end

          # A `belongs_to` matches a key, so an order picks nothing there.
          def picks_one_record?(reflection, scope)
            reflection.limits_per_record? && reflection.has_one? &&
              !scope.effective_order_values.empty?
          end

          # A `distinct` scope rolls up rows that a number of their own tells
          # apart, and a `select` of an expression orders by a name only it reads.
          def number_lateral_rows?(scope, ast)
            !ast.orders.empty? && scope.limit_value != 1 &&
              !scope.distinct_value && scope.selected_columns
          end

          # Numbering takes a window function, and a join reads every column of
          # the table: a `select` that names an expression cannot be left behind.
          def row_number_join?(scope, alias_tracker)
            scope.selected_columns && alias_tracker.supports_window_functions? &&
              scope.groupable_distinct?
          end

          # The link's join, less what ties it to the owner's table, which the
          # subquery it goes in cannot read. Returns what was taken out.
          def untie_from_owner(joins, link, owner_table, owner_klass, within)
            reflection, table = link
            tie = reflection.join_correlation(table, owner_table, owner_klass)
            scope = reflection.join_scope(table, owner_table, owner_klass)
            scope.where_clause -= Relation::WhereClause.new(tie)
            scope.where_clause += Relation::WhereClause.new(within) if within

            match_one_record(scope, reflection, table, owner_table, owner_klass)

            if join = joins.find { |node| AliasTracker.unnest_joins([node]).first.left.equal?(table) }
              join.right.expr = scope.arel.constraints.first || Arel::Nodes::True.new
            else
              # A link with a limit is joined as a subquery, with its scope inside.
              join = joins.find { |node| node.left.is_a?(Arel::Nodes::TableAlias) && node.left.name == table.name }
              join.right.expr = Arel::Nodes::And.new(join.right.expr.children - tie + within.to_a)
            end
            tie
          end

          # Whether the `limit` is the association's own. The scope takes no
          # argument here: `check_eager_loadable!` has run.
          def own_limits?
            return @own_limits if defined?(@own_limits)

            scope = reflection.scope && reflection.scope_for(base_klass.unscoped)
            @own_limits = scope&.has_limit_or_offset?
          end

          def append_constraints(join, constraints)
            if join.is_a?(Arel::Nodes::StringJoin)
              join_string = Arel::Nodes::And.new(constraints.unshift join.left)
              join.left = join_string
            else
              right = join.right
              right.expr = Relation::WhereClause.new([right.expr, *constraints]).ast
            end
          end
      end
    end
  end
end
