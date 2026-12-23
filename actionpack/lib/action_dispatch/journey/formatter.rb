# frozen_string_literal: true

require "action_controller/metal/exceptions"

module ActionDispatch
  # :stopdoc:
  module Journey
    # The Formatter class is used for formatting URLs. For example, parameters
    # passed to `url_for` in Rails will eventually call Formatter#generate.
    class Formatter
      # Holds the routes with the same required defaults, and the nodes for one
      # more default by its key and then its value.
      Node = Struct.new(:routes, :non_dispatchers, :children)
      EMPTY_NODE = Node.new(EMPTY_ARRAY, EMPTY_ARRAY, EMPTY_HASH).freeze
      private_constant :Node, :EMPTY_NODE

      NOT_GIVEN = Object.new.freeze
      private_constant :NOT_GIVEN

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
          options = options.dup
        end
        constraints = path_parameters.merge(options)
        missing_keys = nil

        match_route(name, constraints) do |route|
          parameterized_parts = extract_parameterized_parts(route, options, path_parameters)

          missing_keys = missing_keys(route, parameterized_parts)
          next if missing_keys && !missing_keys.empty?
          params = options.delete_if do |key, _|
            # top-level params' normal behavior of generating query_params should be
            # preserved even if the same key is also a bind_param
            parameterized_parts.key?(key) || route.defaults.key?(key) ||
              (path_params&.key?(key) && !original_options.key?(key))
          end

          defaults       = route.defaults
          required_parts = route.required_parts

          # After query param extraction, so empty values are consumed as path parts.
          parameterized_parts.delete_if do |key, value|
            value.to_s.blank? && !required_parts.include?(key)
          end

          route.parts.reverse_each do |key|
            break if defaults[key].nil? && parameterized_parts[key].present?
            next if parameterized_parts[key].to_s != defaults[key].to_s
            break if required_parts.include?(key)

            parameterized_parts.delete(key)
          end

          return RouteWithParams.new(route, parameterized_parts, params)
        end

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
          # Keep the prefix through the last supplied part, plus all required parts.
          parts = route.parts
          return {} if parts.empty?

          last_kept = parts.rindex { |part|
            (options.key?(part) || route.scope_options.key?(part)) && !(options[part].nil? && recall[part].nil?)
          }
          keys_to_keep = last_kept ? parts.take(last_kept + 1) | route.required_parts : route.required_parts

          unless options.instance_of?(Hash) && recall.instance_of?(Hash)
            options, recall = {}.merge(recall.merge(options)), {}
          end

          keys_to_keep.each_with_object({}) do |key, parameterized_parts|
            value = options.fetch(key) { recall[key] }.to_param
            parameterized_parts[key] = value unless value.nil?
          end
        end

        def named_routes
          routes.named_routes
        end

        def match_route(name, options)
          if named_routes.key?(name)
            yield named_routes[name]
          else
            # Defaults have Symbol keys, and indifferent access would find Strings.
            options = {}.merge(options) unless options.instance_of?(Hash)
            candidates = candidates(cache, options, [], dispatchers_only: !name)
            return if candidates.empty?

            supplied_keys = {}
            options.each { |k, v| supplied_keys[Symbol === k ? k.name : k.to_s] = true if v }

            # The best score comes first, and the first route of those with the same.
            count = self.routes.routes.size
            ranked = candidates.filter_map do |route|
              score = route.score(supplied_keys)
              [route.precedence - score * count, route] if score >= 0
            end
            ranked.sort_by!(&:first) if ranked.size > 1

            ranked.each { |_, route| yield route }
          end
        end

        # Adds the routes whose required defaults are all among the options to
        # +found+.
        def candidates(node, options, found, dispatchers_only:)
          found.concat(node.routes)
          found.concat(node.non_dispatchers) unless dispatchers_only

          node.children.each do |key, nodes|
            value = options.fetch(key, NOT_GIVEN)
            if !NOT_GIVEN.equal?(value) && child = nodes[value]
              candidates(child, options, found, dispatchers_only: dispatchers_only)
            end
          end

          found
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
          root = EMPTY_NODE.dup
          routes.routes.each do |route|
            leaf = route.required_defaults.inject(root) do |node, (key, value)|
              node.children = {} if node.children.empty?
              (node.children[key] ||= {})[value] ||= EMPTY_NODE.dup
            end
            # Rack applications and redirects are only candidates when a route name is
            # given, since we can't determine whether an options hash passed to url_for
            # matches them.
            group = route.dispatcher? ? :routes : :non_dispatchers
            leaf[group] = [] if leaf[group].empty?
            leaf[group] << route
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
