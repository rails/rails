# frozen_string_literal: true

require "active_support/core_ext/string/filters"
require "active_support/inspect_backport"

module ActiveModel
  # Active \Model \Error
  # ====================
  #
  # Represents one single error
  class Error
    CALLBACKS_OPTIONS = [:if, :unless, :on, :except_on, :allow_nil, :allow_blank, :strict].freeze
    MESSAGE_OPTIONS = [:message].freeze

    class_attribute :i18n_customize_full_message, default: false

    def self.full_message(attribute, message, base) # :nodoc:
      return message if attribute == :base

      base_class = base.class
      attribute = attribute.to_s

      if i18n_customize_full_message && base_class.respond_to?(:i18n_scope)
        attribute = attribute.remove(/\[\d+\]/)
        parts = attribute.split(".")
        attribute_name = parts.pop
        namespace = parts.join("/") unless parts.empty?
        attributes_scope = "#{base_class.i18n_scope}.errors.models"

        if namespace
          defaults = base_class.lookup_ancestors.map do |klass|
            [
              :"#{attributes_scope}.#{klass.model_name.i18n_key}/#{namespace}.attributes.#{attribute_name}.format",
              :"#{attributes_scope}.#{klass.model_name.i18n_key}/#{namespace}.format",
            ]
          end
        else
          defaults = base_class.lookup_ancestors.map do |klass|
            [
              :"#{attributes_scope}.#{klass.model_name.i18n_key}.attributes.#{attribute_name}.format",
              :"#{attributes_scope}.#{klass.model_name.i18n_key}.format",
            ]
          end
        end

        defaults.flatten!
      else
        defaults = []
      end

      defaults << :"errors.format"
      defaults << "%{attribute} %{message}"

      attr_name = if attribute.include?(".")
        attribute.remove(/\.base\z/).tr(".", "_").humanize
      else
        attribute.humanize
      end
      attr_name = base_class.human_attribute_name(attribute, {
        default: attr_name,
        base: base,
      })

      I18n.t(defaults.shift,
        default:  defaults,
        attribute: attr_name,
        message:   message)
    end

    def self.generate_message(attribute, type, base, options) # :nodoc:
      type = options.delete(:message) if options[:message].is_a?(Symbol)
      value = (attribute != :base ? base.read_attribute_for_validation(attribute) : nil)

      options = {
        model: base.model_name.human,
        attribute: base.class.human_attribute_name(attribute, { base: base }),
        value: value,
        object: base
      }.merge!(options)

      if base.class.respond_to?(:i18n_scope)
        i18n_scope = base.class.i18n_scope
        i18n_scope = i18n_scope.to_s
        attribute = attribute.to_s
        attribute = attribute.remove(/\[\d+\]/) if attribute.include?("[")

        defaults = []
        base.class.lookup_ancestors.each do |klass|
          defaults << :"#{i18n_scope}.errors.models.#{klass.model_name.i18n_key}.attributes.#{attribute}.#{type}"
          defaults << :"#{i18n_scope}.errors.models.#{klass.model_name.i18n_key}.#{type}"
        end
        defaults << :"#{i18n_scope}.errors.messages.#{type}"

        unless options[:message]
          [defaults.drop(1), [:"errors.attributes.#{attribute}.#{type}", :"errors.messages.#{type}"]].each do |other_keys|
            catch(:exception) do
              translation = I18n.translate(defaults.first, **options, default: other_keys, throw: true)
              return translation unless translation.nil?
            end
          end
        end
      else
        defaults = []
      end

      defaults << :"errors.attributes.#{attribute}.#{type}"
      defaults << :"errors.messages.#{type}"

      key = defaults.shift
      defaults = options.delete(:message) if options[:message]
      options[:default] = defaults

      I18n.translate(key, **options)
    end

    #: (top, Symbol, ?(Symbol | String)?, **untyped) -> void
    def initialize(base, attribute, type = :invalid, **options)
      @base = base
      @attribute = attribute
      @raw_type = type
      @type = type || :invalid
      @options = options
    end

    def initialize_dup(other) # :nodoc:
      @attribute = @attribute.dup
      @raw_type = @raw_type.dup
      @type = @type.dup
      @options = @options.deep_dup
    end

    # The object which the error belongs to
    attr_reader :base #: top
    # The attribute of `base` which the error belongs to
    attr_reader :attribute #: Symbol
    # The type of error, defaults to `:invalid` unless specified
    attr_reader :type #: Symbol | String
    # The raw value provided as the second parameter when calling
    # `errors#add`
    attr_reader :raw_type #: (Symbol | String)?
    # The options provided when calling `errors#add`
    attr_reader :options #: Hash[Symbol, top]

    # Returns the error message.
    #
    # ```
    # error = ActiveModel::Error.new(person, :name, :too_short, count: 5)
    # error.message
    # # => "is too short (minimum is 5 characters)"
    # ```
    #
    #: () -> String
    def message
      case raw_type
      when Symbol
        self.class.generate_message(attribute, raw_type, @base, options.except(*CALLBACKS_OPTIONS))
      else
        raw_type
      end
    end

    # Returns the error details.
    #
    # ```
    # error = ActiveModel::Error.new(person, :name, :too_short, count: 5)
    # error.details
    # # => { error: :too_short, count: 5 }
    # ```
    #
    #: () -> Hash[Symbol, top]
    def details
      { error: raw_type }.merge(options.except(*CALLBACKS_OPTIONS + MESSAGE_OPTIONS))
    end
    alias_method :detail, :details

    # Returns the full error message.
    #
    # ```
    # error = ActiveModel::Error.new(person, :name, :too_short, count: 5)
    # error.full_message
    # # => "Name is too short (minimum is 5 characters)"
    # ```
    #
    #: () -> String
    def full_message
      self.class.full_message(attribute, message, @base)
    end

    # See if error matches provided `attribute`, `type`, and `options`.
    #
    # Omitted params are not checked for a match.
    #
    #: (Symbol, ?Symbol?, **untyped) -> bool
    def match?(attribute, type = nil, **options)
      if @attribute != attribute || (type && @type != type)
        return false
      end

      options.each do |key, value|
        if @options[key] != value
          return false
        end
      end

      true
    end

    # See if error matches provided `attribute`, `type`, and `options` exactly.
    #
    # All params must be equal to Error's own attributes to be considered a
    # strict match. Callback and message options are filtered from both sides.
    #
    #: (Symbol, Symbol, **untyped) -> bool
    def strict_match?(attribute, type, **options)
      return false unless match?(attribute, type)

      options.except(*CALLBACKS_OPTIONS + MESSAGE_OPTIONS) == @options.except(*CALLBACKS_OPTIONS + MESSAGE_OPTIONS)
    end

    def ==(other) # :nodoc:
      other.is_a?(self.class) && attributes_for_hash == other.attributes_for_hash
    end
    alias eql? ==

    def hash # :nodoc:
      attributes_for_hash.hash
    end

    ActiveSupport::InspectBackport.apply(self)

    private
      def instance_variables_to_inspect
        [:@attribute, :@type, :@options].freeze
      end

    protected
      def attributes_for_hash
        [@base, @attribute, @raw_type, @options.except(*CALLBACKS_OPTIONS)]
      end
  end

  ActiveSupport.run_load_hooks(:active_model_error, Error)
end
