# frozen_string_literal: true

module ActiveRecord
  class Relation
    # Describes a statement by everything its SQL depends on, other than the
    # values it binds. The statements of two shapes with the same #key only
    # differ in their #binds, so a connection can reuse the SQL of the first (see
    # ConnectionAdapters::DatabaseStatements#compile_once).
    #
    # Only simple statements have a shape: the methods that add a part to it
    # return a falsy value for anything they don't know.
    #
    # In the key, each part starts with a character for its kind, and each text
    # with its size, so that no text can make two different shapes equal.
    class StatementShape # :nodoc:
      # In bytes. Longer SQL and lists would take too much room to remember.
      TEXT_LIMIT = 200
      LIST_LIMIT = 50
      private_constant :TEXT_LIMIT, :LIST_LIMIT

      COMPARISONS = {
        Arel::Nodes::Equality => "=",
        Arel::Nodes::NotEqual => "!",
        Arel::Nodes::GreaterThan => ">",
        Arel::Nodes::GreaterThanOrEqual => "g",
        Arel::Nodes::LessThan => "<",
        Arel::Nodes::LessThanOrEqual => "l",
        Arel::Nodes::Between => "b",
        Arel::Nodes::HomogeneousIn => "i",
      }.compare_by_identity.freeze
      private_constant :COMPARISONS

      AGGREGATES = {
        Arel::Nodes::Count => "C",
        Arel::Nodes::Sum => "S",
        Arel::Nodes::Avg => "A",
        Arel::Nodes::Min => "m",
        Arel::Nodes::Max => "M",
      }.compare_by_identity.freeze
      private_constant :AGGREGATES

      JOIN_NODES = {
        Arel::Nodes::InnerJoin => "I",
        Arel::Nodes::OuterJoin => "O",
        Arel::Nodes::LeadingJoin => "L",
      }.compare_by_identity.freeze
      private_constant :JOIN_NODES

      # The associations whose join can only depend on their two models.
      JOINABLE_REFLECTIONS = [
        Reflection::BelongsToReflection, Reflection::HasOneReflection,
        Reflection::HasManyReflection, Reflection::ThroughReflection
      ].freeze
      private_constant :JOINABLE_REFLECTIONS

      attr_reader :key, :binds

      def initialize(connection, table)
        @connection = connection
        @table = table
        @key = +""
        @binds = []
      end

      # Adds the SELECT of a relation of +model+ with these +values+.
      def add_select(model, values)
        # A value that isn't listed here can change the SQL.
        values.each_key do |name|
          case name
          when :select, :distinct, :joins, :left_outer_joins, :references, :where, :order, :fallback_order, :limit, :offset
          when :includes, :preload, :eager_load, :readonly, :strict_loading, :create_with, :skip_query_cache, :reordering, :reverse_order
            # These don't show in the SQL.
          else
            return false
          end
        end

        # A model gets another schema context when its columns change.
        @key << "s" << model.schema_context.object_id.to_s
        add_own_table &&
          add_columns(model, values[:select], values[:distinct]) &&
          add_joins(model, values[:joins], values[:left_outer_joins], values[:references]) &&
          add_where(values[:where]) &&
          add_orders(values[:order].presence || values[:fallback_order]) &&
          add_limit_and_offset(values[:limit], values[:offset])
      end

      # Adds an UPDATE that sets +assignments+, pairs of a column and its value.
      def add_update(assignments, where_clause)
        @key << "u"
        add_own_table &&
          assignments.all? { |column, value| add_column(column) && (add_bind(value) || add_increment(value)) } &&
          @key << "w" && add_where(where_clause)
      end

      def add_delete(where_clause)
        @key << "d"
        add_own_table && add_where(where_clause)
      end

      private
        def add_text(kind, text)
          (size = text.bytesize) <= TEXT_LIMIT && (text.ascii_only? || text.encoding == Encoding::UTF_8) &&
            @key << kind << size << text
        end

        def add_bind(bind)
          bind.instance_of?(QueryAttribute) && @binds << bind
        end

        def add_own_table
          @table.table_alias.nil? && add_text("T", @table.name)
        end

        # Adds the table of a column, unless it's the one of the statement.
        def add_table(table)
          table.equal?(@table) || table == @table ||
            table.instance_of?(Arel::Table) && table.table_alias.nil? && add_text("T", table.name)
        end

        def add_column(column)
          column.instance_of?(Arel::Attributes::Attribute) && add_table(column.relation) &&
            (name = column.name).instance_of?(String) && add_text(".", name)
        end

        def add_expression(expression)
          if expression.instance_of?(Arel::Nodes::SqlLiteral)
            kind = expression.preparable ? (expression.retryable ? "p" : "q") : (expression.retryable ? "r" : "n")
            add_text(kind, expression)
          else
            add_column(expression)
          end
        end

        def add_columns(model, columns, distinct)
          @key << "d" if distinct

          if columns && !columns.empty?
            columns.all? do |column|
              if column.instance_of?(Symbol) || column.instance_of?(String)
                add_column_name(model, column)
              elsif aggregate = AGGREGATES[column.class]
                @key << aggregate
                @key << "d" if column.distinct
                column.expressions.size == 1 && add_expression(column.expressions.first)
              else
                add_expression(column)
              end
            end
          else
            @key << (model.enumerate_columns_in_select_statements ? "e" : "*")
          end
        end

        # The model of a column that is named with its table is looked up in the
        # associations.
        def add_column_name(model, column)
          name = column.to_s
          name = model.attribute_aliases[name] || name
          !name.match?(/\A[\w.]+\.\w+\z/) && add_text(column.instance_of?(Symbol) ? ":" : "\"", name)
        end

        # COALESCE(column, 0) + value, as Relation#_increment_attribute builds.
        def add_increment(node)
          kind = node.class
          return unless (kind == Arel::Nodes::Addition || kind == Arel::Nodes::Subtraction) &&
            (coalesce = node.left).instance_of?(Arel::Nodes::NamedFunction) && coalesce.name == "COALESCE" && !coalesce.distinct

          column, zero, *rest = coalesce.expressions
          @key << (kind == Arel::Nodes::Addition ? "+" : "-")
          zero.equal?(0) && rest.empty? && add_column(column) && add_bind(node.right)
        end

        def add_where(where_clause)
          where_clause.nil? || where_clause.predicates.all? { |node| add_predicate(node) }
        end

        def add_predicate(node)
          if comparison = COMPARISONS[node.class]
            @key << comparison
            add_column(node.left) && add_comparison(node)
          elsif node.instance_of?(Arel::Nodes::BoundSqlLiteral)
            add_bound_sql(node)
          elsif node.instance_of?(Arel::Nodes::Grouping)
            @key << "("
            add_predicate(node.expr) && @key << ")"
          elsif node.instance_of?(Arel::Nodes::And)
            @key << "&"
            node.children.all? { |child| add_predicate(child) } && @key << ";"
          end
        end

        def add_comparison(node)
          if node.instance_of?(Arel::Nodes::HomogeneousIn)
            add_list(node)
          elsif node.instance_of?(Arel::Nodes::Between)
            range = node.right
            range.instance_of?(Arel::Nodes::And) && range.children.all? { |bind| add_bind(bind) }
          elsif (bind = node.right).instance_of?(QueryAttribute) && !bind.unboundable?
            if (node.instance_of?(Arel::Nodes::Equality) || node.instance_of?(Arel::Nodes::NotEqual)) && bind.nil?
              @key << "N"
            else
              @binds << bind
            end
          end
        end

        def add_list(node)
          return if node.values.size > LIST_LIMIT

          values = node.casted_values
          return if values.empty?

          @key << (node.type == :in ? "+" : "-") << values.size
          # They are only wrapped to be bound. To quote them they are fine as they are.
          values.map!(&node.proc_for_binds) if @connection.prepared_statements
          @binds.concat(values)
        end

        def add_bound_sql(node)
          return unless values = node.positional_binds
          return if values.any? { |value| value.is_a?(Array) || Arel.arel_node?(value) }

          values.each { |value| @binds << @connection.cast_bound_value(value) }
          add_text("?", node.sql_with_placeholders)
        end

        def add_orders(orders)
          return true if orders.nil?

          @key << "o"
          orders.all? do |order|
            if order.instance_of?(Arel::Nodes::Ascending)
              @key << "a"
              add_expression(order.expr)
            elsif order.instance_of?(Arel::Nodes::Descending)
              @key << "z"
              add_expression(order.expr)
            elsif order.present?
              order.instance_of?(String) ? add_text("n", order) : add_expression(order)
            end
          end
        end

        def add_limit_and_offset(limit, offset)
          if limit
            @key << "L"
            @binds << ActiveModel::Attribute.with_cast_value("LIMIT", limit, Type.default_value)
          end
          if offset
            @key << "O"
            @binds << ActiveModel::Attribute.with_cast_value("OFFSET", offset.to_i, Type.default_value)
          end
          true
        end

        def add_joins(model, joins, left_outer_joins, references)
          return true unless joins || left_outer_joins

          @key << "j"
          return unless joins.nil? || joins.all? do |join|
            JOIN_NODES.key?(join.class) ? add_join_node(join) : add_association_joins(model, join)
          end

          @key << "l"
          return unless left_outer_joins.nil? || add_association_joins(model, left_outer_joins)

          # A joined table is given the name it's referred to by.
          references.nil? || references.all? { |name| !name.is_a?(Arel::Nodes::SqlLiteral) || add_text("R", name) }
        end

        def add_join_node(join)
          @key << JOIN_NODES[join.class]
          return unless (on = join.right).instance_of?(Arel::Nodes::On) && add_table(join.left)

          condition = on.expr
          (condition.instance_of?(Arel::Nodes::And) ? condition.children : [condition]).all? do |equality|
            equality.instance_of?(Arel::Nodes::Equality) && @key << "=" && add_column(equality.left) && add_column(equality.right)
          end
        end

        # Takes the same names as #joins: a Symbol, or Arrays and Hashes of them.
        def add_association_joins(model, names)
          case names
          when Symbol
            add_association_join(model, names)
          when Array
            names.all? { |name| add_association_joins(model, name) }
          when Hash
            names.all? do |name, nested|
              name.instance_of?(Symbol) && (reflection = add_association_join(model, name)) &&
                @key << "{" && add_association_joins(reflection.klass, nested) && @key << "}"
            end
          end
        end

        # The join of an association only depends on the keys of the models it
        # goes through, unless one of them adds conditions.
        def add_association_join(model, name)
          return unless (reflection = model._reflect_on_association(name)) && !reflection.deprecated?

          reflection.check_validity!
          return if reflection.through_reflection? && !reflection.deprecated_nested_reflections.empty?

          @key << "J" << reflection.object_id.to_s
          reflection if reflection.chain.all? { |link| add_joined_model(link) }
        end

        def add_joined_model(reflection)
          return unless JOINABLE_REFLECTIONS.include?(reflection.class) &&
            !reflection.polymorphic? && reflection.type.nil? && reflection.scopes.empty?

          klass = reflection.klass
          return if klass.has_default_scope? || klass.finder_needs_type_condition?
          return unless [:scope_for_association, :default_scoped].all? { |name| klass.method(name).owner == Scoping::Named::ClassMethods }

          @key << "c" << klass.schema_context.object_id.to_s
          add_text("T", klass.table_name)
        end
    end
  end
end
