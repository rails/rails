# frozen_string_literal: true

require "action_controller/metal/exceptions"

module ActionDispatch
  # :stopdoc:
  module Journey
    # The Formatter class is used for formatting URLs. For example, parameters
    # passed to `url_for` in Rails will eventually call Formatter#generate.
    class Formatter
      attr_reader :routes

      def initialize(routes)
        @routes = routes
        @cache  = nil
      end

      class RouteWithParams
        attr_reader :params

        def initialize(route, parameterized_parts, params)
          @route = route
          @parameterized_parts = parameterized_parts
          @params = params
        end

        def path(_)
          @route.format(@parameterized_parts)
        end
      end

      class MissingRoute
        attr_reader :routes, :name, :constraints, :missing_keys, :unmatched_keys

        def initialize(constraints, missing_keys, unmatched_keys, routes, name)
          @constraints = constraints
          @missing_keys = missing_keys
          @unmatched_keys = unmatched_keys
          @routes = routes
          @name = name
        end

        def path(method_name)
          raise ActionController::UrlGenerationError.new(message, routes, name, method_name)
        end

        def params
          path("unknown")
        end

        def message
          message = +"No route matches #{Hash[constraints.sort_by { |k, v| k.to_s }].inspect}"
          message << ", missing required keys: #{missing_keys.sort.inspect}" if missing_keys && !missing_keys.empty?
          message << ", possible unmatched constraints: #{unmatched_keys.sort.inspect}" if unmatched_keys && !unmatched_keys.empty?
          message
        end
      end

      def generate(name, options, path_parameters)
        path_params = options.delete(:path_params)
        if path_params.is_a?(Hash)
          original_options = options
          options = path_params.merge(options)
        else
          path_params = nil
        end

        named_route = name && named_routes[name]
        constraints = path_parameters.merge(options) unless named_route
        missing_keys = nil

        match_route(name, named_route, constraints) do |route|
          parameterized_parts = extract_parameterized_parts(route, options, path_parameters)

          missing_keys = missing_keys(route, parameterized_parts)
          next if missing_keys && !missing_keys.empty?

          defaults = route.defaults
          params = {}
          unless options.empty?
            options.each do |key, value|
              # top-level params' normal behavior of generating query_params should be
              # preserved even if the same key is also a bind_param
              next if parameterized_parts.key?(key) || defaults.key?(key) ||
                (path_params&.key?(key) && !original_options.key?(key))

              params[key] = value
            end
          end

          unless parameterized_parts.empty?
            required_parts = route.required_parts

            # After query param extraction, so empty values are consumed as path parts.
            parameterized_parts.delete_if do |key, value|
              !required_parts.include?(key) && value.to_s.blank?
            end

            route.parts.reverse_each do |key|
              default = defaults[key]
              val = parameterized_parts[key]
              break if default.nil? && val.present?
              next if val.to_s != default.to_s
              break if required_parts.include?(key)

              parameterized_parts.delete(key)
            end
          end

          return RouteWithParams.new(route, parameterized_parts, params)
        end

        constraints ||= path_parameters.merge(options)
        unmatched_keys = (missing_keys || []) & constraints.keys
        missing_keys = (missing_keys || []) - unmatched_keys

        MissingRoute.new(constraints, missing_keys, unmatched_keys, routes, name)
      end

      def clear
        @cache = nil
      end

      def eager_load!
        cache
        nil
      end

      def freeze
        eager_load!

        super
      end

      private
        def extract_parameterized_parts(route, options, recall)
          parts = route.parts
          return {} if parts.empty?

          # Keep the prefix through the last supplied part, plus all required parts.
          scope_options = route.scope_options
          last_kept = parts.size - 1
          while last_kept >= 0
            part = parts[last_kept]
            if (options.key?(part) || scope_options.key?(part)) && !(options[part].nil? && recall[part].nil?)
              break
            end
            last_kept -= 1
          end

          required_parts = route.required_parts
          parameterized_parts = {}
          index = 0
          parts_size = parts.size
          while index < parts_size
            part = parts[index]
            if index <= last_kept || required_parts.include?(part)
              if options.key?(part)
                value = options[part]
              elsif recall.key?(part)
                value = recall[part]
              else
                index += 1
                next
              end

              param = value.to_param
              parameterized_parts[part] = param unless param.nil?
            end
            index += 1
          end

          parameterized_parts
        end

        def named_routes
          routes.named_routes
        end

        def match_route(name, named_route, options)
          if named_route
            yield named_route
          else
            routes = non_recursive(cache, options, dispatchers_only: !name)

            supplied_keys = {}
            options.each do |k, v|
              supplied_keys[k.to_s] = true if v
            end

            if routes.size == 1
              route = routes[0][1]
              yield route if route.score(supplied_keys) >= 0
              return
            end

            hash = routes.group_by { |_, r| r.score(supplied_keys) }

            hash.keys.sort.reverse_each do |score|
              break if score < 0

              hash[score].sort_by { |i, _| i }.each do |_, route|
                yield route
              end
            end
          end
        end

        def non_recursive(cache, options, dispatchers_only:)
          routes = []
          queue  = [cache]
          pairs  = nil

          while queue.any?
            c = queue.shift
            has_routes = c.key?(:___routes)
            routes.concat(c[:___routes]) if has_routes
            has_non_dispatchers = c.key?(:___non_dispatchers)
            routes.concat(c[:___non_dispatchers]) if !dispatchers_only && has_non_dispatchers

            child_count = c.size - (has_routes ? 1 : 0) - (has_non_dispatchers ? 1 : 0)
            next if child_count == 0

            pairs ||= options.to_a
            pairs.each do |pair|
              queue << c[pair] if c.key?(pair)
            end
          end

          routes
        end

        # Returns an array populated with missing keys if any are present.
        def missing_keys(route, parts)
          missing_keys = nil
          tests = route.path.requirements_for_missing_keys_check
          route.required_parts.each { |key|
            case tests[key]
            when nil
              unless parts[key]
                missing_keys ||= []
                missing_keys << key
              end
            else
              unless tests[key].match?(parts[key])
                missing_keys ||= []
                missing_keys << key
              end
            end
          }
          missing_keys
        end

        def build_cache
          root = { ___routes: [] }
          routes.routes.each_with_index do |route, i|
            leaf = route.required_defaults.inject(root) do |h, tuple|
              h[tuple] ||= {}
            end
            # Rack applications and redirects are only candidates when a route name is
            # given, since we can't determine whether an options hash passed to url_for
            # matches them.
            bucket = route.dispatcher? ? :___routes : :___non_dispatchers
            (leaf[bucket] ||= []) << [i, route]
          end
          root
        end

        def cache
          @cache ||= build_cache
        end
    end
  end
  # :startdoc:
end
