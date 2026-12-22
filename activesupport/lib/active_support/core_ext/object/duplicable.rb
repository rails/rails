# frozen_string_literal: true

#--
# Most objects are cloneable, but not all. For example you can't dup singleton
# instances:
#
# ```ruby
# class Config
#   include Singleton
# end
#
# Config.instance.dup # => TypeError: can't dup instance of singleton Config
# ```
#
# Classes may signal their instances are not duplicable removing `dup`/`clone`
# or raising exceptions from them. So, to dup an arbitrary object you normally
# use an optimistic approach and are ready to catch an exception, say:
#
# ```ruby
# arbitrary_object.dup rescue object
# ```
#
# Rails dups objects in a few critical spots where they are not that arbitrary.
# That rescue is very expensive (like 40 times slower than a predicate), and it
# is often triggered.
#
# That's why we hardcode the following cases and check duplicable? instead of
# using that rescue idiom.
#++
class Object
  # Can you safely dup this object?
  #
  # False for singleton instances;
  # true otherwise.
  #
  #: () -> bool
  def duplicable?
    true
  end
end

require "singleton"

module Singleton
  # Singleton instances are not duplicable:
  #
  # ```ruby
  # Class.new.include(Singleton).instance.dup # TypeError (can't dup instance of singleton
  # ```
  #
  #: () -> bool
  def duplicable?
    false
  end
end
