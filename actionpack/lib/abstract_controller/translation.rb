# frozen_string_literal: true

require "active_support/html_safe_translation"

module AbstractController
  module Translation
    # Delegates to `I18n.translate`.
    #
    # When the key or the `:scope` option starts with a period, it will be
    # scoped by the current controller and action. So if you call
    # `translate(".foo")` from `PeopleController#index`, it will convert the
    # call to `I18n.translate("people.index.foo")`; calling
    # `translate("bar", scope: ".foo")` converts to
    # `I18n.translate("bar", scope: "people.index.foo")`. This makes it less
    # repetitive to translate many keys within the same controller / action
    # and gives you a simple framework for scoping them consistently. The
    # key takes precedence: if the key itself starts with a period, the
    # `:scope` option's own leading period is left as-is rather than
    # expanded, preserving the pre-existing behavior for calls like
    # `translate(".bar", scope: ".foo")`.
    #
    # When the key ends in `_html` (`"welcome_html"`) or is named `html`
    # (`"welcome.html"`), `translate` escapes interpolated values and `:default`
    # text, unless they are already `html_safe`. It then marks the translation as
    # `html_safe`, so views render its HTML. It never escapes text from your
    # locale files.
    #
    # For any other key, `translate` neither escapes nor marks anything.
    #
    # For example, when these keys have no translation:
    #
    # ```ruby
    # translate("missing_html", default: "<b>Hi</b>")
    # # => "&lt;b&gt;Hi&lt;/b&gt;" (html_safe)
    #
    # translate("missing_html", default: proc { "<b>Hi</b>" })
    # # => "&lt;b&gt;Hi&lt;/b&gt;" (html_safe)
    #
    # translate("missing_html", default: "<b>Hi</b>".html_safe)
    # # => "<b>Hi</b>" (html_safe)
    #
    # translate("missing", default: "<b>Hi</b>")
    # # => "<b>Hi</b>" (not html_safe)
    # ```
    #
    # HTML entities in text from a proc, such as `&amp;`, are not escaped again.
    def translate(key, **options)
      if key&.start_with?(".")
        defaults = [:"#{controller_scope}#{key}"]
        defaults << options[:default] if options[:default]
        options[:default] = defaults.flatten
        key = "#{controller_action_scope}#{key}"
      elsif (scope = options[:scope])
        options[:scope] = scope_option_by_controller_path(scope)
      end

      if options[:default] && ActiveSupport::HtmlSafeTranslation.html_safe_translation_key?(key)
        default = options[:default]
        options[:default] = html_escape_default(default.is_a?(Hash) ? [default] : Array(default))
      end

      ActiveSupport::HtmlSafeTranslation.translate(key, **options)
    end
    alias :t :translate

    # Delegates to `I18n.localize`.
    def localize(object, **options)
      I18n.localize(object, **options)
    end
    alias :l :localize

    private
      def html_escape_default(default, once: false)
        case default
        when String
          if once && !default.html_safe?
            ERB::Util.html_escape_once(default)
          else
            ERB::Util.html_escape(default)
          end
        when Hash
          default.transform_values { |value| html_escape_default(value, once: once) }
        when Proc
          # The interpolation options that I18n passes to the proc are already escaped.
          ->(*args, **options) { html_escape_default(default.call(*args, **options), once: true) }
        else
          default.respond_to?(:map) ? default.map { |value| html_escape_default(value, once: once) } : default
        end
      end

      def controller_scope
        controller_path.tr("/", ".")
      end

      def controller_action_scope
        "#{controller_scope}.#{action_name}"
      end

      def scope_option_by_controller_path(scope)
        if (scope.is_a?(String) || scope.is_a?(Symbol)) && scope.start_with?(".")
          resolved = "#{controller_action_scope}#{scope}"
          scope.is_a?(Symbol) ? resolved.to_sym : resolved
        else
          scope
        end
      end
  end
end
