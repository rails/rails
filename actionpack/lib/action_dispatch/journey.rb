# frozen_string_literal: true

module ActionDispatch
  module Journey # :nodoc:
    EMPTY_ARRAY = [].freeze
    EMPTY_HASH = {}.freeze
  end
end

require "action_dispatch/journey/router"
require "action_dispatch/journey/gtg/builder"
require "action_dispatch/journey/gtg/simulator"
