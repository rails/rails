# frozen_string_literal: true

# :markup: rdoc

require "active_support/core_ext/string/filters"

module ActiveRecord
  # = Active Record Reflection
  module Reflection # :nodoc:
    extend ActiveSupport::Concern

    included do
      class_attribute :_reflections, instance_writer: false, default: {}.freeze
      class_attribute :aggregate_reflections, instance_writer: false, default: {}.freeze
      class_attribute :automatic_scope_inversing, instance_writer: false, default: false
      class_attribute :automatically_invert_plural_associations, instance_writer: false, default: false
    end

    class << self
      def create(macro, name, scope, options, ar)
        reflection = reflection_class_for(macro).new(name, scope, options, ar)
        options[:through] ? ThroughReflection.new(reflection) : reflection
      end

      def add_reflection(ar, name, reflection)
        name = name.to_sym

        ar.clear_reflections_cache
        ar.descendants.each(&:clear_reflections_cache)

        ActiveSupport::ClassAttribute.update(ar, :_reflections) do |reflections|
          existing = reflections[name]
          next reflections if existing && existing.active_record < ar

          reflections.except(name).merge!(name => reflection).freeze
        end
      end

      def add_aggregate_reflection(ar, name, reflection)
        name = name.to_sym

        ActiveSupport::ClassAttribute.update(ar, :aggregate_reflections) do |reflections|
          existing = reflections[name]
          next reflections if existing && existing.active_record < ar

          reflections.merge(name => reflection).freeze
        end
      end

      private
        def reflection_class_for(macro)
          case macro
          when :composed_of
            AggregateReflection
          when :has_many
            HasManyReflection
          when :has_one
            HasOneReflection
          when :belongs_to
            BelongsToReflection
          else
            raise "Unsupported Macro: #{macro}"
          end
        end
    end

    # = Active Record Reflection
    #
    # \Reflection enables the ability to examine the associations and aggregations of
    # Active Record classes and objects. This information, for example,
    # can be used in a form builder that takes an Active Record object
    # and creates input fields for all of the attributes depending on their type
    # and displays the associations to other objects.
    #
    # MacroReflection class has info for AggregateReflection and AssociationReflection
    # classes.
    module ClassMethods
      # Returns an array of AggregateReflection objects for all the aggregations in the class.
      #
      #: () -> Array[ActiveRecord::Reflection::AggregateReflection]
      def reflect_on_all_aggregations
        aggregate_reflections.values
      end

      # Returns the AggregateReflection object for the named +aggregation+ (use the symbol).
      #
      #   Account.reflect_on_aggregation(:balance) # => the balance AggregateReflection
      #
      #: (String | Symbol) -> ActiveRecord::Reflection::AggregateReflection?
      def reflect_on_aggregation(aggregation)
        aggregate_reflections[aggregation.to_sym]
      end

      # Returns a Hash of name of the reflection as the key and an AssociationReflection as the value.
      #
      #   Account.reflections # => {"balance" => AggregateReflection}
      #
      #: () -> Hash[String, ActiveRecord::Reflection::AssociationReflection | ActiveRecord::Reflection::ThroughReflection]
      def reflections
        normalized_reflections.stringify_keys
      end

      def normalized_reflections # :nodoc:
        @__reflections ||= begin
          ref = {}

          _reflections.each do |name, reflection|
            parent_reflection = reflection.parent_reflection

            if parent_reflection
              parent_name = parent_reflection.name
              ref[parent_name] = parent_reflection
            else
              ref[name] = reflection
            end
          end

          ref.freeze
        end
      end

      # Returns an array of AssociationReflection objects for all the
      # associations in the class. If you only want to reflect on a certain
      # association type, pass in the symbol (<tt>:has_many</tt>, <tt>:has_one</tt>,
      # <tt>:belongs_to</tt>) as the first parameter.
      #
      # Example:
      #
      #   Account.reflect_on_all_associations             # returns an array of all associations
      #   Account.reflect_on_all_associations(:has_many)  # returns an array of all has_many associations
      #
      def reflect_on_all_associations(macro = nil)
        association_reflections = normalized_reflections.values
        association_reflections.select! { |reflection| reflection.macro == macro } if macro
        association_reflections
      end

      # Returns the AssociationReflection object for the +association+ (use the symbol).
      #
      #   Account.reflect_on_association(:owner)             # returns the owner AssociationReflection
      #   Invoice.reflect_on_association(:line_items).macro  # returns :has_many
      #
      #: (String | Symbol) -> (ActiveRecord::Reflection::AssociationReflection | ActiveRecord::Reflection::ThroughReflection)?
      def reflect_on_association(association)
        normalized_reflections[association.to_sym]
      end

      def _reflect_on_association(association) # :nodoc:
        _reflections[association.to_sym]
      end

      # Returns an array of AssociationReflection objects for all associations which have <tt>:autosave</tt> enabled.
      #
      #: () -> Array[ActiveRecord::Reflection::AssociationReflection | ActiveRecord::Reflection::ThroughReflection]
      def reflect_on_all_autosave_associations
        reflections = normalized_reflections.values
        reflections.select! { |reflection| reflection.options[:autosave] }
        reflections
      end

      def clear_reflections_cache # :nodoc:
        @__reflections = nil
      end

      private
        def inherited(subclass)
          super
          subclass.class_eval do
            @__reflections = nil
          end
        end
    end

    # Holds all the methods that are shared between MacroReflection and ThroughReflection.
    #
    #   AbstractReflection
    #     MacroReflection
    #       AggregateReflection
    #       AssociationReflection
    #         HasManyReflection
    #         HasOneReflection
    #         BelongsToReflection
    #         HasAndBelongsToManyReflection
    #     ThroughReflection
    #     PolymorphicReflection
    #     RuntimeReflection
    class AbstractReflection # :nodoc:
      def initialize
        @class_name = nil
        @inverse_of = nil
        @inverse_which_updates_counter_cache_defined = false
        @inverse_which_updates_counter_cache = nil
      end

      def through_reflection?
        false
      end

      # Whether this reads one record of its owner's by a key of its own. One
      # that reads through links does not: those links read it.
      def reads_one_record?
        has_one? && !through_reflection?
      end

      # The columns a record of the klass is read by. A table with no primary
      # key has none, so no record of it can be matched by key.
      def key_columns
        Array(klass.primary_key)
      end

      # Those columns read off a table, as the one value a subquery's row is
      # matched against: a composite key is the row its columns make.
      def key_value(table)
        columns = key_columns.map { |column| table[column] }
        columns.one? ? columns.first : Arel::Nodes::Grouping.new(columns)
      end

      def table_name
        klass.table_name
      end

      # Returns a new, unsaved instance of the associated class. +attributes+ will
      # be passed to the class's constructor.
      def build_association(attributes, &block)
        klass.new(attributes, &block)
      end

      # Returns the class name for the macro.
      #
      # <tt>composed_of :balance, class_name: 'Money'</tt> returns <tt>'Money'</tt>
      # <tt>has_many :clients</tt> returns <tt>'Client'</tt>
      def class_name
        @class_name ||= -(options[:class_name] || derive_class_name).to_s
      end

      # Returns a list of scopes that should be applied for this Reflection
      # object when querying the database.
      def scopes
        scope ? [scope] : []
      end

      def join_scope(table, foreign_table, foreign_klass)
        predicate_builder = klass.predicate_builder.with(TableMetadata.new(klass, table))
        klass_scope = merged_join_scope(table, foreign_klass, predicate_builder)

        # Add the STI type condition after merging the association scope, so
        # that it is not removed by a condition on the inheritance column in
        # the scope, the same as loading the association.
        if klass.finder_needs_type_condition?
          klass_scope._where!(klass.send(:type_condition, table))
        end

        join_correlation(table, foreign_table, foreign_klass, predicate_builder).each do |predicate|
          klass_scope._where!(predicate)
        end

        klass_scope
      end

      # The klass's default scopes with the scopes of the association merged over
      # them, before the STI type condition and the predicates that tie the rows
      # to their owner's.
      def merged_join_scope(table, foreign_klass, predicate_builder, record = nil) # :nodoc:
        scope_chain_items = join_scopes(table, predicate_builder, klass, record)
        klass_scope       = klass_join_scope(table, predicate_builder)

        where_clause = klass_scope.where_clause
        association_route_for_join(foreign_klass).destination_fixed_values.each do |column, value|
          klass_scope._where!(column => value)
        end
        unless scope_chain_items.empty?
          fixed_clause = klass_scope.where_clause - where_clause
          scope_chain_items.inject(klass_scope, &:merge!)
          keep_owner_conditions(klass_scope, Relation::WhereClause.empty, fixed_clause)
        end

        klass_scope
      end

      # The predicates that tie the rows to their owner's, which #join_scope
      # ends with. A join of its own can read the owner's table; a subquery
      # cannot, and leaves them to the join around it.
      def join_correlation(table, foreign_table, foreign_klass, predicate_builder = nil) # :nodoc:
        predicate_builder ||= klass.predicate_builder.with(TableMetadata.new(klass, table))

        association_route_for_join(foreign_klass).each_match.map do |origin_column, destination_column|
          destination_attribute = predicate_builder.predicate_attribute(table[destination_column])
          origin_attribute = predicate_builder.predicate_attribute(foreign_table[origin_column])

          destination_attribute.eq(origin_attribute)
        end
      end

      # Re-applies the conditions tying the records to the owner (the key and
      # the polymorphic type) that the association scope removed or replaced,
      # or warns that it does when +association_scope_keeps_owner_conditions+
      # is disabled.
      def keep_owner_conditions(scope, key_clause, type_clause = Relation::WhereClause.empty) # :nodoc:
        removed_key = key_clause - scope.where_clause
        removed_type = type_clause - scope.where_clause
        return if removed_key.empty? && removed_type.empty?

        if ActiveRecord.association_scope_keeps_owner_conditions
          scope.where_clause += removed_key + removed_type
          return
        end

        columns = (removed_key + removed_type).extract_attributes.map do |attr|
          "`#{attr.relation.table_alias || attr.relation.name}.#{attr.name}`"
        end.uniq

        hints = []
        unless removed_key.empty?
          hints << "To load records of other owners, use a scope or a method instead of the association."
        end
        unless removed_type.empty?
          hints << "To store a different polymorphic type for the owner, override `polymorphic_name` on the owner class. " \
            "To query records of another type, use `foreign_key:` and `where` instead of `as:`."
        end

        ActiveRecord.deprecator.warn(<<~MSG.squish)
          An association scope removes or replaces the conditions tying the records
          to the owner on #{columns.join(", ")} of the `#{active_record.name}##{name}` association.
          This behavior is deprecated and in Rails 8.3 these conditions will always be applied.
          To opt in to the new behavior now, set
          `config.active_record.association_scope_keeps_owner_conditions = true`.
          #{hints.join(" ")}
        MSG
      end

      # Adds the STI type condition of +klass+ on +table+ after merging the
      # association scope, so that a condition on the inheritance column in the
      # association scope doesn't replace it, unless the association scope
      # removes it with +unscope+ (or +rewhere+).
      def add_sti_type_condition(scope, klass, table) # :nodoc:
        return unless klass.finder_needs_type_condition?

        type_clause = Relation::WhereClause.new([klass.send(:type_condition, table)])
        kept_clause = type_clause
        unless scope.unscope_values.empty?
          type_scope = Relation.create(klass, table: table)
          type_scope.where_clause = type_clause
          kept_clause = type_scope.unscope!(*scope.unscope_values).where_clause
        end
        scope.where_clause += kept_clause
        keep_sti_type_condition(scope, klass, table, type_clause - kept_clause)
      end

      # Re-applies the STI type condition of +klass+ on +table+ that the
      # association scope removed, or warns that it does when
      # +association_scope_keeps_sti_type_condition+ is disabled. Narrowing it
      # to some of +klass+'s own classes (e.g. `rewhere(type: "SubClass")`) is
      # fine.
      def keep_sti_type_condition(scope, klass, table, removed_clause = nil) # :nodoc:
        return unless klass.finder_needs_type_condition?

        type_clause = Relation::WhereClause.new([klass.send(:type_condition, table)])
        removed_clause ||= type_clause - scope.where_clause
        return if removed_clause.empty?

        column = klass.inheritance_column
        if sti_names = scope.where_clause.to_h(table.name)[column]
          return if (Array(sti_names) - Array(type_clause.to_h(table.name)[column])).empty?
        end

        if ActiveRecord.association_scope_keeps_sti_type_condition
          scope.where_clause += removed_clause
          return
        end

        ActiveRecord.deprecator.warn(<<~MSG.squish)
          An association scope removes the STI type condition of
          `#{klass.name}` on `#{table.name}.#{column}` of the
          `#{active_record.name}##{name}` association. This behavior is
          deprecated and in Rails 8.3 the condition will always be applied.
          To opt in to the new behavior now, set
          `config.active_record.association_scope_keeps_sti_type_condition = true`.
          To load records of other classes, use `class_name: "#{klass.base_class.name}"` instead.
        MSG
      end

      # Only a +PolymorphicReflection+, built for a +source_type:+, has a source
      # type condition to keep.
      def keep_source_type_condition(scope, table) # :nodoc:
      end

      def source_type_clause(table) # :nodoc:
        Relation::WhereClause.empty
      end

      # Merging the scopes leaves one condition on the type, so the `source_type`
      # cannot be told from the link's own condition afterwards.
      def without_source_type # :nodoc:
        self
      end

      def association_scope_cache(klass, routes, connection, &block)
        key = [self, *routes]
        klass.cached_find_by_statement(connection, key, &block)
      end

      def association_route_for_join(origin_class, destination_class: klass)
        association_route(origin_class: origin_class, destination_class: destination_class)
      end

      def join_scopes(table, predicate_builder = nil, klass = self.klass, record = nil) # :nodoc:
        if scope
          [scope_for(build_scope(table, predicate_builder, klass), record)]
        else
          []
        end
      end

      # The klass's default scopes, built on `table` (which may be an alias).
      # The STI type condition isn't included, since a scope merged over this
      # one would remove it. Callers add it after merging the association scope.
      def klass_join_scope(table, predicate_builder = nil) # :nodoc:
        klass.scope_for_association(build_scope(table, predicate_builder))
      end

      def constraints
        chain.flat_map(&:scopes)
      end

      def counter_cache_column
        return @counter_cache_column if defined?(@counter_cache_column)

        counter_cache = options[:counter_cache]
        @counter_cache_column =
          if belongs_to?
            if counter_cache
              counter_cache[:column] || -"#{active_record.name.demodulize.underscore.pluralize}_count"
            end
          else
            -((counter_cache && counter_cache[:column]) || "#{name}_count")
          end
      end

      def inverse_of
        return unless inverse_name

        @inverse_of ||= klass._reflect_on_association inverse_name
      end

      def check_validity_of_inverse!
        if !polymorphic? && has_inverse?
          if inverse_of.nil?
            raise InverseOfAssociationNotFoundError.new(self)
          end
          if inverse_of == self
            raise InverseOfAssociationRecursiveError.new(self)
          end
        end
      end

      # We need to avoid the following situation:
      #
      #   * An associated record is deleted via record.destroy
      #   * Hence the callbacks run, and they find a belongs_to on the record with a
      #     :counter_cache options which points back at our owner. So they update the
      #     counter cache.
      #   * In which case, we must make sure to *not* update the counter cache, or else
      #     it will be decremented twice.
      #
      # Hence this method.
      def inverse_which_updates_counter_cache
        unless @inverse_which_updates_counter_cache_defined
          if counter_cache_column
            inverse_candidates = inverse_of ? [inverse_of] : klass.reflect_on_all_associations(:belongs_to)
            @inverse_which_updates_counter_cache = inverse_candidates.find do |inverse|
              inverse.counter_cache_column == counter_cache_column && (inverse.polymorphic? || inverse.klass == active_record)
            end
          end
          @inverse_which_updates_counter_cache_defined = true
        end
        @inverse_which_updates_counter_cache
      end
      alias inverse_updates_counter_cache? inverse_which_updates_counter_cache

      def inverse_updates_counter_in_memory?
        inverse_of && inverse_which_updates_counter_cache == inverse_of
      end

      # Returns whether this association has a counter cache.
      #
      # The counter_cache option must be given on either the owner or inverse
      # association, and the column must be present on the owner.
      def has_cached_counter?
        options[:counter_cache] ||
          inverse_which_updates_counter_cache && inverse_which_updates_counter_cache.options[:counter_cache] &&
          active_record.has_attribute?(counter_cache_column)
      end

      # Returns whether this association has a counter cache and its column values were backfilled
      # (and so it is used internally by methods like +size+/+any?+/etc).
      def has_active_cached_counter?
        return false unless has_cached_counter?

        counter_cache = options[:counter_cache] ||
                        (inverse_which_updates_counter_cache && inverse_which_updates_counter_cache.options[:counter_cache])

        counter_cache[:active] != false
      end

      def counter_must_be_updated_by_has_many?
        !inverse_updates_counter_in_memory? && has_cached_counter?
      end

      def alias_candidate(name)
        "#{plural_name}_#{name}"
      end

      def chain
        collect_join_chain
      end

      def build_scope(table, predicate_builder = nil, klass = self.klass)
        Relation.create(klass, table:, predicate_builder:)
      end

      def strict_loading?
        options[:strict_loading]
      end

      # Whether the scope's `limit` picks each owner's own records. The option
      # says so for one association, the model's default for the ones it declares.
      def limits_per_record?
        !!options.fetch(:limits_per_record) { active_record.limits_per_record_by_default }
      end

      # Whether the scope picks the records this reads for each owner of its
      # own, which a chain reading through it reaches no further than.
      def limits_own_records?(klass = nil, owner: nil)
        return false unless limits_per_record?
        # One that takes the owner reads a different limit for each of them.
        return false unless scope && (scope.arity == 0 || owner)

        # Read after the guards: a polymorphic one has no class to read here.
        klass ||= self.klass
        scope_for(klass.unscoped, owner).has_limit_or_offset?
      end

      # Whether the source association picks the records it reads for each
      # record in between, which a chain reading through them reads them of.
      def source_limits_own_records?
        return false unless through_reflection?
        # A limit of its own picks the records of the chain for each owner, and
        # one query cannot pick for them and for the records in between as well.
        return false if limits_own_records?
        # A source that reads through links of its own ends with the same source,
        # and the chain goes through the same records in between.
        return source_reflection.source_limits_own_records? if source_reflection.through_reflection?

        # A `has_one` reads one of them, which the order of its scope picks
        # as a `limit` of one would.
        source_reflection.limits_own_records? ||
          (source_reflection.limits_per_record? && source_reflection.reads_one_record?)
      end

      # Whether, in a chain, this picks its records for each record of the link
      # after it: a `through` association does by the scope of its source, and
      # any other link by its own.
      def limits_records_of_next_link?
        through_reflection? ? source_limits_own_records? : limits_own_records?
      end

      def strict_loading_violation_message(owner)
        message = +"`#{owner}` is marked for strict_loading."
        message << " The #{polymorphic? ? "polymorphic association" : "#{klass} association"}"
        message << " named `:#{name}` cannot be lazily loaded."
      end

      def innermost_source_reflection # :nodoc:
        self
      end

      private
        def primary_key(klass)
          klass.primary_key || raise(UnknownPrimaryKey.new(klass))
        end

        def primary_key_definition(klass)
          definition = klass.primary_key_definition
          definition.present? ? definition : raise(UnknownPrimaryKey.new(klass))
        end

        # The Key form of a model's inferred primary key. A composite key
        # resolves to its inferred key; otherwise +primary_key+ is consulted so
        # a custom getter is respected.
        def inferred_primary_key_definition(klass)
          definition = primary_key_definition(klass)

          if definition.composite?
            definition.inferred_key
          else
            name = primary_key(klass)
            definition.name == name ? definition : ActiveRecord::Key.for(name)
          end
        end

        def ensure_option_not_given_as_class!(option_name)
          if options[option_name] && options[option_name].class == Class
            raise ArgumentError, "A class was passed to `:#{option_name}` but we are expecting a string."
          end
        end
    end

    # Base class for AggregateReflection and AssociationReflection. Objects of
    # AggregateReflection and AssociationReflection are returned by the Reflection::ClassMethods.
    class MacroReflection < AbstractReflection
      # Returns the name of the macro.
      #
      # <tt>composed_of :balance, class_name: 'Money'</tt> returns <tt>:balance</tt>
      # <tt>has_many :clients</tt> returns <tt>:clients</tt>
      attr_reader :name #: Symbol

      attr_reader :scope

      # Returns the hash of options used for the macro.
      #
      # <tt>composed_of :balance, class_name: 'Money'</tt> returns <tt>{ class_name: "Money" }</tt>
      # <tt>has_many :clients</tt> returns <tt>{}</tt>
      attr_reader :options #: Hash[Symbol, top]

      attr_reader :active_record

      attr_reader :plural_name # :nodoc:

      def initialize(name, scope, options, active_record)
        super()
        @name          = name
        @scope         = scope
        @options       = normalize_options(options)
        @active_record = active_record
        @klass         = options[:anonymous_class]
        @plural_name   = active_record.pluralize_table_names ?
                            name.to_s.pluralize.dedup : name.to_s.dedup
      end

      def autosave=(autosave)
        @options[:autosave] = autosave
        parent_reflection = self.parent_reflection
        if parent_reflection
          parent_reflection.autosave = autosave
        end
      end

      # Returns the class for the macro.
      #
      # <tt>composed_of :balance, class_name: 'Money'</tt> returns the Money class
      # <tt>has_many :clients</tt> returns the Client class
      #
      #   class Company < ActiveRecord::Base
      #     has_many :clients
      #   end
      #
      #   Company.reflect_on_association(:clients).klass
      #   # => Client
      #
      # <b>Note:</b> Do not call +klass.new+ or +klass.create+ to instantiate
      # a new association object. Use +build_association+ or +create_association+
      # instead. This allows plugins to hook into association object creation.
      #
      #: () -> Class
      def klass
        _klass(class_name)
      end

      def _klass(class_name) # :nodoc:
        @klass ||= begin
          klass = nil

          if active_record.name.demodulize == class_name
            begin
              klass = compute_class("::#{class_name}")
            rescue
              # Ignored
            end
          end

          klass || compute_class(class_name)
        end
      end

      def compute_class(name)
        name.constantize
      end

      # Returns +true+ if +self+ and +other_aggregation+ have the same +name+ attribute, +active_record+ attribute,
      # and +other_aggregation+ has an options hash assigned to it.
      #
      #: (top) -> bool
      def ==(other_aggregation)
        super ||
          other_aggregation.kind_of?(self.class) &&
          name == other_aggregation.name &&
          !other_aggregation.options.nil? &&
          active_record == other_aggregation.active_record
      end

      def scope_for(relation, owner = nil)
        relation.instance_exec(owner, &scope) || relation
      end

      private
        def derive_class_name
          name.to_s.camelize
        end

        def normalize_options(options)
          counter_cache = options.delete(:counter_cache)

          if counter_cache
            active = true

            case counter_cache
            when String, Symbol
              column = -counter_cache.to_s
            when Hash
              active = counter_cache.fetch(:active, true)
              column = counter_cache[:column]&.to_s
            end

            options[:counter_cache] = { active: active, column: column }
          end

          options
        end
    end

    # Holds all the metadata about an aggregation as it was specified in the
    # Active Record class.
    class AggregateReflection < MacroReflection # :nodoc:
      def mapping
        mapping = options[:mapping] || [name, name]
        mapping.first.is_a?(Array) ? mapping : [mapping]
      end

      def freeze
        klass

        super
      end
    end

    # Holds all the metadata about an association as it was specified in the
    # Active Record class.
    class AssociationReflection < MacroReflection # :nodoc:
      def compute_class(name)
        if polymorphic?
          raise ArgumentError, "Polymorphic associations do not support computing the class."
        end

        begin
          klass = active_record.send(:compute_type, name)
        rescue NameError => error
          if error.name.match?(/(?:\A|::)#{name}\z/)
            message = "Missing model class #{name} for the #{active_record}##{self.name} association."
            message += " You can specify a different model class with the :class_name option." unless options[:class_name]
            raise NameError.new(message, name)
          else
            raise
          end
        end

        unless klass < ActiveRecord::Base
          raise ArgumentError, "The #{name} model class for the #{active_record}##{self.name} association is not an ActiveRecord::Base subclass."
        end

        klass
      end

      # The class if it can be found already. Unlike `klass`, this doesn't remember
      # it, as a class that takes precedence may still be defined.
      def find_klass # :nodoc:
        klass = "::#{class_name}".safe_constantize if active_record.name&.demodulize == class_name
        klass || active_record.find_type(class_name)
      end

      attr_reader :type, :foreign_type, :extensions
      attr_accessor :parent_reflection # Reflection

      FROZEN_EMPTY_ARRAY = [].freeze
      private_constant :FROZEN_EMPTY_ARRAY

      def initialize(name, scope, options, active_record)
        super

        @validated = false
        @type = -(options[:foreign_type]&.to_s || "#{options[:as]}_type") if options[:as]
        @foreign_type = -(options[:foreign_type]&.to_s || "#{name}_type") if options[:polymorphic]
        @join_table = nil
        @foreign_key_definition = nil
        @association_foreign_key_definition = nil
        @association_primary_key_definition = nil
        @active_record_primary_key_definition = nil
        @default_association_route = nil
        @default_association_route_key = :"active_record_default_association_route_#{object_id}"
        @extensions = options[:extend] ? Array(options[:extend]) : FROZEN_EMPTY_ARRAY
        @extensions = @extensions.dup.freeze unless @extensions.frozen?

        if options[:query_constraints]
          raise ConfigurationError, <<~MSG.squish
            Setting `query_constraints:` option on `#{active_record}.#{macro} :#{name}` is not allowed.
            To get the same behavior, use the `foreign_key` option instead.
          MSG
        end

        # If the foreign key is an array, set query constraints options and don't use the foreign key
        if options[:foreign_key].is_a?(Array)
          options[:query_constraints] = options.delete(:foreign_key)
        end

        @deprecated = !!options[:deprecated]

        ensure_option_not_given_as_class!(:class_name)
      end

      def freeze
        return self if frozen?

        check_validity!

        # The primary keys are only memoized with the option. Without it, a join
        # model may not even have one.
        association_primary_key_definition if belongs_to? && options[:primary_key]

        if polymorphic?
          inverse_name
        else
          klass
          inverse_of
          inverse_which_updates_counter_cache
        end

        active_record_primary_key_definition if options[:primary_key]
        association_foreign_key_definition
        counter_cache_column
        foreign_key_definition
        @scope = ActiveSupport::Ractors.try_shareable_proc(@scope) if @scope

        super
      end

      def association_route_chain(origin_class: active_record, destination_class: nil)
        [association_route(origin_class: origin_class, destination_class: destination_class)]
      end

      def join_table
        @join_table ||= -(options[:join_table]&.to_s || derive_join_table)
      end

      def association_route(origin_class: active_record, destination_class: nil)
        if origin_class.equal?(active_record) && (slot = @default_association_route) &&
            (destination_class.nil? || destination_class.equal?(slot[1])) && current_default_association_route?(slot)
          return slot[3]
        end

        destination_class ||= klass unless polymorphic?

        if origin_class.equal?(active_record) && destination_class.equal?(default_destination_class)
          return default_association_route
        end

        # Schema contexts are replaced on reload, so key by both endpoints to
        # avoid reusing routes with outdated keys.
        by_destination = association_route_cache.fetch_or_store(origin_class.schema_context) { AssociationRoute::Cache.new }
        by_destination.fetch_or_store(destination_class&.schema_context) do
          resolve_association_route(origin_class, destination_class)
        end
      end

      def foreign_key(infer_from_inverse_of: true)
        foreign_key_definition(infer_from_inverse_of: infer_from_inverse_of).name
      end

      # Same as +foreign_key+ but returns an ActiveRecord::Key.
      def foreign_key_definition(infer_from_inverse_of: true) # :nodoc:
        @foreign_key_definition ||= if options[:foreign_key]
          ActiveRecord::Key.for(options[:foreign_key])
        elsif options[:query_constraints]
          ActiveRecord::Key.for(options[:query_constraints])
        else
          derived_fk = derive_foreign_key(infer_from_inverse_of: infer_from_inverse_of)

          if !derived_fk.is_a?(Array) && active_record.has_query_constraints?
            derived_fk = derive_fk_query_constraints(derived_fk)
          end

          ActiveRecord::Key.for(derived_fk)
        end
      end

      def association_foreign_key
        association_foreign_key_definition.name
      end

      # Same as +association_foreign_key+ but returns an ActiveRecord::Key.
      def association_foreign_key_definition # :nodoc:
        @association_foreign_key_definition ||= ActiveRecord::Key.for(options[:association_foreign_key] || class_name.foreign_key)
      end

      def association_primary_key(klass = nil)
        association_primary_key_definition(klass).name
      end

      # Same as +association_primary_key+ but returns an ActiveRecord::Key.
      def association_primary_key_definition(klass = nil) # :nodoc:
        primary_key_definition(klass || self.klass)
      end

      def active_record_primary_key
        active_record_primary_key_definition.name
      end

      # Same as +active_record_primary_key+ but returns an ActiveRecord::Key.
      # Only an explicit +:primary_key+ is memoized; derived keys follow the
      # model's current schema.
      def active_record_primary_key_definition # :nodoc:
        if options[:primary_key]
          @active_record_primary_key_definition ||= ActiveRecord::Key.for(options[:primary_key])
        elsif active_record.has_query_constraints? || options[:query_constraints]
          ActiveRecord::Key.for(active_record.query_constraints_list)
        else
          inferred_primary_key_definition(active_record)
        end
      end

      def check_validity!
        return if @validated

        check_validity_of_inverse!

        if !polymorphic? && (klass.composite_primary_key? || active_record.composite_primary_key?)
          if (has_one? || collection?) && active_record_primary_key_definition.length != foreign_key_definition.length
            raise CompositePrimaryKeyMismatchError.new(self)
          elsif belongs_to? && association_primary_key_definition.length != foreign_key_definition.length
            raise CompositePrimaryKeyMismatchError.new(self)
          end
        end

        @validated = true
      end

      def check_eager_loadable!
        return unless scope

        unless scope.arity == 0
          raise ArgumentError, <<-MSG.squish
            The association scope '#{name}' is instance dependent (the scope
            block takes an argument). Eager loading instance dependent scopes
            is not supported.
          MSG
        end
      end

      def through_reflection
        nil
      end

      def source_reflection
        self
      end

      # A chain of reflections from this one back to the owner. For more see the explanation in
      # ThroughReflection.
      def collect_join_chain
        [self]
      end

      # The scopes of the chain, which is only this reflection.
      def constraints
        scopes
      end

      # Pass the concrete target class for polymorphic associations.
      def clear_association_scope_cache(klass = self.klass) # :nodoc:
        AssociationRoute::Cache.clear(self)
        @default_association_route = nil unless frozen?
        ActiveSupport::Ractors[@default_association_route_key] = nil
        klass.initialize_find_by_cache
      end

      def nested?
        false
      end

      def has_scope?
        scope
      end

      def has_inverse?
        inverse_name
      end

      def polymorphic_inverse_of(associated_class)
        if has_inverse?
          if inverse_relationship = associated_class._reflect_on_association(options[:inverse_of])
            inverse_relationship
          else
            raise InverseOfAssociationNotFoundError.new(self, associated_class)
          end
        end
      end

      # Returns the macro type.
      #
      # <tt>has_many :clients</tt> returns <tt>:has_many</tt>
      def macro; raise NotImplementedError; end

      # Returns whether or not this association reflection is for a collection
      # association. Returns +true+ if the +macro+ is either +has_many+ or
      # +has_and_belongs_to_many+, +false+ otherwise.
      def collection?
        false
      end

      # Returns whether or not the association should be validated as part of
      # the parent's validation.
      #
      # Unless you explicitly disable validation with
      # <tt>validate: false</tt>, validation will take place when:
      #
      # * you explicitly enable validation; <tt>validate: true</tt>
      # * you use autosave; <tt>autosave: true</tt>
      # * the association is a +has_many+ association
      def validate?
        !options[:validate].nil? ? options[:validate] : (options[:autosave] == true || collection?)
      end

      # Returns +true+ if +self+ is a +belongs_to+ reflection.
      def belongs_to?; false; end

      # Returns +true+ if +self+ is a +has_one+ reflection.
      def has_one?; false; end

      def association_class; raise NotImplementedError; end

      def polymorphic?
        options[:polymorphic]
      end

      def polymorphic_name
        active_record.polymorphic_name
      end

      def add_as_source(seed)
        seed
      end

      def add_as_polymorphic_through(reflection, seed)
        seed + [PolymorphicReflection.new(self, reflection)]
      end

      def add_as_through(seed)
        seed + [self]
      end

      def deprecated?
        @deprecated
      end

      # Resolves the default route ahead of the reflection being made
      # shareable, so that every Ractor can read it from the frozen slot.
      def prepare_default_association_route # :nodoc:
        return unless @klass || polymorphic?
        return unless active_record.send(:schema_loaded?) && (polymorphic? || klass.send(:schema_loaded?))

        default_association_route
      end

      private
        def association_route_cache
          AssociationRoute::Cache.for(self)
        end

        def default_destination_class
          polymorphic? ? nil : klass
        end

        # Slots contain [origin context, destination class, destination context, route].
        # A slot resolved before the reflection is frozen is shared until a schema
        # context changes; slots resolved later are stored per Ractor.
        def default_association_route
          slot = @default_association_route
          return slot[3] if current_default_association_route?(slot)

          if frozen?
            slot = ActiveSupport::Ractors[@default_association_route_key]
            return slot[3] if current_default_association_route?(slot)
          end

          destination_class = default_destination_class
          origin_context = active_record.schema_context
          destination_context = destination_class&.schema_context
          route = resolve_association_route(active_record, destination_class)
          slot = [origin_context, destination_class, destination_context, route].freeze

          if frozen?
            ActiveSupport::Ractors[@default_association_route_key] = slot
          else
            @default_association_route = slot
          end
          route
        end

        # Compares loaded contexts by identity: a context matching the slot's
        # was loaded when the slot was filled, so this needn't load anything.
        def current_default_association_route?(slot)
          slot &&
            slot[0].equal?(active_record.current_schema_context) &&
            slot[2].equal?(slot[1]&.current_schema_context)
        end

        def initialize_copy(other)
          super
          @default_association_route = nil
          @default_association_route_key = :"active_record_default_association_route_#{object_id}"
        end

        def resolve_association_route(origin_class, destination_class)
          fixed_values = type ? { type => -origin_class.polymorphic_name } : {}
          build_association_route(reference_class: destination_class, target_class: origin_class, fixed_values: fixed_values)
        end

        def association_route_target_key(_target_class)
          active_record_primary_key_definition
        end

        def association_route_class
          AssociationRoute::Reverse
        end

        def build_association_route(reference_class:, target_class:, fixed_values: {})
          reference = Key::Mapping.new(
            reference_key: foreign_key_definition,
            target_key: association_route_target_key(target_class)
          )
          constraints = association_route_constraints(reference_class, target_class)

          association_route_class.new(
            link: AssociationLink.for(
              reference: reference, constraints: constraints, fixed_values: fixed_values,
              reference_class: reference_class, target_class: target_class
            )
          )
        end

        def association_route_constraints(_reference_class, _target_class)
          Key::Mapping.empty
        end

        # Attempts to find the inverse association name automatically.
        # If it cannot find a suitable inverse association name, it returns
        # +nil+.
        def inverse_name
          unless defined?(@inverse_name)
            @inverse_name = options.fetch(:inverse_of) { automatic_inverse_of }
          end

          @inverse_name
        end

        # returns either +nil+ or the inverse association name that it finds.
        def automatic_inverse_of
          if can_find_inverse_of_automatically?(self)
            inverse_name = ActiveSupport::Inflector.underscore(options[:as] || active_record.name.demodulize).to_sym

            begin
              reflection = klass._reflect_on_association(inverse_name)
              if !reflection && active_record.automatically_invert_plural_associations
                plural_inverse_name = ActiveSupport::Inflector.pluralize(inverse_name)
                reflection = klass._reflect_on_association(plural_inverse_name)
              end
            rescue NameError => error
              raise unless error.name.to_s == class_name

              # Give up: we couldn't compute the klass type so we won't be able
              # to find any associations either.
              reflection = false
            end

            if valid_inverse_reflection?(reflection)
              reflection.name
            end
          end
        end

        # Checks if the inverse reflection that is returned from the
        # +automatic_inverse_of+ method is a valid reflection. We must
        # make sure that the reflection's active_record name matches up
        # with the current reflection's klass name.
        def valid_inverse_reflection?(reflection)
          reflection &&
            reflection != self &&
            foreign_key == reflection.foreign_key &&
            klass <= reflection.active_record &&
            can_find_inverse_of_automatically?(reflection, true)
        end

        # Checks to see if the reflection doesn't have any options that prevent
        # us from being able to guess the inverse automatically. First, the
        # <tt>inverse_of</tt> option cannot be set to false. Second, we must
        # have <tt>has_many</tt>, <tt>has_one</tt>, <tt>belongs_to</tt> associations.
        # Third, we must not have options such as <tt>:foreign_key</tt>
        # which prevent us from correctly guessing the inverse association.
        def can_find_inverse_of_automatically?(reflection, inverse_reflection = false)
          reflection.options[:inverse_of] != false &&
            !reflection.options[:through] &&
            !reflection.options[:foreign_key] &&
            scope_allows_automatic_inverse_of?(reflection, inverse_reflection)
        end

        # Scopes on the potential inverse reflection prevent automatic
        # <tt>inverse_of</tt>, since the scope could exclude the owner record
        # we would inverse from. Scopes on the reflection itself allow for
        # automatic <tt>inverse_of</tt> as long as
        # <tt>config.active_record.automatic_scope_inversing<tt> is set to
        # +true+ (the default for new applications).
        def scope_allows_automatic_inverse_of?(reflection, inverse_reflection)
          if inverse_reflection
            !reflection.scope
          else
            !reflection.scope || reflection.klass.automatic_scope_inversing
          end
        end

        def derive_class_name
          class_name = name.to_s
          class_name = class_name.singularize if collection?
          class_name.camelize
        end

        def derive_foreign_key(infer_from_inverse_of: true)
          if belongs_to?
            "#{name}_id"
          elsif options[:as]
            "#{options[:as]}_id"
          elsif options[:inverse_of] && infer_from_inverse_of
            inverse_of.foreign_key(infer_from_inverse_of: false)
          else
            active_record.model_name.to_s.foreign_key
          end
        end

        def derive_fk_query_constraints(foreign_key)
          primary_query_constraints = active_record.query_constraints_list
          owner_pk = active_record.primary_key

          if primary_query_constraints.size > 2
            raise ArgumentError, <<~MSG.squish
              The query constraints list on the `#{active_record}` model has more than 2
              attributes. Active Record is unable to derive the query constraints
              for the association. You need to explicitly define the query constraints
              for this association.
            MSG
          end

          if !primary_query_constraints.include?(owner_pk)
            raise ArgumentError, <<~MSG.squish
              The query constraints on the `#{active_record}` model does not include the primary
              key so Active Record is unable to derive the foreign key constraints for
              the association. You need to explicitly define the query constraints for this
              association.
            MSG
          end

          return foreign_key if primary_query_constraints.include?(foreign_key)

          first_key, last_key = primary_query_constraints

          if first_key == owner_pk
            [foreign_key, last_key.to_s]
          elsif last_key == owner_pk
            [first_key.to_s, foreign_key]
          else
            raise ArgumentError, <<~MSG.squish
              Active Record couldn't correctly interpret the query constraints
              for the `#{active_record}` model. The query constraints on `#{active_record}` are
              `#{primary_query_constraints}` and the foreign key is `#{foreign_key}`.
              You need to explicitly set the query constraints for this association.
            MSG
          end
        end

        def derive_join_table
          ModelSchema.derive_join_table_name active_record.table_name, klass.table_name
        end
    end

    class HasManyReflection < AssociationReflection # :nodoc:
      def macro; :has_many; end

      def collection?; true; end

      def association_class
        if options[:through]
          Associations::HasManyThroughAssociation
        else
          Associations::HasManyAssociation
        end
      end
    end

    class HasOneReflection < AssociationReflection # :nodoc:
      def macro; :has_one; end

      def has_one?; true; end

      def association_class
        if options[:through]
          Associations::HasOneThroughAssociation
        else
          Associations::HasOneAssociation
        end
      end
    end

    class BelongsToReflection < AssociationReflection # :nodoc:
      def macro; :belongs_to; end

      def belongs_to?; true; end

      def association_class
        if polymorphic?
          Associations::BelongsToPolymorphicAssociation
        else
          Associations::BelongsToAssociation
        end
      end

      # klass option is necessary to support loading polymorphic associations
      def association_primary_key(klass = nil)
        association_primary_key_definition(klass).name
      end

      # Same as +association_primary_key+ but returns an ActiveRecord::Key.
      # When the association uses the target model's primary key, the model's
      # cached key is returned so the common case doesn't allocate.
      def association_primary_key_definition(klass = nil) # :nodoc:
        if options[:primary_key]
          return @association_primary_key_definition ||= ActiveRecord::Key.for(options[:primary_key])
        end

        if polymorphic? && options[:inverse_of] && klass
          inverse = klass.reflect_on_association(options[:inverse_of])
          if inverse && inverse.options[:primary_key] && !inverse.options[:query_constraints]
            return inverse.active_record_primary_key_definition
          end
        end

        klass ||= self.klass

        if klass.has_query_constraints? && options[:foreign_key] && !options[:query_constraints]
          return inferred_primary_key_definition(klass)
        end

        if klass.has_query_constraints? || options[:query_constraints]
          klass.composite_query_constraints_definition
        else
          inferred_primary_key_definition(klass)
        end
      end

      private
        def resolve_association_route(origin_class, destination_class)
          if polymorphic?
            unless destination_class
              return AssociationRoute.new(link: AssociationLink.for(reference_key: foreign_key_definition, fixed_values: { foreign_type => nil }, reference_class: origin_class))
            end
            fixed_values = { foreign_type => -destination_class.polymorphic_name }
          else
            fixed_values = {}
          end

          build_association_route(reference_class: origin_class, target_class: destination_class, fixed_values: fixed_values)
        end

        def association_route_target_key(target_class)
          association_primary_key_definition(target_class)
        end

        def association_route_class
          AssociationRoute
        end

        def can_find_inverse_of_automatically?(*)
          !polymorphic? && super
        end
    end

    # A polymorphic +belongs_to+ fixed to the class of a +source_type+, so that it
    # can be joined.
    class SourceTypeReflection < BelongsToReflection # :nodoc:
      def initialize(polymorphic_reflection, source_type)
        options = polymorphic_reflection.options.except(:polymorphic, :foreign_type)
        options = options.merge(class_name: source_type, foreign_key: polymorphic_reflection.foreign_key)
        super(polymorphic_reflection.name, polymorphic_reflection.scope, options, polymorphic_reflection.active_record)
      end

      # A polymorphic association can take the key from its inverse, which one
      # that isn't polymorphic doesn't look at, so let the original pick it.
      def association_primary_key_definition(klass = nil)
        active_record._reflect_on_association(name).association_primary_key_definition(klass || self.klass)
      end
    end

    class HasAndBelongsToManyReflection < AssociationReflection # :nodoc:
      def macro; :has_and_belongs_to_many; end

      def collection?
        true
      end
    end

    # Holds all the metadata about a :through association as it was specified
    # in the Active Record class.
    class ThroughReflection < AbstractReflection # :nodoc:
      delegate :foreign_key, :foreign_key_definition, :foreign_type, :association_foreign_key,
               :association_foreign_key_definition, :type,
               :active_record_primary_key, :active_record_primary_key_definition, to: :source_reflection

      def initialize(delegate_reflection)
        super()

        @validated = false
        @delegate_reflection = delegate_reflection
        @klass = delegate_reflection.options[:anonymous_class]
        @source_reflection_name = delegate_reflection.options[:source]

        ensure_option_not_given_as_class!(:source_type)
      end

      def through_reflection?
        true
      end

      def klass
        @klass ||= delegate_reflection._klass(class_name)
      end

      def freeze
        return self if frozen?

        check_validity!
        klass
        source_reflection_name
        association_primary_key if innermost_source_reflection.options[:primary_key]
        foreign_key
        association_foreign_key
        inverse_which_updates_counter_cache
        deprecated_nested_reflections
        source_type_reflection

        super
      end

      # Returns the source of the through reflection. It checks both a singularized
      # and pluralized form for <tt>:belongs_to</tt> or <tt>:has_many</tt>.
      #
      #   class Post < ActiveRecord::Base
      #     has_many :taggings
      #     has_many :tags, through: :taggings
      #   end
      #
      #   class Tagging < ActiveRecord::Base
      #     belongs_to :post
      #     belongs_to :tag
      #   end
      #
      #   tags_reflection = Post.reflect_on_association(:tags)
      #   tags_reflection.source_reflection
      #   # => <ActiveRecord::Reflection::BelongsToReflection: @name=:tag, @active_record=Tagging, @plural_name="tags">
      #
      def source_reflection
        return unless source_reflection_name

        through_reflection.klass._reflect_on_association(source_reflection_name)
      end

      # The polymorphic source reflection fixed to +source_type+ for eager loading.
      def source_type_reflection # :nodoc:
        return unless source_type = options[:source_type]

        @source_type_reflection ||= SourceTypeReflection.new(source_reflection, source_type.to_s)
      end

      # Returns the AssociationReflection object specified in the <tt>:through</tt> option
      # of a HasManyThrough or HasOneThrough association.
      #
      #   class Post < ActiveRecord::Base
      #     has_many :taggings
      #     has_many :tags, through: :taggings
      #   end
      #
      #   tags_reflection = Post.reflect_on_association(:tags)
      #   tags_reflection.through_reflection
      #   # => <ActiveRecord::Reflection::HasManyReflection: @name=:taggings, @active_record=Post, @plural_name="taggings">
      #
      def through_reflection
        active_record._reflect_on_association(options[:through])
      end

      # Returns an array of reflections which are involved in this association. Each item in the
      # array corresponds to a table which will be part of the query for this association.
      #
      # The chain is built by recursively calling #chain on the source reflection and the through
      # reflection. The base case for the recursion is a normal association, which just returns
      # [self] as its #chain.
      #
      #   class Post < ActiveRecord::Base
      #     has_many :taggings
      #     has_many :tags, through: :taggings
      #   end
      #
      #   tags_reflection = Post.reflect_on_association(:tags)
      #   tags_reflection.chain
      #   # => [<ActiveRecord::Reflection::ThroughReflection: @delegate_reflection=#<ActiveRecord::Reflection::HasManyReflection: @name=:tags...>,
      #         <ActiveRecord::Reflection::HasManyReflection: @name=:taggings, @options={}, @active_record=Post>]
      #
      def collect_join_chain
        collect_join_reflections [self]
      end

      def association_route_chain(origin_class: active_record, destination_class: klass)
        reflections = chain
        reflections.each_with_index.map do |reflection, index|
          hop_destination_class = index.zero? ? destination_class : reflection.klass
          if index == reflections.length - 1
            reflection.association_route(origin_class: origin_class, destination_class: hop_destination_class)
          else
            reflection.association_route_for_join(reflections[index + 1].klass, destination_class: hop_destination_class)
          end
        end
      end

      def association_scope_cache(klass, routes, connection, &block)
        # The default scopes of the through models are part of the statement and
        # can change between loads.
        if chain.drop(1).any? { |reflection| reflection.klass.has_default_scope? }
          StatementCache.create(connection, &block)
        else
          super
        end
      end

      # This is for clearing cache on the reflection. Useful for tests that need to compare
      # SQL queries on associations.
      def clear_association_scope_cache # :nodoc:
        delegate_reflection.clear_association_scope_cache
        source_reflection.clear_association_scope_cache
        through_reflection.clear_association_scope_cache
      end

      def scopes
        source_reflection.scopes + super
      end

      def join_scopes(table, predicate_builder = nil, klass = self.klass, record = nil) # :nodoc:
        source_reflection.join_scopes(table, predicate_builder, klass, record) + super
      end

      def has_scope?
        scope || options[:source_type] ||
          source_reflection.has_scope? ||
          through_reflection.has_scope?
      end

      # A through association is nested if there would be more than one join table
      def nested?
        source_reflection.through_reflection? || through_reflection.through_reflection?
      end

      # We want to use the klass from this reflection, rather than just delegate straight to
      # the source_reflection, because the source_reflection may be polymorphic. We still
      # need to respect the source_reflection's :primary_key option, though.
      def association_primary_key(klass = nil)
        association_primary_key_definition(klass).name
      end

      def association_primary_key_definition(klass = nil) # :nodoc:
        # Get the innermost source reflection if the immediate source reflection has a
        # source reflection itself
        if primary_key = innermost_source_reflection.options[:primary_key]
          @association_primary_key_definition ||= ActiveRecord::Key.for(primary_key)
        else
          primary_key_definition(klass || self.klass)
        end
      end

      def association_route(**)
        raise ArgumentError, "Through associations do not have a single association route"
      end

      # The route from the final through record to the associated target.
      def source_association_route(origin_class: nil, destination_class: klass)
        if source_reflection.through_reflection?
          source_reflection.source_association_route(origin_class: origin_class, destination_class: destination_class)
        else
          source_reflection.association_route(origin_class: origin_class || through_reflection.klass, destination_class: destination_class)
        end
      end

      def association_route_for_join(origin_class, destination_class: klass)
        # The first entry in chain represents the final join to the target table,
        # so resolve that source association here.
        source_association_route(origin_class: origin_class, destination_class: destination_class)
      end

      # Gets an array of possible <tt>:through</tt> source reflection names in both singular and plural form.
      #
      #   class Post < ActiveRecord::Base
      #     has_many :taggings
      #     has_many :tags, through: :taggings
      #   end
      #
      #   tags_reflection = Post.reflect_on_association(:tags)
      #   tags_reflection.source_reflection_names
      #   # => [:tag, :tags]
      #
      def source_reflection_names
        options[:source] ? [options[:source]] : [name.to_s.singularize, name].uniq
      end

      def source_reflection_name # :nodoc:
        @source_reflection_name ||= begin
          names = [name.to_s.singularize, name].collect(&:to_sym).uniq
          names = names.find_all { |n|
            through_reflection.klass._reflect_on_association(n)
          }

          if names.length > 1
            raise AmbiguousSourceReflectionForThroughAssociation.new(
              active_record.name,
              macro,
              name,
              options,
              source_reflection_names
            )
          end
          names.first
        end
      end

      def check_validity!
        return if @validated

        if through_reflection.nil?
          raise HasManyThroughAssociationNotFoundError.new(active_record, self)
        end

        if through_reflection.polymorphic?
          if has_one?
            raise HasOneAssociationPolymorphicThroughError.new(active_record.name, self)
          else
            raise HasManyThroughAssociationPolymorphicThroughError.new(active_record.name, self)
          end
        end

        if source_reflection.nil?
          raise HasManyThroughSourceAssociationNotFoundError.new(self)
        end

        if options[:source_type] && !source_reflection.polymorphic?
          raise HasManyThroughAssociationPointlessSourceTypeError.new(active_record.name, self, source_reflection)
        end

        if source_reflection.polymorphic? && options[:source_type].nil?
          raise HasManyThroughAssociationPolymorphicSourceError.new(active_record.name, self, source_reflection)
        end

        if has_one? && through_reflection.collection?
          raise HasOneThroughCantAssociateThroughCollection.new(active_record.name, self, through_reflection)
        end

        if parent_reflection.nil?
          reflections = active_record.normalized_reflections.keys

          if reflections.index(through_reflection.name) > reflections.index(name)
            raise HasManyThroughOrderError.new(active_record.name, self, through_reflection)
          end
        end

        check_validity_of_inverse!

        @validated = true
      end

      def constraints
        scope_chain = source_reflection.constraints.map do |scope_chain_item|
          if scope_chain_item.arity == 0 || through_reflection.collection?
            scope_chain_item
          else
            through_owner_scope(scope_chain_item)
          end
        end
        scope_chain << scope if scope
        scope_chain
      end

      def add_as_source(seed)
        collect_join_reflections seed
      end

      def add_as_polymorphic_through(reflection, seed)
        collect_join_reflections(seed + [PolymorphicReflection.new(self, reflection)])
      end

      def add_as_through(seed)
        collect_join_reflections(seed + [self])
      end

      def deprecated_nested_reflections
        @deprecated_nested_reflections ||= collect_deprecated_nested_reflections
      end

      def innermost_source_reflection # :nodoc:
        source_reflection.innermost_source_reflection
      end

      private
        attr_reader :delegate_reflection

        def collect_join_reflections(seed)
          a = source_reflection.add_as_source seed
          if options[:source_type]
            through_reflection.add_as_polymorphic_through self, a
          else
            through_reflection.add_as_through a
          end
        end

        # The source association belongs to the through record, so an instance
        # dependent scope on it is evaluated with the through record as the
        # owner, the same record it would receive when the source association
        # is loaded directly. A collection has no single through record to
        # pass, so those scopes keep being evaluated with the original owner.
        def through_owner_scope(scope_chain_item)
          through_name = through_reflection.name
          lambda do |owner|
            if through_record = owner.association(through_name).reader
              instance_exec(through_record, &scope_chain_item)
            end
          end
        end

        def inverse_name; delegate_reflection.send(:inverse_name); end

        def derive_class_name
          # get the class_name of the belongs_to association of the through reflection
          options[:source_type] || source_reflection.class_name
        end

        def collect_deprecated_nested_reflections
          result = []
          [through_reflection, source_reflection].each do |reflection|
            result << reflection if reflection.deprecated?
            # Both the through and the source reflections could be through
            # themselves. Nesting can go an arbitrary number of levels down.
            if reflection.through_reflection?
              result.concat(reflection.deprecated_nested_reflections)
            end
          end
          result
        end

        delegate_methods = AssociationReflection.public_instance_methods -
          public_instance_methods

        delegate(*delegate_methods, to: :delegate_reflection)
    end

    class PolymorphicReflection < AbstractReflection # :nodoc:
      delegate :klass, :scope, :options, :plural_name, :type, :name, :active_record, :scope_for,
               :association_route, :association_route_for_join, :has_one?, :reads_one_record?,
               :source_limits_own_records?, :limits_records_of_next_link?, :innermost_source_reflection,
               to: :@reflection

      def initialize(reflection, previous_reflection, source_type: true)
        super()
        @reflection = reflection
        @previous_reflection = previous_reflection
        @source_type = source_type
      end

      # Not the source of the reflection it wraps: this one reads the records of
      # the `source_type` alone, and a scope that joins that source may join others.
      def source_reflection
        self
      end

      def join_scopes(table, predicate_builder = nil, klass = self.klass, record = nil) # :nodoc:
        scopes = @reflection.join_scopes(table, predicate_builder, klass, record)
        unless @previous_reflection.through_reflection?
          scopes += @previous_reflection.join_scopes(table, predicate_builder, klass, record)
        end
        scopes << build_scope(table, predicate_builder, klass).instance_exec(record, &source_type_scope) if @source_type
        scopes
      end

      def constraints
        @reflection.constraints + [source_type_scope]
      end

      # Re-applies the source type condition on +table+ that the association
      # scope removed or replaced, or warns that it does when
      # +association_scope_keeps_source_type_condition+ is disabled. Narrowing
      # it to, or widening it over, types whose records are in the same table
      # (e.g. `rewhere(taggable_type: ["Post", "NamedPost"])`) is fine.
      def keep_source_type_condition(scope, table) # :nodoc:
        type_clause = source_type_clause(table)
        removed_clause = type_clause - scope.where_clause
        return if removed_clause.empty?

        column = @previous_reflection.foreign_type
        if types = scope.where_clause.to_h(table.name)[column]
          return if Array(types).all? { |type| source_type?(type) }
        end

        if ActiveRecord.association_scope_keeps_source_type_condition
          scope.where_clause += removed_clause
          return
        end

        ActiveRecord.deprecator.warn(<<~MSG.squish)
          An association scope removes or replaces the `source_type:` condition
          on `#{table.name}.#{column}` of the
          `#{@previous_reflection.active_record.name}##{@previous_reflection.name}`
          association. This behavior is deprecated and in Rails 8.3 the
          condition will always be applied. To opt in to the new behavior now,
          set `config.active_record.association_scope_keeps_source_type_condition = true`.
          To load records of other types, declare one association per
          `source_type:`.
        MSG
      end

      def source_type_clause(table) # :nodoc:
        build_scope(table).instance_exec(nil, &source_type_scope).where_clause
      end

      def without_source_type # :nodoc:
        self.class.new(@reflection, @previous_reflection, source_type: false)
      end

      private
        def source_type_scope
          type = @previous_reflection.foreign_type
          source_type = @previous_reflection.options[:source_type]
          lambda { |object| where(type => source_type) }
        end

        # Records of a type in the same table are still correctly classed.
        def source_type?(type)
          source_klass = @previous_reflection.klass
          source_klass.polymorphic_class_for(type).table_name == source_klass.table_name
        rescue NameError
          false
        end
    end

    class RuntimeReflection < AbstractReflection # :nodoc:
      delegate :scope, :type, :constraints, :name, :active_record, :source_reflection,
        :source_limits_own_records?, :limits_records_of_next_link?, :innermost_source_reflection, :join_scopes, to: :@reflection

      def initialize(reflection, association, route)
        super()
        @reflection = reflection
        @association = association
        @route = route
      end

      def klass
        @association.klass
      end

      def aliased_table
        klass.arel_table
      end

      def association_route(**)
        @route
      end
    end
  end
end
