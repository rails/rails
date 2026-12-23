# frozen_string_literal: true

require "action_dispatch/journey"
require "active_support/core_ext/object/to_query"
require "active_support/core_ext/module/redefine_method"
require "active_support/core_ext/module/remove_method"
require "active_support/core_ext/array/extract_options"
require "active_support/hash_with_indifferent_access"
require "action_controller/metal/exceptions"
require "action_dispatch/routing/endpoint"

module ActionDispatch
  module Routing
    # The RouteSet contains a collection of Route instances, representing the routes
    # typically defined in `config/routes.rb`.
    class RouteSet
      # Returns a Route matching the given requirements, or `nil` if none are found.
      #
      # This is intended for use by tools such as Language Servers.
      #
      # Given the routes are defined as:
      #
      #   resources :posts
      #
      # Then the following will return the Route for the `show` action:
      #
      #   Rails.application.routes.from_requirements(controller: "posts", action: "show")
      def from_requirements(requirements)
        routes.find { |route| route.requirements == requirements }
      end
      # :enddoc:

      # Since the router holds references to many parts of the system like engines,
      # controllers and the application itself, inspecting the route set can actually
      # be really slow, therefore we default alias inspect to to_s.
      alias inspect to_s

      class Dispatcher < Routing::Endpoint
        #: () -> bool
        def dispatcher?; true; end

        def serve(req)
          params     = req.path_parameters
          controller = controller req
          res        = controller.make_response! req
          dispatch(controller, params[:action], req, res)
        end

        private
          def controller(req)
            req.controller_class
          end

          def dispatch(controller, action, req, res)
            controller.dispatch(action, req, res)
          end
      end

      DISPATCHER = Dispatcher.new.freeze # :nodoc:

      class StaticDispatcher < Dispatcher
        def initialize(controller_class)
          @controller_class = controller_class
        end

        private
          def controller(_); @controller_class; end
      end

      # A NamedRouteCollection instance is a collection of named routes, and also
      # maintains an anonymous module that can be used to install helpers for the
      # named routes.
      class NamedRouteCollection
        include Enumerable
        attr_reader :routes, :url_helpers_module, :path_helpers_module
        private :routes

        #: () -> void
        def initialize
          @routes = {}
          @path_helpers = Set.new
          @url_helpers = Set.new
          @url_helpers_module  = Module.new
          @path_helpers_module = Module.new
        end

        #: (Symbol) -> bool
        def route_defined?(name)
          key = name.to_sym
          @path_helpers.include?(key) || @url_helpers.include?(key)
        end

        def helper_names
          @path_helpers.map(&:to_s) + @url_helpers.map(&:to_s)
        end

        def helper_name_symbols # :nodoc:
          @path_helpers.to_a + @url_helpers.to_a
        end

        def clear!
          @path_helpers.each do |helper|
            @path_helpers_module.remove_method helper
          end

          @url_helpers.each do |helper|
            @url_helpers_module.remove_method helper
          end

          @routes.clear
          @path_helpers.clear
          @url_helpers.clear
        end

        def add(name, route)
          key       = name.to_sym
          path_name = :"#{name}_path"
          url_name  = :"#{name}_url"

          if routes.key? key
            @path_helpers_module.undef_method path_name
            @url_helpers_module.undef_method url_name
          end
          routes[key] = route

          helper = UrlHelper.create(route, route.defaults, name)
          define_url_helper @path_helpers_module, path_name, helper, PATH
          define_url_helper @url_helpers_module, url_name, helper, UNKNOWN

          @path_helpers << path_name
          @url_helpers << url_name
        end

        def get(name)
          routes[name.to_sym]
        end

        def key?(name)
          return unless name
          routes.key? name.to_sym
        end

        alias []=   add
        alias []    get
        alias clear clear!

        def each(&block)
          routes.each(&block)
          self
        end

        def names
          routes.keys
        end

        def length
          routes.length
        end

        # Given a `name`, defines name_path and name_url helpers. Used by 'direct',
        # 'resolve', and 'polymorphic' route helpers.
        def add_url_helper(name, defaults, &block)
          helper = CustomUrlHelper.new(name, defaults, &block)
          path_name = :"#{name}_path"
          url_name = :"#{name}_url"

          @path_helpers_module.module_eval do
            redefine_method(path_name) do |*args|
              helper.call(self, args, true)
            end
          end

          @url_helpers_module.module_eval do
            redefine_method(url_name) do |*args|
              helper.call(self, args, false)
            end
          end

          @path_helpers << path_name
          @url_helpers << url_name

          self
        end

        class UrlHelper
          def self.create(route, options, route_name)
            helper = if optimize_helper?(route)
              OptimizedUrlHelper.new(route, options, route_name)
            else
              new(route, options, route_name)
            end

            ActiveSupport::Ractors.try_make_shareable(helper)
          end

          #: (ActionDispatch::Journey::Route) -> bool
          def self.optimize_helper?(route)
            return false if route.glob? && !route.positional_parts
            # A route with requirements is optimized only without optional segments
            # other than the format, which the general path fills from the current
            # request.
            route.path.requirements.empty? || (route.segment_keys - route.required_parts - [:format]).empty?
          end

          attr_reader :route_name

          class OptimizedUrlHelper < UrlHelper
            # URL options that a path depends on, besides the route's segments.
            PATH_OPTIONS = [:script_name, :original_script_name, :trailing_slash, :anchor, :params].freeze

            # Options the general path reads besides the route's segments and defaults.
            GENERAL_PATH_OPTIONS = [:controller, :action, :params, :path_params, :_recall, :user, :password].freeze

            attr_reader :arg_size

            def initialize(route, options, route_name)
              super
              @required_parts = @route.required_parts
              @arg_size       = @required_parts.size
              # The general path omits a format equal to the route's default, and fills
              # optional segments before the format from the current request.
              @glob = route.glob?
              @format_optimizable = !@glob && !route.defaults.key?(:format) && @segment_keys - @required_parts == [:format]
              # As in the general path, a trailing slash isn't added after a format,
              # including a format passed as a required segment.
              @format_required = @required_parts.include?(:format)
              # With options, the general path assigns positional arguments to all
              # segment keys in order, so an optional segment before a required one
              # (as in <tt>scope "(:locale)"</tt>) would take the first argument.
              @options_optimizable = @segment_keys.first(@arg_size) == @required_parts &&
                !@segment_keys.intersect?(RESERVED_OPTIONS)
              # As in the general path, only required segments are checked against
              # the route's requirements.
              @requirements = route.path.requirements_for_missing_keys_check.slice(*@required_parts)
              @requirements = nil if @requirements.empty?
              # A path made of literals and the required segments is built straight from
              # the arguments: these are its literals, and each segment's argument index.
              @path_parts = route.positional_parts
              @path_requirements = @requirements && @required_parts.map { |part| @requirements[part] }
              # Without URL options among its defaults, the route takes them only from the
              # context, so a call without options builds its URL from them directly.
              @plain_path = @path_parts && @options_optimizable && !@options.keys.intersect?(RESERVED_OPTIONS + [:user, :password])
            end

            def call(t, method_name, args, inner_options, url_strategy)
              if args.size == arg_size && (optimizable = optimizable_options(inner_options)) && optimize_routes_generation?(t) &&
                  (@options_optimizable || !default_url_options?(t))
                if @plain_path && optimizable == :query && (url = plain_url(t, args, inner_options, url_strategy))
                  return url
                end

                options = t.url_options.merge @options
                # As in RouteSet#url_for, the route set's default URL options come last.
                route_set_defaults = t._routes.default_url_options
                options = route_set_defaults.merge(options) unless route_set_defaults.empty?
                format = inner_options && inner_options[:format]
                path = optimized_helper(args, format)
                if path.nil?
                  # With options or default URL options, the general path handles a
                  # missing argument, as it does any argument that fails a requirement.
                  return super if inner_options || @requirements || @glob || default_url_options?(t)
                  raise_generation_error(args)
                end
                merge_url_and_query_options!(options, inner_options) if inner_options && !sole_format?(inner_options)
                path << "/" if options[:trailing_slash] && !format && !@format_required && !options[:format] && !path.end_with?("/")
                options[:path] = path

                original_script_name = options.delete(:original_script_name)
                script_name = t._routes.find_script_name(options)

                if original_script_name
                  script_name = original_script_name + script_name
                end

                options[:script_name] = script_name

                url_strategy.call options
              else
                super
              end
            end

            private
              # Returns +:query+ if there is nothing but query parameters in the options,
              # +:url+ if there are other options that don't take the general path, and
              # +nil+ otherwise.
              def optimizable_options(inner_options)
                return :query if inner_options.nil?
                return unless @options_optimizable
                # The general path adds a format with a string key to the query string.
                # Indifferent access, as in permitted params, would also find it here.
                return if inner_options.is_a?(ActiveSupport::HashWithIndifferentAccess) && inner_options.key?(:format)

                result = :query
                inner_options.each do |key, value|
                  if key == :format
                    return unless @format_optimizable && value
                    result = :url
                  elsif general_path_option?(key)
                    return
                  elsif result == :query && RESERVED_OPTIONS.include?(key)
                    result = :url
                  end
                end
                result
              end

              def sole_format?(inner_options)
                inner_options.size == 1 && inner_options.key?(:format)
              end

              def general_path_option?(key)
                @segment_keys.include?(key) || @options.key?(key) || GENERAL_PATH_OPTIONS.include?(key)
              end

              # As in the general path, every other option becomes a query parameter.
              def merge_url_and_query_options!(options, inner_options)
                query_params = nil
                inner_options.each do |key, value|
                  if key == :format || RESERVED_OPTIONS.include?(key)
                    options[key] = value
                  else
                    (query_params ||= {})[key] = value
                  end
                end
                options[:params] = query_params if query_params
              end

              # The URL as the general path builds it, straight from the context's URL
              # options, when they have nothing but a script name to add to the path.
              def plain_url(t, args, query_params, url_strategy)
                path_only = url_strategy.equal?(PATH)
                return unless path_only || url_strategy.equal?(UNKNOWN)

                options = t.url_options
                return if options.key?(:trailing_slash) || options.key?(:anchor) || options.key?(:params)
                routes = t._routes
                route_set_defaults = routes.default_url_options
                unless route_set_defaults.empty?
                  return if PATH_OPTIONS.any? { |key| route_set_defaults.key?(key) }
                  # As in RouteSet#url_for, the route set's default URL options come last.
                  options = route_set_defaults.merge(options) unless path_only
                end

                original_script_name = options[:original_script_name]
                script_name = options[:script_name] || routes.relative_url_root || ""
                script_name = original_script_name + script_name if original_script_name

                path = append_path(script_name.to_s.chomp("/"), args)
                ActionDispatch::Http::URL.add_params(path, query_params) if path && query_params

                if path.nil? || path_only || options[:only_path]
                  path
                else
                  ActionDispatch::Http::URL.full_url_for(options, path)
                end
              end

              # Appends the path to +buffer+, or returns +nil+ for an argument that is
              # missing or fails a requirement, as #optimized_helper does.
              def append_path(buffer, args)
                @path_parts.each do |part|
                  if String === part
                    buffer << part
                  else
                    value = args[part].to_param
                    return if value.nil? || (@glob && !(String === value)) || value.empty?
                    return if @path_requirements && (test = @path_requirements[part]) && !test.match?(value)
                    buffer << (part < 0 ? Journey::Router::Utils.escape_path(value) : Journey::Router::Utils.escape_segment(value))
                  end
                end
                buffer
              end

              def optimized_helper(args, format = nil)
                # As in the general path, a blank format is dropped rather than
                # rendered as a trailing dot.
                format = format.to_param.presence if format

                if @path_parts
                  path = append_path(+"", args)
                  path << "." << Journey::Router::Utils.escape_segment(format) if path && format
                  return path
                end

                params = parameterize_args(args) { return }
                return if @requirements && !@requirements.all? { |key, test| test.match?(params[key]) }
                params[:format] = format if format

                @route.format params
              end

              def optimize_routes_generation?(t)
                t.send(:optimize_routes_generation?)
              end

              # Whether default URL options apply, which the general path handles
              # differently on routes whose options aren't optimizable.
              def default_url_options?(t)
                !t._routes.default_url_options.empty? ||
                  (t.respond_to?(:default_url_options, true) && !t.send(:default_url_options).empty?)
              end

              def parameterize_args(args)
                params = {}
                @arg_size.times { |i|
                  key = @required_parts[i]
                  value = args[i].to_param
                  yield key if value.nil? || value.empty?
                  params[key] = value
                }
                params
              end

              def raise_generation_error(args)
                missing_keys = []
                params = parameterize_args(args) { |missing_key|
                  missing_keys << missing_key
                }
                constraints = Hash[@route.requirements.merge(params).sort_by { |k, v| k.to_s }]
                message = +"No route matches #{constraints.inspect}"
                message << ", missing required keys: #{missing_keys.sort.inspect}"

                raise ActionController::UrlGenerationError, message
              end
          end

          def initialize(route, options, route_name)
            @options      = options
            @segment_keys = route.segment_keys.uniq
            @route        = route
            @route_name   = route_name
          end

          def call(t, method_name, args, inner_options, url_strategy)
            controller_options = t.url_options
            options = controller_options.merge @options
            hash = handle_positional_args(controller_options,
                                          inner_options.presence,
                                          args,
                                          options,
                                          @segment_keys)

            t._routes.url_for(hash, route_name, url_strategy, method_name)
          end

          def handle_positional_args(controller_options, inner_options, args, result, path_params)
            if args.size > 0
              # take format into account
              if path_params.include?(:format)
                path_params_size = path_params.size - 1
              else
                path_params_size = path_params.size
              end

              if args.size < path_params_size
                path_params -= controller_options.keys
                path_params -= (result[:path_params] || {}).merge(result).keys
              else
                path_params = path_params.dup
              end

              if inner_options
                inner_options.each_key do |key|
                  path_params.delete(key)
                end
              end

              args.each_with_index do |arg, index|
                param = path_params[index]
                result[param] = arg if param
              end
            end

            result.merge!(inner_options) if inner_options
            result
          end
        end

        private
          # Create a URL helper allowing ordered parameters to be associated with
          # corresponding dynamic segments, so you can do:
          #
          #     foo_url(bar, baz, bang)
          #
          # Instead of:
          #
          #     foo_url(bar: bar, baz: baz, bang: bang)
          #
          # Also allow options hash, so you can do:
          #
          #     foo_url(bar, baz, bang, sort_by: 'baz')
          #
          def define_url_helper(mod, name, helper, url_strategy)
            mod.define_method(name, ActiveSupport::Ractors.try_shareable_proc { |*args|
              last = args.last
              options = \
                case last
                when Hash
                  args.pop
                when ActionController::Parameters
                  args.pop.to_h
                end
              helper.call(self, name, args, options, url_strategy)
            })
          end
      end

      # strategy for building URLs to send to the client
      PATH    = ActiveSupport::Ractors.shareable_lambda { |options| ActionDispatch::Http::URL.path_for(options) }
      UNKNOWN = ActiveSupport::Ractors.shareable_lambda { |options| ActionDispatch::Http::URL.url_for(options) }

      attr_accessor :formatter, :set, :named_routes, :router
      attr_accessor :disable_clear_and_finalize, :resources_path_names
      attr_accessor :default_url_options, :draw_paths
      attr_reader :env_key, :polymorphic_mappings

      alias :routes :set

      def self.default_resources_path_names
        { new: "new", edit: "edit" }
      end

      def self.new_with_config(config)
        route_set_config = DEFAULT_CONFIG.dup

        # engines apparently don't have this set
        if config.respond_to? :relative_url_root
          route_set_config.relative_url_root = config.relative_url_root
        end

        if config.respond_to? :api_only
          route_set_config.api_only = config.api_only
        end

        if config.respond_to? :default_scope
          route_set_config.default_scope = config.default_scope
        end

        new route_set_config
      end

      Config = Struct.new :relative_url_root, :api_only, :default_scope

      DEFAULT_CONFIG = Config.new(nil, false, nil)

      #: (?ActionDispatch::Routing::RouteSet::Config) -> void
      def initialize(config = DEFAULT_CONFIG.dup)
        self.named_routes = NamedRouteCollection.new
        self.resources_path_names = self.class.default_resources_path_names
        self.default_url_options = {}
        self.draw_paths = []

        @config                     = config
        @append                     = []
        @prepend                    = []
        @disable_clear_and_finalize = false
        @finalized                  = false
        @env_key                    = "ROUTES_#{object_id}_SCRIPT_NAME"
        @default_env                = nil

        @set    = Journey::Routes.new
        @router = Journey::Router.new @set
        @formatter = Journey::Formatter.new self
        @polymorphic_mappings = {}
      end

      def eager_load!
        router.eager_load!
        routes.each(&:eager_load!)
        formatter.eager_load!
        nil
      end

      # Resolves the controller of every route that dispatches to one and returns
      # a message for each route whose controller is missing, so that a broken
      # route can be reported when the routes are loaded rather than on the first
      # request that matches it.
      def missing_controller_messages # :nodoc:
        request = request_class.empty

        routes.filter_map do |route|
          next unless route.dispatcher?
          next if StaticDispatcher === route.app

          begin
            request.controller_class_for(route.defaults[:controller])
            nil
          rescue MissingController => error
            message = +"#{route.verb} #{route.path.spec} references a missing controller: #{error.message}"
            message << " (defined at #{route.source_location})" if route.source_location
            message
          end
        end
      end

      def relative_url_root
        @config.relative_url_root
      end

      def api_only?
        @config.api_only
      end

      def default_scope
        @config.default_scope
      end

      def default_scope=(new_default_scope)
        @config.default_scope = new_default_scope
      end

      def request_class
        ActionDispatch::Request
      end

      def make_request(env)
        request_class.new env
      end
      private :make_request

      def default_env
        if default_url_options != @default_env&.[]("action_dispatch.routes.default_url_options")
          url_options = default_url_options.dup.freeze
          uri = URI(ActionDispatch::Http::URL.full_url_for(host: "example.org", **url_options))

          @default_env = {
            "action_dispatch.routes" => self,
            "action_dispatch.routes.default_url_options" => url_options,
            "HTTPS" => uri.scheme == "https" ? "on" : "off",
            "rack.url_scheme" => uri.scheme,
            "HTTP_HOST" => uri.port == uri.default_port ? uri.host : "#{uri.host}:#{uri.port}",
            "SCRIPT_NAME" => uri.path.chomp("/"),
            "rack.input" => "",
          }.freeze
        end

        @default_env
      end

      def draw(&block)
        clear! unless @disable_clear_and_finalize
        eval_block(block)
        finalize! unless @disable_clear_and_finalize
        nil
      end

      def append(&block)
        @append << block
      end

      def prepend(&block)
        @prepend << block
      end

      def eval_block(block)
        mapper = Mapper.new(self)
        if default_scope
          mapper.with_default_scope(default_scope, &block)
        else
          mapper.instance_exec(&block)
        end
      end
      private :eval_block

      def finalize!
        return if @finalized
        @append.each { |blk| eval_block(blk) }

        url_helpers(true)
        url_helpers(false)
        @finalized = true

        # Memoized on first use, which a shareable route set can't do.
        default_env
        ActiveSupport::Ractors.try_make_shareable(self)
      end

      def clear!
        @finalized = false
        named_routes.clear
        set.clear
        formatter.clear
        @polymorphic_mappings.clear
        @prepend.each { |blk| eval_block(blk) }
      end

      module MountedHelpers
        extend ActiveSupport::Concern
        include UrlFor
      end

      # Contains all the mounted helpers across different engines and the `main_app`
      # helper for the application. You can include this in your classes if you want
      # to access routes for other engines.
      def mounted_helpers
        MountedHelpers
      end

      def define_mounted_helper(name, script_namer = nil)
        return if MountedHelpers.method_defined?(name)

        routes = self
        helpers = routes.url_helpers

        MountedHelpers.class_eval do
          define_method "_#{name}" do
            RoutesProxy.new(routes, _routes_context, helpers, script_namer)
          end
        end

        MountedHelpers.class_eval(<<-RUBY, __FILE__, __LINE__ + 1)
          def #{name}
            @_#{name} ||= _#{name}
          end
        RUBY
      end

      def url_helpers(supports_path = true)
        if supports_path
          @url_helpers_with_paths ||= generate_url_helpers(true)
        else
          @url_helpers_without_paths ||= generate_url_helpers(false)
        end
      end

      def generate_url_helpers(supports_path)
        routes = self

        Module.new do
          extend ActiveSupport::Concern
          include UrlFor

          # Define url_for in the singleton level so one can do:
          # Rails.application.routes.url_helpers.url_for(args)
          proxy_class = Class.new do
            include UrlFor
            include routes.named_routes.path_helpers_module
            include routes.named_routes.url_helpers_module

            attr_reader :_routes

            def initialize(routes)
              @_routes = routes
            end

            def optimize_routes_generation?
              @_routes.optimize_routes_generation?
            end
          end

          @_proxy = proxy_class.new(routes).freeze
          # Read by the _routes methods below, which helpers call several times
          # each.
          @_routes = routes

          class << self
            attr_reader :_routes

            def url_for(options)
              @_proxy.url_for(options)
            end

            def full_url_for(options)
              @_proxy.full_url_for(options)
            end

            def route_for(name, *args)
              @_proxy.route_for(name, *args)
            end

            def optimize_routes_generation?
              @_proxy.optimize_routes_generation?
            end

            def polymorphic_url(record_or_hash_or_array, options = {})
              @_proxy.polymorphic_url(record_or_hash_or_array, options)
            end

            def polymorphic_path(record_or_hash_or_array, options = {})
              @_proxy.polymorphic_path(record_or_hash_or_array, options)
            end

            def url_options; {}; end
          end

          url_helpers = routes.named_routes.url_helpers_module

          # Make named_routes available in the module singleton as well, so one can do:
          # Rails.application.routes.url_helpers.posts_path
          extend url_helpers

          # Any class that includes this module will get all named routes...
          include url_helpers

          if supports_path
            path_helpers = routes.named_routes.path_helpers_module

            include path_helpers
            extend path_helpers
          end

          helper_module = self

          # plus a singleton class method called _routes ...
          included do
            redefine_singleton_method(:_routes, &ActiveSupport::Ractors.try_shareable_proc { helper_module._routes })
          end

          # And an instance method _routes. Note that UrlFor (included in this module) add
          # extra conveniences for working with @_routes.
          define_method(:_routes, ActiveSupport::Ractors.try_shareable_proc { @_routes || helper_module._routes })

          define_method(:_generate_paths_by_default, ActiveSupport::Ractors.try_shareable_proc { supports_path })

          private :_generate_paths_by_default

          # If the module is included more than once (for example, in a subclass of an
          # ancestor that includes the module), ensure that the `_routes` singleton and
          # instance methods return the desired route set by including a new copy of the
          # module (recursively if necessary). Note that this method is called for each
          # inclusion, whereas the above `included` block is run only for the initial
          # inclusion of each copy.
          def self.included(base)
            super
            if base.respond_to?(:_routes) && !base._routes.equal?(@_proxy._routes)
              @dup_for_reinclude ||= self.dup
              base.include @dup_for_reinclude
            end
          end
        end
      end

      #: () -> bool
      def empty?
        routes.empty?
      end

      def add_route(mapping, name)
        raise ArgumentError, "Invalid route name: '#{name}'" unless name.blank? || name.to_s.match(/^[_a-z]\w*$/i)

        if name && named_routes[name]
          raise ArgumentError, "Invalid route name, already in use: '#{name}' \n" \
            "You may have defined two routes with the same name using the `:as` option, or " \
            "you may be overriding a route already defined by a resource with the same naming. " \
            "For the latter, you can restrict the routes created with `resources` as explained here: \n" \
            "https://guides.rubyonrails.org/routing.html#restricting-the-routes-created"
        end

        route = @set.add_route(name, mapping)
        named_routes[name] = route if name

        route
      end

      def add_polymorphic_mapping(klass, options, &block)
        @polymorphic_mappings[klass] = CustomUrlHelper.new(klass, options, &block)
      end

      def add_url_helper(name, options, &block)
        named_routes.add_url_helper(name, options, &block)
      end

      class CustomUrlHelper
        attr_reader :name, :defaults, :block

        def initialize(name, defaults, &block)
          @name = name
          @defaults = defaults
          @block = ActiveSupport::Ractors.try_shareable_proc(block)
        end

        def call(t, args, only_path = false)
          options = args.extract_options!
          url = t.full_url_for(eval_block(t, args, options))

          if only_path
            "/" + url.partition(%r{(?<!/)/(?!/)}).last
          else
            url
          end
        end

        private
          def eval_block(t, args, options)
            t.instance_exec(*args, merge_defaults(options), &block)
          end

          def merge_defaults(options)
            defaults ? defaults.merge(options) : options
          end
      end

      class Generator
        attr_reader :options, :recall, :set, :named_route

        def initialize(named_route, options, recall, set)
          @named_route = named_route
          @options     = options
          @recall      = recall
          @set         = set

          normalize_options!
          normalize_controller_action_id!
          use_relative_controller!
          normalize_controller!
        end

        def controller
          @options[:controller]
        end

        def current_controller
          @recall[:controller]
        end

        def use_recall_for(key)
          if @recall[key] && (!@options.key?(key) || @options[key] == @recall[key])
            if !named_route_exists? || segment_keys.include?(key)
              @options[key] = @recall[key]
            end
          end
        end

        def normalize_options!
          # If an explicit :controller was given, always make :action explicit too, so
          # that action expiry works as expected for things like
          #
          #     generate({controller: 'content'}, {controller: 'content', action: 'show'})
          #
          # (the above is from the unit tests). In the above case, because the controller
          # was explicitly given, but no action, the action is implied to be "index", not
          # the recalled action of "show".

          if options[:controller]
            options[:action]     ||= "index"
            options[:controller]   = options[:controller].to_s
          end

          if options.key?(:action)
            options[:action] = (options[:action] || "index").to_s
          end
        end

        # This pulls :controller, :action, and :id out of the recall. The recall key is
        # only used if there is no key in the options or if the key in the options is
        # identical. If any of :controller, :action or :id is not found, don't pull any
        # more keys from the recall.
        def normalize_controller_action_id!
          use_recall_for(:controller) || return
          use_recall_for(:action) || return
          use_recall_for(:id)
        end

        # if the current controller is "foo/bar/baz" and controller: "baz/bat" is
        # specified, the controller becomes "foo/baz/bat"
        def use_relative_controller!
          if !named_route && different_controller? && !controller.start_with?("/")
            old_parts = current_controller.split("/")
            size = controller.count("/") + 1
            parts = old_parts[0...-size] << controller
            @options[:controller] = parts.join("/")
          end
        end

        # Remove leading slashes from controllers
        def normalize_controller!
          if controller
            if controller.start_with?("/")
              @options[:controller] = controller[1..-1]
            else
              @options[:controller] = controller
            end
          end
        end

        # Generates a path from routes, returns a RouteWithParams or MissingRoute.
        # MissingRoute will raise ActionController::UrlGenerationError.
        def generate
          @set.formatter.generate(named_route, options, recall)
        end

        #: () -> bool
        def different_controller?
          return false unless current_controller
          controller.to_param != current_controller.to_param
        end

        private
          def named_route_exists?
            named_route && set.named_routes[named_route]
          end

          def segment_keys
            set.named_routes[named_route].segment_keys
          end
      end

      # Generate the path indicated by the arguments, and return an array of the keys
      # that were not used to generate it.
      def extra_keys(options, recall = {})
        generate_extras(options, recall).last
      end

      def generate_extras(options, recall = {})
        if recall
          options = options.merge(_recall: recall)
        end

        route_name = options.delete :use_route
        generator = generate(route_name, options, recall)
        path_info = path_for(options, route_name, [])
        [URI(path_info).path, generator.params.except(:_recall).keys]
      end

      def generate(route_name, options, recall = {})
        Generator.new(route_name, options, recall, self).generate
      end
      private :generate

      RESERVED_OPTIONS = [:host, :protocol, :port, :subdomain, :domain, :tld_length,
                          :trailing_slash, :anchor, :params, :only_path, :script_name,
                          :original_script_name].freeze

      # Default URL options that the optimized URL helpers handle as the general path
      # does: it passes them to ActionDispatch::Http::URL without generating the path
      # from them.
      OPTIMIZABLE_DEFAULT_URL_OPTIONS = (RESERVED_OPTIONS - [:params]).freeze

      def self.optimizable_default_url_options?(options) # :nodoc:
        return true if options.empty?

        options.each_key { |key| return false unless OPTIMIZABLE_DEFAULT_URL_OPTIONS.include?(key) }
        true
      end

      def optimize_routes_generation?
        RouteSet.optimizable_default_url_options?(default_url_options)
      end

      def find_script_name(options)
        options.delete(:script_name) || relative_url_root || ""
      end

      def path_for(options, route_name = nil, reserved = RESERVED_OPTIONS)
        url_for(options, route_name, PATH, nil, reserved)
      end

      # The `options` argument must be a hash whose keys are **symbols**.
      def url_for(options, route_name = nil, url_strategy = UNKNOWN, method_name = nil, reserved = RESERVED_OPTIONS)
        if default_url_options.empty? && options.instance_of?(Hash)
          options = options.dup
        else
          options = default_url_options.merge options
        end

        has_auth = options[:user] && options[:password]

        recall = options.delete(:_recall) { {} }

        original_script_name = options.delete(:original_script_name)
        script_name = find_script_name options

        if original_script_name
          script_name = original_script_name + script_name
        end

        path_options = has_auth ? options.except(:user, :password, *reserved) : options.except(*reserved)
        route_with_params = generate(route_name, path_options, recall)
        path = route_with_params.path(method_name)

        if options[:trailing_slash] && !options[:format] && !path.end_with?("/")
          path += "/"
        end

        params = route_with_params.params

        if options.key? :params
          if options[:params].respond_to?(:to_hash)
            params.merge! options[:params]
          else
            params[:params] = options[:params]
          end
        end

        options[:path]        = path
        options[:script_name] = script_name
        options[:params]      = params

        url_strategy.call options
      end

      def call(env)
        req = make_request(env)
        path_info = req.path_info
        unless Journey::Router::Utils.normalized_path?(path_info)
          req.path_info = Journey::Router::Utils.normalize_path(path_info)
        end
        @router.serve(req)
      end

      def recognize_path(path, environment = {})
        method = (environment[:method] || "GET").to_s.upcase
        path = Journey::Router::Utils.normalize_path(path) unless path&.include?("://")
        extras = environment[:extras] || {}

        begin
          env = Rack::MockRequest.env_for(path, method: method)
        rescue URI::InvalidURIError => e
          raise ActionController::RoutingError, e.message
        end

        req = make_request(env)
        recognize_path_with_request(req, path, extras)
      end

      def recognize_path_with_request(req, path, extras, raise_on_missing: true)
        @router.recognize(req) do |route, params|
          params.merge!(extras)
          params.each do |key, value|
            if value.is_a?(String)
              value = value.dup.force_encoding(Encoding::BINARY)
              params[key] = URI::RFC2396_PARSER.unescape(value)
            end
          end
          req.path_parameters = params
          app = route.app
          if app.matches?(req) && app.dispatcher?
            begin
              req.controller_class
            rescue NameError
              raise ActionController::RoutingError, "A route matches #{path.inspect}, but references missing controller: #{params[:controller].camelize}Controller"
            end

            return req.path_parameters
          elsif app.matches?(req) && app.engine?
            path_parameters = app.rack_app.routes.recognize_path_with_request(req, path, extras, raise_on_missing: false)
            return path_parameters if path_parameters
          end
        end

        if raise_on_missing
          raise ActionController::RoutingError, "No route matches #{path.inspect}"
        end
      end
    end
  end
end
