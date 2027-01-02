# frozen_string_literal: true

begin
  require "dalli"
rescue LoadError => e
  warn "You don't have dalli installed in your application. Please add it to your Gemfile and run bundle install"
  raise e
end

require "active_support/connection_pool"
require "active_support/core_ext/enumerable"
require "active_support/core_ext/array/extract_options"
require "active_support/core_ext/numeric/time"

module ActiveSupport
  module Cache
    # Memcached \Cache \Store
    # =======================
    #
    # A cache store implementation which stores data in Memcached:
    # https://memcached.org
    #
    # This is currently the most popular cache store for production websites.
    #
    # Special features:
    #
    # - Clustering and load balancing. One can specify multiple memcached servers,
    #   and `MemCacheStore` will load balance between all available servers. If a
    #   server goes down, then `MemCacheStore` will ignore it until it comes back up.
    #
    # `MemCacheStore` implements the Strategy::LocalCache strategy which
    # implements an in-memory cache inside of a block.
    class MemCacheStore < Store
      # These options represent behavior overridden by this implementation and should
      # not be allowed to get down to the Dalli client
      OVERRIDDEN_OPTIONS = UNIVERSAL_OPTIONS

      # Advertise cache versioning support.
      #
      #: () -> bool
      def self.supports_cache_versioning?
        true
      end

      if Dalli::Client.instance_method(:with).arity != 0 && Dalli::Client.method_defined?(:with_deadline) # Dalli >= 5.4
        Client = Dalli::Client # :nodoc:
      else
        class Client < Dalli::Client # :nodoc:
          def with(...)
            yield self
          end

          def with_deadline(...)
            yield self
          end
        end
      end

      prepend Strategy::LocalCache

      # Creates a new Dalli::Client instance with specified addresses and options.
      # If no addresses are provided, we give nil to Dalli::Client, so it uses its fallbacks:
      # - ENV["MEMCACHE_SERVERS"] (if defined)
      # - "127.0.0.1:11211"        (otherwise)
      #
      # ```
      # ActiveSupport::Cache::MemCacheStore.build_mem_cache
      #   # => #<Dalli::Client:0x007f98a47d2028 @servers=["127.0.0.1:11211"], @options={}, @ring=nil>
      # ActiveSupport::Cache::MemCacheStore.build_mem_cache('localhost:10290')
      #   # => #<Dalli::Client:0x007f98a47b3a60 @servers=["localhost:10290"], @options={}, @ring=nil>
      # ```
      def self.build_mem_cache(*addresses) # :nodoc:
        addresses = addresses.flatten
        options = addresses.extract_options!
        addresses = nil if addresses.compact.empty?
        pool_options = retrieve_pool_options(options)

        if pool_options
          ConnectionPool.new(**pool_options) { Client.new(addresses, options.merge(threadsafe: false)) }
        else
          Client.new(addresses, options)
        end
      end

      # Creates a new `MemCacheStore` object, with the given memcached server
      # addresses. Each address is either a host name, or a host-with-port string
      # in the form of "host_name:port". For example:
      #
      # ```
      # ActiveSupport::Cache::MemCacheStore.new("localhost", "server-downstairs.localnetwork:8229")
      # ```
      #
      # If no addresses are provided, but `ENV['MEMCACHE_SERVERS']` is defined, it will be used instead. Otherwise,
      # `MemCacheStore` will connect to localhost:11211 (the default memcached port).
      def initialize(*addresses)
        addresses = addresses.flatten
        options = addresses.extract_options!
        if options.key?(:cache_nils)
          options[:skip_nil] = !options.delete(:cache_nils)
        end
        options[:max_key_size] ||= MAX_KEY_SIZE
        super(options)

        unless [String, NilClass].include?(addresses.first.class)
          raise ArgumentError, "First argument must be an empty array, address, or array of addresses."
        end

        @mem_cache_options = options.dup
        # The value "compress: false" prevents duplicate compression within Dalli.
        @mem_cache_options[:compress] = false
        (OVERRIDDEN_OPTIONS - %i(compress)).each { |name| @mem_cache_options.delete(name) }
        # Set the default serializer for Dalli to prevent warning about
        # inheriting the default serializer.
        @mem_cache_options[:serializer] = Marshal
        pool_options = self.class.send(:retrieve_pool_options, @mem_cache_options.dup)
        @checkout_timeout = pool_options && pool_options[:timeout]
        @data = self.class.build_mem_cache(*(addresses + [@mem_cache_options]))
      end

      def inspect
        instance = @data || @mem_cache_options
        "#<#{self.class} options=#{options.inspect} mem_cache=#{instance.inspect}>"
      end

      ##
      # :method: write
      # :call-seq: write(name, value, options = nil)
      #
      # Behaves the same as ActiveSupport::Cache::Store#write, but supports
      # additional options specific to memcached.
      #
      # #### Additional Options
      #
      # * `raw: true` - Sends the value directly to the server as raw
      #   bytes. The value must be a string or number. You can use memcached
      #   direct operations like `increment` and `decrement` only on raw values.

      # Increment a cached integer value using the memcached incr atomic operator.
      # Returns the updated value.
      #
      # If the key is unset or has expired, it will be set to `amount`:
      #
      # ```
      # cache.increment("foo") # => 1
      # cache.increment("bar", 100) # => 100
      # ```
      #
      # To set a specific value, call #write passing `raw: true`:
      #
      # ```
      # cache.write("baz", 5, raw: true)
      # cache.increment("baz") # => 6
      # ```
      #
      # Incrementing a non-numeric value, or a value written without
      # `raw: true`, will fail and return `nil`.
      #
      # To read the value later, call #read_counter:
      #
      # ```
      # cache.increment("baz") # => 7
      # cache.read_counter("baz") # 7
      # ```
      def increment(name, amount = 1, options = nil)
        options = merged_options(options)
        key = normalize_key(name, options)

        instrument(:increment, key, amount: amount) do
          rescue_error_with nil do
            with_connection { |c| c.incr(key, amount, options[:expires_in], amount) }
          end
        end
      end

      # Decrement a cached integer value using the memcached decr atomic operator.
      # Returns the updated value.
      #
      # If the key is unset or has expired, it will be set to 0. Memcached
      # does not support negative counters.
      #
      # ```
      # cache.decrement("foo") # => 0
      # ```
      #
      # To set a specific value, call #write passing `raw: true`:
      #
      # ```
      # cache.write("baz", 5, raw: true)
      # cache.decrement("baz") # => 4
      # ```
      #
      # Decrementing a non-numeric value, or a value written without
      # `raw: true`, will fail and return `nil`.
      #
      # To read the value later, call #read_counter:
      #
      # ```
      # cache.decrement("baz") # => 3
      # cache.read_counter("baz") # 3
      # ```
      def decrement(name, amount = 1, options = nil)
        options = merged_options(options)
        key = normalize_key(name, options)

        instrument(:decrement, key, amount: amount) do
          rescue_error_with nil do
            with_connection { |c| c.decr(key, amount, options[:expires_in], 0) }
          end
        end
      end

      if Client.method_defined?(:incr_multi) # Dalli >= 5.6.0
        # Increments multiple counters using Dalli's `incr_multi`, in one round
        # trip per memcached server. Returns a hash of names to the updated
        # values, like #increment.
        #
        # ```
        # cache.increment_multi("foo" => 1, "bar" => 10) # => { "foo" => 1, "bar" => 10 }
        # ```
        def increment_multi(amounts, options = nil)
          instrument_counters(:increment_multi, amounts, options) do |keys, options|
            counters = keys.zip(amounts.values).to_h
            # Passing the amounts as the defaults creates a missing counter at its amount.
            counts = rescue_error_with({}) do
              with_connection { |c| c.incr_multi(counters, options[:expires_in], counters) }
            end
            amounts.keys.zip(keys).to_h { |name, key| [name, counts[key]] }
          end
        end

        # Decrements multiple counters using Dalli's `decr_multi`, in one round
        # trip per memcached server. Returns a hash of names to the updated
        # values, like #decrement.
        #
        # ```
        # cache.decrement_multi("foo" => 1, "bar" => 10) # => { "foo" => 0, "bar" => 0 }
        # ```
        def decrement_multi(amounts, options = nil)
          instrument_counters(:decrement_multi, amounts, options) do |keys, options|
            counts = rescue_error_with({}) do
              with_connection { |c| c.decr_multi(keys.zip(amounts.values).to_h, options[:expires_in], 0) }
            end
            amounts.keys.zip(keys).to_h { |name, key| [name, counts[key]] }
          end
        end
      end

      # Clear the entire cache on all memcached servers. This method should
      # be used with care when shared cache is being used.
      def clear(options = nil)
        rescue_error_with(nil) { with_connection { |c| c.flush_all } }
      end

      # Get the statistics from the memcached servers.
      #
      #: () -> Hash[String, Hash[String, String]?]
      def stats
        with_connection { |c| c.stats }
      end

      private
        def with_connection(&block)
          deadline = ActiveSupport.deadline
          if @checkout_timeout
            @data.with(timeout: deadline.clamp(@checkout_timeout)) do |c|
              c.with_deadline(deadline.remaining, &block)
            end
          else
            @data.with do |c|
              c.with_deadline(deadline.remaining, &block)
            end
          end
        rescue ConnectionPool::TimeoutError, Dalli::DalliError => error
          if deadline.exceeded? || (defined?(Dalli::DeadlineExceededError) && error.is_a?(Dalli::DeadlineExceededError))
            raise Deadline::Exceeded, error.message
          end
          raise
        end

        # Read an entry from the cache.
        def read_entry(key, **options)
          deserialize_entry(read_serialized_entry(key, **options), **options)
        end

        def read_serialized_entry(key, **options)
          rescue_error_with(nil) do
            with_connection { |c| c.get(key, options) }
          end
        end

        # Write an entry to the cache.
        def write_entry(key, entry, **options)
          write_serialized_entry(key, serialize_entry(entry, **options), **options)
        end

        def write_serialized_entry(key, payload, **options)
          method = options[:unless_exist] ? :add : :set
          expires_in, dalli_options = dalli_write_options(options)
          rescue_error_with nil do
            with_connection { |c| !!c.send(method, key, payload, expires_in, **dalli_options) }
          end
        end

        if Client.method_defined?(:set_multi)
          def write_multi_entries(entries, **options)
            return if entries.empty?
            # Dalli has no multi counterpart to add.
            return super if options[:unless_exist]

            payloads = entries.transform_values { |entry| serialize_entry(entry, **options) }
            write_multi_serialized_entries(payloads, **options)
          end

          def write_multi_serialized_entries(payloads, **options)
            expires_in, dalli_options = dalli_write_options(options)
            rescue_error_with(nil) do
              # set_multi raises on failure, its return value carries no information.
              with_connection { |c| c.set_multi(payloads, expires_in, dalli_options) }
              true
            end
          end
        end

        def dalli_write_options(options)
          expires_in = options[:expires_in].to_i
          if options[:race_condition_ttl] && expires_in > 0 && !options[:raw]
            # Set the memcache expire a few minutes in the future to support race condition ttls on read
            expires_in += 5.minutes
          end
          # Don't pass compress option to Dalli since we are already dealing with compression.
          [expires_in, options.except(:compress)]
        end

        # Reads multiple entries from the cache implementation.
        def read_multi_entries(names, **options)
          keys_to_names = names.index_by { |name| [normalize_key(name, options), name] }
          payloads = read_multi_serialized_entries(keys_to_names.keys.map(&:first).uniq, **options)

          keys_to_names.each_with_object({}) do |((key, _), name), values|
            entry = deserialize_entry(payloads[key], raw: options[:raw])

            unless entry.nil? || entry.expired? || entry.mismatched?(normalize_version(name, options))
              begin
                values[name] = entry.value
              rescue DeserializationError
              end
            end
          end
        end

        def read_multi_serialized_entries(keys, **options)
          rescue_error_with({}) do
            with_connection { |c| c.get_multi(keys) }
          end
        end

        # Delete an entry from the cache.
        def delete_entry(key, **options)
          rescue_error_with(false) { with_connection { |c| c.delete(key) } }
        end

        # Dalli's delete_multi doesn't return the deleted count before version 5.0.6.
        if Gem::Version.new(Dalli::VERSION) >= Gem::Version.new("5.0.6")
          def delete_multi_entries(entries, **options)
            return 0 if entries.empty?

            rescue_error_with(0) do
              with_connection { |c| c.delete_multi(entries) }
            end
          end
        end

        def serialize_entry(entry, raw: false, **options)
          if raw
            entry.value.to_s
          else
            super(entry, raw: raw, **options)
          end
        end

        # Memcache keys are binaries. So we need to force their encoding to binary
        # before applying the regular expression to ensure we are escaping all
        # characters properly.
        def normalize_key(key, options)
          key = expand_and_namespace_key(key, options)
          key = key.b
          key.gsub!(/[\x00-\x20%\x7F-\xFF]/n) { |match| "%#{match.getbyte(0).to_s(16).upcase}" }
          truncate_key(key)
        end

        def deserialize_entry(payload, raw: false, **)
          if payload && raw
            Entry.new(payload)
          else
            super(payload)
          end
        end

        def rescue_error_with(fallback)
          yield
        rescue Dalli::DalliError, ConnectionPool::Error, ConnectionPool::TimeoutError => error
          logger.error("DalliError (#{error}): #{error.message}") if logger
          ActiveSupport.error_reporter&.report(
            error,
            severity: :warning,
            source: "mem_cache_store.active_support",
          )
          fallback
        end
    end
  end
end
