# frozen_string_literal: true

require "action_dispatch/http/filter_parameters"

module ActionDispatch
  module Http
    module FilterRedirect
      FILTERED = "[FILTERED]" # :nodoc:

      def filtered_location # :nodoc:
        if location_filter_match?
          FILTERED
        else
          parameter_filtered_location
        end
      end

    private
      def location_filters
        if request
          request.get_header("action_dispatch.redirect_filter") || []
        else
          []
        end
      end

      def location_filter_match?
        location_filters.any? do |filter|
          if String === filter
            location.include?(filter)
          elsif Regexp === filter
            location.match?(filter)
          end
        end
      end

      def parameter_filtered_location
        # Without a query there are no parameters to filter.
        return location.dup if URL::PLAIN_HTTP_URL.match?(location)

        uri = URI.parse(location)
        unless uri.query.nil? || uri.query.empty?
          uri.query = FilterParameters.filter_query_string(uri.query, request.parameter_filter)
        end
        uri.to_s
      rescue ArgumentError, URI::Error
        FILTERED
      end
    end
  end
end
