# frozen_string_literal: true

module ActiveRecord::Associations::Builder # :nodoc:
  class HasMany < CollectionAssociation # :nodoc:
    def self.macro
      :has_many
    end

    def self.valid_options(options)
      valid = super + [:counter_cache, :join_table, :index_errors, :fallback_order, :as, :through]
      valid += [:foreign_type] if options[:as]
      valid += options[:through] ? [:source, :source_type, :disable_joins] : [:limits_per_record]
      valid += [:ensuring_owner_was] if options[:dependent] == :destroy_async
      valid
    end

    def self.valid_dependent_options
      [:destroy, :delete_all, :nullify, :restrict_with_error, :restrict_with_exception, :destroy_async]
    end

    def self.define_callbacks(model, reflection)
      super
      add_counter_cache_column(model, reflection) if reflection.options[:as] && reflection.options[:counter_cache]
    end

    # A polymorphic `belongs_to` doesn't know its owners, so it can't do this.
    def self.add_counter_cache_column(model, reflection)
      model._counter_cache_columns = (model._counter_cache_columns | [reflection.counter_cache_column]).freeze
    end

    private_class_method :macro, :valid_options, :valid_dependent_options, :add_counter_cache_column
  end
end
