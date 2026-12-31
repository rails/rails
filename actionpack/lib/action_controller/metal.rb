# frozen_string_literal: true

require "active_support/ractors"
require "action_dispatch/middleware/stack"

module ActionController
  # # Action Controller MiddlewareStack
  #
  # Extend ActionDispatch middleware stack to make it aware of options allowing
  # the following syntax in controllers:
  #
  #     class PostsController < ApplicationController
  #       use AuthenticationMiddleware, except: [:index, :show]
  #     end
  #
  class MiddlewareStack < ActionDispatch::MiddlewareStack # :nodoc:
    class Proxy # :nodoc:
      delegate_missing_to :middleware_stack

      def initialize(controller)
        @controller = controller
      end

      def unshift(...)
        update_middleware_stack { |stack| stack.unshift(...) }
      end

      def insert(...)
        update_middleware_stack { |stack| stack.insert(...) }
      end

      def insert_before(...)
        update_middleware_stack { |stack| stack.insert_before(...) }
      end

      def insert_after(...)
        update_middleware_stack { |stack| stack.insert_after(...) }
      end

      def swap(...)
        update_middleware_stack { |stack| stack.swap(...) }
      end

      def delete(...)
        update_middleware_stack { |stack| stack.delete(...) }
      end

      def delete!(...)
        update_middleware_stack { |stack| stack.delete!(...) }
      end

      def move(...)
        update_middleware_stack { |stack| stack.move(...) }
      end

      def move_before(...)
        update_middleware_stack { |stack| stack.move_before(...) }
      end

      def move_after(...)
        update_middleware_stack { |stack| stack.move_after(...) }
      end

      def use(...)
        update_middleware_stack { |stack| stack.use(...) }
      end

      def middlewares=(middlewares)
        update_middleware_stack { |stack| stack.middlewares = middlewares }
      end

      private
        def middleware_stack
          @controller.middleware_stack
        end

        def update_middleware_stack
          stack = middleware_stack.dup
          result = yield stack
          @controller.middleware_stack = ActiveSupport::Ractors.try_make_shareable(stack)
          result
        end
    end

    class Middleware < ActionDispatch::MiddlewareStack::Middleware # :nodoc:
      def initialize(klass, args, kwargs, actions, strategy, block)
        @actions = actions
        @strategy = strategy
        super(klass, args, kwargs, block)
      end

      def valid?(action)
        @strategy.call @actions, action
      end
    end

    def build(action, app = nil, &block)
      action = action.to_s

      middlewares.reverse.inject(app || block) do |a, middleware|
        middleware.valid?(action) ? middleware.build(a) : a
      end
    end

    private
      INCLUDE = ActiveSupport::Ractors.shareable_lambda { |list, action| list.include? action }
      EXCLUDE = ActiveSupport::Ractors.shareable_lambda { |list, action| !list.include? action }
      NULL    = ActiveSupport::Ractors.shareable_lambda { |list, action| true }

      def build_middleware(klass, args, kwargs, block)
        only   = Array(kwargs.delete(:only)).map(&:to_s)
        except = Array(kwargs.delete(:except)).map(&:to_s)

        strategy = NULL
        list     = nil

        if only.any?
          strategy = INCLUDE
          list     = only
        elsif except.any?
          strategy = EXCLUDE
          list     = except
        end

        Middleware.new(klass, args, kwargs, list, strategy, block)
      end
  end

  # # Action Controller Metal
  #
  # `ActionController::Metal` is the simplest possible controller, providing a
  # valid Rack interface without the additional niceties provided by
  # ActionController::Base.
  #
  # A sample metal controller might look like this:
  #
  #     class HelloController < ActionController::Metal
  #       def index
  #         self.response_body = "Hello World!"
  #       end
  #     end
  #
  # And then to route requests to your metal controller, you would add something
  # like this to `config/routes.rb`:
  #
  #     get 'hello', to: HelloController.action(:index)
  #
  # The ::action method returns a valid Rack application for the Rails router to
  # dispatch to.
  #
  # ## Rendering Helpers
  #
  # By default, `ActionController::Metal` provides no utilities for rendering
  # views, partials, or other responses aside from some low-level setters such
  # as #response_body=, #content_type=, and #status=. To add the render helpers
  # you're used to having in a normal controller, you can do the following:
  #
  #     class HelloController < ActionController::Metal
  #       include AbstractController::Rendering
  #       include ActionView::Layouts
  #       append_view_path "#{Rails.root}/app/views"
  #
  #       def index
  #         render "hello/index"
  #       end
  #     end
  #
  # ## Redirection Helpers
  #
  # To add redirection helpers to your metal controller, do the following:
  #
  #     class HelloController < ActionController::Metal
  #       include ActionController::Redirecting
  #       include Rails.application.routes.url_helpers
  #
  #       self.action_on_open_redirect = ActionController::Base.action_on_open_redirect
  #       self.action_on_path_relative_redirect = ActionController::Base.action_on_path_relative_redirect
  #       self.allowed_redirect_hosts = ActionController::Base.allowed_redirect_hosts
  #
  #       def index
  #         redirect_to root_url
  #       end
  #     end
  #
  # The application's `config.action_controller` settings apply only to
  # ActionController::Base and ActionController::API. A metal controller that
  # includes ActionController::Redirecting keeps the module defaults, which log
  # an open redirect instead of raising, unless it copies the settings as above.
  #
  # ## Other Helpers
  #
  # You can refer to the modules included in ActionController::Base to see other
  # features you can bring into your metal controller.
  class Metal < AbstractController::Base
    abstract!

    # Returns the last part of the controller's name, underscored, without the
    # ending `Controller`. For instance, `PostsController` returns `posts`.
    # Namespaces are left out, so `Admin::PostsController` returns `posts` as well.
    #
    # #### Returns
    # *   `string`
    #
    #: () -> String?
    def self.controller_name
      @controller_name ||= (name.demodulize.delete_suffix("Controller").underscore.freeze unless anonymous?)
    end

    def self.eager_load! # :nodoc:
      controller_name
      super
    end

    def self.make_response!(request)
      ActionDispatch::Response.new.tap do |res|
        res.request = request
      end
    end

    def self.action_encoding_template(action) # :nodoc:
      false
    end

    class << self
      private
        def inherited(subclass)
          super
          subclass.middleware_stack = ActiveSupport::Ractors.try_make_shareable(middleware_stack.dup)
          subclass.class_eval do
            @controller_name = nil
          end
        end
    end

    # Delegates to the class's ::controller_name.
    #
    #: () -> String?
    def controller_name
      self.class.controller_name
    end

    ##
    # :attr_reader: request
    #
    # The ActionDispatch::Request instance for the current request.
    attr_internal :request

    ##
    # :attr_reader: response
    #
    # The ActionDispatch::Response instance for the current response.
    attr_internal_reader :response

    ##
    # The session instance for the current request.
    # See further details in the
    # [Active Controller Session guide](https://guides.rubyonrails.org/action_controller_overview.html#session).
    delegate :session, to: "@_request"

    ##
    # Delegates to ActionDispatch::Response#headers.
    delegate :headers, to: "@_response"

    ##
    # Delegates to ActionDispatch::Response#status=
    delegate :status=, to: "@_response"

    ##
    # Delegates to ActionDispatch::Response#location=
    delegate :location=, to: "@_response"

    ##
    # Delegates to ActionDispatch::Response#content_type=
    delegate :content_type=, to: "@_response"

    ##
    # Delegates to ActionDispatch::Response#status
    delegate :status, to: "@_response"

    ##
    # Delegates to ActionDispatch::Response#location
    delegate :location, to: "@_response"

    ##
    # Delegates to ActionDispatch::Response#content_type
    delegate :content_type, to: "@_response"

    ##
    # Delegates to ActionDispatch::Response#media_type
    delegate :media_type, to: "@_response"

    #: () -> void
    def initialize
      @_request = nil
      @_response = nil
      @_response_body = nil
      @_routes = nil
      @_params = nil
      super
    end

    #: () -> ActiveSupport::HashWithIndifferentAccess
    def params
      @_params ||= request.parameters
    end

    def params=(val)
      @_params = val
    end

    alias :response_code :status # :nodoc:

    # Basic `url_for` that can be overridden for more robust functionality.
    #
    #: (String) -> String
    def url_for(string)
      string
    end

    def response_body=(body)
      if body
        body = [body] if body.is_a?(String)
        response.body = body
        super
      else
        response.reset_body!
      end
    end

    # Tests if render or redirect has already happened.
    def performed?
      response_body || response.committed?
    end

    def dispatch(name, request, response) # :nodoc:
      set_request!(request)
      set_response!(response)
      process(name)
      request.commit_flash
      to_a
    end

    def set_response!(response) # :nodoc:
      if @_response
        _, _, body = @_response
        body.close if body.respond_to?(:close)
      end

      @_response = response
    end

    # Assign the response and mark it as committed. No further processing will
    # occur.
    #
    #: (ActionDispatch::Response | Rack::Response | [Integer, Hash[String, String | Array[String]], _Each[String]]) -> void
    def response=(response)
      set_response!(response)

      # Force `performed?` to return true:
      @_response_body = true
    end

    def set_request!(request) # :nodoc:
      @_request = request
      @_request.controller_instance = self
    end

    def to_a # :nodoc:
      response.to_a
    end

    def reset_session
      @_request.reset_session
    end

    class_attribute :middleware_stack, default: ActionController::MiddlewareStack.new

    class << self
      # Pushes the given Rack middleware and its arguments to the bottom of the
      # middleware stack.
      def use(...)
        middleware.use(...)
      end
    end

    # The middleware stack used by this controller.
    #
    # By default uses a variation of ActionDispatch::MiddlewareStack which allows
    # for the following syntax:
    #
    #     class PostsController < ApplicationController
    #       use AuthenticationMiddleware, except: [:index, :show]
    #     end
    #
    # Read more about [Rails middleware stack]
    # (https://guides.rubyonrails.org/rails_on_rack.html#action-dispatcher-middleware-stack)
    # in the guides.
    #
    #: () -> ActionController::MiddlewareStack::Proxy
    def self.middleware
      ActionController::MiddlewareStack::Proxy.new(self)
    end

    # Returns a Rack endpoint for the given action name.
    def self.action(name)
      app = lambda { |env|
        req = ActionDispatch::Request.new(env)
        res = make_response! req
        new.dispatch(name, req, res)
      }

      if middleware_stack.any?
        middleware_stack.build(name, app)
      else
        app
      end
    end

    # Direct dispatch to the controller. Instantiates the controller, then executes
    # the action named `name`.
    def self.dispatch(name, req, res)
      if middleware_stack.any?
        middleware_stack.build(name) { |env| new.dispatch(name, req, res) }.call req.env
      else
        new.dispatch(name, req, res)
      end
    end
  end
end
