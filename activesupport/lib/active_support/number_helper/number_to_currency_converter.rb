# frozen_string_literal: true

require "active_support/number_helper/number_converter"

module ActiveSupport
  module NumberHelper
    class NumberToCurrencyConverter < NumberConverter # :nodoc:
      self.namespace = :currency

      def convert
        format = options[:format]

        number_d = valid_bigdecimal
        if number_d
          # Round the signed value. Taking the absolute value first makes
          # asymmetric modes (:ceiling, :floor, :up, :down) round in the
          # wrong direction, and a half-up cutoff picks the negative format
          # for amounts that round to zero.
          number_s = NumberToRoundedConverter.convert_with_resolved_options(number_d, options)
          absolute_s = number_s.delete_prefix("-")
          if absolute_s != number_s
            number_s = absolute_s
            format = options[:negative_format] unless zero_without_sign?(number_s)
          end
        else
          number_s = number.to_s.strip
          format = options[:negative_format] if number_s.sub!(/^-/, "")
        end

        format.gsub("%n", number_s).gsub("%u", options[:unit])
      end

      private
        # "0", "0.00", and "0,00" are zero. A rounded negative zero must not
        # use the negative format.
        def zero_without_sign?(number_string)
          separator = Regexp.escape(options[:separator])
          number_string.match?(/\A0+(?:#{separator}0+)?\z/)
        end

        def options
          @options ||= begin
            defaults = default_format_options.merge(i18n_opts)
            # Override negative format if format options are given
            defaults[:negative_format] = "-#{opts[:format]}" if opts[:format]
            defaults.merge!(opts)
          end
        end

        def i18n_opts
          # Set International negative format if it does not exist
          i18n = i18n_format_options
          i18n[:negative_format] ||= "-#{i18n[:format]}" if i18n[:format]
          i18n
        end
    end
  end
end
