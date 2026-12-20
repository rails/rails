# frozen_string_literal: true

module Arel # :nodoc: all
  module Nodes
    class HomogeneousIn < Node
      attr_reader :attribute, :values, :type, :match_nulls

      def initialize(values, attribute, type, match_nulls: false)
        @values = values
        @attribute = attribute
        @type = type
        @match_nulls = match_nulls
      end

      def hash
        ivars.hash
      end

      def eql?(other)
        super || (self.class == other.class && self.ivars == other.ivars)
      end
      alias :== :eql?

      def equality?
        type == :in && !(match_nulls && values.include?(nil))
      end

      def invert
        Arel::Nodes::HomogeneousIn.new(values, attribute, type == :in ? :notin : :in, match_nulls: match_nulls)
      end

      def left
        attribute
      end

      def right
        attribute.quoted_array(values)
      end

      def casted_values
        type = attribute.type_caster

        values.each_with_object([]) do |raw_value, casted_values|
          casted_values << type.serialize(raw_value) if type.serializable?(raw_value)
        end
      end

      def proc_for_binds
        -> value { ActiveModel::Attribute.with_cast_value(attribute.name, value, ActiveModel::Type.default_value) }
      end

      def binds(casted_values)
        binds = casted_values.map(&proc_for_binds)
        binds.map! { |bind| attribute.comparison_expression(bind) } if attribute.respond_to?(:comparison_expression)
        binds
      end

      def fetch_attribute(&block)
        attribute.fetch_attribute(&block)
      end

      protected
        def ivars
          [@attribute, @values, @type, @match_nulls]
        end
    end
  end
end
