# frozen_string_literal: true

module ActiveRecord
  module Associations
    class Preloader
      class ThroughAssociation < Association # :nodoc:
        EMPTY_FIXED_VALUES = {}.freeze
        private_constant :EMPTY_FIXED_VALUES

        SOURCE_REUSING_SCOPE_VALUES = [:includes, :preload, :references, :extending, :optimizer_hints, :annotate, :distinct, :create_with].freeze
        private_constant :SOURCE_REUSING_SCOPE_VALUES

        def self.association_route_for(*)
        end

        def associate_records_from_unscoped(*)
        end

        def preloaded_records
          return records_in_query_order if @owner_chain

          @preloaded_records ||= owners.flat_map { |owner| records_by_owner[owner] }.uniq(&:__id__)
        end

        def records_by_owner
          return source_records_by_owner || {} if @owner_chain

          # Distinct objects for the same row are different owners, as in Association#load_records.
          @records_by_owner ||= owners.each_with_object({}.compare_by_identity) do |owner, result|
            if loaded?(owner)
              result[owner] = target_for(owner)
              next
            end

            records =
              if source_names_owners?
                # The query read them for this owner, not for one in between.
                (source_records_by_owner[owner] || []).dup
              else
                through_records = filter_by_source_type(through_records_by_owner[owner] || [])
                through_records.flat_map { |record| source_records_by_owner[record] }
              end

            records.compact!
            # The through scope eager loads the source records with the scope of
            # the source association, which lacks our `readonly`.
            records.each(&:readonly!) if scope.readonly_value && through_scope_filters_source?
            if source_order_applies? && !source_names_owners?
              # A reused loaded target can hold records missing from the index,
              # such as new ones: keep them last, in their loaded order.
              unranked = records_in_query_order.size
              records.sort_by! { |rhs| preload_index.fetch(rhs) { unranked += 1 } }
            end
            records.uniq! if scope.distinct_value
            result[owner] = records
          end
        end

        def run
          return self if run?

          super
          reset_filtered_sources
          self
        end

        # The query that loads the source applies the limit, so where the source
        # reads through links of its own, it is the one at the end of those.
        def correlate_to_owners!(*)
          super
          ignore_loaded_target!
        end

        def runnable_loaders
          if data_available?
            [self]
          elsif through_preloaders.all?(&:run?)
            source_preloaders.flat_map(&:runnable_loaders)
          else
            through_preloaders.flat_map(&:runnable_loaders)
          end
        end

        def future_classes
          if run?
            []
          elsif through_preloaders.all?(&:run?)
            source_preloaders.flat_map(&:future_classes).uniq
          else
            through_classes = through_preloaders.flat_map(&:future_classes)
            source_classes = source_reflection.
              chain.
              reject { |reflection| reflection.respond_to?(:polymorphic?) && reflection.polymorphic? }.
              map(&:klass)
            (through_classes + source_classes).uniq
          end
        end

        protected
          # The source records in the order their queries returned them, which
          # sorts each owner's records when the source order applies.
          def records_in_query_order
            @records_in_query_order ||= source_preloaders.flat_map do |loader|
              loader.is_a?(ThroughAssociation) ? loader.records_in_query_order : loader.preloaded_records
            end
          end

          def picked_link_records
            if through_reflection.through_reflection?
              records = through_preloaders.map { |loader| loader.picked_link_records }
              records.flatten.uniq(&:__id__) if records.all?
            elsif limits_records_in_between?
              middle_records
            end
          end

          def through_scope_filters_source?
            !@owner_chain && !reflection.options[:disable_joins] &&
              through_reflection.klass.table_name != klass.table_name &&
              !reflection_scope.where_clause.empty? && !source_query_filters?
          end

        private
          # Only the query that loads the source can apply a limit to the records that
          # meet the conditions, and it doesn't always join the tables in between.
          def source_query_filters?
            return @source_query_filters if defined?(@source_query_filters)

            @source_query_filters =
              if reflection.limits_own_records?(klass)
                source_query_limits_owners? && (limits_by_middle_records? || source_query_joins_chain?)
              elsif filters_picked_records?
                true
              else
                own_scope_reads_only_source? &&
                  (reflection.source_limits_own_records? || !reflection_scope.has_limit_or_offset? && source_aliased?) ||
                  !!through_conditions
              end
          end

          # Whether our conditions or order read the chain where a limit picks
          # records of it. The query that loads the records in between can't apply
          # them, as the limit picks first: only the query that loads the source,
          # joined out to the owners, has all of the tables.
          def filters_picked_records?
            return @filters_picked_records if defined?(@filters_picked_records)

            @filters_picked_records = !owners.empty? && !@owner_chain &&
              !reflection.options[:disable_joins] && !reflection.limits_own_records?(klass) &&
              (limits_link_records? && (!own_scope_reads_only_source? || nested_source_filters?) ||
                reflection.source_limits_own_records? && own_conditions_on_links?) &&
              source_query_joins_chain? && source_query_reads_only_chain?
          end

          def limits_link_records?
            reflection.chain.drop(1).any?(&:picks_records_of_next_link?)
          end

          # Not for an order alone: the limit of the source would order by it too,
          # where not every database reads a table outside a window function.
          def own_conditions_on_links?
            reflection.scope && !own_scope.where_clause.references_only?(klass.arel_table)
          end

          # The loaders of a nested source pass its conditions on, which can be
          # on the links it reads through.
          def nested_source_filters?
            source_reflection.through_reflection? && !reflection_scope.where_clause.empty?
          end

          # Joining what the scope eager loads would repeat the rows.
          def source_query_reads_only_chain?
            return false if scope.distinct_on_values.any?
            return true if scope.eager_load_values.empty? && scope.includes_values.empty?

            (scope.references_values.map(&:to_s) - reflection.chain.map { |link| link.klass.table_name }).empty?
          end

          # Whether the query of the records in between would join the source under
          # an alias, as their own scope joins its table too. The conditions can't
          # always be read from there, as an SQL string can use the table name.
          def source_aliased?
            query = through_query
            return false unless query.joins_tables?
            return true if eager_loads_source_table?(query)

            query.eager_load!(joinable_source).eager_loaded_table(joinable_source.name).name != klass.table_name
          end

          # Another association that the scope of the records in between eager loads
          # is joined after the source, which then takes the name of its table.
          def eager_loads_source_table?(query)
            return false if query.references_values.empty?

            associations = query.eager_load_values | query.includes_values
            names = associations.flat_map { |value| value.is_a?(Hash) ? value.keys : value }
            return false if names.empty? || names.include?(joinable_source.name)

            joins = query.construct_join_dependency(associations, Arel::Nodes::OuterJoin)
            AliasTracker.joined_names(query.spawn.joins!(joins).arel.join_sources).include?(klass.table_name)
          end

          # A polymorphic source can't be joined, but the one that `source_type` fixes
          # to a class can.
          def joinable_source
            reflection.source_type_reflection || source_reflection
          end

          # Whether our own conditions are on the records in between, and the source
          # has a scope of its own, which its own query applies.
          def source_scope_applies_separately?
            return false unless reflection.scope

            !own_scope.joins_tables? && own_scope.effective_order_values.empty? &&
              !own_scope.where_clause.may_reference_tables?([klass.table_name]) && source_aliased?
          end

          # The conditions of our own scope on the records in between, if it has joins
          # and its others can be applied by the query of the source, which has them.
          def through_conditions
            return @through_conditions if defined?(@through_conditions)

            @through_conditions = (split_own_conditions if splits_own_scope?)
          end

          def splits_own_scope?
            reflection.scope && !reflection.limits_per_record? &&
              own_scope.joins_tables? && source_aliased?
          end

          def split_own_conditions
            through_name = through_reflection.klass.table_name
            orders = Relation::WhereClause.new(reflection_scope.effective_order_values)
            source_names = [klass.table_name, *AliasTracker.joined_names(own_scope.arel.join_sources)]
            return if !source_names.include?(through_name) && orders.may_reference_tables?([through_name])

            source_clause = self.class.reflection_scope_for(source_reflection, klass).where_clause
            (reflection_scope.where_clause - source_clause).split_by_tables([through_name], source_names - [through_name])&.first
          end

          def own_scope
            reflection.scope_for(klass.unscoped, owners.first)
          end

          def through_query
            through_klass = through_reflection.klass
            through_klass.scope_for_association
              .merge!(self.class.reflection_scope_for(through_reflection, through_klass, owners.first))
          end

          def source_query_limits_owners?
            # The subquery that applies the limit doesn't join what the scope eager loads.
            !scope.eager_loading? && LoaderQuery.new(scope, nil, true).partitions_by_owner?
          end

          # One query for all the owners has no single owner to give a link's scope.
          def source_query_joins_chain?
            reflection.chain.drop(1).all? { |link| link.scope.nil? || link.scope.arity == 0 }
          end

          # A `has_one` link leaves one record in between for each owner, so its key
          # applies the limit per owner as it is.
          def limits_by_middle_records?
            through_reflection.limits_per_record? && through_reflection.reads_one_record? &&
              !source_reflection.through_reflection? && own_scope_reads_only_source?
          end

          def own_scope_reads_only_source?
            !reflection.scope || reads_only_source?(own_scope)
          end

          def reads_only_source?(scope)
            table = scope.table
            scope.where_clause.references_only?(table) && scope.effective_order_values.all? do |order|
              order.is_a?(Arel::Nodes::Ordering) && order.expr.is_a?(Arel::Attribute) && order.expr.relation == table
            end
          end

          def destination_fixed_values
            EMPTY_FIXED_VALUES
          end

          def data_available?
            owners.all? { |owner| loaded?(owner) } ||
              through_preloaders.all?(&:run?) && source_preloaders.all?(&:run?)
          end

          def source_preloaders
            @source_preloaders ||= ActiveRecord::Associations::Preloader.new(records: middle_records, associations: source_reflection.name, scope: source_scope, associate_by_default: false).loaders.tap do |loaders|
              loaders.each(&:ignore_loaded_target!) if source_scope_filters_source? || through_scope_skipped?

              if @owner_chain || filters_picked_records? || limits_per_owner? && !limits_by_middle_records?
                owner_chain = @owner_chain || OwnerChain.new(reflection, owners, picked_link_records)
                loaders.each { |loader| loader.correlate_to_owners!(owner_chain) }
              elsif limits_per_owner?
                loaders.each(&:limits_per_record!)
              elsif !reflection.source_limits_own_records?
                # These keys are the records in between, not the owners here, so
                # a limit applied per key there is not applied per owner. One of
                # the source's own picks for them, which is what this query loads.
                loaders.each { |loader| loader.ignore_limits_per_record!(reflection.limits_per_record?) }
              end
            end
          end

          def source_scope
            return scope if through_scope_filters_source? || !through_conditions

            scope.except(:limit, :offset).tap { |source_scope| source_scope.where_clause -= through_conditions }
          end

          # Whether the source query named the owner of each row it read.
          def source_names_owners?
            return @source_names_owners if defined?(@source_names_owners)

            @source_names_owners = (limits_per_owner? || filters_picked_records?) && source_preloaders.any?(&:pairs_owners?)
          end

          # The limit picks the owners' records only where it is the
          # association's own: loading it leaves any other behind too.
          def limits_per_owner?
            return false if owners.empty?
            # Without a join there is no chain to correlate, and a through
            # query that loads the source does so under a scope of its own.
            return false if reflection.options[:disable_joins] || through_scope_filters_source?

            reflection.limits_own_records?(klass) &&
              # A nested source has more links to join, which only the query that
              # applies the limit does.
              (!source_reflection.through_reflection? || source_query_limits_owners? && source_query_joins_chain?)
          end

          # The query of the records in between eager loaded only the source
          # records that meet our conditions, which is not what the source
          # association means on them. The source records can reach them by
          # their inverse, so leave none to reuse. A `belongs_to` source is the
          # record its key names, whatever the conditions are.
          def reset_filtered_sources
            return if source_reflection.belongs_to?
            return if !through_scope_filters_source? || through_scope_skipped?
            return unless own_scope_filters_source?
            # The owners had the association loaded already.
            return unless through_preloaders.all?(&:run?)

            through_preloaders.flat_map(&:preloaded_records).each do |record|
              record.association(source_reflection.name).reset
            end
          end

          # Conditions only on the records in between leave all of the source
          # records on the ones that meet them.
          def own_scope_filters_source?
            return false if !reflection.scope || source_scope_applies_separately?

            own_scope.joins_values.any? ||
              !own_scope.where_clause.references_only?(through_reflection.klass.arel_table)
          end

          def middle_records
            # In the order the through query returned them, not grouped by
            # owner, as an order on the source table orders that query.
            filter_by_source_type(through_preloaders.flat_map(&:preloaded_records))
          end

          # Already loaded through records aren't filtered by `source_type`.
          def filter_by_source_type(through_records)
            if source_type = reflection.options[:source_type]
              source_type = source_type.to_s
              through_records.select do |record|
                record.read_attr(reflection.foreign_type) == source_type
              end
            else
              through_records
            end
          end

          def through_preloaders
            @through_preloaders ||= ActiveRecord::Associations::Preloader.new(records: owners, associations: through_reflection.name, scope: through_scope, associate_by_default: false).loaders.tap do |loaders|
              loaders.each(&:ignore_loaded_target!) if through_scope_filters_source? || through_conditions
              # A limit of the records in between picks them for the chain as a
              # whole, which falls back, so this query does not apply it either.
              unless limits_records_in_between?
                loaders.each { |loader| loader.ignore_limits_per_record!(reflection.limits_per_record?) }
              end
            end
          end

          # Whether the records in between are picked for each of these owners,
          # which the chain then reaches no further than: a limit picks them,
          # and a `has_one` reads one of them.
          def limits_records_in_between?
            # One that reads them through links of its own picks them for the
            # owners of those, which this chain cannot reach back to.
            return false if through_reflection.through_reflection?

            return false unless through_reflection.limits_per_record?

            # A scope that takes the owner is loaded for each of them.
            through_reflection.reads_one_record? || through_reflection.scope&.arity&.nonzero? ||
              through_reflection.limits_own_records?
          end

          # Whether the query that loads the records in between picks them: a
          # limit does, and so does the order of a `has_one`, which a scope that
          # takes an argument is assumed to have.
          def picks_records_in_between?
            return false if through_scope_filters_source?
            return true if through_reflection.source_limits_own_records?
            return false unless limits_records_in_between?
            return true if through_reflection.limits_own_records?

            link_scope = through_reflection.klass_join_scope(through_reflection.klass.arel_table)
            if link = through_reflection.scope
              return true unless link.arity == 0
              link_scope = through_reflection.scope_for(link_scope)
            end
            !link_scope.effective_order_values.empty?
          end

          def through_reflection
            reflection.through_reflection
          end

          def source_reflection
            reflection.source_reflection
          end

          def source_records_by_owner
            @source_records_by_owner ||= source_preloaders.map(&:records_by_owner).reduce(:merge)
          end

          def through_records_by_owner
            @through_records_by_owner ||= through_preloaders.map(&:records_by_owner).reduce(:merge)
          end

          def preload_index
            @preload_index ||= records_in_query_order.each_with_object({}).with_index do |(record, result), index|
              result[record] = index
            end
          end

          # When the through scope doesn't eager load the source records, already
          # loaded ones are reused only if the scope can't change which records
          # come back or how they're built, and never by a nested through
          # association whose loaded targets are ignored: the source records
          # loaded on its middle records don't reflect the scope passed down to it.
          def source_scope_filters_source?
            !through_scope_filters_source? &&
              (!@reuse_loaded_target || !reflection_scope.values.except(*SOURCE_REUSING_SCOPE_VALUES).empty?)
          end

          # A nested through association filtered on its own through table loads
          # its source records with its own query, without the through scope
          # passed down to it, so what they have loaded isn't filtered by ours.
          def through_scope_skipped?
            through_scope_filters_source? &&
              through_preloaders.any? { |loader| loader.is_a?(ThroughAssociation) && loader.through_scope_filters_source? }
          end

          # As in SQL, an explicit order on the through association beats the
          # fallback order of the source.
          def source_order_applies?
            return @source_order_applies if defined?(@source_order_applies)

            @source_order_applies = scope.order_values.any? ||
              (!scope.effective_order_values.empty? &&
                through_preloaders.none? { |loader| loader.scope.order_values.any? })
          end

          def through_scope
            scope = Relation.create(through_reflection.klass)
            options = reflection.options

            return scope if options[:disable_joins]

            values = reflection_scope.values
            if annotations = values[:annotate]
              scope.annotate!(*annotations)
            end

            # A link that picks its records picks them among all of them, and
            # the ones of the `source_type` are kept once they are loaded.
            if options[:source_type] && !picks_records_in_between?
              scope.where! reflection.foreign_type => options[:source_type]
            end

            if through_scope_filters_source?
              includes = [*values[:includes], *values[:eager_load]].presence

              if source_scope_applies_separately?
                scope.where_clause += own_scope.where_clause
                scope.skip_limits_per_record!
                scope.preload!(source_reflection.name => [*includes, *values[:preload]])
                return cascade_strict_loading(scope)
              end

              scope.where_clause += reflection_scope.where_clause
              scope.skip_limits_per_record!

              # The class fixed by `source_type` can't be preloaded, only eager loaded.
              if source = reflection.source_type_reflection
                scope.eager_load!(includes ? { source => includes } : source)
              else
                source = source_reflection.name
                scope.includes!(includes ? { source => includes } : source)
              end

              # The scope's conditions and order can be on the source table
              # without referencing it, so the source table is always joined.
              scope.references!(*values[:references], joinable_source.table_name)

              if preload = values[:preload]
                scope.preload!(source_reflection.name => preload)
              end

              if joins = values[:joins]
                scope.joins!(source => joins)
              end

              if left_outer_joins = values[:left_outer_joins]
                # Eager loading only shares the join of the source with inner joins,
                # and a record in between without a source has none to load.
                scope.joins!(source => {})
                scope.left_outer_joins!(source => left_outer_joins)
              end

              # A reference to a table that is joined already doesn't eager load it.
              scope.eager_load!(source) if joins || left_outer_joins

              # Both are kept so that `effective_order_values` picks one as for the source.
              if scope.eager_loading?
                scope.order_values = reflection_scope.order_values
                scope.fallback_order_values = reflection_scope.fallback_order_values
              end

              read_aliased_source(scope)
            elsif through_conditions
              scope.where_clause += through_conditions
            end

            cascade_strict_loading(scope)
          end

          # The query of the records in between has the joins of their own scope
          # too. If one of those takes the name of the source table, the source is
          # joined under an alias, so read our conditions and order from there.
          def read_aliased_source(scope)
            query = through_query
            return unless query.joins_tables?

            table = query.merge!(scope).eager_loaded_table(joinable_source.name)
            return if table.name == klass.table_name

            # The name of the source table is that of the other join, which alone
            # doesn't make the query eager load the source.
            scope.references!(table.name)

            tables = { klass.table_name => table }
            scope.where_clause = scope.where_clause.replace_tables(tables)
            scope.order_values = Relation::WhereClause.replace_tables(reflection_scope.order_values, tables)
            scope.fallback_order_values = Relation::WhereClause.replace_tables(reflection_scope.fallback_order_values, tables)
          end
      end
    end
  end
end
