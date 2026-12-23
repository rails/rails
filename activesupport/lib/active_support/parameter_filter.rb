# frozen_string_literal: true

require "active_support/core_ext/object/duplicable"
require "active_support/core_ext/array/extract"

module ActiveSupport
  # Active Support Parameter Filter
  # ===============================
  #
  # `ParameterFilter` replaces values in a `Hash`-like object if their
  # keys match one of the specified filters.
  #
  # Matching based on nested keys is possible by using dot notation, e.g.
  # `"credit_card.number"`.
  #
  # If a proc is given as a filter, each key and value of the `Hash`-like
  # and of any nested `Hash`es will be passed to it. The value or key can
  # then be mutated as desired using methods such as `String#replace`.
  #
  # ```
  # # Replaces values with "[FILTERED]" for keys that match /password/i.
  # ActiveSupport::ParameterFilter.new([:password])
  #
  # # Replaces values with "[FILTERED]" for keys that match /foo|bar/i.
  # ActiveSupport::ParameterFilter.new([:foo, "bar"])
  #
  # # Replaces values for the exact key "pin" and for keys that begin with
  # # "pin_". Does not match keys that otherwise include "pin" as a
  # # substring, such as "shipping_id".
  # ActiveSupport::ParameterFilter.new([/\Apin\z/, /\Apin_/])
  #
  # # Replaces the value for :code in `{ credit_card: { code: "xxxx" } }`.
  # # Does not change `{ file: { code: "xxxx" } }`.
  # ActiveSupport::ParameterFilter.new(["credit_card.code"])
  #
  # # Reverses values for keys that match /secret/i.
  # ActiveSupport::ParameterFilter.new([-> (k, v) do
  #   v.reverse! if /secret/i.match?(k)
  # end])
  # ```
  #
  class ParameterFilter
    FILTERED = "[FILTERED]" # :nodoc:

    # Precompiles an array of filters that otherwise would be passed directly to
    # #initialize. Depending on the quantity and types of filters,
    # precompilation can improve filtering performance, especially in the case
    # where the ParameterFilter instance itself cannot be retained (but the
    # precompiled filters can be retained).
    #
    # ```
    # filters = [/foo/, :bar, "nested.baz", /nested\.qux/]
    #
    # precompiled = ActiveSupport::ParameterFilter.precompile_filters(filters)
    # # => [/(?-mix:foo)|(?i-mx:bar)/, /(?-mix:nested\.qux)|(?i-mx:nested\.baz)/]
    #
    # ActiveSupport::ParameterFilter.new(precompiled)
    # ```
    #
    def self.precompile_filters(filters)
      filters, patterns = filters.partition { |filter| filter.is_a?(Proc) }
      regexps, patterns = patterns.partition { |filter| filter.is_a?(Regexp) }

      patterns.map!(&:to_s)

      patterns.sort_by! { |p| [p.count("."), p.size] }

      string_regexps = []
      patterns.each do |pattern|
        # Remove redundant patterns, e.g. it's pointless to search for `user.password` or `user.password_confirmation`
        # if `password` is already a filter.
        unless string_regexps.any? { |r| r.match?(pattern) }
          string_regexps << Regexp.new(Regexp.escape(pattern), Regexp::IGNORECASE)
        end
      end

      regexps.concat(string_regexps)
      deep_regexps = regexps.extract! { |regexp| regexp.source.include?("\\.") }

      filters << Regexp.union(regexps) unless regexps.empty?
      filters << Regexp.union(deep_regexps) unless deep_regexps.empty?
      filters
    end

    # Create instance with given filters. Supported type of filters are `String`, `Regexp`, and `Proc`.
    # Other types of filters are treated as `String` using `to_s`.
    # For `Proc` filters, key, value, and optional original hash is passed to block arguments.
    #
    # #### Options
    #
    # * `:mask` - A replaced object when filtered. Defaults to `"[FILTERED]"`.
    def initialize(filters = [], mask: FILTERED)
      @mask = mask
      compile_filters!(filters)
    end

    # Mask value of `params` if key matches one of filters.
    def filter(params)
      @no_filters ? params.dup : call(params)
    end

    # Returns filtered value for given key. `Proc` filters receive `{ key => value }`
    # as their third block argument, as `filter` would pass for that single pair.
    def filter_param(key, value)
      @no_filters ? value : value_for_key(key, value, nil, @blocks && { key => value })
    end

  private
    def compile_filters!(filters)
      @no_filters = filters.empty?
      return if @no_filters

      @regexps, strings = [], []
      @deep_regexps, deep_strings = nil, nil
      @blocks = nil
      @exact_string_keys = nil
      @exact_line_keys = nil

      filters.each do |item|
        case item
        when Proc
          (@blocks ||= []) << item
        when Regexp
          if item.source.include?("\\.")
            (@deep_regexps ||= []) << item
          elsif (literal = extract_exact_string_key(item))
            (@exact_string_keys ||= {})[literal] = true
          elsif (literal = extract_exact_line_key(item))
            (@exact_line_keys ||= {})[literal] = true
          else
            @regexps << item
          end
        else
          s = Regexp.escape(item.to_s)
          if s.include?("\\.")
            (deep_strings ||= []) << s
          else
            strings << s
          end
        end
      end

      @regexps << Regexp.new(strings.join("|"), true) unless strings.empty?
      (@deep_regexps ||= []) << Regexp.new(deep_strings.join("|"), true) if deep_strings
      @ascii_regexps = @regexps.map { |regexp| look_ahead_for_literals(regexp) }
    end

    # A regexp like /passw|email|secret/i, which .precompile_filters builds too,
    # tries each literal wherever one of their first characters is. Looking at
    # the next characters first skips most of that. This is for ASCII keys only,
    # as other characters can match two when ignoring case, like "\u00DF" and "ss".
    def look_ahead_for_literals(regexp)
      literals = regexp.source.gsub(/\(\?i-mx:(\w+)\)/, '\1').split("|", -1)
      return regexp unless literals.size > 1 && literals.all?(/\A[a-zA-Z0-9_]+\z/)

      prefix_length = [literals.map(&:size).min, 3].min
      prefix = Array.new(prefix_length) { |i| "[#{literals.map { |literal| literal[i] }.uniq.join}]" }
      Regexp.new("(?i:(?=#{prefix.join}))(?:#{regexp})")
    end

    # If the regexp is a string-anchored exact match like /\Atoken\z/,
    # returns the literal string. A match is semantically equivalent to an
    # exact string comparison against the full key.
    def extract_exact_string_key(regexp)
      extract_exact_key(regexp, "\\A", "\\z")
    end

    # If the regexp is a line-anchored exact match like /^token$/, returns
    # the literal string. A match is equivalent to an exact comparison
    # against any individual line of the key. Mixed anchors such as
    # /\Atoken$/ have asymmetric semantics and are not accepted - they fall
    # through to full regexp matching.
    def extract_exact_line_key(regexp)
      extract_exact_key(regexp, "^", "$")
    end

    def extract_exact_key(regexp, prefix, suffix)
      return if regexp.casefold?
      source = regexp.source
      return unless source.start_with?(prefix) && source.end_with?(suffix)

      literal = source.delete_prefix(prefix).delete_suffix(suffix)
      literal if literal.match?(/\A[a-zA-Z0-9_]+\z/)
    end

    def call(params, full_parent_key = nil, original_params = params)
      filtered_params = params.class.new

      params.each do |key, value|
        filtered_params[key] = value_for_key(key, value, full_parent_key, original_params)
      end

      filtered_params
    end

    def value_for_key(key, value, full_parent_key = nil, original_params = nil)
      key_s = key.to_s

      if @deep_regexps
        full_key = full_parent_key ? "#{full_parent_key}.#{key_s}" : key_s
      end

      if @exact_string_keys && @exact_string_keys[key_s]
        value = @mask
      elsif @exact_line_keys && @exact_line_keys[key_s]
        value = @mask
      elsif @exact_line_keys && key_s.include?("\n") &&
            key_s.split("\n").any? { |line| @exact_line_keys[line] }
        value = @mask
      elsif (key_s.ascii_only? ? @ascii_regexps : @regexps).any? { |r| r.match?(key_s) }
        value = @mask
      elsif @deep_regexps&.any? { |r| r.match?(full_key) }
        value = @mask
      elsif value.is_a?(Hash)
        value = call(value, full_key, original_params)
      elsif value.is_a?(Array)
        value = value.map { |v| value_for_key(key, v, full_parent_key, original_params) }
      elsif @blocks
        key = key.dup if key.duplicable?
        value = value.dup if value.duplicable?
        @blocks.each { |b| b.arity == 2 ? b.call(key, value) : b.call(key, value, original_params) }
      end

      value
    end
  end
end
