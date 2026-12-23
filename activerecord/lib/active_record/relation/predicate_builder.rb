# frozen_string_literal: true

module ActiveRecord
  class PredicateBuilder # :nodoc:
    NO_MATCH = Arel.sql("1=0", retryable: true).freeze

    LITERAL_CLASSES = [
      String, Symbol, Integer, Float, BigDecimal, TrueClass, FalseClass, NilClass, Date, DateTime, Time
    ].index_with(true).compare_by_identity.freeze
    DEFAULT_HANDLED_CLASSES = [Set, Array, Relation, Range, BasicObject].freeze
    private_constant :LITERAL_CLASSES, :DEFAULT_HANDLED_CLASSES

    require "active_record/relation/predicate_builder/comparison"
    require "active_record/relation/predicate_builder/array_handler"
    require "active_record/relation/predicate_builder/basic_object_handler"
    require "active_record/relation/predicate_builder/range_handler"
    require "active_record/relation/predicate_builder/relation_handler"
    require "active_record/relation/predicate_builder/association_query_value"
    require "active_record/relation/predicate_builder/polymorphic_array_value"

    def initialize(table)
      @table = table
      @handlers = []

      register_handlers
      @default_handlers_size = @handlers.size if @handlers.map(&:first) == DEFAULT_HANDLED_CLASSES

      ActiveSupport::Ractors.make_shareable(self)
    end

    def build_from_hash(attributes, &block)
      expand_from_hash(convert_dot_notation_to_hash(attributes), &block)
    end

    # Normalizes "topics.title" => "Rails" into "topics" => { "title" => "Rails" },
    # returning attributes itself when there is nothing to normalize.
    def convert_dot_notation_to_hash(attributes)
      return attributes unless attributes.any? { |key, value| value.is_a?(Hash) || (key.is_a?(String) && key.include?(".")) }

      attributes.each_with_object({}) do |(key, value), converted|
        if value.is_a?(Hash)
          if (existing = converted[key])
            existing.merge!(value)
          else
            converted[key] = value.dup
          end
        elsif (idx = key.rindex("."))
          table_name, column_name = key[0, idx], key[idx + 1, key.length]

          if (existing = converted[table_name])
            existing[column_name] = value
          else
            converted[table_name] = { column_name => value }
          end
        else
          converted[key] = value
        end
      end
    end

    # Returns the tables referenced by normalized attributes, or nil for none.
    # Tuple keys are normalized only when expanded, so parse their dot notation here.
    def self.references(attributes)
      references = nil

      attributes.each do |key, value|
        if value.is_a?(Hash)
          (references ||= []) << Arel.sql(key, retryable: true)
        elsif key.is_a?(Array)
          key.each do |column|
            if (idx = column.rindex("."))
              (references ||= []) << Arel.sql(column[0, idx], retryable: true)
            end
          end
        end
      end

      references
    end

    # Define how a class is converted to Arel nodes when passed to `where`.
    # The handler can be any object that responds to `call`, and will be used
    # for any value that `===` the class given. For example:
    #
    # ```
    # MyCustomDateRange = Struct.new(:start, :end)
    # handler = proc do |column, range|
    #   Arel::Nodes::Between.new(column,
    #     Arel::Nodes::And.new([range.start, range.end])
    #   )
    # end
    # ActiveRecord::PredicateBuilder.new("users").register_handler(MyCustomDateRange, handler)
    # ```
    #
    # The column exposes its effective type through `type_caster`. Call
    # `fetch_attribute { |attribute| ... }` to access the underlying
    # logical Arel attribute when a type supplies a comparison expression. The
    # handler is responsible for constructing its right-hand side.
    def register_handler(klass, handler)
      @handlers.unshift([klass, handler])
    end

    def [](attr_name, value, operator = nil)
      build(table.arel_table[attr_name], value, operator)
    end

    def build(attribute, value, operator = nil)
      value = value.id if value.respond_to?(:id)
      type = attribute.type_caster
      attribute = predicate_attribute(attribute, type)

      if operator ||= type.force_equality?(value) && :eq
        attribute.public_send(operator, predicate_value(attribute, value, type))
      elsif @handlers.size == @default_handlers_size && LITERAL_CLASSES[value.class]
        # What BasicObjectHandler does. No other default handler takes these.
        attribute.eq(build_bind_attribute(attribute, value, type))
      elsif (handler = handler_for(value)).instance_of?(BasicObjectHandler)
        # As BasicObjectHandler#call, without looking up the type again.
        attribute.eq(predicate_value(attribute, value, type))
      else
        handler.call(attribute, value)
      end
    end

    def predicate_attribute(attribute, type = attribute.type_caster)
      if !attribute.is_a?(ComparisonAttribute) && Type::QueryPredicates.type?(type)
        ComparisonAttribute.new(attribute, type)
      else
        attribute
      end
    end

    def predicate_value(attribute, value, type = nil)
      if Arel.arel_node?(value)
        attribute.is_a?(ComparisonAttribute) ? attribute.comparison_expression(value) : value
      else
        build_bind_attribute(attribute, value, type)
      end
    end

    def build_bind_attribute(attribute, value, type = nil)
      bind = Relation::QueryAttribute.new(attribute.name, value, type || attribute.type_caster)
      attribute.is_a?(ComparisonAttribute) ? ComparisonValue.new(bind) : bind
    end

    def resolve_arel_attribute(table_name, column_name, &block)
      table.associated_table(table_name, &block).arel_table[column_name]
    end

    def with(table)
      other = dup
      other.table = table
      other
    end

    def expand_from_hash(attributes, &block)
      return [NO_MATCH] if attributes.empty?

      attributes.flat_map do |key, value|
        if key.is_a?(Array) && key.size == 1
          key = key.first
          value = value.flatten
        end

        if key.is_a?(Array)
          queries = Array(value).map do |ids_set|
            ids_set = ids_set.id if ids_set.respond_to?(:id)
            raise ArgumentError, "Expected corresponding value for #{key} to be an Array" unless ids_set.is_a?(Array)
            build_from_hash(key.zip(ids_set).to_h, &block)
          end
          grouping_queries(queries)
        elsif value.is_a?(Hash) && !table.has_column?(key)
          value = value.transform_keys { |k| k.is_a?(Array) ? k.map(&:to_s) : k.to_s }
          table.associated_table(key, &block)
            .predicate_builder.expand_from_hash(value, &block)
        elsif (associated_reflection = table.associated_with(key))
          # Find the foreign key when using queries such as:
          # Post.where(author: author)
          #
          # For polymorphic relationships, find the foreign key and type:
          # PriceEstimate.where(estimate_of: treasure)

          if associated_reflection.polymorphic?
            value = [value] unless value.is_a?(Array)
            query_value = PolymorphicArrayValue.new(associated_reflection, value, table.model)
          elsif associated_reflection.through_reflection?
            associated_table = table.associated_table(key)

            next associated_table.predicate_builder.expand_from_hash(
              associated_table.primary_key => value
            )
          end

          query_value ||= AssociationQueryValue.new(associated_reflection, value, table.model)
          queries = query_value.queries.map! do |query|
            # If the query produced is identical to attributes don't go any deeper.
            # Prevents stack level too deep errors when association and foreign_key are identical.
            query == attributes ? self[key, value] : expand_from_hash(query)
          end

          grouping_queries(queries)
        elsif table.aggregated_with?(key)
          mapping = table.reflect_on_aggregation(key).mapping
          values = value.nil? ? [nil] : Array.wrap(value)
          if mapping.length == 1 || values.empty?
            column_name, aggr_attr = mapping.first
            values = values.map do |object|
              if object.is_a?(Range)
                range_begin = aggregate_attribute_value(object.begin, aggr_attr)
                range_end = aggregate_attribute_value(object.end, aggr_attr)

                Range.new(range_begin, range_end, object.exclude_end?)
              else
                aggregate_attribute_value(object, aggr_attr)
              end
            end

            self[column_name, values]
          else
            queries = values.map do |object|
              mapping.map do |field_attr, aggregate_attr|
                self[field_attr, object.try!(aggregate_attr)]
              end
            end

            grouping_queries(queries)
          end
        else
          self[key, value]
        end
      end
    end

    protected
      attr_writer :table

      def register_handlers
        register_handler(BasicObject, BasicObjectHandler.new(self))
        register_handler(Range, RangeHandler.new(self))
        register_handler(Relation, RelationHandler.new)
        register_handler(Array, ArrayHandler.new(self))
        register_handler(Set, ArrayHandler.new(self))
      end

    private
      attr_reader :table

      def grouping_queries(queries)
        if queries.one?
          queries.first
        else
          queries.map! { |query|
            if query.one?
              query.first
            else
              Arel::Nodes::And.new(query)
            end
          }
          queries = Arel::Nodes::Or.new(queries)
          Arel::Nodes::Grouping.new(queries)
        end
      end

      def handler_for(object)
        # Every condition looks up its handler, and a loop is faster than #detect.
        index = 0
        index += 1 until @handlers[index][0] === object
        @handlers[index][1]
      end

      def aggregate_attribute_value(object, attribute)
        object.respond_to?(attribute) ? object.public_send(attribute) : object
      end
  end
end
