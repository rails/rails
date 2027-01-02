# frozen_string_literal: true

require "active_support/core_ext/array/extract"

module ActiveRecord
  class Relation
    class WhereClause # :nodoc:
      delegate :any?, :empty?, to: :predicates

      def initialize(predicates)
        @predicates = predicates
      end

      def +(other)
        return other if empty?
        return self if other.empty?

        WhereClause.new(predicates + other.predicates)
      end

      def -(other)
        WhereClause.new(predicates - other.predicates)
      end

      def |(other)
        WhereClause.new(predicates | other.predicates)
      end

      def merge(other)
        return EMPTY if EMPTY.equal?(self) && EMPTY.equal?(other)

        predicates = empty? ? self.predicates : except_predicates(other.extract_attributes)

        WhereClause.new(predicates | other.predicates)
      end

      def except(*columns)
        WhereClause.new(except_predicates(columns))
      end

      def or(other)
        left = self - other
        common = self - left
        right = other - common

        if left.empty? || right.empty?
          common
        else
          left = left.ast
          left = left.expr if left.is_a?(Arel::Nodes::Grouping)

          right = right.ast
          right = right.expr if right.is_a?(Arel::Nodes::Grouping)

          common.predicates << left.or(right)
          common
        end
      end

      def to_h(table_name = nil, equality_only: false)
        equalities(predicates, equality_only).each_with_object({}) do |node, hash|
          next if table_name&.!= node.left.try(:relation)&.name
          name = node.left.name.to_s
          value = extract_node_value(node.right)
          hash[name] = value
        end
      end

      def ast
        if predicates.size == 1 && (node = predicates.first) && !node.eql?("")
          wrap_sql_literal(node)
        else
          nodes = predicates_with_wrapped_sql_literals
          nodes.one? ? nodes.first : Arel::Nodes::And.new(nodes)
        end
      end

      def ==(other)
        other.is_a?(WhereClause) &&
          predicates == other.predicates
      end
      alias :eql? :==

      def hash
        [self.class, predicates].hash
      end

      def invert
        if predicates.empty?
          WhereClause.empty
        elsif predicates.size == 1
          WhereClause.new([ invert_predicate(predicates.first) ])
        else
          WhereClause.new([ Arel::Nodes::Not.new(ast) ])
        end
      end

      def self.empty
        EMPTY
      end

      def contradiction?
        predicates.any? do |x|
          x = x.expr while x.is_a?(Arel::Nodes::Grouping)
          case x
          when Arel::Nodes::In
            Array === x.right && x.right.empty?
          when Arel::Nodes::Equality
            x.right.respond_to?(:unboundable?) && x.right.unboundable?
          when Arel::Nodes::Or
            x.children.empty?
          end
        end
      end

      # `outer_tables` are the tables that the query has without the joins of the
      # scope, so comparing a column with one of theirs needs none of those joins.
      def references_other_tables?(table, outer_tables = nil)
        predicates.any? { |node| predicate_references_other_table?(node, table, outer_tables) }
      end

      # False if in doubt, such as for a subquery or an SQL string.
      def references_only?(table)
        predicates.all? { |node| predicate_references_only?(node, table) }
      end

      # The conditions for which `references_only?` is true, also out of an `AND`
      # with others.
      def only_on(table)
        WhereClause.new(conjuncts(predicates).select { |node| predicate_references_only?(node, table) })
      end

      # The conditions that read other tables and nothing of this one. Left out if
      # in doubt, as for `references_only?`.
      def only_on_others(table)
        WhereClause.new(predicates.select { |node| predicate_references_only_others?(node, table) })
      end

      # A subquery is not looked into, so it counts as one that may.
      def may_reference_tables?(names)
        predicates.any? do |node|
          operands(node).any? do |operand|
            case operand
            when Arel::Attributes::Attribute
              names.include?(operand.relation.name)
            when String
              names.any? { |name| WhereClause.names_table?(operand, name) }
            else
              !plain_value?(operand)
            end
          end
        end
      end

      def self.names_table?(sql, name)
        /(?<!\w)#{Regexp.escape(name.split(".").last)}\W?\s*\./i.match?(sql)
      end

      # Splits into the predicates only on `table` and the others, such as the
      # ones on other tables or SQL strings.
      def partition_by_table(table, outer_tables = nil)
        return [self, WhereClause.empty] unless references_other_tables?(table, outer_tables)

        others, own = predicates.partition { |node| predicate_references_other_table?(node, table, outer_tables) }
        [WhereClause.new(own), WhereClause.new(others)]
      end

      # Whether an SQL string names one of the columns without a table. False if in
      # doubt, as for SQL that has a query of its own.
      def names_bare_columns?(columns)
        pattern = nil
        predicates.any? do |node|
          operands(node).any? do |operand|
            next unless operand.is_a?(String) && !operand.match?(/\bselect\b/i)

            pattern ||= /(?<![\w.:"`])(["`]?)(?:#{Regexp.union(columns).source})\1(?![\w"`]|\s*[.(])/i
            pattern.match?(operand.gsub(/'(?:[^']|'')*'/, "''"))
          end
        end
      end

      # Splits into the predicates on the tables in `names` and the ones on those in
      # `other_names`. Returns nil if one may be on both, or on neither.
      def split_by_tables(names, other_names)
        parts = predicates.partition do |node|
          clause = WhereClause.new([node])
          on_names = clause.may_reference_tables?(names)
          return if on_names == clause.may_reference_tables?(other_names)
          on_names
        end
        parts.map { |nodes| WhereClause.new(nodes) }
      end

      # Reads the columns of the tables named by the keys from the values instead.
      # An SQL string or a subquery is left as it is.
      def replace_tables(tables)
        tables = tables.reject { |name, table| table.name == name }
        return self if tables.empty?

        WhereClause.new(replace_tables_in(predicates, tables))
      end

      # The same for the nodes of another clause, such as the order.
      def self.replace_tables(nodes, tables)
        EMPTY.send(:replace_tables_in, nodes, tables)
      end

      def extract_attributes
        attrs = []
        each_attributes { |attr, _| attrs << attr }
        attrs
      end

      protected
        attr_reader :predicates

      private
        def conjuncts(nodes)
          nodes.flat_map { |node| node.is_a?(Arel::Nodes::And) ? conjuncts(node.children) : [node] }
        end

        def predicate_references_only?(node, table)
          node.eql?("") || operands(node).all? do |operand|
            operand.is_a?(Arel::Attributes::Attribute) ? operand.relation == table : plain_value?(operand)
          end
        end

        def predicate_references_only_others?(node, table)
          attributes, others = operands(node).partition { |operand| operand.is_a?(Arel::Attributes::Attribute) }
          attributes.any? && attributes.none? { |attribute| attribute.relation == table } &&
            others.all? { |operand| plain_value?(operand) }
        end

        def predicate_references_other_table?(node, table, outer_tables)
          return false if node.eql?("")
          return true unless Arel.fetch_attribute(node) { |attr| attr.relation.name == table.name }
          return false unless outer_tables

          # `fetch_attribute` yields only one side of a comparison, so look at both.
          names = [table, *outer_tables].map(&:name)
          operands(node).any? do |operand|
            operand.is_a?(Arel::Attributes::Attribute) && names.exclude?(operand.relation.name)
          end
        end

        # The columns and values that a predicate is made of, and the nodes that
        # are not looked into, such as a subquery, which has its own tables.
        def operands(node)
          return [node] if plain_value?(node)

          case node
          when Arel::Nodes::HomogeneousIn
            [node.attribute]
          when Arel::Nodes::Binary
            operands(node.left) + operands(node.right)
          when Arel::Nodes::Nary
            operands(node.children)
          when Arel::Nodes::Unary
            operands(node.expr)
          when Arel::Nodes::Function
            operands(node.expressions)
          when Array
            node.flat_map { |child| operands(child) }
          when Arel::Nodes::BoundSqlLiteral
            binds = [*node.positional_binds, *node.named_binds&.values].flatten
            [node.sql_with_placeholders, *binds.select { |bind| Arel.arel_node?(bind) || bind.is_a?(Relation) }]
          else
            [node]
          end
        end

        def replace_tables_in(node, tables)
          return node if plain_value?(node)

          case node
          when PredicateBuilder::ComparisonAttribute
            node.class.new(replace_tables_in(node.attribute, tables), node.type_caster)
          when Arel::Attributes::Attribute
            table = tables[node.relation.name]
            table ? table[node.name] : node
          when Arel::Nodes::HomogeneousIn
            node.class.new(node.values, replace_tables_in(node.attribute, tables), node.type)
          when Arel::Nodes::Binary
            node.dup.tap do |copy|
              copy.left = replace_tables_in(node.left, tables)
              copy.right = replace_tables_in(node.right, tables)
            end
          when Arel::Nodes::Nary
            node.class.new(replace_tables_in(node.children, tables))
          when Arel::Nodes::Unary
            node.dup.tap { |copy| copy.expr = replace_tables_in(node.expr, tables) }
          when Arel::Nodes::Function
            node.dup.tap { |copy| copy.expressions = replace_tables_in(node.expressions, tables) }
          when Array
            node.map { |child| replace_tables_in(child, tables) }
          else
            node
          end
        end

        def plain_value?(node)
          case node
          when nil, ActiveModel::Attribute, Arel::Nodes::Casted, Arel::Nodes::Quoted, Arel::Nodes::BindParam
            true
          end
        end

        def each_attributes
          predicates.each do |node|
            attr = extract_attribute(node) || begin
              node.left if equality_node?(node) && node.left.is_a?(Arel::Predications)
            end

            yield attr, node if attr
          end
        end

        def extract_attribute(node)
          attr_node = nil

          valid_attrs = Arel.fetch_attribute(node) do |attr|
            !attr_node || attr_node == attr # all attr nodes should be the same
          ensure
            attr_node = attr
          end
          return unless valid_attrs # all nested nodes should yield an attribute

          attr_node
        end

        def equalities(predicates, equality_only)
          equalities = []

          predicates.each do |node|
            if equality_only ? Arel::Nodes::Equality === node : equality_node?(node)
              equalities << node
            elsif node.is_a?(Arel::Nodes::And)
              equalities.concat equalities(node.children, equality_only)
            end
          end

          equalities
        end

        def equality_node?(node)
          !node.is_a?(String) && node.respond_to?(:equality?) && node.equality?
        end

        def invert_predicate(node)
          case node
          when NilClass
            raise ArgumentError, "Invalid argument for .where.not(), got nil."
          when String
            Arel::Nodes::Not.new(Arel::Nodes::SqlLiteral.new(node))
          else
            node.invert
          end
        end

        def except_predicates(columns)
          return predicates if columns.empty? || predicates.empty?

          attrs = columns.extract! { |node| node.is_a?(Arel::Attribute) }
          non_attrs = columns.extract! { |node| node.is_a?(Arel::Predications) } unless columns.empty?

          predicates.reject do |node|
            if non_attrs && !non_attrs.empty? && equality_node?(node) && node.left.is_a?(Arel::Predications)
              non_attrs.include?(node.left)
            end || Arel.fetch_attribute(node) do |attr|
              attrs.include?(attr) || columns.include?(attr.name.to_s)
            end
          end
        end

        def predicates_with_wrapped_sql_literals
          nodes = []
          predicates.each do |node|
            next if node.eql?("")

            nodes << wrap_sql_literal(node)
          end
          nodes
        end

        def wrap_sql_literal(node)
          case node
          when Arel::Nodes::SqlLiteral, Arel::Nodes::BoundSqlLiteral, ::String
            Arel::Nodes::Grouping.new(node)
          else node
          end
        end

        EMPTY = new([].freeze).freeze

        def extract_node_value(node)
          if node.respond_to?(:value_before_type_cast)
            node.value_before_type_cast
          elsif Array === node
            node.map { |v| extract_node_value(v) }
          end
        end
    end
  end
end
