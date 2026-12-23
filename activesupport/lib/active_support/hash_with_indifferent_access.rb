# frozen_string_literal: true

require "active_support/core_ext/hash/keys"
require "active_support/core_ext/hash/reverse_merge"
require "active_support/core_ext/hash/except"
require "active_support/core_ext/hash/slice"

module ActiveSupport
  # \Hash With Indifferent Access
  # =============================
  #
  # Implements a hash where keys `:foo` and `"foo"` are considered
  # to be the same.
  #
  # ```
  # rgb = ActiveSupport::HashWithIndifferentAccess.new
  #
  # rgb[:black] = '#000000'
  # rgb[:black]  # => '#000000'
  # rgb['black'] # => '#000000'
  #
  # rgb['white'] = '#FFFFFF'
  # rgb[:white]  # => '#FFFFFF'
  # rgb['white'] # => '#FFFFFF'
  # ```
  #
  # Internally symbols are mapped to strings when used as keys in the entire
  # writing interface (calling `[]=`, `merge`, etc). This
  # mapping belongs to the public interface. For example, given:
  #
  # ```
  # hash = ActiveSupport::HashWithIndifferentAccess.new(a: 1)
  # ```
  #
  # You are guaranteed that the key is returned as a string:
  #
  # ```
  # hash.keys # => ["a"]
  # ```
  #
  # Technically other types of keys are accepted:
  #
  # ```
  # hash = ActiveSupport::HashWithIndifferentAccess.new(a: 1)
  # hash[0] = 0
  # hash # => {"a"=>1, 0=>0}
  # ```
  #
  # but this class is intended for use cases where strings or symbols are the
  # expected keys and it is convenient to understand both as the same. For
  # example the `params` hash in Ruby on \Rails.
  #
  # Note that core extensions define `Hash#with_indifferent_access`:
  #
  # ```
  # rgb = { black: '#000000', white: '#FFFFFF' }.with_indifferent_access
  # ```
  #
  # which may be handy.
  #
  # To access this class outside of \Rails, require the core extension with:
  #
  # ```
  # require "active_support/core_ext/hash/indifferent_access"
  # ```
  #
  # which will, in turn, require this file.
  class HashWithIndifferentAccess < Hash
    # Returns `true` so that `Array#extract_options!` finds members of
    # this class.
    #
    #: () -> bool
    def extractable_options?
      true
    end

    #: () -> ActiveSupport::HashWithIndifferentAccess
    def with_indifferent_access
      dup
    end

    def nested_under_indifferent_access
      self
    end

    def initialize(constructor = nil)
      if constructor.nil?
        super()
      elsif constructor.respond_to?(:to_hash)
        super()
        update_with_single_argument(constructor, nil)

        hash = constructor.is_a?(Hash) ? constructor : constructor.to_hash
        self.default = hash.default unless hash.default.nil?
        self.default_proc = hash.default_proc if hash.default_proc
      else
        super(constructor)
      end
    end

    def self.[](*args)
      new.merge!(Hash[*args])
    end

    alias_method :regular_writer, :[]= unless method_defined?(:regular_writer)
    alias_method :regular_update, :update unless method_defined?(:regular_update)

    # Assigns a new value to the hash:
    #
    # ```
    # hash = ActiveSupport::HashWithIndifferentAccess.new
    # hash[:key] = 'value'
    # ```
    #
    # This value can be later fetched using either `:key` or `'key'`.
    #
    # If the value is a Hash or contains one or multiple Hashes, they will be
    # converted to `HashWithIndifferentAccess`.
    def []=(key, value)
      regular_writer(convert_key(key), convert_value(value, conversion: :assignment))
    end

    # Assigns a new value to the hash:
    #
    # ```
    # hash = ActiveSupport::HashWithIndifferentAccess.new
    # hash[:key] = 'value'
    # ```
    #
    # This value can be later fetched using either `:key` or `'key'`.
    #
    # If the value is a Hash or contains one or multiple Hashes, they will be
    # converted to `HashWithIndifferentAccess`. unless `convert_value: false`
    # is set.
    def store(key, value, convert_value: true)
      value = convert_value(value, conversion: :assignment) if convert_value
      regular_writer(convert_key(key), value)
    end

    # Updates the receiver in-place, merging in the hashes passed as arguments:
    #
    # ```
    # hash_1 = ActiveSupport::HashWithIndifferentAccess.new
    # hash_1[:key] = 'value'
    #
    # hash_2 = ActiveSupport::HashWithIndifferentAccess.new
    # hash_2[:key] = 'New Value!'
    #
    # hash_1.update(hash_2) # => {"key"=>"New Value!"}
    #
    # hash = ActiveSupport::HashWithIndifferentAccess.new
    # hash.update({ "a" => 1 }, { "b" => 2 }) # => { "a" => 1, "b" => 2 }
    # ```
    #
    # The arguments can be either an
    # `ActiveSupport::HashWithIndifferentAccess` or a regular `Hash`.
    # In either case the merge respects the semantics of indifferent access.
    #
    # If the argument is a regular hash with keys `:key` and `"key"` only one
    # of the values end up in the receiver, but which one is unspecified.
    #
    # When given a block, the value for duplicated keys will be determined
    # by the result of invoking the block with the duplicated key, the value
    # in the receiver, and the value in `other_hash`. The rules for duplicated
    # keys follow the semantics of indifferent access:
    #
    # ```
    # hash_1[:key] = 10
    # hash_2['key'] = 12
    # hash_1.update(hash_2) { |key, old, new| old + new } # => {"key"=>22}
    # ```
    def update(*other_hashes, &block)
      if other_hashes.size == 1
        update_with_single_argument(other_hashes.first, block)
      else
        other_hashes.each do |other_hash|
          update_with_single_argument(other_hash, block)
        end
      end
      self
    end

    alias_method :merge!, :update

    # Checks the hash for a key matching the argument passed in:
    #
    # ```
    # hash = ActiveSupport::HashWithIndifferentAccess.new
    # hash['key'] = 'value'
    # hash.key?(:key)  # => true
    # hash.key?('key') # => true
    # ```
    #
    #: (top) -> bool
    def key?(key)
      super(convert_key(key))
    end

    alias_method :include?, :key?
    alias_method :has_key?, :key?
    alias_method :member?, :key?

    # Same as `Hash#[]` where the key passed as argument can be
    # either a string or a symbol:
    #
    # ```
    # counters = ActiveSupport::HashWithIndifferentAccess.new
    # counters[:foo] = 1
    #
    # counters['foo'] # => 1
    # counters[:foo]  # => 1
    # counters[:zoo]  # => nil
    # ```
    def [](key)
      super(convert_key(key))
    end

    # Same as `Hash#assoc` where the key passed as argument can be
    # either a string or a symbol:
    #
    # ```
    # counters = ActiveSupport::HashWithIndifferentAccess.new
    # counters[:foo] = 1
    #
    # counters.assoc('foo') # => ["foo", 1]
    # counters.assoc(:foo)  # => ["foo", 1]
    # counters.assoc(:zoo)  # => nil
    # ```
    def assoc(key)
      super(convert_key(key))
    end

    # Same as `Hash#fetch` where the key passed as argument can be
    # either a string or a symbol:
    #
    # ```
    # counters = ActiveSupport::HashWithIndifferentAccess.new
    # counters[:foo] = 1
    #
    # counters.fetch('foo')          # => 1
    # counters.fetch(:bar, 0)        # => 0
    # counters.fetch(:bar) { |key| 0 } # => 0
    # counters.fetch(:zoo)           # => KeyError: key not found: "zoo"
    # ```
    def fetch(key, default = (no_default = true; nil))
      if no_default
        super(convert_key(key))
      else
        super(convert_key(key), default)
      end
    end

    # Same as `Hash#dig` where the key passed as argument can be
    # either a string or a symbol:
    #
    # ```
    # counters = ActiveSupport::HashWithIndifferentAccess.new
    # counters[:foo] = { bar: 1 }
    #
    # counters.dig('foo', 'bar')     # => 1
    # counters.dig(:foo, :bar)       # => 1
    # counters.dig(:zoo)             # => nil
    # ```
    def dig(*args)
      args[0] = convert_key(args[0]) if args.size > 0
      super(*args)
    end

    # Same as `Hash#default` where the key passed as argument can be
    # either a string or a symbol:
    #
    # ```
    # hash = ActiveSupport::HashWithIndifferentAccess.new(1)
    # hash.default                   # => 1
    #
    # hash = ActiveSupport::HashWithIndifferentAccess.new { |hash, key| key }
    # hash.default                   # => nil
    # hash.default('foo')            # => 'foo'
    # hash.default(:foo)             # => 'foo'
    # ```
    def default(key = (no_key = true))
      if no_key
        super()
      else
        super(convert_key(key))
      end
    end

    # Returns an array of the values at the specified indices:
    #
    # ```
    # hash = ActiveSupport::HashWithIndifferentAccess.new
    # hash[:a] = 'x'
    # hash[:b] = 'y'
    # hash.values_at('a', 'b') # => ["x", "y"]
    # ```
    def values_at(*keys)
      keys.map! { |key| convert_key(key) }
      super
    end

    # Returns an array of the values at the specified indices, but also
    # raises an exception when one of the keys can't be found.
    #
    # ```
    # hash = ActiveSupport::HashWithIndifferentAccess.new
    # hash[:a] = 'x'
    # hash[:b] = 'y'
    # hash.fetch_values('a', 'b') # => ["x", "y"]
    # hash.fetch_values('a', 'c') { |key| 'z' } # => ["x", "z"]
    # hash.fetch_values('a', 'c') # => KeyError: key not found: "c"
    # ```
    def fetch_values(*indices, &block)
      indices.map! { |key| convert_key(key) }
      super
    end

    # Returns a shallow copy of the hash.
    #
    # ```
    # hash = ActiveSupport::HashWithIndifferentAccess.new({ a: { b: 'b' } })
    # dup  = hash.dup
    # dup[:a][:c] = 'c'
    #
    # hash[:a][:c] # => "c"
    # dup[:a][:c]  # => "c"
    # ```
    def dup
      # Hash#dup copies the pairs and the default without running #initialize.
      # It would also share a default proc, keep identity comparison, and copy
      # instance variables, so leave those, and subclasses, to the general case.
      if instance_of?(HashWithIndifferentAccess) && !default_proc && !compare_by_identity? && instance_variables.empty?
        super
      else
        copy_defaults(self.class.new(self))
      end
    end

    # This method has the same semantics of `update`, except it does not
    # modify the receiver but rather returns a new hash with indifferent
    # access with the result of the merge.
    def merge(...)
      dup.update(...)
    end

    # Like `merge` but the other way around: Merges the receiver into the
    # argument and returns a new hash with indifferent access as result:
    #
    # ```
    # hash = ActiveSupport::HashWithIndifferentAccess.new
    # hash['a'] = nil
    # hash.reverse_merge(a: 0, b: 1) # => {"a"=>nil, "b"=>1}
    # ```
    def reverse_merge(other_hash)
      super(cast(other_hash))
    end
    alias_method :with_defaults, :reverse_merge

    # Same semantics as `reverse_merge` but modifies the receiver in-place.
    def reverse_merge!(other_hash)
      super(cast(other_hash))
    end
    alias_method :with_defaults!, :reverse_merge!

    # Replaces the contents of this hash with other_hash.
    #
    # ```
    # h = { "a" => 100, "b" => 200 }
    # h.replace({ "c" => 300, "d" => 400 }) # => {"c"=>300, "d"=>400}
    # ```
    def replace(other_hash)
      super(cast(other_hash))
    end

    # Removes the specified key from the hash.
    def delete(key)
      super(convert_key(key))
    end

    # Returns a hash with indifferent access that includes everything except given keys.
    #
    # ```
    # hash = { a: "x", b: "y", c: 10 }.with_indifferent_access
    # hash.except(:a, "b") # => {c: 10}.with_indifferent_access
    # hash                 # => { a: "x", b: "y", c: 10 }.with_indifferent_access
    # ```
    def except(*keys)
      dup.except!(*keys)
    end
    alias_method :without, :except

    undef :symbolize_keys!
    undef :deep_symbolize_keys!
    def symbolize_keys; to_hash.symbolize_keys! end
    alias_method :to_options, :symbolize_keys
    def deep_symbolize_keys; to_hash.deep_symbolize_keys! end
    def to_options!; self end

    def select(*args, &block)
      return to_enum(:select) unless block_given?
      dup.tap { |hash| hash.select!(*args, &block) }
    end
    alias_method :filter, :select

    def reject(*args, &block)
      return to_enum(:reject) unless block_given?
      dup.tap { |hash| hash.reject!(*args, &block) }
    end

    def transform_values(&block)
      return to_enum(:transform_values) unless block_given?
      dup.tap { |hash| hash.transform_values!(&block) }
    end

    NOT_GIVEN = Object.new.freeze # :nodoc:

    def transform_keys(hash = NOT_GIVEN, &block)
      if NOT_GIVEN.equal?(hash)
        if block_given?
          self.class.new(super(&block))
        else
          to_enum(:transform_keys)
        end
      else
        hash = hash.transform_keys { |key| convert_key(key) } if hash.is_a?(Hash)
        self.class.new(super)
      end
    end

    def transform_keys!(hash = NOT_GIVEN, &block)
      if NOT_GIVEN.equal?(hash)
        if block_given?
          replace(copy_defaults(transform_keys(&block)))
        else
          return to_enum(:transform_keys!)
        end
      else
        replace(copy_defaults(transform_keys(hash, &block)))
      end

      self
    end

    def slice(*keys)
      keys.map! { |key| convert_key(key) }
      self.class.new(super)
    end

    def slice!(*keys)
      keys.map! { |key| convert_key(key) }
      super
    end

    def compact
      dup.tap(&:compact!)
    end

    # Convert to a regular hash with string keys.
    def to_hash
      copy = Hash[self]
      copy.transform_values! { |v| convert_value_to_hash(v) }
      copy_defaults(copy)
    end

    def to_proc
      proc { |key| self[key] }
    end

    private
      def cast(other)
        self.class === other ? other : self.class.new(other)
      end

      def convert_key(key)
        Symbol === key ? key.name : key
      end

      def convert_value(value, conversion: nil)
        if value.is_a? Hash
          value.nested_under_indifferent_access
        elsif value.is_a?(Array)
          if conversion != :assignment || value.frozen?
            value = value.dup
          end
          value.map! { |e| convert_value(e, conversion: conversion) }
        else
          value
        end
      end

      def convert_value_to_hash(value)
        if value.is_a? Hash
          value.to_hash
        elsif value.is_a?(Array)
          value.map { |e| convert_value_to_hash(e) }
        else
          value
        end
      end


      def copy_defaults(target)
        if default_proc
          target.default_proc = default_proc.dup
        else
          target.default = default
        end
        target
      end

      def update_with_single_argument(other_hash, block)
        if other_hash.is_a? HashWithIndifferentAccess
          regular_update(other_hash, &block)
        else
          other_hash.to_hash.each_pair do |key, value|
            if block && key?(key)
              value = block.call(convert_key(key), self[key], value)
            end
            regular_writer(convert_key(key), convert_value(value))
          end
        end
      end
  end
end

# :stopdoc:

HashWithIndifferentAccess = ActiveSupport::HashWithIndifferentAccess
