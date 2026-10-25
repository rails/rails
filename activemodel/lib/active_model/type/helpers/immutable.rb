# frozen_string_literal: true

module ActiveModel
  module Type
    module Helpers # :nodoc: all
      module Immutable
        def changed_in_place?(raw_old_value, new_value)
          false
        end

        def mutable? # :nodoc:
          false
        end
      end
    end
  end
end
