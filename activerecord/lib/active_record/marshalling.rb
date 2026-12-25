# frozen_string_literal: true

module ActiveRecord
  module Marshalling
    @format_version = 7.1

    class << self
      attr_reader :format_version

      def format_version=(version)
        case version
        when 7.1
          Methods.alias_method(:marshal_dump, :_marshal_dump_7_1)
        else
          raise ArgumentError, "Unknown marshalling format: #{version.inspect}"
        end
        @format_version = version
      end
    end

    module Methods
      def _attributes_for_dump # :nodoc:
        if method(:attributes_for_database).owner == AttributeMethods::BeforeTypeCast
          @attributes.initialized_values_for_database
        else
          attributes_for_database.reject { |name, value| value.nil? && !@attributes[name].initialized? }
        end
      end

      def _marshal_dump_7_1
        payload = [_attributes_for_dump, new_record?]

        cached_associations = self.class.reflect_on_all_associations.select do |reflection|
          if association_cached?(reflection.name)
            association = association(reflection.name)
            association.loaded? || association.target.present?
          end
        end

        unless cached_associations.empty?
          payload << cached_associations.map do |reflection|
            [reflection.name, association(reflection.name).target]
          end
        end

        payload
      end
      alias_method :marshal_dump, :_marshal_dump_7_1

      #: (Array[untyped]) -> void
      def marshal_load(state)
        attributes_from_database, new_record, associations = state

        builder = self.class.attributes_builder
        attributes = builder.build_from_indexed_row(builder.row_from_hash(attributes_from_database))
        init_with_attributes(attributes, new_record)

        if associations
          associations.each do |name, target|
            association(name).target = target
          rescue ActiveRecord::AssociationNotFoundError
            # the association no longer exist, we can just skip it.
          end
        end
      end
    end
  end
end
