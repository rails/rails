# frozen_string_literal: true

require "active_support/core_ext/string/inflections"

module ActiveSupport
  module Cache
    module Strategy
      # Local \Cache \Strategy
      # ======================
      #
      # Caches that implement LocalCache will be backed by an in-memory cache for the
      # duration of a block. Repeated calls to the cache for the same key will hit the
      # in-memory cache for faster access.
      module LocalCache
        autoload :Middleware, "active_support/cache/strategy/local_cache_middleware"

        # Class for storing and registering the local caches.
        module LocalCacheRegistry # :nodoc:
          extend self

          def cache_for(local_cache_key)
            registry = ActiveSupport::IsolatedExecutionState[:active_support_local_cache_registry] ||= {}
            registry[local_cache_key]
          end

          def set_cache_for(local_cache_key, value)
            registry = ActiveSupport::IsolatedExecutionState[:active_support_local_cache_registry] ||= {}
            registry[local_cache_key] = value
          end
        end

        # Local \Cache \Store
        # ===================
        #
        # Simple memory backed cache. This cache is not thread safe and is intended only
        # for serving as a temporary memory cache for a single thread.
        class LocalStore
          #: () -> void
          def initialize
            @data = {}
          end

          def clear(options = nil)
            @data.clear
          end

          def read_entry(key)
            @data[key]
          end

          def read_multi_entries(keys)
            @data.slice(*keys)
          end

          def write_entry(key, entry)
            @data[key] = entry
            true
          end

          def delete_entry(key)
            !!@data.delete(key)
          end

          def fetch_entry(key) # :nodoc:
            @data.fetch(key) { @data[key] = yield }
          end
        end

        def initialize(...)
          super
          @local_cache_key = :"local_cache_#{object_id}"
        end

        # Use a local cache for the duration of block.
        def with_local_cache(&block)
          use_temporary_local_cache(LocalStore.new, &block)
        end

        # Set a new local cache.
        #
        #: () -> void
        def new_local_cache
          LocalCacheRegistry.set_cache_for(local_cache_key, LocalStore.new)
        end

        # Unset the current local cache.
        #
        #: () -> void
        def unset_local_cache
          LocalCacheRegistry.set_cache_for(local_cache_key, nil)
        end

        # The current local cache.
        #
        #: () -> ActiveSupport::Cache::Strategy::LocalCache::LocalStore?
        def local_cache
          LocalCacheRegistry.cache_for(local_cache_key)
        end

        # Middleware class can be inserted as a Rack handler to be local cache for the
        # duration of request.
        #
        #: () -> ActiveSupport::Cache::Strategy::LocalCache::Middleware
        def middleware
          @middleware ||= Middleware.new("ActiveSupport::Cache::Strategy::LocalCache", self)
        end

        def clear(options = nil) # :nodoc:
          local_cache&.clear(options)
          super
        end

        def cleanup(options = nil) # :nodoc:
          local_cache&.clear(options)
          super
        end

        def delete_matched(matcher, options = nil) # :nodoc:
          local_cache&.clear(options)
          super
        end

        def increment(name, amount = 1, **options) # :nodoc:
          value = super
          if local_cache
            write_cache_value(name, value, raw: true, **options)
          end
          value
        end

        def decrement(name, amount = 1, **options) # :nodoc:
          value = super
          if local_cache
            write_cache_value(name, value, raw: true, **options)
          end
          value
        end

        def increment_multi(amounts, options = nil) # :nodoc:
          values = super
          if local_cache
            write_cache_values(values, options)
          end
          values
        end

        def decrement_multi(amounts, options = nil) # :nodoc:
          values = super
          if local_cache
            write_cache_values(values, options)
          end
          values
        end

        private
          attr_reader :local_cache_key

          def read_serialized_entry(key, raw: false, **options)
            if cache = local_cache
              if options[:delete]
                entry = super
                cache.delete_entry(key)
                entry
              else
                hit = true
                entry = cache.fetch_entry(key) do
                  hit = false
                  super
                end
                options[:event][:store] = cache.class.name if hit && options[:event]
                entry
              end
            else
              super
            end
          end

          # Like +read_serialized_entry+, records misses so they aren't requested again.
          def read_multi_serialized_entries(keys, **options)
            cache = local_cache
            return super unless cache

            payloads = cache.read_multi_entries(keys)
            missing = keys - payloads.keys
            unless missing.empty?
              fetched = super(missing, **options)
              missing.each do |key|
                payloads[key] = fetched[key]
                cache.write_entry(key, fetched[key])
              end
            end
            payloads.compact!
            payloads
          end

          def write_serialized_entry(key, payload, **)
            if return_value = super
              local_cache.write_entry(key, payload) if local_cache
            else
              local_cache.delete_entry(key) if local_cache
            end
            return_value
          end

          def write_multi_serialized_entries(payloads, **)
            return_value = super
            if cache = local_cache
              if return_value
                payloads.each { |key, payload| cache.write_entry(key, payload) }
              else
                payloads.each_key { |key| cache.delete_entry(key) }
              end
            end
            return_value
          end

          # Batch writes may bypass +write_serialized_entry+.
          def write_multi_entries(entries, **)
            if cache = local_cache
              entries.each_key { |key| cache.delete_entry(key) }
            end
            super
          end

          def delete_entry(key, **)
            local_cache&.delete_entry(key)
            super
          end

          # Batch deletes may bypass +delete_entry+.
          def delete_multi_entries(entries, **)
            if cache = local_cache
              entries.each { |key| cache.delete_entry(key) }
            end
            super
          end

          def write_cache_value(name, value, **options)
            name = normalize_key(name, options)
            cache = local_cache
            if value
              cache.write_entry(name, serialize_entry(new_entry(value, **options), **options))
            else
              cache.delete_entry(name)
            end
          end

          def write_cache_values(values, options)
            options = merged_options(options).merge(raw: true)
            values.each { |name, value| write_cache_value(name, value, **options) }
          end

          def use_temporary_local_cache(temporary_cache)
            save_cache = LocalCacheRegistry.cache_for(local_cache_key)
            begin
              LocalCacheRegistry.set_cache_for(local_cache_key, temporary_cache)
              yield
            ensure
              LocalCacheRegistry.set_cache_for(local_cache_key, save_cache)
            end
          end
      end
    end
  end
end
