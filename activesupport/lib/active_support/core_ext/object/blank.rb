# frozen_string_literal: true

require "concurrent/map"

class Object
  # An object is blank if it's false, empty, or a whitespace string.
  # For example, `nil`, '', '   ', [], {}, and `false` are all blank.
  #
  # This simplifies
  #
  # ```ruby
  # !address || address.empty?
  # ```
  #
  # to
  #
  # ```ruby
  # address.blank?
  # ```
  #
  # @return [true, false]
  #: () -> bool
  def blank?
    respond_to?(:empty?) ? !!empty? : false
  end

  # An object is present if it's not blank.
  #
  # @return [true, false]
  #: () -> bool
  def present?
    !blank?
  end

  # Returns the receiver if it's present otherwise returns `nil`.
  # `object.presence` is equivalent to
  #
  # ```ruby
  # object.present? ? object : nil
  # ```
  #
  # For example, something like
  #
  # ```ruby
  # state   = params[:state]   if params[:state].present?
  # country = params[:country] if params[:country].present?
  # region  = state || country || 'US'
  # ```
  #
  # becomes
  #
  # ```ruby
  # region = params[:state].presence || params[:country].presence || 'US'
  # ```
  #
  # @return [Object]
  #: () -> self?
  def presence
    self if present?
  end
end

class NilClass
  # `nil` is blank:
  #
  # ```ruby
  # nil.blank? # => true
  # ```
  #
  # @return [true]
  #: () -> true
  def blank?
    true
  end

  def present? # :nodoc:
    false
  end
end

class FalseClass
  # `false` is blank:
  #
  # ```ruby
  # false.blank? # => true
  # ```
  #
  # @return [true]
  #: () -> true
  def blank?
    true
  end

  def present? # :nodoc:
    false
  end
end

class TrueClass
  # `true` is not blank:
  #
  # ```ruby
  # true.blank? # => false
  # ```
  #
  # @return [false]
  #: () -> false
  def blank?
    false
  end

  def present? # :nodoc:
    true
  end
end

class Array
  # An array is blank if it's empty:
  #
  # ```ruby
  # [].blank?      # => true
  # [1,2,3].blank? # => false
  # ```
  #
  # @return [true, false]
  alias_method :blank?, :empty?

  def present? # :nodoc:
    !empty?
  end
end

class Hash
  # A hash is blank if it's empty:
  #
  # ```ruby
  # {}.blank?                # => true
  # { key: 'value' }.blank?  # => false
  # ```
  #
  # @return [true, false]
  alias_method :blank?, :empty?

  def present? # :nodoc:
    !empty?
  end
end

class Symbol
  # A Symbol is blank if it's empty:
  #
  # ```ruby
  # :''.blank?     # => true
  # :symbol.blank? # => false
  # ```
  alias_method :blank?, :empty?

  def present? # :nodoc:
    !empty?
  end
end

class String
  BLANK_RE = /\A[[:space:]]*\z/
  ENCODED_BLANKS = Concurrent::Map.new do |h, enc|
    h[enc] = Regexp.new(BLANK_RE.source.encode(enc), BLANK_RE.options | Regexp::FIXEDENCODING)
  end

  # A string is blank if it's empty or contains whitespaces only:
  #
  # ```ruby
  # ''.blank?       # => true
  # '   '.blank?    # => true
  # "\t\n\r".blank? # => true
  # ' blah '.blank? # => false
  # ```
  #
  # Unicode whitespace is supported:
  #
  # ```ruby
  # "\u00a0".blank? # => true
  # ```
  #
  # @return [true, false]
  #: () -> bool
  def blank?
    return true if empty?

    # ASCII-only strings are settled by looking at the bytes: most start with
    # a printable character, and scanning the rest beats the regexp engine
    # under YJIT. Everything else keeps the regexp.
    if ascii_only?
      return false if getbyte(0) > 32

      i = 0
      len = bytesize
      while i < len
        byte = getbyte(i)
        return false unless byte == 32 || (byte >= 9 && byte <= 13)
        i += 1
      end
      true
    else
      begin
        BLANK_RE.match?(self)
      rescue Encoding::CompatibilityError
        ENCODED_BLANKS[encoding].match?(self)
      end
    end
  end

  # The negation of #blank?, spelled out to save a method call. Keep the two in
  # sync: test_present_is_the_negation_of_blank_for_strings checks they agree.
  def present? # :nodoc:
    return false if empty?

    if ascii_only?
      return true if getbyte(0) > 32

      i = 0
      len = bytesize
      while i < len
        byte = getbyte(i)
        return true unless byte == 32 || (byte >= 9 && byte <= 13)
        i += 1
      end
      false
    else
      begin
        !BLANK_RE.match?(self)
      rescue Encoding::CompatibilityError
        !ENCODED_BLANKS[encoding].match?(self)
      end
    end
  end
end

class Numeric # :nodoc:
  # No number is blank:
  #
  # ```ruby
  # 1.blank? # => false
  # 0.blank? # => false
  # ```
  #
  # @return [false]
  def blank?
    false
  end

  def present?
    true
  end
end

class Time # :nodoc:
  # No Time is blank:
  #
  # ```ruby
  # Time.now.blank? # => false
  # ```
  #
  # @return [false]
  def blank?
    false
  end

  def present?
    true
  end
end
