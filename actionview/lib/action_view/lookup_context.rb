# frozen_string_literal: true

require "concurrent/map"
require "active_support/core_ext/module/attribute_accessors"
require "action_view/template/resolver"

module ActionView
  # Action View Lookup Context
  # ==========================
  #
  # `LookupContext` is the object responsible for holding all information
  # required for looking up templates, i.e. view paths and details.
  # `LookupContext` is also responsible for generating a key, given to
  # view paths, used in the resolver cache lookup. Since this key is generated
  # only once during the request, it speeds up all cache accesses.
  class LookupContext # :nodoc:
    attr_accessor :prefixes

    singleton_class.attr_reader :default_procs, :registered_details
    @default_procs = {}.freeze
    @registered_details = [].freeze

    def self.register_detail(name, &block)
      block = ActiveSupport::Ractors.shareable_proc(&block)
      @default_procs = @default_procs.merge(name => block).freeze
      @registered_details = @default_procs.keys.freeze

      Accessors.define_method(:"default_#{name}", &block)
      Accessors.module_eval <<-METHOD, __FILE__, __LINE__ + 1
        def #{name}
          @details[:#{name}] || []
        end

        def #{name}=(value)
          value = value.present? ? Array(value) : default_#{name}
          _set_detail(:#{name}, value) if value != @details[:#{name}]
        end
      METHOD
    end

    # Holds accessors for the registered details.
    module Accessors # :nodoc:
    end

    def self.locales_for(locale)
      locales = [locale]
      locales.concat(I18n.fallbacks[locale]) if I18n.respond_to? :fallbacks
      locales << I18n.default_locale
      locales.uniq!
      locales
    end

    register_detail(:locale) { LookupContext.locales_for(I18n.locale) }
    register_detail(:formats) { ActionView::Base.default_formats || [:html, :text, :js, :css,  :xml, :json] }
    register_detail(:variants) { [] }
    register_detail(:handlers) { Template::Handlers.extensions }

    class DetailsKey # :nodoc:
      alias :eql? :equal?

      def self.digest_cache(details)
        digest_cache_store.compute_if_absent(details_cache_key(details)) { Concurrent::Map.new }
      end

      def self.details_cache_key(details)
        details_keys.fetch(details) do
          if formats = details[:formats]
            if normalized = Template.normalized_formats(formats)
              details = details.dup
              details[:formats] = normalized
            end
          end
          details_keys[details] ||= TemplateDetails::Requested.new(**details)
        end
      end

      def self.clear
        ActionView::PathRegistry.all_resolvers.each do |resolver|
          resolver.clear_cache
        end
        ActionView::LookupContext.reset_view_context_class
        details_keys.clear
        digest_cache_store.clear
      end

      def self.digest_caches
        digest_cache_store.values
      end

      def self.details_keys
        ActiveSupport::Ractors.store_if_absent(:action_view_details_keys) { Concurrent::Map.new }
      end
      private_class_method :details_keys

      def self.digest_cache_store
        ActiveSupport::Ractors.store_if_absent(:action_view_digest_caches) { Concurrent::Map.new }
      end
      private_class_method :digest_cache_store
    end

    def self.reset_view_context_class
      if ActiveSupport::Ractors.main?
        @view_context_mutex.synchronize { @view_context_class = nil }
      else
        ActiveSupport::Ractors[:action_view_context_class]&.clear
      end
    end

    def self.view_context_class
      base = ActionView::Base # prevent recursive locking
      if ActiveSupport::Ractors.main?
        return @view_context_class if @view_context_class
        @view_context_mutex.synchronize do
          @view_context_class = base.with_empty_template_cache
        end
      else
        cache = ActiveSupport::Ractors.store_if_absent(:action_view_context_class) { Concurrent::Map.new }
        # Subclass the main Ractor's class so templates precompiled at boot stay callable,
        # while templates first compiled in this Ractor go into a class it owns.
        cache.compute_if_absent(:class) { @view_context_class.with_empty_template_cache }
      end
    end
    @view_context_mutex = Mutex.new
    ActiveSupport.on_load(:action_view) { ActionView::LookupContext.view_context_class }

    # Add caching behavior on top of Details.
    module DetailsCache
      attr_accessor :cache

      # Calculate the details key. Remove the handlers from calculation to improve performance
      # since the user cannot modify it explicitly.
      def details_key # :nodoc:
        details_key_for(details_for)
      end

      # Temporary skip passing the details_key forward.
      def disable_cache
        old_value, @cache = @cache, false
        yield
      ensure
        @cache = old_value
      end

    private
      def _set_detail(key, value) # :doc:
        @details = @details.dup if @digest_cache || @details_key
        @digest_cache = nil
        @details_key = nil
        @details[key] = value
      end

      def details_key_for(details)
        return unless @cache
        return DetailsKey.details_cache_key(details) unless details.equal?(@details)

        @details_key ||= DetailsKey.details_cache_key(details)
      end
    end

    # Helpers related to template lookup using the lookup context information.
    module ViewPaths
      attr_reader :view_paths, :html_fallback_for_js

      def find(name, prefixes = [], partial = false, keys = [], options = {})
        details = details_for(options)
        @view_paths.find(name, prefixes, partial, details, details_key_for(details), keys)
      end

      def find!(name, prefixes = [], partial = false, keys = [], options = {})
        details = details_for(options)
        @view_paths.find!(name, prefixes, partial, details, details_key_for(details), keys)
      end
      alias :find_template :find!

      def find_all(name, prefixes = [], partial = false, keys = [], options = {})
        details = details_for(options)
        @view_paths.find_all(name, prefixes, partial, details, details_key_for(details), keys)
      end

      def exists?(name, prefixes = [], partial = false, keys = [], **options)
        details = details_for(options)
        @view_paths.exists?(name, prefixes, partial, details, details_key_for(details), keys)
      end
      alias :template_exists? :exists?

      def any?(name, prefixes = [], partial = false)
        details, details_key = detail_args_for_any
        @view_paths.exists?(name, prefixes, partial, details, details_key, [])
      end
      alias :any_templates? :any?

      def any_formats?(name, prefixes = [], partial = false, keys = [], options = {})
        exists?(name, prefixes, partial, keys, **options, formats: default_formats)
      end

      def append_view_paths(paths)
        @view_paths = build_view_paths(@view_paths.to_a + paths)
      end

      def prepend_view_paths(paths)
        @view_paths = build_view_paths(paths + @view_paths.to_a)
      end

    private
      # Whenever setting view paths, makes a copy so that we can manipulate them in
      # instance objects as we wish.
      def build_view_paths(paths)
        if ActionView::PathSet === paths
          paths
        else
          ActionView::PathSet.new(Array(paths))
        end
      end

      # Compute details hash and key according to user options (e.g. passed from #render).
      def detail_args_for(options) # :doc:
        details = details_for(options)
        [details, details_key_for(details)]
      end

      # A copy of the I18nProxy has its own locales, and shares the other details with the request.
      def details_for(options = {})
        if @shared && locales = copy_locales
          options = { locale: locales }.merge(options)
        end
        options.empty? ? @details : @details.merge(options)
      end

      def detail_args_for_any
        @detail_args_for_any ||= begin
          details = {}

          LookupContext.registered_details.each do |k|
            if k == :variants
              details[k] = :any
            else
              details[k] = LookupContext.default_procs[k].call
            end
          end

          if @cache
            [details, DetailsKey.details_cache_key(details)]
          else
            [details, nil]
          end
        end
      end
    end

    include Accessors
    include DetailsCache
    include ViewPaths

    def initialize(view_paths, details = {}, prefixes = [])
      @details_key = nil
      @digest_cache = nil
      @cache = true
      @shared = false
      @prefixes = prefixes

      @details = initialize_details({}, details)
      @view_paths = build_view_paths(view_paths)
    end

    def digest_cache
      details = details_for
      return DetailsKey.digest_cache(details) unless details.equal?(@details)

      @digest_cache ||= DetailsKey.digest_cache(details)
    end

    def with_prepended_formats(formats)
      self.class.new(@view_paths, details_for(formats: formats), @prefixes)
    end

    def initialize_details(target, details)
      LookupContext.registered_details.each do |k|
        target[k] = details[k] || LookupContext.default_procs[k].call
      end
      target
    end
    private :initialize_details

    # Override formats= to expand ["\*/*"] values and automatically
    # add :html as fallback to :js.
    def formats=(values)
      if values
        values = values.dup
        defaults = default_formats if values.delete "*/*"
        values.uniq!

        Template.validate_formats(values)

        if defaults
          values.concat(defaults)
          values.uniq!
        end
      end

      @html_fallback_for_js = values && values.length == 1 && values[0] == :js
      values << :html if @html_fallback_for_js
      super(values)
    end

    # Override locale to return a symbol instead of array.
    def locale
      details_for[:locale].first
    end

    # Gives the current locales to a copy of the I18nProxy, which keeps its own from then on.
    def share_locales
      @shared = true
      @details[:locale]
    end

    # Overload locale= to also set the I18n.locale. If the current I18n.config object responds
    # to original_config, it means that it has a copy of the original I18n configuration and it's
    # acting as proxy, which we need to skip.
    def locale=(value)
      if copy_locales
        I18n.locale = value || I18n.locale
        return
      end

      if value
        config = I18n.config.respond_to?(:original_config) ? I18n.config.original_config : I18n.config
        config.locale = value
      end

      super(default_locale)
    end

    private
      def copy_locales
        config = I18n.config
        config.locales if config.respond_to?(:lookup_context) && config.lookup_context.equal?(self)
      end
  end
end
