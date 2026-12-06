# frozen_string_literal: true

require "bigdecimal"

module ActiveSupport
  class Duration
    # Serializes duration to string according to ISO 8601 Duration format.
    class ISO8601Serializer # :nodoc:
      DATE_COMPONENTS = %i(years months days).freeze
      # Each part that a fraction can be carried from, the part it goes to,
      # how many of that part make up one of the larger, and all smaller parts.
      FRACTION_CARRIES = [
        [:weeks, :days, 7, %i(days hours minutes seconds).freeze],
        [:days, :hours, 24, %i(hours minutes seconds).freeze],
        [:hours, :minutes, 60, %i(minutes seconds).freeze],
        [:minutes, :seconds, 60, %i(seconds).freeze],
      ].freeze

      def initialize(duration, precision: nil)
        @duration = duration
        @precision = precision
      end

      # Builds and returns output string.
      def serialize
        parts = normalize
        return "PT0S" if parts.empty?

        output = +"P"
        output << "#{format_number(parts[:years])}Y"   if parts.key?(:years)
        output << "#{format_number(parts[:months])}M"  if parts.key?(:months)
        output << "#{format_number(parts[:days])}D"    if parts.key?(:days)
        output << "#{format_number(parts[:weeks])}W"   if parts.key?(:weeks)
        time = +""
        time << "#{format_number(parts[:hours])}H"     if parts.key?(:hours)
        time << "#{format_number(parts[:minutes])}M"   if parts.key?(:minutes)
        if parts.key?(:seconds)
          time << "#{format_seconds(parts[:seconds])}S"
        end
        output << "T#{time}" unless time.empty?
        output
      end

      private
        # Return pair of duration's parts and whole duration sign.
        # Parts are summarized (as they can become repetitive due to addition, etc).
        # Zero parts are removed as not significant.
        def normalize
          parts = @duration.parts.each_with_object(Hash.new(0)) do |(k, v), p|
            p[k] += v  unless v.zero?
          end

          # Convert weeks to days and remove weeks if mixed with date parts
          if week_mixed_with_date?(parts)
            parts[:days] += parts.delete(:weeks) * SECONDS_PER_WEEK / SECONDS_PER_DAY
          end

          carry_fractions(parts)
          parts
        end

        # ISO 8601 only allows the smallest part to have a fraction, so the
        # fraction of a larger part is moved into the next smaller one, taking
        # a week as 7 days and a day as 24 hours, as Time#advance does. Weeks
        # can't be written next to days, so they all become days. Years and
        # months have no fixed size and are left as they are.
        def carry_fractions(parts)
          FRACTION_CARRIES.each do |unit, smaller, ratio, smaller_units|
            number = parts[unit]
            next unless fractional?(number) && smaller_units.any? { |smaller_unit| parts.key?(smaller_unit) }

            # Work with exact fractions. A float is read with the digits of
            # Float#to_s, so 1.1 carries 0.1 and not 0.10000000000000009.
            number = number.is_a?(Float) ? Rational(number.to_s) : number.to_r
            whole = unit == :weeks ? 0 : number.truncate
            fraction = number - whole
            set_part(parts, unit, whole)

            carried = parts[smaller] + fraction * ratio
            carried = carried.to_i if carried.is_a?(Rational) && carried.denominator == 1
            set_part(parts, smaller, carried)
          end
        end

        def set_part(parts, unit, number)
          if number.zero?
            parts.delete(unit)
          else
            parts[unit] = number
          end
        end

        def fractional?(number)
          (!number.is_a?(Float) || number.finite?) && number % 1 != 0
        end

        def week_mixed_with_date?(parts)
          parts.key?(:weeks) && parts.keys.intersect?(DATE_COMPONENTS)
        end

        def format_seconds(seconds)
          if @precision
            sprintf("%0.0#{@precision}f", seconds)
          else
            format_number(seconds)
          end
        end

        # Float#to_s uses scientific notation for very small and very large values
        # (e.g. "5.0e-05") and Rational#to_s writes a fraction ("3/2"), neither of
        # which is valid in ISO 8601.
        def format_number(number)
          case number
          when Integer
            number
          when Float
            str = number.to_s
            if str.include?("e")
              BigDecimal(str).to_s("F")
            else
              str
            end
          when Rational
            format_number(number.to_f)
          else
            number.to_s
          end
        end
    end
  end
end
