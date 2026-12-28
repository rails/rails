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
        if predicates.size == 1
          inverted_predicates = [ invert_predicate(predicates.first) ]
        else
          inverted_predicates = [ Arel::Nodes::Not.new(ast) ]
        end

        WhereClause.new(inverted_predicates)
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

      def references_other_tables?(table)
        predicates.any? { |node| predicate_references_other_table?(node, table) }
      end

      # Whether every predicate only compares columns of `table` with values. Unlike
      # `references_other_tables?`, it looks at both sides of a comparison.
      def compares_only_values?(table)
        predicates.all? { |node| compares_only_values_of?(node, table) }
      end

      # Splits into the predicates only on `table` and the others, such as the
      # ones on other tables or SQL strings.
      def partition_by_table(table)
        return [self, WhereClause.empty] unless references_other_tables?(table)

        others, own = predicates.partition { |node| predicate_references_other_table?(node, table) }
        [WhereClause.new(own), WhereClause.new(others)]
      end

      def extract_attributes
        attrs = []
        each_attributes { |attr, _| attrs << attr }
        attrs
      end

      protected
        attr_reader :predicates

      private
        def predicate_references_other_table?(node, table)
          !node.eql?("") && !Arel.fetch_attribute(node) { |attr| attr.relation.name == table.name }
        end

        def compares_only_values_of?(node, table)
          case node
          when Arel::Nodes::And, Arel::Nodes::Or
            node.children.all? { |child| compares_only_values_of?(child, table) }
          when Arel::Nodes::Grouping, Arel::Nodes::Not
            compares_only_values_of?(node.expr, table)
          when Arel::Nodes::HomogeneousIn
            node.attribute.relation == table
          when Arel::Nodes::Binary
            node.left.is_a?(Arel::Attributes::Attribute) && node.left.relation == table && plain_value?(node.right)
          else
            node.eql?("")
          end
        end

        def plain_value?(node)
          case node
          when nil, ActiveModel::Attribute, Arel::Nodes::Casted, Arel::Nodes::Quoted, Arel::Nodes::BindParam
            true
          when Array
            node.all? { |value| plain_value?(value) }
          when Arel::Nodes::And # The two ends of a BETWEEN.
            plain_value?(node.children)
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
          !node.is_a?(String) && node.equality?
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
