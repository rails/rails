# frozen_string_literal: true

require "concurrent/map"
require "active_support/core_ext/enumerable"
require "active_support/i18n"
require "active_support/ractors"

module ActiveSupport
  # Does what +I18n.translate+ and +I18n.localize+ do, for the helpers that look
  # the same few keys up over and over, mostly to find a plain String or nothing.
  #
  # I18n does a lot on top of finding those: it goes through itself again for
  # every default, catches missing translations, and merges and filters options.
  # This reads the Hash that +I18n::Backend::Simple+ keeps the translations in,
  # and asks I18n for anything more: other backends, replaced methods, links,
  # procs, and unusual options. Nothing but the split keys and texts is
  # remembered, so changed translations, locales and backends are seen right away.
  module DirectTranslations # :nodoc:
    # Where I18n defines the methods this stands in for.
    SOURCES = %r{/i18n[^/]*/lib/i18n(?:|/backend/(?:base|simple|fallbacks))\.rb\z}

    # Options that say where to look, and don't matter once there is a translation.
    LOOKUP_OPTIONS = [:locale, :default, :scope, :raise, :throw, :exception_handler, :object].freeze

    EMPTY = {}.freeze
    private_constant :SOURCES, :LOOKUP_OPTIONS, :EMPTY

    @originals = {}.freeze
    @paths = Concurrent::Map.new
    @texts = Concurrent::Map.new
    @backend = @rejected = @fallbacks = nil

    class << self
      def translate(key, **options)
        translation = read_translation(key, options)
        translation.nil? ? ::I18n.translate(key, **options) : translation
      end

      # Not an alias, as those who replace <tt>I18n.t</tt> expect it to be called.
      def t(key, **options)
        translation = read_translation(key, options) if Ractors.main? && original?(:t, ::I18n.method(:t))
        translation.nil? ? ::I18n.t(key, **options) : translation
      end

      def localize(object, **options)
        read_localization(object, options) || ::I18n.localize(object, **options)
      end

      # Returns the translations of the locale, or nil if I18n has to be asked
      # for them.
      def table(locale = nil, config = ::I18n.config)
        return unless Ractors.main?

        backend = config.backend
        return if backend.equal?(@rejected)

        originals = @originals
        unless ::I18n.method(:translate) == originals[:translate] &&
            backend.method(:translate) == originals[:backend_translate] &&
            backend.method(:lookup) == originals[:backend_lookup]
          return unless check(backend)
        end

        locale ||= config.locale
        if backend.initialized? && config.default_separator == "." && config.available_locales_set.include?(locale)
          backend.translations.fetch(locale.to_sym, EMPTY)
        end
      end

      # Returns the entry of a key, which dots split, nil if there is none, or a
      # Symbol or Proc if only I18n can resolve it.
      def lookup(table, key)
        path = @paths[key] ||= ::I18n.normalize_keys(nil, key, nil, ".")
        return :"" if path.empty?

        index = 0
        while index < path.size && Hash === table
          name = path[index]
          entry = table[name]
          entry = table[name.to_s.to_sym] if entry.nil? && !(Symbol === name)
          table = entry
          index += 1
        end
        table if index == path.size || Symbol === table || Proc === table
      end

      private
        # Returns the translation, or nil if I18n has to be asked for it.
        def read_translation(key, options)
          return unless Symbol === key || String === key
          config = ::I18n.config
          locale = options[:locale] || config.locale
          return unless table = self.table(locale, config)

          kinds = option_kinds
          values = false
          options.keys.each do |name|
            reserved = kinds[name]
            return if reserved
            values = true if reserved.nil?
          end

          entry = find(table, key, options)

          if entry.nil?
            return if @fallbacks && in_fallbacks?(locale, key, options)

            entry = options[:default]
            if Array === entry
              defaults, entry = entry, nil
              defaults.each { |default| entry = default if entry.nil? && !(Symbol === default) }
            end
            if entry.nil? && options[:throw] && options.fetch(:default, true)
              throw :exception, ::I18n::MissingTranslation.new(locale, key, options)
            end
          end

          evaluate(entry, options, (config if values))
        end

        # Returns the localized time or date, or nil if I18n has to be asked for it.
        def read_localization(object, options)
          format = options.empty? ? :default : options[:format]
          return unless Symbol === format && options.size <= 1 && object.respond_to?(:strftime)
          return unless table = self.table
          return unless original?(:localize, ::I18n.method(:localize)) && original?(:t, ::I18n.method(:t)) &&
            original?(:backend_localize, @backend.method(:localize))

          format = lookup(table, "#{object.respond_to?(:sec) ? "time" : "date"}.formats.#{format}")
          return if !(String === format) || format.match?(/%\{|%\^[pP]/)

          format = format.gsub(/%(?:\^?[aAbB]|[pP])/) do |directive|
            name =
              case directive[-1]
              when "a" then lookup_name(table, :"date.abbr_day_names", object.wday)
              when "A" then lookup_name(table, :"date.day_names", object.wday)
              when "b" then lookup_name(table, :"date.abbr_month_names", object.mon)
              when "B" then lookup_name(table, :"date.month_names", object.mon)
              else lookup(table, object.respond_to?(:hour) && object.hour > 11 ? :"time.pm" : :"time.am")
              end
            return if !(String === name) || name.include?("%{")

            case directive
            when "%P" then name.downcase
            when "%p", /\^/ then name.upcase
            else name
            end
          end

          object.strftime(format)
        end

        def lookup_name(table, key, index)
          names = lookup(table, key)
          names[index] if Array === names
        end

        def in_fallbacks?(locale, key, options)
          locales = ::I18n.fallbacks[locale]
          locales.size > 1 && locales.drop(1).any? do |fallback|
            !find(@backend.translations.fetch(fallback, EMPTY), key, options).nil?
          end
        end

        # Tells the reserved options, true if only I18n knows what to do about
        # them, from the values to interpolate, which aren't in here.
        def option_kinds
          @option_kinds ||= (::I18n::RESERVED_KEYS | LOOKUP_OPTIONS).index_with { |name| !LOOKUP_OPTIONS.include?(name) }.freeze
        end

        # Returns the backend if it and I18n look translations up as usual.
        def check(backend)
          return unless original?(:translate, ::I18n.method(:translate))

          if backend.instance_of?(::I18n::Backend::Simple)
            # Set first, as other threads go by them once the checks have passed.
            @backend = backend
            @fallbacks = backend.method(:translate).owner == ::I18n::Backend::Fallbacks
            return backend if original?(:backend_translate, backend.method(:translate)) && original?(:backend_lookup, backend.method(:lookup))
          end

          @rejected = backend
          nil
        end

        # Whether nobody but I18n defines the method. The last one that passed
        # is remembered, as comparing with it is cheaper than finding its source.
        def original?(key, method)
          method == @originals[key] || known_source?(key, method)
        end

        def known_source?(key, method)
          definition = method
          while definition
            return false unless SOURCES.match?(definition.source_location&.first)
            definition = definition.super_method
          end

          @originals = @originals.merge(key => method).freeze
          true
        end

        # Returns the entry of the key, or else the one of the first default that
        # has one, down to the first default that isn't a key.
        def find(table, key, options)
          if scope = options[:scope]
            Array === scope ? scope.each { |name| table = lookup(table, name) } : table = lookup(table, scope)
          end
          entry = lookup(table, key)

          if entry.nil? && defaults = options[:default]
            return lookup(table, defaults) if Symbol === defaults
            return unless Array === defaults

            defaults.each do |default|
              defaults = nil unless Symbol === default
              entry = lookup(table, default) if defaults && entry.nil?
            end
          end

          entry
        end

        # Returns what the entry stands for, or nil if it takes I18n to tell.
        # There is only a +config+ if there are values to interpolate.
        def evaluate(entry, options, config)
          if Hash === entry
            return entry unless count = options[:count]
            return unless original?(:backend_pluralize, @backend.method(:pluralize))

            entry = entry[count == 0 && entry.key?(:zero) ? :zero : count == 1 ? :one : :other]
          end

          if String === entry
            if config.nil?
              entry.dup unless entry.include?("%{")
            elsif config.interpolation_patterns == ::I18n::DEFAULT_INTERPOLATION_PATTERNS
              interpolate(entry, options)
            end
          elsif Integer === entry
            entry
          end
        end

        # Returns nil if there is anything to fill in but plain values. I18n may
        # interpolate the translation of a default again, so a value with a
        # percent sign isn't plain.
        def interpolate(entry, options)
          return entry.dup if (parts = split(entry)).size == 1
          return unless parts.any? && original?(:backend_interpolate, @backend.method(:interpolate))

          text = parts[0].dup
          parts.each do |part|
            if Symbol === part
              value = options.fetch(part) { return }
              unless Integer === value
                return if value.respond_to?(:call) || value.to_s.include?("%")
              end
              text << value.to_s
            elsif !part.equal?(parts[0])
              text << part
            end
          end
          text
        end

        # Splits a text like <tt>"%{count} days"</tt> into its first text, which
        # may be empty, and the names and texts that follow. Returns an empty
        # Array if there is more to it.
        def split(entry)
          @texts[entry] || begin
            text, *rest = entry.split("%", -1)
            parts = [text.to_s]
            rest.each do |part|
              name = part[/\A\{(\w+)\}/, 1]&.to_sym
              break parts = [] if name.nil? || option_kinds.key?(name)

              parts << name << part.delete_prefix("{#{name}}")
            end
            @texts[entry] = parts.each(&:freeze).freeze if @texts.size < 1000
            parts
          end
        end
    end
  end
end
