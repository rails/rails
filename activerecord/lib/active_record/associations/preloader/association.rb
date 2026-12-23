# frozen_string_literal: true

# :enddoc:

module ActiveRecord
  module Associations
    class Preloader
      class Association # :nodoc:
        class LoaderQuery
          attr_reader :scope, :destination_key_name, :limits_per_record

          # `nil` where nothing asked for the limit to be applied per record,
          # `false` where something did but these keys are a chain's middle ones.
          def initialize(scope, destination_key_name, limits_per_record = nil)
            @scope = scope
            @destination_key_name = destination_key_name
            # A scope with no limit runs the same either way, so this must not
            # keep two such queries from being run as one.
            @limits_per_record = limits_per_record if scope.limit_value || scope.offset_value
          end

          def eql?(other)
            destination_key_name == other.destination_key_name &&
              limits_per_record == other.limits_per_record &&
              # Not one of the scope's values, though the SQL depends on it.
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

            # A `none` relation has no SQL to build a subquery from.
            unless limits_per_record.nil? || filtered.null_relation?
              partitioned = partition_by_owner(filtered, keys)
              return deduplicate(partitioned, &block) unless partitioned.equal?(filtered)
            end

            filtered.load(&block)
          end

          private
            # The database may read two keys as equal where Ruby did not, and
            # a record both of them reach comes back once for each. Such a copy
            # is one row read twice, so it is alike down to the last column,
            # which a row of the scope's own making need not be.
            def deduplicate(relation, &block)
              relation.load(&block).records.uniq(&:attributes_before_type_cast)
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
              key_names = Array(destination_key_name).map(&:to_s)
              # A name of the keys' own: the scope names every other table here.
              owners = Arel::Table.new(name: "__preload_owners")

              # The keys travel as binds, so batches of a size share a prepared
              # statement. An integer goes as the widest of those types: a key
              # its column has no room for matches no row rather than raising.
              types = key_names.map do |name|
                type = model.type_for_attribute(name)
                type.type == :integer ? ActiveModel::Type::BigInteger.new : type
              end
              composite_key = destination_key_name.is_a?(Array)
              attributes = keys.map do |values|
                # One column is one value, which `Array()` might take apart.
                values = [values] unless composite_key
                values.each_with_index.map do |value, i|
                  Relation::QueryAttribute.new(key_names[i], value, types[i])
                end
              end

              owner_keys = Arel::Nodes::ValuesTable.new(
                owners.name, key_names, values_table_rows(connection, model, key_names, attributes)
              )

              # A type that compares through an expression correlates through it.
              correlations = key_names.each_with_index.map do |name, i|
                attribute = table[name]
                next attribute.eq(owners[name]) unless Type::QueryPredicates.type?(types[i])

                attribute = PredicateBuilder::ComparisonAttribute.new(attribute, types[i])
                attribute.eq(attribute.comparison_expression(owners[name]))
              end

              # Correlate on `scope`: `unscope`ing the `IN` filter off the
              # filtered relation takes its own key conditions with it.
              inner = scope.where(correlations.inject(:and))

              join = Arel::Nodes::CrossJoin.new(
                Arel::Nodes::TableAlias.new(Arel::Nodes::Lateral.new(inner.arel.ast), table.name)
              )

              # `Relation.create` leaves out the inheritance condition, which the
              # subquery applied and need not return a column for.
              lateral = Relation.create(model).from(owner_keys)
                                .joins(join)
                                .select(table[Arel.star])

              # Settings the records are built with, rather than queried by, are
              # applied outside the SQL. `strict_loading` has three states.
              lateral.readonly! if relation.readonly_value
              lateral.skip_query_cache! if relation.skip_query_cache_value
              lateral.skip_preloading! if relation.skip_preloading_value
              lateral.preload!(*relation.preload_values) unless relation.preload_values.empty?
              lateral.strict_loading!(relation.strict_loading_value) unless relation.strict_loading_value.nil?

              # The lock stays in the subquery, so the query around it has to say
              # what a locking query says: keep it out of the query cache, and
              # refuse it where writes are prevented.
              if relation.lock_value
                if model.current_preventing_writes
                  raise ActiveRecord::ReadOnlyError, "Lock query attempted while in readonly mode"
                end

                lateral.skip_query_cache!
              end

              orders = outer_orders(relation)
              orders.empty? ? lateral : lateral.order(*orders)
            end

            # The join is unordered, so repeat the order outside, naming only
            # what the subquery projects. One left behind still picks the rows.
            def outer_orders(relation)
              orders = relation.arel.orders
              return [] unless orders.all? { |order| projected?(order, relation) }

              orders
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
          @owners        = owners
          @reflection    = reflection
          @preload_scope = preload_scope
          @reflection_scope = reflection_scope
          @associate     = associate_by_default || !preload_scope || preload_scope.empty_scope?
          @model         = owners.first && owners.first.class
          @reuse_loaded_target = true
          @limits_per_record = reflection.limits_per_record?
          @through_middle_records = false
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

          associate_records_to_owners if @associate

          self
        end

        def records_by_owner
          # owners can be duplicated when a relation has a collection association join
          # #compare_by_identity makes such owners different hash keys
          @records_by_owner ||= records_by_key.each_with_object({}.compare_by_identity) do |(key, records), result|
            owners_by_key[key].each { |owner| result[owner] = records }
          end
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
          LoaderQuery.new(scope, destination_key_name, limits_per_record)
        end

        def limits_per_record
          !@through_middle_records if @limits_per_record
        end

        def owners_by_key
          @owners_by_key ||= begin
            column = origin_key_column
            route = association_route
            owners.each_with_object({}) do |owner, result|
              if column
                key = owner._read_attribute(column)
                next if key.nil?
              else
                next unless route.origin_reference_complete?(owner)
                key = origin_key_value(owner)
              end
              (result[key] ||= []) << owner
            end
          end
        end

        # Owners' already loaded targets don't reflect the preload scope, so
        # they must not be reused when the scope filters the records.
        def ignore_loaded_target!
          @reuse_loaded_target = false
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

        # An association is loaded only once it's been built.
        def loaded?(owner)
          @reuse_loaded_target && owner.association_cached?(reflection.name) && owner.association(reflection.name).loaded?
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

        # The owners of a key all get the same records, and there are usually
        # fewer keys than owners.
        def load_records(raw_records = nil)
          @records_by_key = {}
          raw_records ||= loader_query.records_for([self])
          @preloaded_records = raw_records.select do |record|
            key = destination_key_value(record)

            if records = @records_by_key[key]
              records << record if reflection.collection?
            elsif owners_by_key.key?(key)
              @records_by_key[key] = [record]
            end
          end
        end

        def associate_records_from_unscoped(unscoped_records)
          return if unscoped_records.nil? || unscoped_records.empty?
          return if reflection_scoped?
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

          def records_by_key
            load_records unless defined?(@records_by_key)
            @records_by_key
          end

          def associate_records_to_owners
            records_by_key = self.records_by_key
            associated = 0
            owners_by_key.each do |key, owners|
              records = records_by_key[key] || []
              owners.each { |owner| associate_records_to_owner(owner, records, key) }
              associated += owners.size
            end

            # Owners without a complete key have no records.
            if associated < owners.size
              keyed = owners_by_key.each_value.with_object({}.compare_by_identity) do |owners, keyed|
                owners.each { |owner| keyed[owner] = true }
              end
              owners.each do |owner|
                associate_records_to_owner(owner, []) unless keyed.key?(owner)
              end
            end
          end

          def associate_records_to_owner(owner, records, key = nil)
            association = owner.association_for(reflection)
            return if @reuse_loaded_target && association.loaded?

            if reflection.collection?
              target = association.target
              association.target = target.empty? ? records.dup : records + target.reject(&:persisted?)
            elsif key.is_a?(Integer) && stale_state_is_key?(association)
              association.preloaded(records.first, key)
            else
              association.target = records.first
            end
          end

          # Whether the stale state of the owners' association is the value of
          # their key, as read by #owners_by_key: then it's not read again. An
          # Integer key is the owner's own value, though another object.
          def stale_state_is_key?(association)
            owner_class = association.owner.class
            unless owner_class.equal?(@stale_state_owner_class)
              @stale_state_owner_class = owner_class
              column = origin_key_column
              @stale_state_is_key = !column.nil? && association.instance_of?(BelongsToAssociation) &&
                association.foreign_key.columns == [column]
            end
            @stale_state_is_key
          end

          # The owners' key, when it is a single column that is also the whole
          # reference, so that an owner has a complete reference if it has a
          # key, and is matched as it is read.
          def origin_key_column
            route = association_route
            key = route._origin_key
            if !key.composite? && route._reference_origin_key.columns == key.columns &&
                route.origin_fixed_values.empty? && match_normalizers.first.nil?
              key.name
            end
          end

          # Owners are grouped so that each loader's owners share its route.
          def origin_key_value(record)
            association_route._origin_key._value_of(record, match_normalizers.first)
          end

          # Loaded records can be subclasses of klass with their own aliases.
          def destination_key_value(record)
            if record.class.equal?(klass)
              if column = destination_key_column
                record._read_attribute(column)
              else
                association_route._destination_key._value_of(record, match_normalizers.last)
              end
            else
              association_route.destination_key.value_of(record, match_normalizers.last)
            end
          end

          # The column of the key on the associated records, when it's read as is.
          def destination_key_column
            return @destination_key_column if defined?(@destination_key_column)

            key = association_route._destination_key
            @destination_key_column = key.name if !key.composite? && match_normalizers.last.nil?
          end

          def match_normalizers
            @match_normalizers ||= association_route.match_normalizers(origin_class: model, destination_class: klass)
          end

          def reflection_scope
            @reflection_scope ||= self.class.reflection_scope_for(reflection, klass)
          end

          def reflection_scoped?
            (@reflection_scope || reflection.has_scope? || klass.finder_needs_type_condition?) && !reflection_scope.empty_scope?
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

            if reflection_scoped?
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
