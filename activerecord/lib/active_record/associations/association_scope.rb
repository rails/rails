# frozen_string_literal: true

module ActiveRecord
  module Associations
    class AssociationScope # :nodoc:
      include RowNumbering

      def self.scope(association, routes = nil)
        INSTANCE.scope(association, routes)
      end

      def self.create(&block)
        block ||= ActiveSupport::Ractors.shareable_lambda { |owner, column| owner.read_attr(column) }
        new(block)
      end

      def initialize(value_reader)
        @value_reader = value_reader
      end

      INSTANCE = ActiveSupport::Ractors.make_shareable(create)

      def scope(association, routes = nil)
        klass = association.klass
        reflection = association.reflection
        scope = klass.unscoped
        owner = association.owner
        routes ||= reflection.association_route_chain(origin_class: owner.class, destination_class: klass)
        chain = get_chain(reflection, association, scope, routes)

        extensions = reflection.extensions
        scope.extending!(extensions) unless extensions.empty?

        scope = add_constraints(scope, owner, chain)
        scope.fallback_order!(reflection.options[:fallback_order]) if reflection.options[:fallback_order].present?
        scope.limit!(1) unless reflection.collection?
        scope
      end

      private
        attr_reader :value_reader

        def join(table, constraint)
          Arel::Nodes::LeadingJoin.new(table, Arel::Nodes::On.new(constraint))
        end

        # Returns the scope with the conditions that tie the records to the owner,
        # and the key conditions among them.
        def last_chain_scope(scope, reflection, owner)
          table = reflection.aliased_table
          route = reflection.association_route
          where_clause = scope.where_clause

          route.each_constraint do |origin_column, destination_column|
            value = value_reader.call(owner, origin_column)
            scope = apply_scope(scope, table, destination_column, value, create_default: false)
          end

          route.each_reference do |origin_column, destination_column|
            value = value_reader.call(owner, origin_column)
            scope = apply_scope(scope, table, destination_column, value)
          end

          key_clause = scope.where_clause - where_clause

          route.destination_fixed_values.each do |column, value|
            scope = apply_scope(scope, table, column, value)
          end

          [scope, key_clause]
        end

        def next_chain_scope(scope, reflection, next_reflection)
          table = reflection.aliased_table
          foreign_table = next_reflection.aliased_table
          constraints = reflection.join_correlation(table, foreign_table, next_reflection.klass, scope.predicate_builder)

          reflection.association_route.destination_fixed_values.each do |column, value|
            apply_scope(scope, table, column, value)
          end

          scope.joins!(join(foreign_table, constraints.inject(&:and)))
        end

        class ReflectionProxy < ActiveSupport::Delegation::DelegateClass(Reflection::MacroReflection) # :nodoc:
          attr_reader :aliased_table

          def initialize(reflection, aliased_table, route)
            super(reflection)
            @aliased_table = aliased_table
            @route = route
          end

          def association_route(**)
            @route
          end
        end

        def get_chain(reflection, association, scope, routes)
          name = reflection.name
          chain = []
          tracker = nil
          reflection.chain.zip(routes) do |refl, route|
            if chain.empty?
              chain << Reflection::RuntimeReflection.new(reflection, association, route)
            else
              tracker ||= scope.alias_tracker
              aliased_table = tracker.aliased_table_for(refl.klass.arel_table) do
                refl.alias_candidate(name)
              end
              chain << ReflectionProxy.new(refl, aliased_table, route)
            end
          end
          chain
        end

        def add_constraints(scope, owner, chain)
          where_clause = scope.where_clause
          scope, key_clause = last_chain_scope(scope, chain.last, owner)

          chain.each_cons(2) do |reflection, next_reflection|
            next_chain_scope(scope, reflection, next_reflection)
          end

          # A link reads some of its owner's records, which the join of the
          # chain cannot say: a subquery matches the ones it reads.
          chain.drop(1).each { |link| match_one_record(scope, link, owner) }
          if chain.length > 1
            match_limited_records(scope, chain.last, owner)
            match_source_records(scope, chain.first, chain[1], owner)
          end

          fixed_clause = scope.where_clause - where_clause - key_clause

          merge_scopes(scope, owner, chain)

          chain.first.keep_owner_conditions(scope, key_clause, fixed_clause)

          # The STI type condition of the target klass is in `klass.unscoped`,
          # which the association scope may remove with `unscope`. Those of the
          # other klasses in the chain are added after the association scope, so
          # that its conditions on the inheritance column don't replace them, and
          # are removed by its `unscope` the same way.
          chain.first.keep_sti_type_condition(scope, scope.model, scope.table)
          chain.drop(1).each do |reflection|
            table = reflection.aliased_table
            reflection.add_sti_type_condition(scope, reflection.klass, table)
            reflection.keep_source_type_condition(scope, table)
          end

          scope
        end

        # Merges the scopes of the links, from the one next to the owner to the
        # association's own.
        def merge_scopes(scope, owner, chain)
          items = chain.map do |reflection|
            reflection.constraints.map { |item| [item, eval_scope(reflection, item, owner)] }
          end
          taken_names = nil

          (chain.length - 1).downto(0) do |index|
            items[index].each do |scope_chain_item, item|
              if scope_chain_item == chain.first.scope
                scope.merge! item.except(:where, :includes, :unscope, :order)
              elsif item.distinct_on_values.any?
                # The scope of a middle association is joined in, where
                # DISTINCT ON would pick from the joined rows.
                raise ArgumentError, "Cannot load the association '#{chain.first.name}' through '#{chain[index].name}', its scope uses distinct_on. Use preload instead."
              elsif reads_joins?(item, chain)
                # Decided first, as the join of the source is one that is left out.
                own_tables = tables_on_chain(item, chain, index)
                drop_redundant_joins(scope, item, chain, index)

                unless index.zero?
                  taken_names ||= chain.map { |link| link.aliased_table.name } +
                    items.first.flat_map { |_, head_item| joined_names(scope_joins(head_item).first) }
                  aliased_joins = alias_joins(scope, item, own_tables, taken_names)
                end

                aliased_joins ? scope.joins!(*aliased_joins) : merge_joins(scope, item)
              end

              scope.includes_values |= item.includes_values if index.zero?
              scope.unscope!(*item.table_name_qualified_unscope_values)
              scope.where_clause += item.where_clause
              scope.order_values = item.order_values | scope.order_values
              scope.fallback_order_values = item.fallback_order_values | scope.fallback_order_values
            end
          end
        end

        # Whether the chain needs the joins of a scope: if it references tables, or
        # if its conditions read others without `references`, e.g. by `merge`.
        def reads_joins?(item, chain)
          return true unless item.references_values.empty?
          return false if item.joins_values.empty? && item.left_outer_joins_values.empty?

          item.where_clause.references_other_tables?(item.table, chain.map(&:aliased_table))
        end

        # Joins by the names of the associations, which the conditions use too.
        def merge_joins(scope, item)
          scope.merge! item.only(:joins, :left_outer_joins)
          scope.references_values |= item.references_values - [item.model.table_name]

          associations = item.eager_load_values | item.includes_values
          scope.joins!(item.construct_join_dependency(associations, Arel::Nodes::OuterJoin)) unless associations.empty?
        end

        # The names under which the conditions of a link's scope read the tables of
        # the chain: its own and, if the scope joins the source itself, that one's.
        def tables_on_chain(item, chain, index)
          names = [item.model.table_name]
          names << chain[index - 1].klass.table_name if index > 0 && joins_source?(item, chain[index - 1])
          names
        end

        # Returns the joins of a link's scope if they can't be merged by name, and
        # makes its conditions read the aliases that they take.
        def alias_joins(scope, item, own_tables, taken_names)
          joins, tables = scope_joins(item, taken_names)
          taken_names.concat(joined_names(joins))

          aliased_clause = item.where_clause.replace_tables(tables.except(*own_tables))
          # Merged into a scope on the same table, the joins would be on the source.
          return if aliased_clause == item.where_clause && item.model.table_name != scope.model.table_name

          item.where_clause = aliased_clause
          joins
        end

        # The name a subquery of this one's goes by. An alias carries no schema
        # of its own, so a table read under one is named without it here.
        def subquery_name(outer, picked)
          "#{outer.name.tr(".", "_")}_#{picked}"
        end

        # The aliases for a query whose joins take an alias for the tables in `names`.
        def aliases_without(names)
          names.each_with_object(Hash.new(0)) { |name, counts| counts[name] = 1 }
        end

        # The query for the keys of the records that a subquery picks.
        def select_keys(inner, keys, table)
          inner.reselect(keys.map { |key| table[key] }).drop_global_optimizer_hints!
        end

        # The record the link reads, read by a query of its own: the join around
        # it stands for every record the owner has.
        def match_one_record(scope, reflection, owner)
          return unless reflection.limits_per_record? && reflection.reads_one_record?

          keys = reflection.key_columns
          return if keys.empty?

          # The keys the record is read by are taken off the row of the join,
          # which the owner is matched by already.
          outer = reflection.aliased_table
          table = reflection.klass.arel_table.alias(subquery_name(outer, "one"))
          inner = reflection.klass_join_scope(table)
          route = reflection.association_route

          route.each_match do |_origin_column, destination_column|
            inner.where!(table[destination_column].eq(outer[destination_column]))
          end
          route.destination_fixed_values.each do |column, value|
            apply_scope(inner, table, column, value, create_default: false)
          end

          inner = apply_link_scope(inner, reflection, table, owner)

          # An order picks the record; without one the link reads whichever
          # record the join reaches, which the join says already.
          return if inner.effective_order_values.empty?

          # MySQL takes no `LIMIT` in an `IN` subquery, where one row is read:
          # the key is matched to it as the one value it is.
          inner = select_keys(inner, keys, table).limit(1)
          # Keep the scope's joins from hiding the outer table.
          arel = inner.arel(aliases_without([outer.name]))
          scope.where!(reflection.key_value(outer).eq(Arel::Nodes::Grouping.new(arel.ast)))
        end

        # The records the chain's last link reads for the owner, read by a
        # query of its own: the join around it stands for every record it has.
        def match_limited_records(scope, reflection, owner)
          return unless reflection.limits_own_records?(owner: owner)

          keys = reflection.key_columns
          return if keys.empty?

          # The owner is one record here, so the keys it is read by are values
          # the query takes rather than a row it is correlated to. Nothing
          # outside is read in it, so it reads its table unaliased, the way
          # SQL of the scope's own names it.
          table = reflection.klass.arel_table
          link = ReflectionProxy.new(reflection, table, reflection.association_route)
          inner, _ = last_chain_scope(reflection.klass_join_scope(table), link, owner)
          inner = apply_link_scope(inner, reflection, table, owner)

          inner = select_keys(inner, keys, table)
          scope.where!(reflection.key_value(reflection.aliased_table).in(inner.arel))
        end

        # The records the source association reads for each record in between,
        # read by a query of its own: the join around it reads every one of them.
        def match_source_records(scope, reflection, next_reflection, owner)
          return unless reflection.source_limits_own_records?

          keys = reflection.key_columns
          return if keys.empty?

          # The query is correlated to the record in between, which the join
          # reads outside it. Its own `FROM` hides the table of the association
          # there, so it reads it unaliased, the way its own SQL names it.
          klass = reflection.klass
          table = klass.arel_table
          predicate_builder = klass.predicate_builder.with(TableMetadata.new(klass, table))
          inner = reflection.merged_join_scope(table, next_reflection.klass, predicate_builder, owner)
          reflection.add_sti_type_condition(inner, klass, table)

          # Without an order, a `has_one` source reads whichever record the join reaches.
          if reflection.source_reflection.reads_one_record?
            return unless inner.has_limit_or_offset? || !inner.effective_order_values.empty?

            inner.limit!(1)
          end

          # The query reads the row outside it where a `LATERAL` subquery can
          # be run, and numbers the rows of each record in between where one
          # cannot, as the joins that read them pick between the two.
          picks = klass.with_connection do |connection|
            if connection.supports_lateral_joins?
              :lateral
            elsif connection.supports_window_functions? && inner.groupable_distinct?
              :row_number
            end
          end
          return unless picks

          outer = reflection.aliased_table
          foreign_table = next_reflection.aliased_table
          inner = select_keys(inner, keys, table)

          if picks == :lateral
            # The tie comes after the scopes, so that an `unscope` of their own
            # does not take it away, as it does not in `join_scope`.
            reflection.join_correlation(table, foreign_table, next_reflection.klass, predicate_builder).each do |predicate|
              inner.where!(predicate)
            end
            # Keep the scope's joins from hiding the outer table.
            query = inner.arel(aliases_without([foreign_table.name]))
          else
            # The numbers stand in for the `LIMIT`, which the rows of every
            # record in between are read under rather than the one row's.
            partitions = reflection.association_route.each_match.map { |_origin_column, destination_column| table[destination_column] }
            numbered = number_rows(inner, partitions, "__row_number")
            picked = Arel::Nodes::TableAlias.new(Arel::Nodes::Grouping.new(numbered), subquery_name(outer, "picked"))
            query = Arel::SelectManager.new(picked).project(*keys.map { |key| picked[key] })
            query = query.where(Arel::Nodes::And.new(number_range(picked["__row_number"], inner)))
          end
          scope.where!(reflection.key_value(outer).in(query))
        end

        # The scope of the link's own, and the type condition after it, as in
        # `join_scope`, so that a condition of its own on the inheritance
        # column does not take the type condition away.
        def apply_link_scope(inner, reflection, table, owner)
          inner = reflection.scope_for(inner, owner) if reflection.scope
          reflection.add_sti_type_condition(inner, reflection.klass, table)
          inner
        end

        def apply_scope(scope, table, key, value, create_default: true)
          if scope.table == table && create_default
            scope._where!(key => value)
          else
            if scope.table != table
              scope.references_values |= [Arel.sql(table.name, retryable: true)]
              predicate_builder = TableMetadata.new(table.klass, table).predicate_builder
            else
              predicate_builder = scope.predicate_builder
            end

            predicate = predicate_builder[key, value]
            predicate = query_constraint(predicate) unless create_default
            scope._where!(predicate)
          end
        end

        def query_constraint(predicate)
          # WhereClause#to_h extracts ungrouped equalities for scope_for_create, so by
          # grouping here, we hide query-only constraints from that extraction and avoid
          # assigning them to new records.
          Arel::Nodes::Grouping.new(predicate)
        end

        # Leaves the joins the chain already makes out of the scope of a link.
        # `joins` flattens arrays, so a name is given on its own or as a `Hash`
        # key; the names nested under a key are on another class.
        def drop_redundant_joins(scope, item, chain, index)
          item.joins_values = item.joins_values.filter_map do |join|
            case join
            when Symbol
              join unless redundant_join?(item, chain, index, join)
            when Hash
              join.reject { |name, nested| drop_join?(scope, item, chain, index, name, nested) }.presence
            else
              join
            end
          end
          item.left_outer_joins_values = item.left_outer_joins_values.reject do |join|
            redundant_join?(item, chain, index, join)
          end
        end

        # Whether a `Hash` entry of a `joins` value goes away with the join its
        # name makes. The joins nested under the name read the class the name
        # joins, so they only stay when there is a table left to hang them on.
        def drop_join?(scope, item, chain, index, name, nested)
          return false unless redundant_join?(item, chain, index, name)
          return true if nested.nil? || (nested.respond_to?(:empty?) && nested.empty?)

          # The chain reads that very class as the `FROM` table when the name is
          # its source reflection, so the nested joins are moved there, where
          # they match the same rows they matched off the join being dropped.
          source_reflection = chain.first.source_reflection
          return false unless source_reflection == item.model._reflect_on_association(name)

          # A join nested under a collection can be of another record in it.
          return false if source_reflection.collection?

          # The nested joins are named on the class the source reflection joins,
          # so the chain has to read that class there, or one of its subclasses.
          return false if source_reflection.polymorphic? || !(chain.first.klass <= source_reflection.klass)

          # On its own a `String` would be SQL, but nested it is a name.
          scope.joins!(JoinDependency.make_tree(nested))
          true
        end

        def redundant_join?(item, chain, index, name)
          reflection = item.model._reflect_on_association(name) if name.is_a?(Symbol)
          return false unless reflection && !reflection.through_reflection?

          # The conditions read the join by the name of the association.
          return false if name.name != reflection.table_name && item.references_values.include?(name.name)
          return false if read_by_alias?(item, reflection)

          # The chain reads the source reflection's table as the `FROM` table, and
          # the scope's conditions are qualified with the table name, so they are
          # applied to it. Joining a collection again repeats its records. It leaves
          # some out only if the association's scope removes a condition of the source.
          return true if index == 1 && chain.first.source_reflection == reflection

          # The scope's join of another collection can read other rows than the chain.
          !reflection.collection? && chain.drop(1).any? { |chain_reflection| chain_reflection == reflection }
        end

        # Whether the conditions or the order read the join by the alias that it
        # takes if its table is joined already, or is the one of the scope.
        def read_by_alias?(item, reflection)
          table_name = item.model.table_name
          names = [reflection.alias_candidate(table_name)]
          clause = item.where_clause + Relation::WhereClause.new(item.order_values)

          clause.may_reference_tables?(names) &&
            joined_names(scope_joins(item, [table_name]).first).intersect?(names)
        end

        def joins_source?(item, link)
          values = item.joins_values + item.left_outer_joins_values + item.eager_load_values + item.includes_values
          names = values.flat_map { |value| value.is_a?(Hash) ? value.keys : [value] }
          names.any? { |name| name.is_a?(Symbol) && item.model._reflect_on_association(name) == link.source_reflection }
        end

        # Returns the joins of a scope, which take an alias for the tables in `names`,
        # and the joined tables by the names that its conditions use.
        def scope_joins(item, names = [])
          return [[], {}] if item.references_values.empty? && item.joins_values.empty? && item.left_outer_joins_values.empty?

          item = item.spawn
          associations = item.references_values.empty? ? [] : item.eager_load_values | item.includes_values
          item.joins!(item.construct_join_dependency(associations, Arel::Nodes::OuterJoin)) unless associations.empty?
          tables = {}
          [item.arel(aliases_without(names), tables).join_sources, tables]
        end

        def joined_names(joins)
          AliasTracker.unnest_joins(joins).map(&:left).grep_v(String).map(&:name)
        end

        def eval_scope(reflection, scope, owner)
          relation = reflection.build_scope(reflection.aliased_table)
          relation.instance_exec(owner, &scope) || relation
        end
    end
  end
end
