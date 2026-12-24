# frozen_string_literal: true

require_relative "gem_version"

module ActionMailbox
  # Returns the currently loaded version of Action Mailbox as a `Gem::Version`.
  #
  #: () -> Gem::Version
  def self.version
    gem_version
  end
end
