# frozen_string_literal: true

require "cgi/escape"
require "cgi/util" if RUBY_VERSION < "3.5"

class Object
  # Alias of `to_s`.
  #
  #: () -> String
  def to_param
    to_s
  end

  # Converts an object into a string suitable for use as a URL query string,
  # using the given `key` as the param name.
  def to_query(key)
    "#{CGI.escape(key.to_param)}=#{CGI.escape(to_param.to_s)}"
  end
end

class Symbol
  # Returns the name of the symbol as a frozen String, the same object
  # `Symbol#name` returns.
  #
  #: () -> String
  def to_param
    name
  end
end

class NilClass
  # Returns a CGI-escaped `key`.
  def to_query(key)
    CGI.escape(key.to_param)
  end

  # Returns `self`.
  #
  #: () -> self
  def to_param
    self
  end
end

class TrueClass
  # Returns `self`.
  #
  #: () -> self
  def to_param
    self
  end
end

class FalseClass
  # Returns `self`.
  #
  #: () -> self
  def to_param
    self
  end
end

class Array
  # Calls `to_param` on all its elements and joins the result with
  # slashes. This is used by `url_for` in Action Pack.
  #
  #: () -> String
  def to_param
    collect(&:to_param).join "/"
  end

  # Converts an array into a string suitable for use as a URL query string,
  # using the given `key` as the param name.
  #
  # ```ruby
  # ['Rails', 'coding'].to_query('hobbies') # => "hobbies%5B%5D=Rails&hobbies%5B%5D=coding"
  # ```
  def to_query(key)
    prefix = "#{key}[]"

    if empty?
      nil.to_query(prefix)
    else
      filter_map { |value|
        next if (value.is_a?(Hash) || value.is_a?(Array)) && value.empty?
        query = value.to_query(prefix)
        query unless query.empty?
      }.join "&"
    end
  end
end

class Hash
  # Returns a string representation of the receiver suitable for use as a URL
  # query string:
  #
  # ```ruby
  # {name: 'David', nationality: 'Danish'}.to_query
  # # => "name=David&nationality=Danish"
  # ```
  #
  # An optional namespace can be passed to enclose key names:
  #
  # ```ruby
  # {name: 'David', nationality: 'Danish'}.to_query('user')
  # # => "user%5Bname%5D=David&user%5Bnationality%5D=Danish"
  # ```
  #
  # The string pairs "key=value" that conform the query string
  # are sorted lexicographically in ascending order.
  def to_query(namespace = nil)
    query = filter_map do |key, value|
      next if (value.is_a?(Hash) || value.is_a?(Array)) && value.empty?
      pair = value.to_query(namespace ? "#{namespace}[#{key}]" : key)
      pair unless pair.empty?
    end

    query.sort! unless namespace.to_s.include?("[]")
    query.join("&")
  end

  alias_method :to_param, :to_query
end
