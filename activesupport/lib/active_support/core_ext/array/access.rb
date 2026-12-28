# frozen_string_literal: true

class Array
  # Returns the tail of the array from `position`.
  #
  # ```
  # %w( a b c d ).from(0)  # => ["a", "b", "c", "d"]
  # %w( a b c d ).from(2)  # => ["c", "d"]
  # %w( a b c d ).from(10) # => []
  # %w().from(0)           # => []
  # %w( a b c d ).from(-2) # => ["c", "d"]
  # %w( a b c ).from(-10)  # => []
  # ```
  #: (Integer) -> Array[E]
  def from(position)
    self[position, length] || []
  end

  # Returns the beginning of the array up to `position`.
  #
  # ```
  # %w( a b c d ).to(0)  # => ["a"]
  # %w( a b c d ).to(2)  # => ["a", "b", "c"]
  # %w( a b c d ).to(10) # => ["a", "b", "c", "d"]
  # %w().to(0)           # => []
  # %w( a b c d ).to(-2) # => ["a", "b", "c"]
  # %w( a b c ).to(-10)  # => []
  # ```
  #: (Integer) -> Array[E]
  def to(position)
    if position >= 0
      take position + 1
    else
      self[0..position]
    end
  end

  # Returns a new array that includes the passed elements.
  #
  # ```
  # [ 1, 2, 3 ].including(4, 5) # => [ 1, 2, 3, 4, 5 ]
  # [ [ 0, 1 ] ].including([ [ 1, 0 ] ]) # => [ [ 0, 1 ], [ 1, 0 ] ]
  # ```
  #: [F] (*F | Array[F]) -> Array[E | F]
  def including(*elements)
    self + elements.flatten(1)
  end

  # Returns a copy of the Array excluding the specified elements.
  #
  # ```
  # ["David", "Rafael", "Aaron", "Todd"].excluding("Aaron", "Todd") # => ["David", "Rafael"]
  # [ [ 0, 1 ], [ 1, 0 ] ].excluding([ [ 1, 0 ] ]) # => [ [ 0, 1 ] ]
  # ```
  #
  # Note: This is an optimization of `Enumerable#excluding` that uses `Array#-`
  # instead of `Array#reject` for performance reasons.
  #: (*top) -> Array[E]
  def excluding(*elements)
    self - elements.flatten(1)
  end
  alias :without :excluding

  # Equal to `self[1]`.
  #
  # ```
  # %w( a b c d e ).second # => "b"
  # ```
  #: () -> E?
  def second
    self[1]
  end

  # Equal to `self[2]`.
  #
  # ```
  # %w( a b c d e ).third # => "c"
  # ```
  #: () -> E?
  def third
    self[2]
  end

  # Equal to `self[3]`.
  #
  # ```
  # %w( a b c d e ).fourth # => "d"
  # ```
  #: () -> E?
  def fourth
    self[3]
  end

  # Equal to `self[4]`.
  #
  # ```
  # %w( a b c d e ).fifth # => "e"
  # ```
  #: () -> E?
  def fifth
    self[4]
  end

  # Equal to `self[41]`. Also known as accessing "the reddit".
  #
  # ```
  # (1..42).to_a.forty_two # => 42
  # ```
  #: () -> E?
  def forty_two
    self[41]
  end

  # Equal to `self[-3]`.
  #
  # ```
  # %w( a b c d e ).third_to_last # => "c"
  # ```
  #: () -> E?
  def third_to_last
    self[-3]
  end

  # Equal to `self[-2]`.
  #
  # ```
  # %w( a b c d e ).second_to_last # => "d"
  # ```
  #: () -> E?
  def second_to_last
    self[-2]
  end
end
