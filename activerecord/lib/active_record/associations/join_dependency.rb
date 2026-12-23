# frozen_string_literal: true

module ActiveRecord
  module Associations
    class JoinDependency # :nodoc:
      extend ActiveSupport::Autoload

      eager_autoload do
        autoload :JoinBase
        autoload :JoinAssociation
      end

      # Builds the records of a join part from the rows of a result.
      class PartRecords # :nodoc:
        NO_COLUMN_TYPES = {}.freeze
        private_constant :NO_COLUMN_TYPES

        attr_reader :part, :children

        # The values of the part's +columns+ are at +positions+ in a row, and
        # the ones that identify its record are at +key+. If those are only
        # what the part was joined on, +unique+ is false.
        def initialize(part, columns, positions, key, unique, children)
          builder = part.base_klass.attributes_builder
          @layout = Result::RowLayout.new(columns, builder)
          @part = part
          @positions = positions
          @key = key
          @single_key = key.first if key.one?
          @records = unique ? {} : nil
          @records_by_owner = {}.compare_by_identity
          @children = children
        end

        def key_in(row)
          @single_key ? row[@single_key] : @key.map { |index| row[index] if index }
        end

        def null_key?(key)
          key.nil? || (!@single_key && key.include?(nil))
        end

        # The part's record with +key+, which the block sets up when it's built.
        def fetch(key, row, column_types = NO_COLUMN_TYPES, &block)
          @records&.[](key) || begin
            values = @layout.build(row.values_at(*@positions)).freeze
            record = @part.instantiate(ActiveModel::IndexedRow.new(@layout.indexes, values), column_types, &block)
            @records[key] = record if @records
            record
          end
        end

        # The records that were added to the collection of +owner+, by key.
        def of_owner(owner)
          @records_by_owner[owner] ||= {} if @records
        end

        def records
          @records.values
        end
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
            cache = hash[k] ||= {}
            walk_tree v, cache if v
          end
        else
          raise ConfigurationError, associations.inspect
        end
      end

      def initialize(base, table, associations, join_type)
        tree = self.class.make_tree associations
        @join_root = JoinBase.new(base, table, build(tree, base))
        @join_type = join_type
      end

      def base_klass
        join_root.base_klass
      end

      def reflections
        join_root.drop(1).map!(&:reflection)
      end

      def join_constraints(joins_to_add, alias_tracker, references)
        @alias_tracker = alias_tracker
        @joined_tables = {}
        @references = {}

        references.each do |table_name|
          @references[table_name.to_sym] = table_name if table_name.is_a?(Arel::Nodes::SqlLiteral)
        end unless references.empty?

        alias_tracker.joined_through(joined_through_reflections(join_root))
        joins_to_add.each { |oj| alias_tracker.joined_through(joined_through_reflections(oj.join_root)) }

        joins = make_join_constraints(join_root, join_type)

        joins.concat joins_to_add.flat_map { |oj|
          if join_root.match? oj.join_root
            walk(join_root, oj.join_root, oj.join_type)
          else
            make_join_constraints(oj.join_root, oj.join_type)
          end
        }
      end

      # The reflections a tree's associations are joined through, sharing a join.
      def joined_through_reflections(root)
        root.flat_map do |node|
          node.is_a?(JoinAssociation) ? node.reflection.chain.drop(1) : []
        end
      end

      #: (ActiveRecord::Result, bool?) ?{ (ActiveRecord::Base) -> void } -> Array[ActiveRecord::Base]
      def instantiate(result_set, strict_loading_value, &block)
        parts = join_root.to_a
        columns = result_set.columns
        column_types = {}

        # Columns other than the ones of the join parts are the root's.
        extra_columns = {}
        unless columns.size == parts.sum { |part| selected_columns(part).size }
          columns.each_with_index { |name, index| extra_columns[name] = index unless /\At\d+_r\d+\z/.match?(name) }

          column_types = result_set.column_types
          unless column_types.empty?
            attribute_types = join_root.attribute_types
            column_types = column_types.slice(*extra_columns.keys).delete_if { |k, _| attribute_types.key?(k) }.freeze
          end
        end

        root = part_records(join_root, nil, parts, columns, extra_columns)
        message_bus = ActiveSupport::Notifications.instrumenter

        payload = {
          record_count: result_set.length,
          class_name: join_root.base_klass.name
        }

        message_bus.instrument("instantiation.active_record", payload) do
          result_set.rows.each do |row|
            key = join_root.primary_key ? root.key_in(row) : row
            construct(root.fetch(key, row, column_types, &block), root, row, strict_loading_value)
          end
        end

        root.records
      end

      def apply_column_aliases(relation)
        @join_root_alias = relation.select_values.empty?
        relation._select!(-> { aliased_columns })
      end

      def each(&block)
        join_root.each(&block)
      end

      protected
        attr_reader :join_root, :join_type

      private
        attr_reader :alias_tracker, :join_root_alias

        # The columns of each part are selected in order, as t<part>_r<column>.
        def aliased_columns
          join_root.each_with_index.flat_map do |part, i|
            table = part.table
            selected_columns(part).each_with_index.map { |name, j| table[name].as("t#{i}_r#{j}") }
          end
        end

        def selected_columns(part)
          part == join_root && !join_root_alias ? Array(part.primary_key) : part.column_names
        end

        def part_records(part, parent, parts, result_columns, extra_columns = {})
          columns = selected_columns(part)
          start = result_columns.rindex("t#{parts.index(part)}_r0") || 0
          key = Array(part.primary_key || (parent && part.destination_key(parent.base_klass)))

          PartRecords.new(
            part,
            columns + extra_columns.keys,
            [start...(start + columns.size), *extra_columns.values],
            key.map { |name| (index = columns.index(name)) && start + index },
            part.primary_key || !parent,
            part.children.map { |child| part_records(child, part, parts, result_columns) }
          )
        end

        def make_join_constraints(join_root, join_type)
          join_root.children.flat_map do |child|
            make_constraints(join_root, child, join_type)
          end
        end

        def make_constraints(parent, child, join_type)
          foreign_table = parent.table
          foreign_klass = parent.base_klass
          child.join_constraints(foreign_table, foreign_klass, join_type, alias_tracker) do |reflection, remaining_reflection_chain|
            joined_table_key = [foreign_table, remaining_reflection_chain]
            table, terminated = @joined_tables[joined_table_key]
            root = reflection == child.reflection

            if table && (!root || !terminated)
              @joined_tables[joined_table_key] = [table, root] if root
              next table, true
            end

            table_name = @references[reflection.name.to_sym]&.to_s

            table = alias_tracker.aliased_table_for(reflection.klass.arel_table, table_name) do
              name = reflection.alias_candidate(parent.table_name)
              root ? name : "#{name}_join"
            end

            @joined_tables[joined_table_key] ||= [table, root] if join_type == Arel::Nodes::OuterJoin
            table
          end.concat child.children.flat_map { |c| make_constraints(child, c, join_type) }
        end

        def walk(left, right, join_type)
          intersection, missing = right.children.map { |node1|
            [left.children.find { |node2| node1.match? node2 }, node1]
          }.partition(&:first)

          joins = intersection.flat_map { |l, r| r.table = l.table; walk(l, r, join_type) }
          joins.concat missing.flat_map { |_, n| make_constraints(left, n, join_type) }
        end

        def find_reflection(klass, name)
          klass._reflect_on_association(name) ||
            raise(ConfigurationError, "Can't join '#{klass.name}' to association named '#{name}'; perhaps you misspelled it?")
        end

        def build(associations, base_klass)
          associations.map do |name, right|
            reflection = name.is_a?(Reflection::AbstractReflection) ? name : find_reflection(base_klass, name)
            reflection.check_validity!
            reflection.check_eager_loadable!

            if reflection.polymorphic?
              raise EagerLoadPolymorphicError.new(reflection)
            end

            Deprecation.guard(reflection) { "referenced in query to join its table" }

            JoinAssociation.new(reflection, build(right, reflection.klass))
          end
        end

        def construct(owner, records, row, strict_loading_value)
          records.children.each do |child|
            reflection = child.part.reflection

            if reflection.collection?
              association = owner.association(reflection.name)
              association.loaded!
              associated = child.of_owner(owner)
            elsif owner.association_cached?(reflection.name)
              model = owner.association(reflection.name).target
              construct(model, child, row, strict_loading_value) if model
              next
            else
              association = owner.association(reflection.name)
              associated = nil
            end

            key = child.key_in(row)
            if child.null_key?(key)
              association.loaded!
              next
            end

            unless model = associated&.[](key)
              model = child.fetch(key, row) do |m|
                m.strict_loading! if strict_loading_value
                association.set_inverse_instance(m)
              end
              associated[key] = model if associated

              if reflection.collection?
                association.target.push(model)
              else
                association.target = model
              end

              model.readonly! if child.part.readonly?
              model.strict_loading! if child.part.strict_loading?
            end

            construct(model, child, row, strict_loading_value)
          end
        end
    end
  end
end
