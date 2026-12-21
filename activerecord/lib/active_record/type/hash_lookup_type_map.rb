# frozen_string_literal: true

module ActiveRecord
  module Type
    class HashLookupTypeMap # :nodoc:
      def initialize
        @mapping = {}
        @cache = Concurrent::Map.new do |h, key|
          h.fetch_or_store(key, Concurrent::Map.new)
        end
        @result_types = Concurrent::Map.new
      end

      def lookup(lookup_key, *args)
        fetch(lookup_key, *args) { Type.default_value }
      end

      def fetch(lookup_key, *args, &block)
        if args.size == 2 && "".eql?(args[1]) && @mapping.key?(lookup_key)
          return fetch_result_type_with_sql_type(lookup_key, *args, &block)
        end

        @cache[lookup_key].fetch_or_store(args) do
          perform_fetch(lookup_key, *args, &block)
        end
      end

      # Same as `fetch(lookup_key, modifier, "")`, for lookups without a
      # SQL type, such as PostgreSQL result columns.
      def fetch_result_type(lookup_key, modifier, &block)
        fetch_result_type_with_sql_type(lookup_key, modifier, "", &block)
      end

      def cached_result_type(lookup_key, modifier)
        if (by_modifier = @result_types[lookup_key])
          by_modifier[modifier]
        end
      end

      def register_type(key, value = nil, &block)
        raise ::ArgumentError unless value || block

        if block
          @mapping[key] = block
        else
          value.freeze
          @mapping[key] = proc { value }
        end
        @cache.clear
        @result_types = Concurrent::Map.new
      end

      def clear
        @mapping.clear
        @cache.clear
        @result_types = Concurrent::Map.new
      end

      def alias_type(type, alias_type)
        register_type(type) { |_, *args| lookup(alias_type, *args) }
      end

      def key?(key)
        @mapping.key?(key)
      end

      def keys
        @mapping.keys
      end

      private
        # Capture the cache generation before a factory can re-register a type,
        # and the cache key before it can mutate a String alias target.
        def fetch_result_type_with_sql_type(lookup_key, modifier, sql_type, &block)
          result_types = @result_types
          unless @mapping.key?(lookup_key)
            return @cache[lookup_key].fetch_or_store([modifier, sql_type]) do
              perform_fetch(lookup_key, modifier, sql_type, &block)
            end
          end

          if (by_modifier = result_types[lookup_key])
            return by_modifier.fetch_or_store(modifier) do
              perform_fetch(lookup_key, modifier, sql_type, &block)
            end
          end

          cache_key = lookup_key.is_a?(::String) && !lookup_key.frozen? ? lookup_key.dup.freeze : lookup_key
          type = perform_fetch(lookup_key, modifier, sql_type, &block)
          by_modifier = result_types.compute_if_absent(cache_key) { Concurrent::Map.new }
          by_modifier[modifier] = type
        end

        def perform_fetch(type, *args, &block)
          @mapping.fetch(type, block).call(type, *args).freeze
        end
    end
  end
end
