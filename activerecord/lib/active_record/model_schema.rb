# frozen_string_literal: true

require "monitor"
require "active_record/model_schema/schema_context"

module ActiveRecord
  module ModelSchema
    extend ActiveSupport::Concern

    ##
    # :method: id_value
    # :call-seq: id_value
    #
    # Returns the underlying column value for a column named "id". Useful when defining
    # a composite primary key including an "id" column so that the value is readable.

    ##
    # :singleton-method: primary_key_prefix_type
    # :call-seq: primary_key_prefix_type
    #
    # The prefix type that will be prepended to every primary key column name.
    # The options are `:table_name` and `:table_name_with_underscore`. If the first is specified,
    # the Product class will look for "productid" instead of "id" as the primary column. If the
    # latter is specified, the Product class will look for "product_id" instead of "id". Remember
    # that this is a global setting for all Active Records.

    ##
    # :singleton-method: primary_key_prefix_type=
    # :call-seq: primary_key_prefix_type=(prefix_type)
    #
    # Sets the prefix type that will be prepended to every primary key column name.
    # The options are `:table_name` and `:table_name_with_underscore`. If the first is specified,
    # the Product class will look for "productid" instead of "id" as the primary column. If the
    # latter is specified, the Product class will look for "product_id" instead of "id". Remember
    # that this is a global setting for all Active Records.

    ##
    # :singleton-method: table_name_prefix
    # :call-seq: table_name_prefix
    #
    # The prefix string to prepend to every table name.

    ##
    # :singleton-method: table_name_prefix=
    # :call-seq: table_name_prefix=(prefix)
    #
    # Sets the prefix string to prepend to every table name. So if set to "basecamp_", all table
    # names will be named like "basecamp_projects", "basecamp_people", etc. This is a convenient
    # way of creating a namespace for tables in a shared database. By default, the prefix is the
    # empty string.
    #
    # If you are organizing your models within modules you can add a prefix to the models within
    # a namespace by defining a singleton method in the parent module called table_name_prefix which
    # returns your chosen prefix.

    ##
    # :singleton-method: table_name_suffix
    # :call-seq: table_name_suffix
    #
    # The suffix string to append to every table name.

    ##
    # :singleton-method: table_name_suffix=
    # :call-seq: table_name_suffix=(suffix)
    #
    # Works like `table_name_prefix=`, but appends instead of prepends (set to "\_basecamp" gives "projects_basecamp",
    # "people_basecamp"). By default, the suffix is the empty string.
    #
    # If you are organizing your models within modules, you can add a suffix to the models within
    # a namespace by defining a singleton method in the parent module called table_name_suffix which
    # returns your chosen suffix.

    ##
    # :singleton-method: schema_migrations_table_name
    # :call-seq: schema_migrations_table_name
    #
    # The name of the schema migrations table. By default, the value is `"schema_migrations"`.

    ##
    # :singleton-method: schema_migrations_table_name=
    # :call-seq: schema_migrations_table_name=(table_name)
    #
    # Sets the name of the schema migrations table.

    ##
    # :singleton-method: internal_metadata_table_name
    # :call-seq: internal_metadata_table_name
    #
    # The name of the internal metadata table. By default, the value is `"ar_internal_metadata"`.

    ##
    # :singleton-method: internal_metadata_table_name=
    # :call-seq: internal_metadata_table_name=(table_name)
    #
    # Sets the name of the internal metadata table.

    ##
    # :singleton-method: pluralize_table_names
    # :call-seq: pluralize_table_names
    #
    # Indicates whether table names should be the pluralized versions of the corresponding class names.
    # If true, the default table name for a Product class will be "products". If false, it would just be "product".
    # See table_name for the full rules on table/class naming. This is true, by default.

    ##
    # :singleton-method: pluralize_table_names=
    # :call-seq: pluralize_table_names=(value)
    #
    # Set whether table names should be the pluralized versions of the corresponding class names.
    # If true, the default table name for a Product class will be "products". If false, it would just be "product".
    # See table_name for the full rules on table/class naming. This is true, by default.

    ##
    # :singleton-method: implicit_order_column
    # :call-seq: implicit_order_column
    #
    # The name of the column(s) records are ordered by if no explicit order clause
    # is used during an ordered finder call. If not set the primary key is used.

    ##
    # :singleton-method: implicit_order_column=
    # :call-seq: implicit_order_column=(column_name)
    #
    # Sets the column(s) to sort records by when no explicit order clause is used
    # during an ordered finder call. Useful for models where the primary key isn't an
    # auto-incrementing integer (such as UUID).
    #
    # By default, records are subsorted by primary key to ensure deterministic results.
    # To disable this subsort behavior, set `implicit_order_column` to `["column_name", nil]`.

    ##
    # :singleton-method: immutable_strings_by_default=
    # :call-seq: immutable_strings_by_default=(bool)
    #
    # Determines whether columns should infer their type as `:string` or
    # `:immutable_string`. This setting does not affect the behavior of
    # `attribute :foo, :string`. Defaults to false.

    ##
    # :singleton-method: inheritance_column
    # :call-seq: inheritance_column
    #
    # The name of the table column which stores the class name on single-table
    # inheritance situations.
    #
    # The default inheritance column name is `type`, which means it's a
    # reserved word inside Active Record. To be able to use single-table
    # inheritance with another column name, or to use the column `type` in
    # your own model for something else, you can set `inheritance_column`:
    #
    # ```
    # self.inheritance_column = 'zoink'
    # ```
    #
    # If you wish to disable single-table inheritance altogether you can set
    # `inheritance_column` to `nil`
    #
    # ```
    # self.inheritance_column = nil
    # ```

    ##
    # :singleton-method: inheritance_column=
    # :call-seq: inheritance_column=(column)
    #
    # Defines the name of the table column which will store the class name on single-table
    # inheritance situations.

    included do
      class_attribute :primary_key_prefix_type, instance_writer: false
      class_attribute :table_name_prefix, instance_writer: false, default: ""
      class_attribute :table_name_suffix, instance_writer: false, default: ""
      class_attribute :schema_migrations_table_name, instance_accessor: false, default: "schema_migrations"
      class_attribute :internal_metadata_table_name, instance_accessor: false, default: "ar_internal_metadata"
      class_attribute :pluralize_table_names, instance_writer: false, default: true
      class_attribute :implicit_order_column, instance_accessor: false
      class_attribute :immutable_strings_by_default, instance_accessor: false

      class_attribute :inheritance_column, instance_accessor: false, default: "type"
      singleton_class.class_eval do
        alias_method :_inheritance_column=, :inheritance_column=
        private :_inheritance_column=
        alias_method :inheritance_column=, :real_inheritance_column=
      end

      initialize_load_schema_monitor

      self.ignored_columns = [].freeze
      self.only_columns = [].freeze

      delegate :type_for_attribute, :column_for_attribute, to: :class
    end

    # Derives the join table name for `first_table` and `second_table`. The
    # table names appear in alphabetical order. A common prefix is removed
    # (useful for namespaced models like Music::Artist and Music::Record):
    #
    # ```
    # artists, records => artists_records
    # records, artists => artists_records
    # music_artists, music_records => music_artists_records
    # music.artists, music.records => music.artists_records
    # ```
    def self.derive_join_table_name(first_table, second_table) # :nodoc:
      [first_table.to_s, second_table.to_s].sort.join("\0").gsub(/^(.*[_.])(.+)\0\1(.+)/, '\1\2_\3').tr("\0", "_")
    end

    module ClassMethods
      def current_schema_context # :nodoc:
        @schema_context
      end

      def schema_context # :nodoc:
        return @schema_context if @schema_context

        ActiveSupport::Ractors.on_main(self) do
          @load_schema_monitor.synchronize do
            @schema_context ||= ActiveSupport::Ractors.make_shareable(build_schema_context)
          end
        end
      end

      def build_schema_context # :nodoc:
        ActiveRecord::ModelSchema::SchemaContext.new(self)
      end

      def loaded_mapped_table # :nodoc:
        @loaded_mapped_table
      end

      def mapped_table # :nodoc:
        loaded_mapped_table || schema_context.mapped_table
      end

      def schema_attributes # :nodoc:
        if table = loaded_mapped_table
          table.attributes || schema_context.ractor_attributes
        else
          schema_context.attributes
        end
      end

      # Guesses the table name (in forced lower-case) based on the name of the class in the
      # inheritance hierarchy descending directly from ActiveRecord::Base. So if the hierarchy
      # looks like: Reply < Message < ActiveRecord::Base, then Message is used
      # to guess the table name even when called on Reply. The rules used to do the guess
      # are handled by the Inflector class in Active Support, which knows almost all common
      # English inflections. You can add new inflections in config/initializers/inflections.rb.
      #
      # Nested classes are given table names prefixed by the singular form of
      # the parent's table name. Enclosing modules are not considered.
      #
      # #### Examples
      #
      # ```
      # class Invoice < ActiveRecord::Base
      # end
      #
      # file                  class               table_name
      # invoice.rb            Invoice             invoices
      #
      # class Invoice < ActiveRecord::Base
      #   class Lineitem < ActiveRecord::Base
      #   end
      # end
      #
      # file                  class               table_name
      # invoice.rb            Invoice::Lineitem   invoice_lineitems
      #
      # module Invoice
      #   class Lineitem < ActiveRecord::Base
      #   end
      # end
      #
      # file                  class               table_name
      # invoice/lineitem.rb   Invoice::Lineitem   lineitems
      # ```
      #
      # Additionally, the class-level `table_name_prefix` is prepended and the
      # `table_name_suffix` is appended. So if you have "myapp_" as a prefix,
      # the table name guess for an Invoice class becomes "myapp_invoices".
      # Invoice::Lineitem becomes "myapp_invoice_lineitems".
      #
      # Active Model Naming's `model_name` is the base name used to guess the
      # table name. In case a custom Active Model Name is defined, it will be
      # used for the table name as well:
      #
      # ```
      # class PostRecord < ActiveRecord::Base
      #   class << self
      #     def model_name
      #       ActiveModel::Name.new(self, nil, "Post")
      #     end
      #   end
      # end
      #
      # PostRecord.table_name
      # # => "posts"
      # ```
      #
      # You can also set your own table name explicitly:
      #
      # ```
      # class Mouse < ActiveRecord::Base
      #   self.table_name = "mice"
      # end
      # ```
      #
      #: () -> String?
      def table_name
        reset_table_name unless defined?(@table_name)
        @table_name
      end

      # Sets the table name explicitly. Example:
      #
      # ```
      # class Project < ActiveRecord::Base
      #   self.table_name = "project"
      # end
      # ```
      #
      #: ((String | Symbol)?) -> void
      def table_name=(value)
        value = (value && value.to_s).freeze

        renaming = defined?(@table_name)
        if renaming
          return if value == @table_name
          reset_column_information if connected?
        end

        reload_schema_from_cache if @schema_context

        @table_name        = value
        @arel_table        = Arel::Table.new(klass: self)
        @predicate_builder = PredicateBuilder.new(TableMetadata.new(self, @arel_table)) if renaming
        @sequence_name     = nil unless @explicit_sequence_name
      end

      # Returns a quoted version of the table name.
      #
      #: () -> String
      def quoted_table_name
        adapter_class.quote_table_name(table_name)
      end

      # Computes the table name, (re)sets it internally, and returns it.
      def reset_table_name # :nodoc:
        ActiveSupport::Ractors.on_main(self) do
          self.table_name = if self == Base
            nil
          elsif abstract_class?
            superclass.table_name
          elsif superclass.abstract_class?
            superclass.table_name || compute_table_name
          else
            compute_table_name
          end
        end
      end

      def full_table_name_prefix # :nodoc:
        (module_parents.detect { |p| p.respond_to?(:table_name_prefix) } || self).table_name_prefix
      end

      def full_table_name_suffix # :nodoc:
        (module_parents.detect { |p| p.respond_to?(:table_name_suffix) } || self).table_name_suffix
      end

      # The array of names of environments where destructive actions should be prohibited. By default,
      # the value is `["production"]`.
      def protected_environments
        ActiveRecord.deprecator.warn <<~MSG
          ActiveRecord::Base.protected_environments is deprecated in favor of
          ActiveRecord.protected_environments and will be removed in Rails 8.3.
        MSG

        if self == ActiveRecord::Base
          ActiveRecord.protected_environments
        elsif defined?(@protected_environments)
          @protected_environments
        else
          superclass.protected_environments
        end
      end

      # Sets an array of names of environments where destructive actions should be prohibited.
      def protected_environments=(environments)
        ActiveRecord.deprecator.warn <<~MSG
          ActiveRecord::Base.protected_environments= is deprecated in favor of
          ActiveRecord.protected_environments= and will be removed in Rails 8.3.
        MSG

        if self == ActiveRecord::Base
          ActiveRecord.protected_environments = environments
        else
          @protected_environments = environments.map(&:to_s)
        end
      end

      def real_inheritance_column=(value) # :nodoc:
        reload_schema_from_cache
        self._inheritance_column = value.to_s
      end

      # The list of columns names the model should ignore. Ignored columns won't have attribute
      # accessors defined, and won't be referenced in SQL queries.
      #
      #: () -> Array[String]
      def ignored_columns
        @ignored_columns || superclass.ignored_columns
      end

      # The list of columns names the model should allow. Only columns are used to define
      # attribute accessors, and are referenced in SQL queries.
      #
      #: () -> Array[String]
      def only_columns
        @only_columns || superclass.only_columns
      end

      # Sets the columns names the model should ignore. Ignored columns won't have attribute
      # accessors defined, and won't be referenced in SQL queries.
      #
      # A common usage pattern for this method is to ensure all references to an attribute
      # have been removed and deployed, before a migration to drop the column from the database
      # has been deployed and run. Using this two step approach to dropping columns ensures there
      # is no code that raises errors due to having a cached schema in memory at the time the
      # schema migration is run.
      #
      # For example, given a model where you want to drop the "category" attribute, first mark it
      # as ignored:
      #
      # ```
      # class Project < ActiveRecord::Base
      #   # schema:
      #   #   id         :bigint
      #   #   name       :string, limit: 255
      #   #   category   :string, limit: 255
      #
      #   self.ignored_columns += [:category]
      # end
      # ```
      #
      # The schema still contains "category", but now the model omits it, so any meta-driven code or
      # schema caching will not attempt to use the column:
      #
      # ```
      # Project.columns_hash["category"] => nil
      # ```
      #
      # You will get an error if accessing that attribute directly, so ensure all usages of the
      # column are removed (automated tests can help you find any usages).
      #
      # ```
      # user = Project.create!(name: "First Project")
      # user.category # => raises NoMethodError
      # ```
      #
      #: (Array[String | Symbol]) -> void
      def ignored_columns=(columns)
        check_model_columns(@only_columns.present?)
        reload_schema_from_cache
        @ignored_columns = columns.map(&:to_s).freeze
      end

      def only_columns=(columns)
        check_model_columns(@ignored_columns.present?)
        reload_schema_from_cache
        @only_columns = columns.map(&:to_s).freeze
      end

      def sequence_name
        if base_class?
          @sequence_name ||= reset_sequence_name
        else
          (@sequence_name ||= nil) || base_class.sequence_name
        end
      end

      def reset_sequence_name # :nodoc:
        @explicit_sequence_name = false
        @sequence_name          = with_connection { |c| c.default_sequence_name(table_name, primary_key) }
      end

      # Sets the name of the sequence to use when generating ids to the given
      # value, or (if the value is `nil` or `false`) to the value returned by the
      # given block. This is required for Oracle and is useful for any
      # database which relies on sequences for primary key generation.
      #
      # If a sequence name is not explicitly set when using Oracle,
      # it will default to the commonly used pattern of: #{table_name}\_seq
      #
      # If a sequence name is not explicitly set when using PostgreSQL, it
      # will discover the sequence corresponding to your primary key for you.
      #
      # ```
      # class Project < ActiveRecord::Base
      #   self.sequence_name = "projectseq"   # default would have been "project_seq"
      # end
      # ```
      #
      #: (String | Symbol) -> void
      def sequence_name=(value)
        @sequence_name          = value.to_s
        @explicit_sequence_name = true
      end

      # Determines if the primary key values should be selected from their
      # corresponding sequence before the insert statement.
      #
      #: () -> bool
      def prefetch_primary_key?
        with_connection { |c| c.prefetch_primary_key?(table_name) }
      end

      # Returns the next value that will be used as the primary key on
      # an insert statement.
      #
      #: () -> Integer
      def next_sequence_value
        with_connection { |c| c.next_sequence_value(sequence_name) }
      end

      # Indicates whether the table associated with this class exists
      def table_exists?
        schema_cache.data_source_exists?(table_name)
      end

      def attributes_builder # :nodoc:
        schema_attributes.builder
      end

      def columns_hash # :nodoc:
        mapped_table.columns_hash
      end

      def columns
        mapped_table.columns
      end

      def _returning_columns_for_insert(connection) # :nodoc:
        mapped_table._returning_columns_for_insert(connection)
      end

      def _returning_columns_for_update(connection) # :nodoc:
        mapped_table._returning_columns_for_update(connection)
      end

      # Returns the column object for the named attribute.
      # Returns an ActiveRecord::ConnectionAdapters::NullColumn if the
      # named attribute does not exist.
      #
      # ```
      # class Person < ActiveRecord::Base
      # end
      #
      # person = Person.new
      # person.column_for_attribute(:name) # the result depends on the ConnectionAdapter
      # # => #<ActiveRecord::ConnectionAdapters::Column:0x007ff4ab083980 @name="name", @sql_type="varchar(255)", @null=true, ...>
      #
      # person.column_for_attribute(:nothing)
      # # => #<ActiveRecord::ConnectionAdapters::NullColumn:0xXXX @name=nil, @sql_type=nil, @cast_type=#<Type::Value>, ...>
      # ```
      #
      #: (String | Symbol) -> ActiveRecord::ConnectionAdapters::Column
      def column_for_attribute(name)
        name = name.to_s
        columns_hash.fetch(name) do
          ConnectionAdapters::NullColumn.new(name)
        end
      end

      # Returns a hash where the keys are column names and the values are
      # default values when instantiating the Active Record object for this table.
      #
      #: () -> Hash[String, top]
      def column_defaults
        schema_attributes.column_defaults
      end

      # Returns an array of column names as strings.
      #
      #: () -> Array[String]
      def column_names
        mapped_table.column_names
      end

      # Returns an array of column objects where the primary id, all columns ending in "\_id" or "\_count",
      # and columns used for single table inheritance have been removed.
      #
      #: () -> Array[ActiveRecord::ConnectionAdapters::Column]
      def content_columns
        mapped_table.content_columns
      end

      # Resets all the cached information about columns, which will cause them
      # to be reloaded on the next request.
      #
      # The most common usage pattern for this method is probably in a migration,
      # when just after creating a table you want to populate it with some default
      # values, e.g.:
      #
      # ```
      # class CreateJobLevels < ActiveRecord::Migration[8.2]
      #   def up
      #     create_table :job_levels do |t|
      #       t.integer :id
      #       t.string :name
      #
      #       t.timestamps
      #     end
      #
      #     JobLevel.reset_column_information
      #     %w{assistant executive manager director}.each do |type|
      #       JobLevel.create(name: type)
      #     end
      #   end
      #
      #   def down
      #     drop_table :job_levels
      #   end
      # end
      # ```
      #
      #: () -> void
      def reset_column_information
        connection_pool.active_connection&.clear_cache!
        expire_attribute_methods
        schema_cache.clear_data_source_cache!(table_name)

        reload_schema_from_cache
      end

      # Load the model's schema information either from the schema cache
      # or directly from the database.
      #
      #: () -> void
      def load_schema
        return if schema_loaded?
        schema_context.mapped_table
        true
      end

      def load_schema_context(context) # :nodoc:
        if table = context.loaded_mapped_table
          return table
        end

        ActiveSupport::Ractors.on_main(self) do
          # A forked child can inherit another thread's in-progress load.
          reentrant = @load_schema_monitor.mon_owned?
          @load_schema_monitor.synchronize do
            if table = context.loaded_mapped_table
              table
            elsif reentrant && @schema_loading_tables.key?(context)
              @schema_loading_tables[context]
            else
              begin
                @schema_loading_tables[context] = nil
                table = context.load_schema! { |loading| @schema_loading_tables[context] = loading }
                if context.equal?(current_schema_context) && !@schema_hooks_loaded
                  load_schema!
                  @schema_hooks_loaded = true
                end
                @loaded_mapped_table = table if context.equal?(current_schema_context)
                table
              rescue
                reload_schema_from_cache if context.equal?(current_schema_context)
                raise
              ensure
                @schema_loading_tables.delete(context)
              end
            end
          end
        end
      end

      # The slot of each attribute this model has laid out so far, by name.
      #: () -> Hash[String, Integer]?
      def attribute_slots # :nodoc:
        @attribute_slots
      end

      # Returns the slot of each of +names+. A name keeps the slot it was
      # first given for as long as the model's generated attribute methods
      # are around, because the generated readers read by slot. So when a
      # model has more than one schema context, and their tables order the
      # columns differently, they still lay the attributes out the same way.
      #
      # A name that has no slot yet gets the one the block returns for it
      # (its column's position in the table), unless another name has it
      # already. Otherwise it goes after the last slot. An STI subclass
      # prefers the slots of its parent, so they can share rows.
      #: (Array[String]) { (String) -> Integer? } -> Hash[String, Integer]
      def attribute_slots_for(names) # :nodoc:
        slots = @attribute_slots
        unless slots && names.all? { |name| slots.key?(name) }
          slots = @load_schema_monitor.synchronize do
            # The parent has no slots until it has laid something out, and
            # this model can be loaded first.
            parent_slots = (superclass.attribute_slots unless base_class?) || {}
            slots = (@attribute_slots || {}).dup
            taken = slots.each_value.to_set
            unplaced = []

            names.reject { |name| slots.key?(name) }.each do |name|
              # If the parent has the slot, use it, otherwise yield to get the
              # slot id from the columns hash (it could be nil for a column
              # that doesn't exist, like an `attribute :blah`)
              slot = parent_slots[name] || yield(name)
              if slot && taken.add?(slot)
                slots[name] = slot
              else
                unplaced << name
              end
            end

            last_slot = taken.max || -1
            unplaced.each { |name| slots[name] = (last_slot += 1) }

            @attribute_slots = ActiveSupport::Ractors.make_shareable(slots.freeze)
          end
        end

        names.index_with { |name| slots[name] }.freeze
      end

      def make_reflections_shareable! # :nodoc:
        _reflections.each_value do |reflection|
          reflection.prepare_default_association_route if reflection.is_a?(ActiveRecord::Reflection::AssociationReflection)
        end
        ActiveSupport::Ractors.try_make_shareable(aggregate_reflections)
        ActiveSupport::Ractors.try_make_shareable(_reflections)
        normalized_reflections
      end

      protected
        def initialize_load_schema_monitor
          @load_schema_monitor = Monitor.new
          @schema_loading_tables = {}.compare_by_identity
        end

        def reload_schema_from_cache(recursive = true)
          @schema_hooks_loaded = false
          @arel_table = Arel::Table.new(klass: self)
          @predicate_builder = PredicateBuilder.new(TableMetadata.new(self, @arel_table)) unless self == Base
          @attribute_names = nil
          # The generated readers are compiled with these slots, so they have
          # to last as long as the readers do.
          @attribute_slots = nil unless @attribute_methods_generated

          reload_schema_contexts_from_cache

          if recursive
            subclasses.each do |descendant|
              descendant.send(:reload_schema_from_cache)
            end
          end
        end

        def reload_schema_contexts_from_cache
          @load_schema_monitor.synchronize do
            @schema_context = nil
            @loaded_mapped_table = nil
          end
        end

        def schema_loaded?
          @schema_context&.schema_loaded? || false
        end

      private
        def inherited(child_class)
          super
          child_class.initialize_load_schema_monitor
          child_class.reload_schema_from_cache(false)
          child_class.class_eval do
            @ignored_columns = nil
            @only_columns = nil
          end
        end

        def load_schema!
          # The current schema context handles the default schema load.
        end

        # Guesses the table name, but does not decorate it with prefix and suffix information.
        def undecorated_table_name(model_name)
          table_name = model_name.to_s.demodulize.underscore
          pluralize_table_names ? table_name.pluralize : table_name
        end

        # Computes and returns a table name according to default conventions.
        def compute_table_name
          if base_class?
            # Nested classes are prefixed with singular parent table name.
            if module_parent < Base && !module_parent.abstract_class?
              contained = module_parent.table_name
              contained = contained.singularize if module_parent.pluralize_table_names
              contained += "_"
            end

            "#{full_table_name_prefix}#{contained}#{undecorated_table_name(model_name)}#{full_table_name_suffix}".freeze
          else
            # STI subclasses always use their superclass's table.
            base_class.table_name
          end
        end

        def type_for_column(column)
          type = column.cast_type

          # `text`, `xml` and friends are string-backed, but aren't `:string`,
          # and `OID::Array` reports `:string` while being an array.
          if immutable_strings_by_default && type.type == :string &&
              type.respond_to?(:to_immutable_string)
            type = type.to_immutable_string
          end

          type
        end

        def check_model_columns(columns_present)
          raise ArgumentError, "You can not use both only_columns and ignored_columns in the same model." if columns_present
        end
    end
  end
end
