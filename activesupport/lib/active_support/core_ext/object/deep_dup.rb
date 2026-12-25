# frozen_string_literal: true

require "active_support/core_ext/object/duplicable"

class Object
  # Returns a deep copy of object if it's duplicable. If it's
  # not duplicable, returns `self`.
  #
  # ```ruby
  # object = Object.new
  # dup    = object.deep_dup
  # dup.instance_variable_set(:@a, 1)
  #
  # object.instance_variable_defined?(:@a) # => false
  # dup.instance_variable_defined?(:@a)    # => true
  # ```
  #
  #: () -> self
  def deep_dup
    duplicable? ? dup : self
  end
end

class Array
  # Returns a deep copy of array.
  #
  # ```ruby
  # array = [1, [2, 3]]
  # dup   = array.deep_dup
  # dup[1][2] = 4
  #
  # array[1][2] # => nil
  # dup[1][2]   # => 4
  # ```
  #
  #: () -> Array[E]
  def deep_dup
    map(&:deep_dup)
  end
end

class Hash
  # Returns a deep copy of hash.
  #
  # ```ruby
  # hash = { a: { b: 'b' } }
  # dup  = hash.deep_dup
  # dup[:a][:c] = 'c'
  #
  # hash[:a][:c] # => nil
  # dup[:a][:c]  # => "c"
  # ```
  #
  #: () -> Hash[K, V]
  def deep_dup
    hash = dup
    each_pair do |key, value|
      if ::String === key || ::Symbol === key
        hash[key] = value.deep_dup
      else
        hash.delete(key)
        hash[key.deep_dup] = value.deep_dup
      end
    end
    hash
  end
end

class Module
  # Returns a copy of module or class if it's anonymous. If it's
  # named, returns `self`.
  #
  # ```ruby
  # Object.deep_dup == Object # => true
  # klass = Class.new
  # klass.deep_dup == klass # => false
  # ```
  #
  #: () -> self
  def deep_dup
    if name.nil?
      super
    else
      self
    end
  end
end
