# frozen_string_literal: true

module ActiveRecord
  module Associations
    # An association joined under a table alias given with the `_as` key, as in
    # `joins(manager: { _as: :boss })`. JoinDependency keys the association by
    # it instead of by its name, so that the same association joined under two
    # aliases makes two joins.
    class AliasedJoin < Data.define(:name, :alias_name) # :nodoc:
      FORMAT = /\A[a-z_][a-z0-9_]*\z/

      class << self
        def key?(key)
          key == :_as || key == "_as"
        end

        # Whether an alias is given in what is nested under an association.
        def declared?(associations)
          case associations
          when Hash
            associations.key?(:_as) || associations.key?("_as")
          when Array
            associations.any? { |association| association.is_a?(Hash) && declared?(association) }
          else
            false
          end
        end

        # Splits what is nested under the association `name`, in which an
        # alias is given, into the key to build the association by and the
        # associations to build under it.
        #
        # The nested associations are never modified, because a relation
        # builds its joins from the same values more than once.
        def split(name, associations)
          if associations.is_a?(Hash)
            if associations.key?(:_as) && associations.key?("_as")
              raise ArgumentError, "`_as` is given more than once for the association '#{association_name(name)}'."
            end

            alias_name = associations.fetch(:_as) { associations["_as"] }
            [new(name, alias_name), associations.except(:_as, "_as")]
          else
            key = nil
            nested = associations.map do |association|
              next association unless association.is_a?(Hash) && declared?(association)

              if key
                raise ArgumentError, "`_as` is given more than once for the association '#{association_name(name)}'."
              end

              key, association = split(name, association)
              association
            end

            [key, nested]
          end
        end

        # An association is named by a Symbol or a String, or given as its
        # reflection.
        def association_name(name)
          name.is_a?(Reflection::AbstractReflection) ? name.name : name
        end
      end

      def initialize(name:, alias_name:)
        unless (alias_name.is_a?(Symbol) || alias_name.is_a?(String)) && FORMAT.match?(alias_name)
          raise ArgumentError,
            "Invalid table alias #{alias_name.inspect} for the association '#{self.class.association_name(name)}'. " \
            "An alias given with `_as` must be a Symbol or a String of lowercase letters, " \
            "digits and underscores that does not start with a digit."
        end

        name = name.to_sym if name.is_a?(String)
        super(name: name, alias_name: alias_name.to_sym)
      end
    end
  end
end
