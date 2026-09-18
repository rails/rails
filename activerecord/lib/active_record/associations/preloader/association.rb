# frozen_string_literal: true

# :enddoc:

module ActiveRecord
  module Associations
    class Preloader
      class Association # :nodoc:
        class LoaderQuery
          # A name of the keys' own for this one query: the only other tables
          # in it are the ones the scope names.
          OWNERS_TABLE_NAME = "__preload_owners"

          attr_reader :scope, :destination_key_name, :limits_per_record

          def initialize(scope, destination_key_name, limits_per_record = true)
            @scope = scope
            @destination_key_name = destination_key_name
            # Only a scope that is run per record is read differently for the
            # answer, so for any other it must not tell two queries apart
            # that would otherwise be run as one.
            @limits_per_record = limits_per_record ||
              !(ActiveRecord.association_scope_applies_limits_per_record &&
                (scope.limit_value || scope.offset_value))
          end

          def eql?(other)
            destination_key_name == other.destination_key_name &&
              limits_per_record == other.limits_per_record &&
              # Not one of the scope's values, and the SQL of what it joins
              # is read off it all the same.
              scope.skip_limits_per_record_value == other.scope.skip_limits_per_record_value &&
              scope.table_name == other.scope.table_name &&
              scope.model.connection_specification_name == other.scope.model.connection_specification_name &&
              scope.values_for_queries == other.scope.values_for_queries
          end

          def hash
            [destination_key_name, limits_per_record, scope.skip_limits_per_record_value, scope.model.table_name,
             scope.model.connection_specification_name, scope.values_for_queries].hash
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

          def load_records_for_keys(keys, &block)
            return [] if keys.empty?

            filtered = apply_key_filter(keys)

            # A relation of none returns nothing, which it says for itself
            # rather than in the SQL a subquery would be built from.
            if ActiveRecord.association_scope_applies_limits_per_record &&
                (filtered.limit_value || filtered.offset_value) && !filtered.null_relation?
              partitioned = partition_by_owner(filtered, keys)
              return deduplicate(partitioned, &block) unless partitioned.equal?(filtered)
            end

            filtered.load(&block)
          end

          private
            # The keys stand in a row each, which the database may read as
            # equal where Ruby did not: a record every one of them reaches
            # comes back once for each, and the owner whose key matches it
            # would be given a copy of it each time. One query of the keys
            # read them as one row and returned it once.
            #
            # Those copies are rows the scope returned once and the keys
            # repeated, so they are alike down to the last column, which a
            # row of the scope's own making need not be.
            def deduplicate(relation, &block)
              relation.load(&block).to_a.uniq(&:attributes_before_type_cast)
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
              model = relation.model

              model.with_connection do |connection|
                # The keys stand in a table of their own, which takes its names
                # and types from the columns they are matched against.
                columns = model.columns_hash.values_at(*Array(destination_key_name))

                reason = no_lateral_join_reason(connection, relation, columns)
                next partition_by_lateral(connection, relation, keys, columns) unless reason

                Associations.warn_scope_limits_ignored(reason)
                relation
              end
            end

            # Running the scope once per owner takes a `LATERAL` subquery it
            # can be put in whole, and a table of owner keys to correlate it
            # with. Where the scope or the key is not one of those, the
            # `LIMIT` goes on covering the batch as a whole.
            def no_lateral_join_reason(connection, relation, columns)
              unless connection.supports_lateral_joins? && connection.supports_values_table?
                return "#{connection.adapter_name} has no LATERAL subquery to apply it with"
              end

              model = relation.model

              # The limit belongs to the owner's own records, and the keys
              # here are those of the records in between.
              unless limits_per_record
                return "#{model.name} is preloaded through another association"
              end

              # A record that more than one row of keys reaches comes back
              # once for each, and telling those copies apart takes a key of
              # the record's own.
              if model.primary_key.nil?
                return "#{model.name} has no primary key to tell its records apart by"
              end

              # A column of the table holds one value of a record, and a
              # record is one row of it. An expression the scope selects
              # need be neither, and can bring a record back row after row.
              unless relation.select_values.all? { |value| column_name?(relation, value) }
                return "#{model.name} is preloaded with a scope that selects an expression of its own"
              end

              # The subquery stands in for the association's table, so the
              # records come back out of what it projects, which has to be
              # enough to match them to their owners and to tell them apart.
              missing = names_not_projected(relation, Array(destination_key_name) | Array(model.primary_key))
              unless missing.empty?
                return "#{model.name} is preloaded without #{missing.join(", ")}, " \
                  "which its records have to come back with"
              end

              # The scope is compiled on its own here, without the join
              # dependency that its own joins are built from.
              unless relation.joins_values.empty? && relation.left_outer_joins_values.empty? &&
                  relation.includes_values.empty? && relation.eager_load_values.empty?
                return "#{model.name} is preloaded with a scope that joins another table"
              end

              # A `FROM` clause of the scope's own can name a table the rows
              # of which bring a record back more than once, and a copy of
              # the scope's own making is not one to drop.
              unless relation.from_clause.empty?
                return "#{model.name} is preloaded with a scope that reads from a FROM clause of its own"
              end

              # A `WITH` clause of the scope's own can stand in for the table
              # under its name, and bring a record back more than once as a
              # `FROM` clause would.
              unless relation.with_values.empty?
                return "#{model.name} is preloaded with a scope that reads from a WITH clause of its own"
              end

              # A qualified name is not a name a subquery can be given.
              if model.table_name.include?(".")
                return "#{model.name} is preloaded from a qualified table name"
              end

              # The keys go by a name of their own, which the table they are
              # matched against cannot go by as well.
              if model.table_name == OWNERS_TABLE_NAME
                return "#{model.name} is preloaded from a table named #{OWNERS_TABLE_NAME}"
              end

              unless columns.all?
                return "#{model.name} is preloaded on #{Array(destination_key_name).join(", ")}, which it has no column for"
              end

              # An array column takes a key that is itself an array, and a
              # type a bare placeholder cannot be cast to.
              if columns.any? { |column| column.respond_to?(:array?) && column.array? }
                return "#{model.name} is preloaded on an array column"
              end

              nil
            end

            # Whether the scope selects this as a column of the model's table,
            # plainly enough to be named outside the subquery as well.
            def column_name?(relation, value)
              (value.is_a?(Symbol) || value.is_a?(String)) &&
                relation.model.column_names.include?(value.to_s)
            end

            # Of the names the records have to come back with, those the
            # scope's `select` does not name plainly, the way the orders
            # repeated outside the subquery have to be named.
            def names_not_projected(relation, names)
              if relation.select_values.empty?
                # Without a `select` the columns the model knows of come back,
                # which is not every column of the table: one it ignores, or
                # one left out of the columns it is kept to, does not.
                column_names = relation.model.column_names
                names.reject { |name| column_names.include?(name.to_s) }
              else
                names.reject do |name|
                  relation.select_values.any? do |value|
                    (value.is_a?(Symbol) || value.is_a?(String)) && value.to_s == name.to_s
                  end
                end
              end
            end

            # A bare placeholder leaves the database nothing to read a column's
            # type from, where the database reads one from the values at all.
            # Where the adapter names a type to send the keys as, the first row
            # casts to it, and the rows after it are read against the first.
            def values_table_rows(connection, columns, attributes)
              cast_types = columns.map { |column| connection.values_table_cast_type(column.sql_type) }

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

            def partition_by_lateral(connection, relation, keys, columns)
              model = relation.model
              table = model.arel_table
              key_names = columns.map(&:name)
              owners = Arel::Table.new(name: OWNERS_TABLE_NAME)

              # A row per owner key to run the scope against. The keys travel as
              # bind parameters, so batches of the same size can share a
              # prepared statement.
              types = key_names.map { |name| model.type_for_attribute(name) }
              composite_key = destination_key_name.is_a?(Array)
              attributes = keys.map do |values|
                # A key of one column is one value, which may itself be a
                # range or another value an `Array()` would take apart.
                values = [values] unless composite_key
                values.each_with_index.map do |value, i|
                  Relation::QueryAttribute.new(key_names[i], value, types[i])
                end
              end

              # A key its column cannot hold matches nothing, which the `IN`
              # predicate says on its own and a bind parameter cannot say at
              # all: it raises instead.
              if attributes.any? { |row| row.any?(&:unboundable?) }
                Associations.warn_scope_limits_ignored("#{model.name} is preloaded on a key outside its column's range")
                return relation
              end

              owner_keys = Arel::Nodes::ValuesTable.new(
                owners.name, key_names, values_table_rows(connection, columns, attributes)
              )

              # A key whose type compares through an expression of its own is
              # correlated through it on both sides, the way a join is.
              correlations = key_names.each_with_index.map do |name, i|
                attribute = table[name]
                next attribute.eq(owners[name]) unless Type::QueryPredicates.type?(types[i])

                attribute = PredicateBuilder::ComparisonAttribute.new(attribute, types[i])
                attribute.eq(attribute.comparison_expression(owners[name]))
              end

              # Correlate on `scope`, not on the filtered relation: `unscope`ing
              # its `IN` filter would take the scope's own conditions on the key
              # column with it.
              inner = scope.where(correlations.inject(:and))

              join = Arel::Nodes::CrossJoin.new(
                Arel::Nodes::TableAlias.new(Arel::Nodes::Lateral.new(inner.arel.ast), table.name)
              )

              # A relation of the model's own carries the condition on its
              # inheritance column, which the scope inside the subquery has
              # already applied and the subquery need not return a column for.
              lateral = Relation.create(model).from(owner_keys)
                                .joins(join)
                                .select(table[Arel.star])

              # Settings the records are built with, rather than queried by,
              # are applied outside the SQL and so have to be carried over.
              # `strict_loading` has three states, and an explicit `false` is
              # not the absence of one.
              lateral.readonly! if relation.readonly_value
              lateral.skip_query_cache! if relation.skip_query_cache_value
              lateral.skip_preloading! if relation.skip_preloading_value
              lateral.preload!(*relation.preload_values) unless relation.preload_values.empty?
              lateral.strict_loading!(relation.strict_loading_value) unless relation.strict_loading_value.nil?

              # A lock of the scope's own stays in the subquery, where it
              # locks the rows the scope picks rather than every row the
              # query reads. What the query around it says of itself is then
              # the subquery's to say: it is a query to keep out of the
              # query cache, and not one to run where writes are prevented.
              if relation.lock_value
                if model.current_preventing_writes
                  raise ActiveRecord::ReadOnlyError, "Lock query attempted while in readonly mode"
                end

                lateral.skip_query_cache!
              end

              orders = outer_orders(relation)
              orders.empty? ? lateral : lateral.order(*orders)
            end

            # The join is unordered, so the scope's order is repeated outside --
            # but only what the subquery projects can be named there. An order
            # left behind still picks the rows; only their order falls to the
            # database.
            def outer_orders(relation)
              orders = relation.arel.orders
              return [] unless orders.all? { |order| projected?(order, relation) }

              orders
            end

            def projected?(order, relation)
              order = order.expr if order.is_a?(Arel::Nodes::Ordering)
              return false unless order.is_a?(Arel::Attributes::Attribute)
              return false unless order.relation.name == relation.model.arel_table.name

              # With a `select`, only a column named plainly in it comes
              # back. Without one, the columns the model knows of do, which
              # is not every column of the table: an ignored one is left out.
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

              @keys_to_load.subtract(already_loaded_records_by_key.keys)
            end

            def load_records
              loader_query.load_records_for_keys(keys_to_load) do |record|
                loaders.each { |l|  l.set_inverse(record) }
              end
            end

            def already_loaded_records
              already_loaded_records_by_key.values.flatten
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
          reflection.add_sti_type_condition(scope, klass, klass.arel_table) if klass.finder_needs_type_condition?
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
          @limits_per_record = true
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

        # The name of the key on the associated records
        def destination_key_name
          association_route.destination_key.name
        end

        def loader_query
          LoaderQuery.new(scope, destination_key_name, @limits_per_record)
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

        # A limit in the scope of a through association belongs to the
        # records of its owners, not to those of the records in between.
        def ignore_limits_per_record!
          @limits_per_record = false

          # The records in between come back under a limit for the chain as a
          # whole, which is not what the association they are read through
          # means on an owner of its own, so they are not the ones to leave in
          # its target for a later preload of that association to reuse.
          @associate = false if ActiveRecord.association_scope_applies_limits_per_record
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
            if record.class.equal?(klass)
              association_route._destination_key._value_of(record, match_normalizers.last)
            else
              association_route.destination_key.value_of(record, match_normalizers.last)
            end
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
