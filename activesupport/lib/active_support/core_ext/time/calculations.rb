# frozen_string_literal: true

require "time"

require "active_support/duration"
require "active_support/core_ext/time/conversions"
require "active_support/time_with_zone"
require "active_support/core_ext/time/zones"
require "active_support/core_ext/date_and_time/calculations"
require "active_support/core_ext/date/calculations"
require "active_support/core_ext/module/remove_method"

class Time
  include DateAndTime::Calculations

  COMMON_YEAR_DAYS_IN_MONTH = [nil, 31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31].freeze
  NOT_GIVEN = Object.new.freeze
  private_constant :NOT_GIVEN

  class << self
    # Overriding case equality method so that it returns `true` for ActiveSupport::TimeWithZone instances
    #
    #: (top) -> bool
    def ===(other)
      super || (self == Time && other.is_a?(ActiveSupport::TimeWithZone))
    end

    # Returns the number of days in the given month.
    # If no year is specified, it will use the current year.
    def days_in_month(month, year = NOT_GIVEN)
      if month == 2 && ::Date.gregorian_leap?(NOT_GIVEN.equal?(year) ? current.year : year)
        29
      else
        COMMON_YEAR_DAYS_IN_MONTH[month]
      end
    end

    # Returns the number of days in the given year.
    # If no year is specified, it will use the current year.
    def days_in_year(year = current.year)
      days_in_month(2, year) + 337
    end

    # Returns `Time.zone.now` when `Time.zone` or `config.time_zone` are set, otherwise just returns `Time.now`.
    #: () -> (ActiveSupport::TimeWithZone | ::Time)
    def current
      ::Time.zone ? ::Time.zone.now : ::Time.now
    end

    # Layers additional behavior on Time.at so that ActiveSupport::TimeWithZone and DateTime
    # instances can be used when called with a single argument
    def at_with_coercion(time_or_number, *args, **kwargs)
      return at_without_coercion(time_or_number, *args, **kwargs) unless args.empty? && kwargs.empty?

      case time_or_number
      when ActiveSupport::TimeWithZone
        at_without_coercion(time_or_number.to_r).getlocal
      when DateTime
        at_without_coercion(time_or_number.to_i + time_or_number.sec_fraction).getlocal
      else
        at_without_coercion(time_or_number)
      end
    end
    alias_method :at_without_coercion, :at
    alias_method :at, :at_with_coercion

    unless ::Time.respond_to?(:rfc3339)
      # Creates a `Time` instance from an RFC 3339 string.
      #
      # ```
      # Time.rfc3339('1999-12-31T14:00:00-10:00') # => 1999-12-31 14:00:00 -1000
      # ```
      #
      # If the time or offset components are missing then an `ArgumentError` will be raised.
      #
      # ```
      # Time.rfc3339('1999-12-31') # => ArgumentError: invalid date
      # ```
      #
      # Strings with the "Z" UTC designator or the "-00:00" offset return a UTC
      # time, matching Ruby's `Time.rfc3339`.
      #
      # ```
      # Time.rfc3339('1999-12-31T14:00:00Z').utc?      # => true
      # Time.rfc3339('1999-12-31T14:00:00-00:00').utc? # => true
      # ```
      def rfc3339(str)
        parts = Date._rfc3339(str)

        raise ArgumentError, "invalid date" if parts.empty?

        # Pass the zone string rather than the integer offset, so that "Z" and
        # "-00:00" return a UTC time, as they do in Ruby.
        Time.new(
          parts.fetch(:year),
          parts.fetch(:mon),
          parts.fetch(:mday),
          parts.fetch(:hour),
          parts.fetch(:min),
          parts.fetch(:sec) + parts.fetch(:sec_fraction, 0),
          parts.fetch(:zone).upcase
        )
      end
    end
  end

  # Returns the number of seconds since 00:00:00.
  #
  # ```
  # Time.new(2012, 8, 29,  0,  0,  0).seconds_since_midnight # => 0.0
  # Time.new(2012, 8, 29, 12, 34, 56).seconds_since_midnight # => 45296.0
  # Time.new(2012, 8, 29, 23, 59, 59).seconds_since_midnight # => 86399.0
  # ```
  def seconds_since_midnight
    to_i - change(hour: 0).to_i + (usec / 1.0e+6)
  end

  # Returns the number of seconds until 23:59:59.
  #
  # ```
  # Time.new(2012, 8, 29,  0,  0,  0).seconds_until_end_of_day # => 86399
  # Time.new(2012, 8, 29, 12, 34, 56).seconds_until_end_of_day # => 41103
  # Time.new(2012, 8, 29, 23, 59, 59).seconds_until_end_of_day # => 0
  # ```
  def seconds_until_end_of_day
    end_of_day.to_i - to_i
  end

  # Returns the fraction of a second as a `Rational`
  #
  # ```
  # Time.new(2012, 8, 29, 0, 0, 0.5).sec_fraction # => (1/2)
  # ```
  def sec_fraction
    subsec
  end

  # Returns a new Time where one or more of the elements have been changed according
  # to the `options` parameter. The time options (`:hour`, `:min`,
  # `:sec`, `:usec`, `:nsec`) reset cascadingly, so if only
  # the hour is passed, then minute, sec, usec, and nsec is set to 0. If the hour
  # and minute is passed, then sec, usec, and nsec is set to 0. The `options` parameter
  # takes a hash with any of these keys: `:year`, `:month`, `:day`,
  # `:hour`, `:min`, `:sec`, `:usec`, `:nsec`,
  # `:offset`. Pass either `:usec` or `:nsec`, not both.
  #
  # ```
  # Time.new(2012, 8, 29, 22, 35, 0).change(day: 1)              # => Time.new(2012, 8, 1, 22, 35, 0)
  # Time.new(2012, 8, 29, 22, 35, 0).change(year: 1981, day: 1)  # => Time.new(1981, 8, 1, 22, 35, 0)
  # Time.new(2012, 8, 29, 22, 35, 0).change(year: 1981, hour: 0) # => Time.new(1981, 8, 29, 0, 0, 0)
  # ```
  def change(options)
    new_year   = options.fetch(:year, year)
    new_month  = options.fetch(:month, month)
    new_day    = options.fetch(:day, day)
    new_hour   = options.fetch(:hour, hour)
    new_min    = options.fetch(:min, options[:hour] ? 0 : min)
    new_sec    = options.fetch(:sec, (options[:hour] || options[:min]) ? 0 : sec)
    new_offset = options.fetch(:offset, nil)

    if new_nsec = options[:nsec]
      raise ArgumentError, "Can't change both :nsec and :usec at the same time: #{options.inspect}" if options[:usec]
      new_usec = Rational(new_nsec, 1000)
    else
      new_usec = options.fetch(:usec, (options[:hour] || options[:min] || options[:sec] || nsec == 0) ? 0 : Rational(nsec, 1000))
    end

    raise ArgumentError, "argument out of range" if new_usec >= 1000000

    unless new_usec == 0
      if !new_offset && utc? && new_usec > 0 && new_sec.is_a?(Integer)
        # Time.utc builds a time several times faster from Integer seconds and
        # separate microseconds than from Rational seconds. Both give the same
        # time as long as the seconds have no fraction of their own, which
        # Time.utc would drop, and the microseconds are not negative.
        return ::Time.utc(new_year, new_month, new_day, new_hour, new_min, new_sec, new_usec)
      end

      new_sec += Rational(new_usec, 1000000)
    end

    if new_offset
      ::Time.new(new_year, new_month, new_day, new_hour, new_min, new_sec, new_offset)
    elsif utc?
      ::Time.utc(new_year, new_month, new_day, new_hour, new_min, new_sec)
    elsif zone.respond_to?(:utc_to_local)
      # Prefer this time's offset, so a repeated hour keeps the occurrence it is in.
      new_time = (::Time.utc(new_year, new_month, new_day, new_hour, new_min, new_sec) - utc_offset).getlocal(zone)
      if new_time.utc_offset == utc_offset
        new_time
      else
        ::Time.new(new_year, new_month, new_day, new_hour, new_min, new_sec, zone)
      end
    elsif zone
      ::Time.local(new_sec, new_min, new_hour, new_day, new_month, new_year, nil, nil, isdst, nil)
    else
      ::Time.new(new_year, new_month, new_day, new_hour, new_min, new_sec, utc_offset)
    end
  end

  # Uses Date to provide precise Time calculations for years, months, and days
  # according to the proleptic Gregorian calendar. The `options` parameter
  # takes a hash with any of these keys: `:years`, `:months`,
  # `:weeks`, `:days`, `:hours`, `:minutes`,
  # `:seconds`.
  #
  # ```
  # Time.new(2015, 8, 1, 14, 35, 0).advance(seconds: 1) # => 2015-08-01 14:35:01 -0700
  # Time.new(2015, 8, 1, 14, 35, 0).advance(minutes: 1) # => 2015-08-01 14:36:00 -0700
  # Time.new(2015, 8, 1, 14, 35, 0).advance(hours: 1)   # => 2015-08-01 15:35:00 -0700
  # Time.new(2015, 8, 1, 14, 35, 0).advance(days: 1)    # => 2015-08-02 14:35:00 -0700
  # Time.new(2015, 8, 1, 14, 35, 0).advance(weeks: 1)   # => 2015-08-08 14:35:00 -0700
  # ```
  #
  # Just like Date#advance, increments are applied in order of time units from
  # largest to smallest. This order can affect the result around the end of a
  # month.
  def advance(options)
    if utc? && advanced = advance_utc_by_whole_days(options)
      return advanced
    end

    options = options.dup
    unless options[:weeks].nil?
      options[:weeks], partial_weeks = options[:weeks].divmod(1)
      options[:days] = options.fetch(:days, 0) + 7 * partial_weeks
    end

    unless options[:days].nil?
      options[:days], partial_days = options[:days].divmod(1)
      options[:hours] = options.fetch(:hours, 0) + 24 * partial_days
    end

    d = to_date.gregorian.advance(options)
    time_advanced_by_date = change(year: d.year, month: d.month, day: d.day)
    seconds_to_advance = \
      options.fetch(:seconds, 0) +
      options.fetch(:minutes, 0) * 60 +
      options.fetch(:hours, 0) * 3600

    if seconds_to_advance.zero?
      time_advanced_by_date
    else
      time_advanced_by_date.since(seconds_to_advance)
    end
  end

  # Returns a new Time representing the time a number of seconds ago, this is basically a wrapper around the Numeric extension
  def ago(seconds)
    since(-seconds)
  end

  # Returns a new Time representing the time a number of seconds since the instance time
  def since(seconds)
    self + seconds
  end
  alias :in :since

  # Returns a new Time representing the start of the day (0:00)
  def beginning_of_day
    utc? ? ::Time.utc(year, month, day) : change(hour: 0)
  end
  alias :midnight :beginning_of_day
  alias :at_midnight :beginning_of_day
  alias :at_beginning_of_day :beginning_of_day

  # Returns a new Time representing the middle of the day (12:00)
  def middle_of_day
    change(hour: 12)
  end
  alias :midday :middle_of_day
  alias :noon :middle_of_day
  alias :at_midday :middle_of_day
  alias :at_noon :middle_of_day
  alias :at_middle_of_day :middle_of_day

  # Returns a new Time representing the end of the day, 23:59:59.999999
  def end_of_day
    return utc_at(::Time.utc(year, month, day, 23, 59, 59).to_i, 999_999_999) if utc?

    change(
      hour: 23,
      min: 59,
      sec: 59,
      usec: Rational(999999999, 1000)
    )
  end
  alias :at_end_of_day :end_of_day

  # Returns a new Time representing the start of the hour (x:00)
  def beginning_of_hour
    change(min: 0)
  end
  alias :at_beginning_of_hour :beginning_of_hour

  # Returns a new Time representing the end of the hour, x:59:59.999999
  def end_of_hour
    change(
      min: 59,
      sec: 59,
      usec: Rational(999999999, 1000)
    )
  end
  alias :at_end_of_hour :end_of_hour

  # Returns a new Time representing the start of the minute (x:xx:00)
  def beginning_of_minute
    change(sec: 0)
  end
  alias :at_beginning_of_minute :beginning_of_minute

  # Returns a new Time representing the end of the minute, x:xx:59.999999
  def end_of_minute
    change(
      sec: 59,
      usec: Rational(999999999, 1000)
    )
  end
  alias :at_end_of_minute :end_of_minute

  def plus_with_duration(other) # :nodoc:
    if ActiveSupport::Duration === other
      other.since(self)
    else
      plus_without_duration(other)
    end
  end
  alias_method :plus_without_duration, :+
  alias_method :+, :plus_with_duration

  def minus_with_duration(other) # :nodoc:
    if ActiveSupport::Duration === other
      other.until(self)
    else
      minus_without_duration(other)
    end
  end
  alias_method :minus_without_duration, :-
  alias_method :-, :minus_with_duration

  # Time#- can also be used to determine the number of seconds between two Time instances.
  # We're layering on additional behavior so that ActiveSupport::TimeWithZone instances
  # are coerced into values that Time#- will recognize
  def minus_with_coercion(other)
    other = other.comparable_time if other.respond_to?(:comparable_time)
    if other.is_a?(DateTime)
      # Prefer an exact rational difference: Float (to_f) cannot represent every
      # microsecond, so sub-second DateTime values lost precision (same class of
      # issue as Time.at with DateTime). The difference is returned as a Float
      # to match Time#-(Time) and ActiveSupport::TimeWithZone#-(DateTime).
      (to_r - other.to_i - other.sec_fraction).to_f
    else
      minus_without_coercion(other)
    end
  end
  alias_method :minus_without_coercion, :-
  alias_method :-, :minus_with_coercion # rubocop:disable Lint/DuplicateMethods

  # Layers additional behavior on Time#<=> so that DateTime and ActiveSupport::TimeWithZone instances
  # can be chronologically compared with a Time
  def compare_with_coercion(other)
    # we're avoiding Time#to_datetime and Time#to_time because they're expensive
    if other.class == Time
      compare_without_coercion(other)
    elsif other.is_a?(Time)
      # also avoid ActiveSupport::TimeWithZone#to_time before Rails 8.0
      if other.respond_to?(:comparable_time)
        compare_without_coercion(other.comparable_time)
      else
        compare_without_coercion(other.to_time)
      end
    else
      to_datetime <=> other
    end
  end
  alias_method :compare_without_coercion, :<=>
  alias_method :<=>, :compare_with_coercion

  # Layers additional behavior on Time#eql? so that ActiveSupport::TimeWithZone instances
  # can be eql? to an equivalent Time
  #
  #: (top) -> bool
  def eql_with_coercion(other)
    # if other is an ActiveSupport::TimeWithZone, coerce a Time instance from it so we can do eql? comparison
    other = other.comparable_time if other.respond_to?(:comparable_time)
    eql_without_coercion(other)
  end
  alias_method :eql_without_coercion, :eql?
  alias_method :eql?, :eql_with_coercion

  # Returns a new time the specified number of days ago.
  def prev_day(days = 1)
    advance(days: -days)
  end

  # Returns a new time the specified number of days in the future.
  def next_day(days = 1)
    advance(days: days)
  end

  # Returns a new time the specified number of months ago.
  def prev_month(months = 1)
    advance(months: -months)
  end

  # Returns a new time the specified number of months in the future.
  def next_month(months = 1)
    advance(months: months)
  end

  # Returns a new time the specified number of years ago.
  def prev_year(years = 1)
    advance(years: -years)
  end

  # Returns a new time the specified number of years in the future.
  def next_year(years = 1)
    advance(years: years)
  end

  private
    # Does the work of #advance without a Date for a whole number of days, weeks,
    # months or years. Returns nil for other options.
    def advance_utc_by_whole_days(options)
      return unless options.size == 1

      if days = options[:days] || options[:weeks]&.*(7)
        utc_at(to_i + days * 86400, nsec) if Integer === days
      elsif months = options[:months] || options[:years]&.*(12)
        if Integer === months
          new_year, new_month = (year * 12 + month - 1 + months).divmod(12)
          new_month += 1
          new_day = [day, ::Time.days_in_month(new_month, new_year)].min
          utc_at(::Time.utc(new_year, new_month, new_day, hour, min, sec).to_i, nsec)
        end
      end
    end

    def utc_at(seconds, nsec)
      ::Time.at_without_coercion(seconds, nsec, :nsec).utc
    end
end
