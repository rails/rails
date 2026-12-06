# frozen_string_literal: true

module ActiveRecord
  module Associations
    class JoinDependency # :nodoc:
      extend ActiveSupport::Autoload

      eager_autoload do
        autoload :JoinBase
        autoload :JoinAssociation
      end

      class Aliases # :nodoc:
        def initialize(tables)
          @tables = tables
          @alias_cache = tables.each_with_object({}) { |table, h|
            h[table.node] = table.columns.each_with_object({}) { |column, i|
              i[column.name] = column.alias
            }
          }
          @columns_cache = tables.each_with_object({}) { |table, h|
            h[table.node] = table.columns
          }
        end

        def columns
          @tables.flat_map(&:column_aliases)
        end

        def column_aliases(node)
          @columns_cache[node]
        end

        def column_alias(node, column)
          @alias_cache[node][column]
        end

        Table = Struct.new(:node, :columns) do # :nodoc:
          def column_aliases
            t = node.table
            columns.map { |column| t[column.name].as(column.alias) }
          end
        end
        Column = Struct.new(:name, :alias)
      end

      def self.make_tree(associations)
        hash = {}
        walk_tree associations, hash
        hash
      end

      def self.walk_tree(associations, hash)
        case associations
        when Symbol, String
          hash[associations.to_sym] ||= {}
        when Reflection::AbstractReflection
          hash[associations] ||= {}
        when Array
          associations.each do |assoc|
            walk_tree assoc, hash
          end
        when Hash
          associations.each do |k, v|
            if AliasedJoin.key?(k)
              raise ArgumentError,
                "`_as` must be given in the hash of the association it names, " \
                "as in `joins(manager: { _as: :boss })`."
            end

            k, v = AliasedJoin.split(k, v) if AliasedJoin.declared?(v)
            cache = hash[k] ||= {}
            walk_tree v, cache if v
          end
        else
          raise ConfigurationError, associations.inspect
        end
      end

      def initialize(base, table, associations, join_type)
        tree = self.class.make_tree associations
        @explicit_aliases = false
        @join_root = JoinBase.new(base, table, build(tree, base))
        @join_type = join_type
        @remappers = {}
        @primary_key_aliases = {}
      end

      def base_klass
        join_root.base_klass
      end

      def reflections
        join_root.drop(1).map!(&:reflection)
      end

      # Whether an association is joined under an alias given with `_as`.
      def explicit_aliases?
        @explicit_aliases
      end

      # Yields each association joined under an alias given with `_as`, and
      # whether it is joined directly to the base model.
      def each_aliased_join
        join_root.each_children do |parent, child|
          yield child, parent.equal?(join_root) if child.alias_name
        end
      end

      def join_constraints(joins_to_add, alias_tracker, references)
        @alias_tracker = alias_tracker
        @joined_tables = {}
        @references = {}

        references.each do |table_name|
          @references[table_name.to_sym] = table_name if table_name.is_a?(Arel::Nodes::SqlLiteral)
        end unless references.empty?

        if explicit_aliases? || joins_to_add.any?(&:explicit_aliases?)
          reserve_explicit_aliases(joins_to_add)
        end

        joins = make_join_constraints(join_root, join_type)

        joins.concat joins_to_add.flat_map { |oj|
          if join_root.match? oj.join_root
            walk(join_root, oj.join_root, oj.join_type)
          else
            make_join_constraints(oj.join_root, oj.join_type)
          end
        }
      end

      EMPTY_HASH = {}.freeze
      private_constant :EMPTY_HASH

      #: (ActiveRecord::Result, bool?) ?{ (ActiveRecord::Base) -> void } -> Array[ActiveRecord::Base]
      def instantiate(result_set, strict_loading_value, &block)
        primary_key = Array(join_root.primary_key).map { |column| aliases.column_alias(join_root, column) }

        seen = Hash.new { |i, parent|
          i[parent] = Hash.new { |j, child_class|
            j[child_class] = {}
          }
        }.compare_by_identity

        model_cache = Hash.new { |h, klass| h[klass] = {} }
        parents = model_cache[join_root]

        column_aliases = aliases.column_aliases(join_root)

        column_names = result_set.columns.reject do |name|
          /\At\d+_r\d+\z/.match?(name)
        end

        if column_names.empty?
          column_types = EMPTY_HASH
        else
          column_types = result_set.column_types
          unless column_types.empty?
            attribute_types = join_root.attribute_types
            column_types = column_types.slice(*column_names).delete_if { |k, _| attribute_types.key?(k) }.freeze
            column_types = EMPTY_HASH if column_types.empty?
          end
          column_aliases += column_names.map! { |name| Aliases::Column.new(name, name) }
        end

        message_bus = ActiveSupport::Notifications.instrumenter

        payload = {
          record_count: result_set.length,
          class_name: join_root.base_klass.name
        }

        primary_key_indexes = primary_key.map { |name| result_set.column_indexes.fetch(name) }.freeze
        remapper = ActiveModel::IndexedRow::Remapper.new(result_set.column_indexes, column_aliases.map(&:alias), column_aliases.map(&:name), join_root.base_klass.attributes_builder.indexes)

        message_bus.instrument("instantiation.active_record", payload) do
          result_set.indexed_rows.each do |indexed_row|
            row = indexed_row.row
            parent_key = primary_key_indexes.empty? ? row : row.values_at(*primary_key_indexes)

            parent = parents[parent_key] ||= join_root.instantiate(remapper.build(indexed_row), column_types, &block)
            construct(parent, join_root, indexed_row, seen, model_cache, strict_loading_value)
          end
        end

        parents.values
      end

      def apply_column_aliases(relation)
        @join_root_alias = relation.select_values.empty?
        relation._select!(-> { aliases.columns })
      end

      def each(&block)
        join_root.each(&block)
      end

      protected
        attr_reader :join_root, :join_type

      private
        attr_reader :alias_tracker, :join_root_alias

        def aliases
          @aliases ||= Aliases.new join_root.each_with_index.map { |join_part, i|
            column_names = if join_part == join_root && !join_root_alias
              Array(join_root.primary_key)
            else
              join_part.column_names
            end

            columns = column_names.each_with_index.map { |column_name, j|
              Aliases::Column.new column_name, "t#{i}_r#{j}"
            }
            Aliases::Table.new(join_part, columns)
          }
        end

        def make_join_constraints(join_root, join_type)
          join_root.children.flat_map do |child|
            make_constraints(join_root, child, join_type)
          end
        end

        def make_constraints(parent, child, join_type)
          foreign_table = parent.table
          foreign_klass = parent.base_klass
          child.join_constraints(foreign_table, foreign_klass, join_type, alias_tracker) do |reflection, remaining_reflection_chain, index|
            # A join with an explicit alias has all its names reserved already.
            # It never shares the tables it goes through with another join,
            # so that its names do not depend on the rest of the query.
            if child.alias_name
              table = reflection.klass.arel_table
              table_name = child.explicit_table_name(index)
              next table.name == table_name ? table : table.alias(table_name)
            end

            joined_table_key = [foreign_table, remaining_reflection_chain]
            root = reflection == child.reflection
            # A `LATERAL` subquery keeps only the records its `LIMIT` picks, and
            # takes the links of its chain in, so another association neither
            # reads through its tables nor lends it any.
            shared = !lateral_join?(child.reflection)
            table, terminated = @joined_tables[joined_table_key] if shared

            if table && (!root || !terminated)
              @joined_tables[joined_table_key] = [table, root] if root
              next table, true
            end

            table_name = @references[reflection.name.to_sym]&.to_s
            table_name ||= unqualified_table_name(reflection, child.reflection)

            table = alias_tracker.aliased_table_for(reflection.klass.arel_table, table_name) do
              name = reflection.alias_candidate(parent.table_name)
              root ? name : "#{name}_join"
            end

            @joined_tables[joined_table_key] ||= [table, root] if shared && join_type == Arel::Nodes::OuterJoin
            table
          end.concat child.children.flat_map { |c| make_constraints(child, c, join_type) }
        end

        # The name a table read under a schema goes by where a subquery stands
        # in for it in the join: an alias carries no schema of its own.
        def unqualified_table_name(reflection, association)
          return unless alias_tracker.limits_per_record?
          return unless reflection.limits_per_record? || association.limits_per_record?

          name = reflection.klass.arel_table.name
          name.tr(".", "_") if name.include?(".")
        end

        # The scope is not built yet, so a declared option with no `limit` in
        # its scope counts too: it costs the join that is not shared, no more.
        def lateral_join?(reflection)
          reflection.limits_per_record? &&
            alias_tracker.limits_per_record? &&
            alias_tracker.supports_lateral_joins?
        end

        def walk(left, right, join_type)
          intersection, missing = right.children.map { |node1|
            [left.children.find { |node2| node1.match? node2 }, node1]
          }.partition(&:first)

          joins = intersection.flat_map { |l, r| r.table = l.table; walk(l, r, join_type) }
          joins.concat missing.flat_map { |_, n| make_constraints(left, n, join_type) }
        end

        # Reserves the names of the joins that have an explicit alias before any
        # other join is given a name, so that the order of the joins does not
        # decide which of two joins a name goes to.
        def reserve_explicit_aliases(joins_to_add)
          joins = join_root.select(&:alias_name)
          merged = []

          joins_to_add.each do |oj|
            if join_root.match? oj.join_root
              collect_aliased_joins_to_add(join_root, oj.join_root, joins)
            else
              aliased = oj.join_root.select(&:alias_name)

              # The joins of relations of another model are made for each
              # relation that is merged, so the same join in two of them is
              # two joins with one alias.
              aliased.each do |join|
                raise_merged_more_than_once(join) if merged.any? { |other| join.match?(other) }
              end

              merged.concat aliased
              joins.concat aliased
            end
          end

          joins.each do |join|
            join.explicit_table_names.each do |name|
              alias_tracker.reserve(name, join.alias_name, join.reflection.name)
            end
          end
        end

        def raise_merged_more_than_once(join)
          raise ArgumentError,
            "The table alias '#{join.alias_name}' is given to more than one join, because more than one " \
            "of the merged relations joins '#{join.reflection.name}' as '#{join.alias_name}'. " \
            "Chain them into one relation and merge that, so that the join is made once."
        end

        # Collects the joins that #walk makes for `right`, which are the ones
        # that match no join of `left`.
        def collect_aliased_joins_to_add(left, right, joins)
          right.children.each do |node1|
            if (node2 = left.children.find { |node| node1.match? node })
              collect_aliased_joins_to_add(node2, node1, joins)
            else
              joins.concat node1.select(&:alias_name)
            end
          end
        end

        def find_reflection(klass, name)
          klass._reflect_on_association(name) ||
            raise(ConfigurationError, "Can't join '#{klass.name}' to association named '#{name}'; perhaps you misspelled it?")
        end

        def build(associations, base_klass)
          associations.map do |name, right|
            if name.is_a?(AliasedJoin)
              @explicit_aliases = true
              alias_name = name.alias_name.name
              name = name.name
            end

            reflection = name.is_a?(Reflection::AbstractReflection) ? name : find_reflection(base_klass, name)
            reflection.check_validity!
            reflection.check_eager_loadable!

            if reflection.polymorphic?
              raise EagerLoadPolymorphicError.new(reflection)
            end

            Deprecation.guard(reflection) { "referenced in query to join its table" }

            JoinAssociation.new(reflection, build(right, reflection.klass), alias_name)
          end
        end

        def construct(ar_parent, parent, row, seen, model_cache, strict_loading_value)
          return if ar_parent.nil?

          parent.children.each do |node|
            if node.reflection.collection?
              other = ar_parent.association(node.reflection.name)
              other.loaded!
            elsif ar_parent.association_cached?(node.reflection.name)
              model = ar_parent.association(node.reflection.name).target
              construct(model, node, row, seen, model_cache, strict_loading_value)
              next
            end

            if (keys = primary_key_aliases(node))
              id = keys.map { |key| row[key] }
            else
              keys = node.destination_key(parent.base_klass).map { |column| aliases.column_alias(node, column) }
              id = nil # Avoid id-based model caching.
            end

            if keys.any? { |key| row[key].nil? }
              nil_association = ar_parent.association(node.reflection.name)
              nil_association.loaded!
              next
            end

            unless model = seen[ar_parent][node][id]
              model = construct_model(ar_parent, node, row, model_cache, id, strict_loading_value)
              seen[ar_parent][node][id] = model if id
            end

            construct(model, node, row, seen, model_cache, strict_loading_value)
          end
        end

        #: (ActiveRecord::Associations::JoinDependency::JoinPart, Hash[String, Integer]) -> ActiveModel::IndexedRow::Remapper
        def remapper(node, indexes)
          @remappers[node] ||= begin
            column_aliases = aliases.column_aliases(node)
            ActiveModel::IndexedRow::Remapper.new(indexes, column_aliases.map(&:alias), column_aliases.map(&:name), node.base_klass.attributes_builder.indexes)
          end
        end

        def construct_model(record, node, row, model_cache, id, strict_loading_value)
          other = record.association(node.reflection.name)

          unless model = model_cache[node][id]
            model = node.instantiate(remapper(node, row.indexes).build(row)) do |m|
              m.strict_loading! if strict_loading_value
              other.set_inverse_instance(m)
            end
            model_cache[node][id] = model if id
          end

          if node.reflection.collection?
            other.target.push(model)
          else
            other.target = model
          end

          model.readonly! if node.readonly?
          model.strict_loading! if node.strict_loading?
          model
        end

        def primary_key_aliases(node)
          @primary_key_aliases.fetch(node) do
            @primary_key_aliases[node] = node.primary_key && Array(node.primary_key).map { |column| aliases.column_alias(node, column) }
          end
        end
    end
  end
end
