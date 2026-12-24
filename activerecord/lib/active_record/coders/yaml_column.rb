# frozen_string_literal: true

require "yaml"
require "active_support/hash_with_indifferent_access"

module ActiveRecord
  module Coders
    class YAMLColumn < ColumnSerializer # :nodoc:
      class SafeCoder # :nodoc:
        def initialize(permitted_classes: [], unsafe_load: nil)
          @permitted_classes = permitted_classes
          @unsafe_load = unsafe_load
        end

        if Gem::Version.new(Psych::VERSION) >= Gem::Version.new("5.1")
          def dump(object)
            if @unsafe_load.nil? ? ActiveRecord.use_yaml_unsafe_load : @unsafe_load
              ::YAML.dump(object)
            else
              permitted_classes = @permitted_classes + ActiveRecord.yaml_column_permitted_classes

              begin
                ::YAML.safe_dump(object, permitted_classes: permitted_classes, aliases: true)
              rescue Psych::DisallowedClass
                # Both `accepts_nested_attributes_for` and strong parameters hand
                # the attribute an indifferent hash, which `safe_dump` refuses to
                # dump, and one can sit anywhere in the value.
                ::YAML.safe_dump(
                  as_regular_hash(object, permitted_classes),
                  permitted_classes: permitted_classes,
                  aliases: true,
                )
              end
            end
          end
        else
          def dump(object)
            YAML.dump(object)
          end
        end

        if YAML.respond_to?(:unsafe_load)
          def load(payload)
            if @unsafe_load.nil? ? ActiveRecord.use_yaml_unsafe_load : @unsafe_load
              YAML.unsafe_load(payload)
            else
              YAML.safe_load(
                payload,
                permitted_classes: @permitted_classes + ActiveRecord.yaml_column_permitted_classes,
                aliases: true,
              )
            end
          end
        else
          def load(payload)
            if @unsafe_load.nil? ? ActiveRecord.use_yaml_unsafe_load : @unsafe_load
              YAML.load(payload)
            else
              YAML.safe_load(
                payload,
                permitted_classes: @permitted_classes + ActiveRecord.yaml_column_permitted_classes,
                aliases: true,
              )
            end
          end
        end

        private
          # Replaces the indifferent Hashes in the value with regular ones. A Hash
          # or an Array of another class is left as it is, since the column was
          # told to allow what it dumps as.
          def as_regular_hash(object, permitted_classes)
            if object.instance_of?(Hash) ||
                (object.is_a?(ActiveSupport::HashWithIndifferentAccess) && !permitted_classes.include?(object.class))
              object.each_with_object({}) { |(key, value), hash| hash[key] = as_regular_hash(value, permitted_classes) }
            elsif object.instance_of?(Array)
              object.map { |value| as_regular_hash(value, permitted_classes) }
            else
              object
            end
          end
      end

      def initialize(attr_name, object_class = Object, permitted_classes: [], unsafe_load: nil)
        super(
          attr_name,
          SafeCoder.new(permitted_classes: permitted_classes || [], unsafe_load: unsafe_load),
          object_class,
        )
        check_arity_of_constructor
      end

      def init_with(coder) # :nodoc:
        unless coder["coder"]
          permitted_classes = coder["permitted_classes"] || []
          unsafe_load = coder["unsafe_load"] || false
          coder["coder"] = SafeCoder.new(permitted_classes: permitted_classes, unsafe_load: unsafe_load)
        end
        super(coder)
      end

      def coder
        # This is to retain forward compatibility when loading records serialized with Marshal
        # from a previous version of Rails.
        @coder ||= begin
          permitted_classes = defined?(@permitted_classes) ? @permitted_classes : []
          unsafe_load = defined?(@unsafe_load) && @unsafe_load.nil?
          SafeCoder.new(permitted_classes: permitted_classes, unsafe_load: unsafe_load)
        end
      end

      private
        def check_arity_of_constructor
          load(nil)
        rescue ArgumentError
          raise ArgumentError, "Cannot serialize #{object_class}. Classes passed to `serialize` must have a 0 argument constructor."
        end
    end
  end
end
