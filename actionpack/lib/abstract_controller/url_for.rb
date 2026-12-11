# frozen_string_literal: true

module AbstractController
  # # URL For
  #
  # Includes `url_for` into the host class (e.g. an abstract controller or
  # mailer). The class has to provide a `RouteSet` by implementing the `_routes`
  # methods. Otherwise, an exception will be raised.
  #
  # Note that this module is completely decoupled from HTTP - the only requirement
  # is a valid `_routes` implementation.
  module UrlFor
    extend ActiveSupport::Concern
    include ActionDispatch::Routing::UrlFor

    def _routes
      raise "In order to use #url_for, you must include routing helpers explicitly. " \
            "For instance, `include Rails.application.routes.url_helpers`."
    end

    module ClassMethods
      def _routes
        nil
      end

      def action_method_symbols # :nodoc:
        routes = _routes
        return super unless routes

        # Collect the public methods defined below the abstract base class, skipping the route
        # set's helper modules, so that the url helpers are never listed only to be subtracted.
        named_routes = routes.named_routes
        helper_modules = [named_routes.path_helpers_module, named_routes.url_helpers_module]
        methods = []
        ancestors.each do |mod|
          break if mod.is_a?(Class) && mod.abstract?
          methods.concat(mod.public_instance_methods(false)) unless helper_modules.include?(mod)
        end

        methods.uniq!
        methods -= internal_methods
        methods.select! { |method| public_method_defined?(method) && !named_routes.helper_name?(method) }
        methods
      end
    end
  end
end
