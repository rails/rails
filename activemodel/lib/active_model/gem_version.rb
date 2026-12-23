# frozen_string_literal: true

module ActiveModel
  # Returns the currently loaded version of \Active \Model as a `Gem::Version`.
  #
  #: () -> Gem::Version
  def self.gem_version
    Gem::Version.new VERSION::STRING
  end

  module VERSION
    MAJOR = 8
    MINOR = 2
    TINY  = 0
    PRE   = "alpha"

    STRING = [MAJOR, MINOR, TINY, PRE].compact.join(".")
  end
end
