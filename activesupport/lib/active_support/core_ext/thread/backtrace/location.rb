# frozen_string_literal: true

class Thread::Backtrace::Location # :nodoc:
  # Whether ErrorHighlight is loaded and can find the node of a backtrace
  # location.
  #
  # The node id of a location is assigned by the parser Ruby was built with.
  # Without Ruby::Prism, the node is looked up in a syntax tree parsed by the
  # prism gem, which numbers nodes the same way only when it is the version
  # shipped with Ruby.
  def self.error_highlight_supported?
    return false unless defined?(ErrorHighlight)
    return true unless defined?(RubyVM::InstructionSequence) && RubyVM::InstructionSequence.compile("").to_a[4][:parser] == :prism
    return true if defined?(Ruby::Prism)

    require "prism"
    builtin = Gem::Specification.default_stubs.find { |spec| spec.name == "prism" }
    !builtin.nil? && Prism::VERSION == builtin.version.to_s
  end

  def spot(ex)
    ErrorHighlight.spot(ex, backtrace_location: self) if self.class.error_highlight_supported?
  end
end
