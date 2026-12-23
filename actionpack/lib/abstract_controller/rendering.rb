# frozen_string_literal: true

require "abstract_controller/error"
require "action_view"
require "action_view/view_paths"
require "active_support/ractors"
require "concurrent/map"

module AbstractController
  class DoubleRenderError < Error
    DEFAULT_MESSAGE = "Render and/or redirect were called multiple times in this action. Please note that you may only call render OR redirect, and at most once per action. Also note that neither redirect nor render terminate execution of the action, so if you want to exit an action after redirecting, you need to do something like \"redirect_to(...); return\"."

    def initialize(message = nil)
      super(message || DEFAULT_MESSAGE)
    end
  end

  module Rendering
    extend ActiveSupport::Concern
    include ActionView::ViewPaths

    # Normalizes arguments and options, and then delegates to render_to_body and
    # sticks the result in `self.response_body`.
    #
    # Supported options depend on the underlying `render_to_body` implementation.
    def render(*args, &block)
      options = _normalize_render(*args)
      rendered_body = render_to_body(options, &block)
      if options[:html]
        _set_html_content_type
      else
        _set_rendered_content_type rendered_format
      end
      _set_vary_header
      self.response_body = rendered_body
    end

    # Similar to #render, but only returns the rendered template as a string,
    # instead of setting `self.response_body`.
    #
    # If a component extends the semantics of `response_body` (as ActionController
    # extends it to be anything that responds to the method each), this method needs
    # to be overridden in order to still return a string.
    def render_to_string(*args, &block)
      options = _normalize_render(*args)
      render_to_body(options, &block)
    end

    # Performs the actual template rendering.
    def render_to_body(options = {}, &block)
    end

    # Returns `Content-Type` of rendered content.
    def rendered_format
      Mime[:text]
    end

    DEFAULT_PROTECTED_INSTANCE_VARIABLES = %i(@_action_name @_response_body @_formats @_prefixes).freeze

    # This method should return a hash with assigns. You can overwrite this
    # configuration per controller.
    def view_assigns
      protected_ivars = Rendering.protected_ivars_set(_protected_ivars)

      assigns = {}
      instance_variables.each do |name|
        assigns[name.slice(1, name.length)] = instance_variable_get(name) unless protected_ivars.include?(name)
      end
      assigns
    end

    # Returns a Set of the names in a frozen list, which is faster to look them up
    # in. There is one list per kind of controller.
    def self.protected_ivars_set(names) # :nodoc:
      return names unless names.frozen?

      sets = ActiveSupport::Ractors.store_if_absent(:abstract_controller_protected_ivars_sets) { Concurrent::Map.new }
      sets[names.object_id] || begin
        sets.clear if sets.size >= 100
        sets[names.object_id] = names.to_set.freeze
      end
    end

  private
    # Normalize args by converting `render "foo"` to `render action: "foo"` and
    # `render "foo/bar"` to `render file: "foo/bar"`.
    def _normalize_args(action = nil, options = {}) # :doc:
      if action.respond_to?(:permitted?)
        if action.permitted?
          action
        else
          raise ArgumentError, "render parameters are not permitted"
        end
      elsif action.is_a?(Hash)
        action
      else
        options
      end
    end

    # Normalize options.
    def _normalize_options(options) # :doc:
      options
    end

    # Process extra options.
    def _process_options(options) # :doc:
      options
    end

    # Process the rendered format.
    def _process_format(format) # :nodoc:
    end

    def _process_variant(options)
    end

    def _set_html_content_type # :nodoc:
    end

    def _set_vary_header # :nodoc:
    end

    def _set_rendered_content_type(format) # :nodoc:
    end

    # Normalize args and options.
    def _normalize_render(*args) # :nodoc:
      options = _normalize_args(*args)
      _process_variant(options)
      _normalize_options(options)
      options
    end

    def _protected_ivars
      DEFAULT_PROTECTED_INSTANCE_VARIABLES
    end
  end
end
