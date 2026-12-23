# frozen_string_literal: true

require "active_support/direct_translations"

module ActiveRecord
  # Active Record \RecordInvalid
  # ============================
  #
  # Raised by [ActiveRecord::Base#save!](rdoc-ref:Persistence#save!) and
  # [ActiveRecord::Base#create!](rdoc-ref:Persistence::ClassMethods#create!) when the record is invalid.
  # Use the #record method to retrieve the record which did not validate.
  #
  # ```
  # begin
  #   complex_operation_that_internally_calls_save!
  # rescue ActiveRecord::RecordInvalid => invalid
  #   puts invalid.record.errors
  # end
  # ```
  class RecordInvalid < ActiveRecordError
    attr_reader :record

    #: (?ActiveRecord::Base?) -> void
    def initialize(record = nil)
      if record
        @record = record
        errors = @record.errors.full_messages.join(", ")
        message = ActiveSupport::DirectTranslations.t(:"#{@record.class.i18n_scope}.errors.messages.record_invalid", errors: errors, default: :"errors.messages.record_invalid")
      else
        message = "Record invalid"
      end

      super(message)
    end
  end

  # Active Record \Validations
  # ==========================
  #
  # Active Record includes the majority of its validations from ActiveModel::Validations.
  #
  # In Active Record, all validations are performed on save by default.
  # Validations accept the `:on` argument to define the context where
  # the validations are active. Active Record will pass either the context of
  # `:create` or `:update` depending on whether the model is a
  # [new_record?](rdoc-ref:Persistence#new_record?).
  module Validations
    extend ActiveSupport::Concern

    include ActiveSupport::Deprecation::DeprecatedConstantAccessor

    deprecate_constant :NumericalityValidator, "ActiveModel::Validations::NumericalityValidator",
      deprecator: ActiveRecord.deprecator,
      message: "ActiveRecord::Validations::NumericalityValidator is deprecated and will be removed in Rails 8.3. " \
        "Use ActiveModel::Validations::NumericalityValidator instead."

    # The validation process on save can be skipped by passing `validate: false`.
    # The validation context can be changed by passing `context: context`.
    # The regular [ActiveRecord::Base#save](rdoc-ref:Persistence#save) method is replaced
    # with this when the validations module is mixed in, which it is by default.
    def save(**options)
      perform_validations(options) ? super : false
    end

    # Attempts to save the record just like [ActiveRecord::Base#save](rdoc-ref:Base#save) but
    # will raise an ActiveRecord::RecordInvalid exception instead of returning `false` if the record is not valid.
    def save!(**options)
      perform_validations(options) ? super : raise_validation_error
    end

    # Runs all the validations within the specified context. Returns `true` if
    # no errors are found, `false` otherwise.
    #
    # Aliased as #validate.
    #
    # If the argument is `false` (default is `nil`), the context is set to `:create` if
    # [new_record?](rdoc-ref:Persistence#new_record?) is `true`, and to `:update` if it is not.
    # If the argument is an array of contexts, `post.valid?([:create, :update])`, the validations are
    # run within multiple contexts.
    #
    # \Validations with no `:on` option will run no matter the context. \Validations with
    # some `:on` option will only run in the specified context.
    def valid?(context = nil)
      context ||= default_validation_context
      output = super(context)
      errors.empty? && output
    end

    alias_method :validate, :valid?

    # A column that was not selected raises ActiveModel::MissingAttributeError,
    # instead of being read as +nil+.
    def read_attribute_for_validation(attribute) # :nodoc:
      self.class.columns_hash.key?(attribute.to_s) ? send(attribute) : super
    end

    def custom_validation_context? # :nodoc:
      validation_context && [:create, :update].exclude?(validation_context)
    end

  private
    def default_validation_context
      new_record? ? :create : :update
    end

    def raise_validation_error
      raise(RecordInvalid.new(self))
    end

    def perform_validations(options = {})
      options[:validate] == false || valid?(options[:context])
    end
  end
end

require "active_record/validations/associated"
require "active_record/validations/uniqueness"
require "active_record/validations/presence"
require "active_record/validations/absence"
require "active_record/validations/length"
