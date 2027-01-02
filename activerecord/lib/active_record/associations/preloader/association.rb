# frozen_string_literal: true

# :enddoc:

module ActiveRecord
  module Associations
    class Preloader
      class Association # :nodoc:
        class LoaderQuery
          attr_reader :scope, :destination_key_name, :limits_per_record, :owner_chain, :picks_one_record

          # The key of each record, under the record, where the scope's
          # `select` left it out and the query read it beside them.
          attr_reader :extracted_keys

          # `nil` where nothing asked for the limit to be applied per record,
          # `false` where something did but these keys are a chain's middle ones.
          def initialize(scope, destination_key_name, limits_per_record = nil, owner_chain = nil, picks_one_record = false)
            @scope = scope
            @destination_key_name = destination_key_name
            @key_columns = []
            @extracted_keys = nil
            @owner_chain = owner_chain
            # A scope with no limit runs the same either way, so this must not
            # keep two such queries from being run as one.
            if scope.has_limit_or_offset? || picks_one_record
              @limits_per_record = limits_per_record
              @picks_one_record = picks_one_record
            end
          end

          def eql?(other)
            destination_key_name == other.destination_key_name &&
              limits_per_record == other.limits_per_record &&
              picks_one_record == other.picks_one_record &&
              # Correlated to owners of its own, which another query's are not.
              owner_chain.equal?(other.owner_chain) &&
              # Not one of the scope's values, though the SQL depends on it.
              scope.skip_limits_per_record_value == other.scope.skip_limits_per_record_value &&
              scope.table_name == other.scope.table_name &&
              scope.model.connection_specification_name == other.scope.model.connection_specification_name &&
              scope.values_for_queries == other.scope.values_for_queries
          end

          def hash
            [destination_key_name, limits_per_record, picks_one_record, owner_chain, scope.skip_limits_per_record_value,
             scope.model.table_name, scope.model.connection_specification_name, scope.values_for_queries].hash
          end

          def records_for(loaders)
            LoaderRecords.new(loaders, self).records
          end

          def load_records_in_batch(loaders)
            raw_records = records_for(loaders)

            loaders.each do |loader|
              loader.load_records(raw_records)
              loader.run
            end
          end

          def partitions_by_owner?
            scope.model.with_connection do |connection|
              !no_lateral_join_reason(connection, scope) || row_number_partition?(connection, scope)
            end
          end

          def load_records_for_keys(keys, &block)
            return [] if keys.empty?

            # A record read without the key reaches no owner. The scope reads
            # it, since its own subqueries project only what it names.
            @key_columns = missing_key_columns(scope)
            @scope = scope.select(*@key_columns) unless @key_columns.empty?

            filtered = apply_key_filter(keys)

            # A `none` relation has no SQL to build a subquery from.
            if owner_chain && !owner_chain.limits_owners? && !filtered.null_relation?
              return pair_with_owners(join_owners, &block)
            end

            unless limits_per_record.nil? || filtered.null_relation?
              partitioned = partition_by_owner(filtered, keys)
              unless partitioned.equal?(filtered)
                return pair_with_owners(partitioned, &block) if owner_chain&.attributes_owners?

                return deduplicate(partitioned, &block)
              end
            end

            return filtered.load(&block) if @key_columns.empty?

            records = filtered.extract_columns!(@key_columns).load(&block).records
            capture_keys(filtered.extracted_values, records)
            records
          end

          private
            # The query reads the owner of each row, which lines up with the
            # records it built, so pair them up.
            def pair_with_owners(relation, &block)
              records = relation.load(&block).records
              # Nothing is extracted where the query returns no rows.
              values = relation.extracted_values || []
              owner_chain.pairs = owner_values(values, owner_chain.key_names.size).zip(records)
              capture_keys(values, records)
              records
            end

            # The database may read two keys as equal where Ruby did not, and
            # a record both of them reach comes back once for each. Such a copy
            # is one row read twice, so it is alike down to the last column,
            # which a row of the scope's own making need not be.
            def deduplicate(relation, &block)
              records = relation.load(&block).records
              capture_keys(relation.extracted_values, records)
              records.uniq(&:attributes_before_type_cast)
            end

            # The key columns the scope's `select` leaves out. One that names
            # nothing reads them all, and an expression may name them already.
            def missing_key_columns(relation)
              columns = relation.selected_columns
              return [] if columns.nil? || columns.empty?

              Array(destination_key_name).map(&:to_s) - columns.map { |column| column.name.to_s }
            end

            # The key is read before the columns a query reads of its own, as
            # the row has it, so what a row says about the owner comes after.
            def owner_values(values, size)
              values.map { |row| row[@key_columns.size, size] }
            end

            def capture_keys(values, records)
              return if @key_columns.empty?

              size = @key_columns.size
              @extracted_keys = {}.compare_by_identity
              records.each_with_index { |record, index| @extracted_keys[record] = values[index].first(size) }
            end

            def apply_key_filter(keys)
              if destination_key_name.is_a?(Array)
                query_constraints = Hash.new { |hsh, key| hsh[key] = Set.new }
                keys.each_with_object(query_constraints) do |values_set, constraints|
                  destination_key_name.each_with_index do |key_name, index|
                    constraints[key_name] << values_set[index]
                  end
                end

                scope.where(query_constraints)
              else
                scope.where(destination_key_name => keys)
              end
            end

            def partition_by_owner(relation, keys)
              relation.model.with_connection do |connection|
                reason = no_lateral_join_reason(connection, relation)
                next partition_by_lateral(connection, relation, keys) unless reason
                next partition_by_row_number(relation) if row_number_partition?(connection, relation)

                # Nothing the scope asked for is left out here: the records are
                # read as they were, and the first of each owner's is kept.
                next relation if picks_one_record

                Associations.warn_scope_limits_ignored(reason)
                relation
              end
            end

            # Running the scope once per owner takes a `LATERAL` subquery and a
            # table of owner keys. Without them the `LIMIT` covers the batch.
            def no_lateral_join_reason(connection, relation)
              unless connection.supports_lateral_joins? && connection.supports_values_table?
                return "#{connection.adapter_name} has no LATERAL subquery to apply it with"
              end

              # These keys are a chain's middle records, not the owners.
              unless limits_per_record
                return "#{relation.model.name} is preloaded through another association"
              end

              nil
            end

            # Without a LATERAL subquery, a window function numbers the rows for
            # the limit, where the scope neither locks them nor ranks them.
            def row_number_partition?(connection, relation)
              limits_per_record && connection.supports_window_functions? &&
                relation.distinct_on_values.empty? && !relation.lock_value &&
                relation.groupable_distinct?
            end

            # An integer key goes as the widest of those types: one its column
            # has no room for matches no row rather than raising.
            def bind_type(type)
              type.type == :integer ? ActiveModel::Type::BigInteger.new : type
            end

            # A bare placeholder leaves the database no type to read. Where the
            # adapter names one, the first row casts to it and the rest follow.
            def values_table_rows(connection, model, key_names, attributes)
              cast_types = key_names.map do |name|
                column = model.columns_hash[name]
                column && connection.values_table_cast_type(column.sql_type)
              end

              attributes.map.with_index do |row, index|
                row.map.with_index do |attribute, i|
                  value = Arel::Nodes::BindParam.new(attribute)
                  next value unless index == 0 && cast_types[i]

                  Arel::Nodes::NamedFunction.new("CAST", [
                    Arel::Nodes::InfixOperation.new("AS", value, Arel.sql(cast_types[i]))
                  ])
                end
              end
            end

            def partition_by_lateral(connection, relation, keys)
              model = relation.model
              table = model.arel_table
              chain = owner_chain
              # A chain's keys are its owners', read as the last link reads them.
              key_model = chain ? chain.cast_model : model
              key_names = chain ? chain.key_names : Array(destination_key_name).map(&:to_s)
              cast_names = chain ? chain.cast_names : key_names
              keys = chain.keys if chain
              # A name of the keys' own: the scope names every other table here.
              owners = Arel::Table.new(name: "__preload_owners", type_caster: chain&.model&.type_caster)

              # The keys travel as binds, so batches of a size share a prepared statement.
              types = cast_names.map { |name| bind_type(key_model.type_for_attribute(name)) }
              composite_key = chain ? key_names.size > 1 : destination_key_name.is_a?(Array)
              attributes = keys.map do |values|
                # One column is one value, which `Array()` might take apart.
                values = [values] unless composite_key
                values.each_with_index.map do |value, i|
                  Relation::QueryAttribute.new(key_names[i], value, types[i])
                end
              end

              owner_keys = Arel::Nodes::ValuesTable.new(
                owners.name, key_names, values_table_rows(connection, key_model, cast_names, attributes)
              )

              # Correlate on `scope`: `unscope`ing the `IN` filter off the
              # filtered relation takes its own key conditions with it.
              if chain
                inner, = chain.correlate(scope, owners)
              else
                # A type that compares through an expression correlates through it.
                correlations = key_names.each_with_index.map do |name, i|
                  attribute = table[name]
                  next attribute.eq(owners[name]) unless Type::QueryPredicates.type?(types[i])

                  attribute = PredicateBuilder::ComparisonAttribute.new(attribute, types[i])
                  attribute.eq(attribute.comparison_expression(owners[name]))
                end

                inner = scope.where(correlations.inject(:and))
              end

              # A `has_one` reads one of the records its scope orders, which the
              # subquery picks with a `LIMIT` of its own.
              inner.limit!(1) if picks_one_record

              picked = derived_table(table)
              join = Arel::Nodes::CrossJoin.new(
                Arel::Nodes::TableAlias.new(Arel::Nodes::Lateral.new(inner.arel.ast), picked.name)
              )

              selects = [picked[Arel.star]]
              extracted = @key_columns.dup

              # No column of a record says which owner it came back for, so read
              # the key that does, and keep it out of the records.
              if chain&.attributes_owners?
                names = key_names.each_index.map { |i| "__preload_owner_#{i}" }
                key_names.each_with_index { |name, i| selects << owners[name].as(names[i]) }
                extracted.concat(names)
              end

              # `Relation.create` leaves out the inheritance condition, which the
              # subquery applied and need not return a column for.
              lateral = Relation.create(model).from(owner_keys)
                                .joins(join)
                                .select(*selects)

              lateral = carry_over(lateral, relation, picked)
              lateral.extract_columns!(extracted) unless extracted.empty?
              lateral
            end

            # The scope joined out to the owners, which reads each of their rows
            # as it is, with no limit to apply for them.
            def join_owners
              relation, link_table = owner_chain.correlate(scope)
              partitions = partitions_for(owner_chain.cast_model, link_table, owner_chain.cast_names)
              relation = relation.where(owner_keys_filter(owner_chain, partitions))
              relation = relation.group(*partitions) unless relation.group_values.empty?

              # Nothing but the chain is read, which is joined already.
              relation.preload_values |= relation.eager_load_values | relation.includes_values
              relation.eager_load_values = relation.includes_values = []

              names = partitions.each_index.map { |i| "__preload_owner_#{i}" }
              relation = relation.select(scope.table[Arel.star]) if relation.select_values.empty?
              relation.select(*partitions.zip(names).map { |partition, name| partition.as(name) })
                .extract_columns!(@key_columns + names)
            end

            # Number each owner's rows the way the scope orders them, in a
            # subquery, and keep the ones its limit and offset pick.
            def partition_by_row_number(relation)
              model = relation.model
              table = model.arel_table
              picked = derived_table(table)
              number = picked["__row_number"]
              chain = owner_chain
              extracted = @key_columns.dup

              # A chain's rows stand for the owners the last link reads, which
              # it has to be joined here to number them by. It reaches every
              # record in between, as the `LATERAL` subquery does, so it is
              # correlated to the owners rather than filtered by their keys.
              if chain
                inner, link_table = chain.correlate(scope.unscope(:limit, :offset))
                partitions = partitions_for(chain.cast_model, link_table, chain.cast_names)
                inner = inner.where(owner_keys_filter(chain, partitions))
              else
                inner = relation.unscope(:limit, :offset)
                partitions = partitions_for(model, table)
              end

              # Rows a scope rolls up are rolled up before they are numbered,
              # so what one of them stands for has to be one owner's.
              ast = inner.group_rows_by(partitions).arel.ast

              window = Arel::Nodes::Window.new
              window.partitions = partitions
              window.orders = ast.orders
              ast.cores.first.projections << window.row_number(number.name)

              # No column of a record says which owner it came back for, so read
              # the key that does, and keep it out of the records.
              if chain&.attributes_owners?
                names = chain.key_names.each_index.map { |i| "__preload_owner_#{i}" }
                partitions.each_with_index { |partition, i| ast.cores.first.projections << partition.as(names[i]) }
                extracted.concat(names)
              end

              from = Arel::Nodes::TableAlias.new(Arel::Nodes::Grouping.new(ast), picked.name)
              outer = Relation.create(model).from(from).select(picked[Arel.star])
              offset = relation.offset_value
              # A `has_one` reads one of the records its scope orders, which the
              # numbered rows are picked by, as a `LIMIT` of one would be.
              limit = relation.limit_value || (1 if picks_one_record)
              outer = outer.where(number.gt(offset)) if offset
              outer = outer.where(number.lteq(offset.to_i + limit)) if limit

              # The number says which rows to keep, not what the records are.
              carry_over(outer, relation, picked).extract_columns!(extracted << number.name)
            end

            def owner_keys_filter(chain, partitions)
              model = chain.cast_model
              names = chain.cast_names
              composite_key = names.size > 1

              names.each_with_index.map { |name, index|
                type = model.type_for_attribute(name)
                values = chain.keys.map { |key| composite_key ? key[index] : key }.uniq

                binds = values.map do |value|
                  bind = Arel::Nodes::BindParam.new(Relation::QueryAttribute.new(name, value, bind_type(type)))
                  # A type that compares through an expression is matched by it.
                  Type::QueryPredicates.type?(type) ? type.comparison_expression(bind) : bind
                end

                partitions[index].in(binds)
              }.inject(:and)
            end

            # The keys the owners are matched by. A type that compares through
            # an expression groups by it, so that the keys the database reads
            # as equal are one owner's.
            def partitions_for(model, table, names = Array(destination_key_name))
              names.map do |name|
                attribute = table[name]
                type = model.type_for_attribute(name)
                next attribute unless Type::QueryPredicates.type?(type)

                type.comparison_expression(attribute)
              end
            end

            # A derived table takes an alias of its own, which carries no schema:
            # one read under a schema is named without it in the query around.
            def derived_table(table)
              table.name.include?(".") ? table.alias(table.name.tr(".", "_")) : table
            end

            # Settings the records are built with, rather than queried by, are
            # applied outside the SQL. `strict_loading` has three states.
            def carry_over(outer, relation, picked)
              outer.readonly! if relation.readonly_value
              outer.skip_query_cache! if relation.skip_query_cache_value
              outer.skip_preloading! if relation.skip_preloading_value
              outer.preload!(*relation.preload_values) unless relation.preload_values.empty?
              outer.strict_loading!(relation.strict_loading_value) unless relation.strict_loading_value.nil?

              # The lock stays in the subquery, so the query around it has to say
              # what a locking query says: keep it out of the query cache, and
              # refuse it where writes are prevented.
              if relation.lock_value
                if relation.model.current_preventing_writes
                  raise ActiveRecord::ReadOnlyError, "Lock query attempted while in readonly mode"
                end

                outer.skip_query_cache!
              end

              orders = outer_orders(relation)
              orders = orders.map { |order| order_on(order, picked) } unless picked.equal?(relation.model.arel_table)
              outer.order!(*orders) unless orders.empty?
              outer
            end

            # The join is unordered, so repeat the order outside, naming only
            # what the subquery projects. One left behind still picks the rows.
            def outer_orders(relation)
              orders = relation.arel.orders
              return [] unless orders.all? { |order| projected?(order, relation) }

              orders
            end

            # Each one names a column of the table, which the query around the
            # subquery reads under the name the subquery goes by.
            def order_on(order, picked)
              return picked[order.name] unless order.is_a?(Arel::Nodes::Ordering)

              order.class.new(picked[order.expr.name])
            end

            def projected?(order, relation)
              order = order.expr if order.is_a?(Arel::Nodes::Ordering)
              return false unless order.is_a?(Arel::Attributes::Attribute)
              return false unless order.relation.name == relation.model.arel_table.name

              # With a `select`, only a column named plainly in it comes back;
              # without one, those the model knows of, minus the ignored ones.
              if relation.select_values.empty?
                relation.model.column_names.include?(order.name.to_s)
              else
                relation.select_values.any? do |value|
                  (value.is_a?(Symbol) || value.is_a?(String)) && value.to_s == order.name.to_s
                end
              end
            end
        end

        class LoaderRecords
          def initialize(loaders, loader_query)
            @loader_query = loader_query
            @loaders = loaders
            @keys_to_load = Set.new
            @already_loaded_records_by_key = {}

            populate_keys_to_load_and_already_loaded_records
          end

          def records
            load_records + already_loaded_records
          end

          private
            attr_reader :loader_query, :loaders, :keys_to_load, :already_loaded_records_by_key

            def populate_keys_to_load_and_already_loaded_records
              loaders.each do |loader|
                loader.owners_by_key.each do |key, owners|
                  if loaded_owner = owners.find { |owner| loader.loaded?(owner) }
                    already_loaded_records_by_key[key] = loader.target_for(loaded_owner)
                  else
                    keys_to_load << key
                  end
                end
              end

              @keys_to_load.subtract(already_loaded_records_by_key.keys) unless already_loaded_records_by_key.empty?
            end

            def load_records
              records = loader_query.load_records_for_keys(keys_to_load) do |record|
                loaders.each { |l|  l.set_inverse(record) }
              end

              if keys = loader_query.extracted_keys
                loaders.each { |l| l.extracted_keys = keys }
              end
              records
            end

            def already_loaded_records
              already_loaded_records_by_key.values.flatten
            end
        end

        # The keys of a through association's query are the records in between,
        # so its subquery is correlated to the owners at the end of the chain.
        class OwnerChain # :nodoc:
          include SourceLimit

          attr_reader :model

          # The owner each row came back for, where the keys of the records in
          # between cannot be read back as the owners' own.
          attr_accessor :pairs

          def initialize(reflection, owners, picked_link_records = nil)
            @reflection = reflection
            @owners = owners
            @picked_link_records = picked_link_records
            @model = owners.first.class
            @pairs = nil
          end

          # A `belongs_to` source reads one record back under a key several of
          # an owner's records in between share, so the query has to say which
          # owner each row came back for. The keys of a source that reads through
          # links of its own are the records of those, not the ones in between.
          def attributes_owners?
            return @attributes_owners if defined?(@attributes_owners)

            source = @reflection.source_reflection
            @attributes_owners = !limits_owners? || source.belongs_to? || source.through_reflection? || reads_one_record_in_between?
          end

          # Whether the limit is the owners' own, rather than one that picks the
          # records in between for conditions to be applied to.
          def limits_owners?
            return @limits_owners if defined?(@limits_owners)

            @limits_owners = @reflection.limits_own_records?
          end

          def owners_by_key
            @owners_by_key ||= @owners.each_with_object({}) do |owner, result|
              values = key_names.map { |name| owner.read_attr(name) }
              next if values.any?(&:nil?)

              (result[values] ||= []) << owner
            end
          end

          # The owners' columns the chain's last link matches, which name the
          # table of keys, and its own, whose types they travel as.
          def key_names
            matches.map(&:first)
          end

          def cast_names
            matches.map(&:last)
          end

          def cast_model
            chain.last.klass
          end

          def keys
            @keys ||= @owners.filter_map { |owner|
              values = key_names.map { |name| owner.read_attr(name) }
              next if values.any?(&:nil?)

              values.size == 1 ? values.first : values
            }.uniq
          end

          # Join the links the chain reads through, the last of them tied to the
          # table of keys, or, with none, given back to read the owners off.
          def correlate(relation, owners_table = nil)
            # The chain takes an alias for a table that it reads twice, as it does for
            # loading the association, or that the scope joins in its own SQL.
            tracker = relation.alias_tracker(written_joins(relation))
            tables = chain.each_with_index.map do |link, index|
              next link.klass.arel_table if index.zero?

              tracker.aliased_table_for(link.klass.arel_table) { link.alias_candidate(@reflection.name) }
            end

            # What ties each link to the one after it, out to the owners', which
            # the last link is tied to only where there is a table of them.
            matches = []
            chain.first.association_route_for_join(chain[1].klass).each_match do |origin, destination|
              matches << tables.first[destination].eq(tables[1][origin])
            end

            unless limits_owners?
              relation = without_source_limit(relation)
              match_source_records(relation, chain.first, tables.first, chain[1], tables[1])
            end

            ties = [matches]
            scopes = [nil]
            chain.each_with_index.drop(1).each do |link, index|
              foreign_table = tables[index + 1] || owners_table || model.arel_table
              foreign_klass = chain[index + 1]&.klass || model

              tie = link.join_correlation(tables[index], foreign_table, foreign_klass)
              scope = picked_link_scope(tables[index]) if index == chain.length - 1
              unless scope
                scope = link.join_scope(tables[index], foreign_table, foreign_klass)
                scope.where_clause -= Relation::WhereClause.new(tie)
                if next_link = chain[index + 1]
                  match_source_records(scope, link, tables[index], next_link, foreign_table)
                end
              end
              ties << tie
              scopes << scope
            end

            if owners_table
              # From the owners inwards: a link names the one before it, which
              # its own join has to come after.
              relation = relation.where(ties.first.inject(:and))
              indexes = chain.each_index.drop(1).reverse_each
            else
              # From the scope's table outwards, the last link naming no owners:
              # a link is joined by what ties it to the one it is read through.
              indexes = chain.each_index.drop(1)
            end

            indexes.each do |index|
              tie = owners_table ? ties[index] : ties[index - 1]
              relation = relation.joins(
                Arel::Nodes::InnerJoin.new(tables[index], Arel::Nodes::On.new(tie.inject(:and))),
                *scope_joins(scopes[index], tables[index], tracker.aliases)
              )
              relation.where_clause += scopes[index].where_clause
            end

            relation = order_by_links(relation, tables) unless limits_owners?

            [relation, tables.last]
          end

          private
            # A source that reads through links of its own can have a `has_one`
            # among them, which reads one record for each record of the next.
            def picks_records_of_next_link?(link)
              link.picks_records_of_next_link?
            end

            # The limit of the source picks its records for each record in
            # between, where one of the association's own is left as it is.
            def without_source_limit(relation)
              own_scope = @reflection.scope_for(@reflection.klass.unscoped, @owners.first) if @reflection.scope
              own_scope&.has_limit_or_offset? ? relation.spawn : relation.unscope(:limit, :offset)
            end

            # The records come in the order of the links where the scope's own
            # leaves it open. A `DISTINCT` can't be ordered by another table.
            def order_by_links(relation, tables)
              return relation if relation.distinct_value || relation.group_values.any?

              chain.each_with_index.drop(1).each do |link, index|
                scope = link.merged_join_scope(tables[index], chain[index + 1]&.klass || model, nil)
                next if scope.joins_tables?

                relation.order_values |= scope.order_values
                relation.fallback_order_values |= scope.fallback_order_values
              end
              relation
            end

            # The records were loaded with the scope of the last link already.
            def picked_link_scope(table)
              link = chain.last
              keys = link.key_columns
              return if @picked_link_records.nil? || keys.empty?

              ids = @picked_link_records.map { |record| keys.map { |key| record.read_attr(key) } }.uniq
              keys, ids = keys.first, ids.flatten(1) if keys.one?
              link.build_scope(table).where(keys => ids)
            end

            # Joins given as SQL or Arel nodes, which keep the names written there.
            def written_joins(relation)
              relation.joins_values.filter_map do |join|
                case join
                when String then Arel::Nodes::StringJoin.new(Arel.sql(join.strip))
                when Arel::Nodes::Join then join
                end
              end
            end

            # Only conditions on other tables need the joins. They are left out
            # otherwise, as a join of a collection would repeat the rows.
            def scope_joins(scope, table, aliases)
              return [] unless scope.where_clause.references_other_tables?(table)

              associations = scope.eager_load_values | scope.includes_values
              unless scope.references_values.empty? || associations.empty?
                scope.joins!(scope.construct_join_dependency(associations, Arel::Nodes::OuterJoin))
              end

              scope.arel(aliases).join_sources
            end

            # A singular link loads one record in between for each owner, where
            # the chain reads every one of them, so a record read back for an
            # owner need not be under a key those records have.
            def reads_one_record_in_between?(reflection = @reflection)
              through = reflection.through_reflection
              !through.collection? ||
                through.through_reflection? && reads_one_record_in_between?(through)
            end

            def chain
              @chain ||= @reflection.chain
            end

            def matches
              @matches ||= [].tap do |columns|
                chain.last.association_route_for_join(model).each_match do |origin, destination|
                  columns << [origin.to_s, destination.to_s]
                end
              end
            end
        end

        def self.association_route_for(reflection, owner_class, klass)
          reflection.association_route(origin_class: owner_class, destination_class: klass)
        end

        # The association scope for loading +klass+ records. The STI type
        # condition is added after merging the scope, the same as loading the
        # association, so that a condition on the inheritance column in the
        # scope doesn't remove it.
        def self.reflection_scope_for(reflection, klass, record = nil)
          scope = reflection.join_scopes(klass.arel_table, klass.predicate_builder, klass, record)
            .inject(Relation.create(klass), &:merge!)
          reflection.add_sti_type_condition(scope, klass, klass.arel_table)
          scope
        end

        attr_reader :klass

        def initialize(klass, owners, reflection, preload_scope, reflection_scope, associate_by_default)
          @klass         = klass
          @owners        = owners.uniq(&:__id__)
          @reflection    = reflection
          @preload_scope = preload_scope
          @reflection_scope = reflection_scope
          @associate     = associate_by_default || !preload_scope || preload_scope.empty_scope?
          @model         = owners.first && owners.first.class
          @reuse_loaded_target = true
          @limits_per_record = reflection.limits_per_record?
          @through_middle_records = false
          @owner_chain = nil
          @extracted_keys = nil
          @run = false
        end

        def table_name
          @klass.table_name
        end

        def future_classes
          if run?
            []
          else
            [@klass]
          end
        end

        def runnable_loaders
          [self]
        end

        def run?
          @run
        end

        def run
          return self if run?
          @run = true

          records = records_by_owner

          owners.each do |owner|
            associate_records_to_owner(owner, records[owner] || [])
          end if @associate

          self
        end

        def records_by_owner
          load_records unless defined?(@records_by_owner)

          @records_by_owner
        end

        def preloaded_records
          load_records unless defined?(@preloaded_records)

          @preloaded_records
        end

        # The key of each record, under the record, where the scope's `select`
        # left it out and the query read it beside them.
        attr_writer :extracted_keys

        # Each row is one of an owner's records, in the order and the number the
        # limit picked them, under the owner the query named for it.
        def load_records_by_pair
          owners_by_key = @owner_chain.owners_by_key
          preloaded = []

          @owner_chain.pairs.each do |owner_key, record|
            preloaded << record
            owners_by_key[owner_key]&.each do |owner|
              (@records_by_owner[owner] ||= []) << record
            end
          end

          preloaded
        end

        # Whether the query named the owner of each row, rather than leaving it
        # to the keys of the records in between.
        def pairs_owners?
          !!@owner_chain&.attributes_owners?
        end

        # The name of the key on the associated records
        def destination_key_name
          association_route.destination_key.name
        end

        def loader_query
          LoaderQuery.new(scope, destination_key_name, limits_per_record, @owner_chain, picks_one_record?)
        end

        def limits_per_record
          !@through_middle_records if @limits_per_record
        end

        # A `has_one` keeps the first of the records its scope orders, which the
        # query can read one of for each owner rather than every one of them.
        def picks_one_record?
          reflection.reads_one_record? && !!limits_per_record && !@owner_chain &&
            !scope.effective_order_values.empty? && !scope.limit_value && !scope.offset_value &&
            !scope.skip_limits_per_record_value
        end

        def owners_by_key
          @owners_by_key ||= begin
            route = association_route
            owners.each_with_object({}) do |owner, result|
              next unless route.origin_reference_complete?(owner)

              (result[origin_key_value(owner)] ||= []) << owner
            end
          end
        end

        # Owners' already loaded targets don't reflect the preload scope, so
        # they must not be reused when the scope filters the records.
        def ignore_loaded_target!
          @reuse_loaded_target = false
        end

        # A through association's limit picks its owners' records, not the keys
        # of this query: correlate it to those owners, through the chain's links.
        def correlate_to_owners!(owner_chain)
          @owner_chain = owner_chain
          @limits_per_record = true

          # They came back under the owners' limit, which is not what this
          # association means on a record in between, so leave none to reuse.
          @associate = false
        end

        # A `has_one` link leaves one record in between for each owner, so the
        # keys of those records apply the limit per owner as they are.
        def limits_per_record!
          @limits_per_record = true

          # They came back under the limit of the association reading through
          # them, which is not what this one means on a record in between.
          @associate = false
        end

        # A limit in the scope of a through association belongs to its owners'
        # records, not to the ones in between, so this query need not apply it.
        def ignore_limits_per_record!(asked_for_by_the_chain = false)
          @limits_per_record ||= asked_for_by_the_chain
          @through_middle_records = true

          # They came back under a limit for the chain, which is not what that
          # association means on an owner of its own, so leave none to reuse.
          @associate = false if @limits_per_record
        end

        def loaded?(owner)
          @reuse_loaded_target && owner.association(reflection.name).loaded?
        end

        def target_for(owner)
          Array.wrap(owner.association(reflection.name).target)
        end

        def scope
          @scope ||= build_scope
        end

        def set_inverse(record)
          if owners = owners_by_key[destination_key_value(record)]
            # Processing only the first owner
            # because the record is modified but not an owner
            association = owners.first.association(reflection.name)
            association.set_inverse_instance(record)
          end
        end

        def load_records(raw_records = nil)
          # owners can be duplicated when a relation has a collection association join
          # #compare_by_identity makes such owners different hash keys
          @records_by_owner = {}.compare_by_identity
          raw_records ||= loader_query.records_for([self])

          if @owner_chain&.pairs
            return @preloaded_records = load_records_by_pair
          end
          @preloaded_records = raw_records.select do |record|
            assignments = false

            owners_by_key[destination_key_value(record)]&.each do |owner|
              entries = (@records_by_owner[owner] ||= [])

              if reflection.collection? || entries.empty?
                entries << record
                assignments = true
              end
            end

            assignments
          end
        end

        def associate_records_from_unscoped(unscoped_records)
          return if unscoped_records.nil? || unscoped_records.empty?
          return if !reflection_scope.empty_scope?
          return if preload_scope && !preload_scope.empty_scope?
          return if reflection.collection?

          unscoped_records.each do |record|
            owners = owners_by_key[destination_key_value(record)]
            owners&.each_with_index do |owner, i|
              association = owner.association(reflection.name)
              association.target = record

              if i == 0 # Set inverse on first owner
                association.set_inverse_instance(record)
              end
            end
          end
        end

        private
          attr_reader :owners, :reflection, :preload_scope, :model

          def association_route
            @association_route ||= self.class.association_route_for(reflection, model, klass)
          end

          def associate_records_to_owner(owner, records)
            return if loaded?(owner)

            association = owner.association(reflection.name)

            if reflection.collection?
              not_persisted_records = association.target.reject(&:persisted?)
              association.target = records + not_persisted_records
            else
              association.target = records.first
            end
          end

          # Owners are grouped so that each loader's owners share its route.
          def origin_key_value(record)
            association_route._origin_key._value_of(record, match_normalizers.first)
          end

          # Loaded records can be subclasses of klass with their own aliases.
          def destination_key_value(record)
            if @extracted_keys && (values = @extracted_keys[record])
              return extracted_key_value(values)
            end

            if record.class.equal?(klass)
              association_route._destination_key._value_of(record, match_normalizers.last)
            else
              association_route.destination_key.value_of(record, match_normalizers.last)
            end
          end

          # The key as the record would have read it, had the `select` kept it.
          def extracted_key_value(values)
            normalizers = match_normalizers.last
            values = values.each_with_index.map do |value, index|
              value = key_types[index].deserialize(value)
              normalizer = normalizers && normalizers[index]
              normalizer ? normalizer.call(value) : value
            end
            values.size == 1 ? values.first : values
          end

          def key_types
            @key_types ||= Array(destination_key_name).map { |name| klass.type_for_attribute(name) }
          end

          def match_normalizers
            @match_normalizers ||= association_route.match_normalizers(origin_class: model, destination_class: klass)
          end

          def reflection_scope
            @reflection_scope ||= self.class.reflection_scope_for(reflection, klass)
          end

          def destination_fixed_values
            association_route.destination_fixed_values
          end

          def build_scope
            scope = klass.scope_for_association
            fixed_values = destination_fixed_values
            unless fixed_values.empty?
              where_clause = scope.where_clause
              scope._where!(fixed_values)
              fixed_clause = scope.where_clause - where_clause
            end

            unless reflection_scope.empty_scope?
              scope.merge!(reflection_scope)
              reflection.keep_owner_conditions(scope, Relation::WhereClause.empty, fixed_clause) if fixed_clause
            end
            scope.fallback_order!(reflection.options[:fallback_order]) if reflection.options[:fallback_order].present?

            if preload_scope && !preload_scope.empty_scope?
              scope.merge!(preload_scope)
            end

            # One query loads the records of every owner, so keep the first
            # records of each group for each owner.
            if scope.distinct_on_values.any?
              keys = Array(destination_key_name).map { |key| scope.table[key] }
              if scope.order_values.empty?
                scope.order!(*keys, *scope.distinct_on_values)
              else
                scope.order_values = keys + scope.order_values
              end
              scope.distinct_on_values = keys | scope.distinct_on_values
            end

            scope.skip_limits_per_record! if preload_scope&.skip_limits_per_record_value

            cascade_strict_loading(scope)
          end

          def cascade_strict_loading(scope)
            preload_scope&.strict_loading_value ? scope.strict_loading : scope
          end
      end
    end
  end
end
