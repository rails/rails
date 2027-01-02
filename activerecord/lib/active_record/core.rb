# frozen_string_literal: true

require "active_support/core_ext/enumerable"
require "active_support/parameter_filter"
require "active_support/ractors"
require "active_support/weak_key_map"
require "concurrent/map"

module ActiveRecord
  # Active Record \Core
  # ===================
  module Core
    extend ActiveSupport::Concern
    include ActiveModel::Access

    included do
      @arel_table = Arel::Table.new(klass: self)

      ##
      # :singleton-method:
      #
      # Accepts a logger conforming to the interface of Log4r or the default
      # Ruby `Logger` class, which is then passed on to any new database
      # connections made. You can retrieve this logger by calling `logger` on
      # either an Active Record model class or an Active Record model instance.
      class_attribute :logger, instance_writer: false

      class_attribute :_destroy_association_async_job, instance_accessor: false, default: "ActiveRecord::DestroyAssociationAsyncJob"

      # The job class used to destroy associations in the background.
      #
      #: () -> Class?
      def self.destroy_association_async_job
        if _destroy_association_async_job.is_a?(String)
          self._destroy_association_async_job = _destroy_association_async_job.constantize
        end
        _destroy_association_async_job
      rescue NameError => error
        raise NameError, "Unable to load destroy_association_async_job: #{error.message}"
      end

      singleton_class.alias_method :destroy_association_async_job=, :_destroy_association_async_job=
      delegate :destroy_association_async_job, to: :class

      ##
      # :singleton-method:
      #
      # Specifies the maximum number of records that will be destroyed in a
      # single background job by the `dependent: :destroy_async`
      # association option. When `nil` (default), all dependent records will be
      # destroyed in a single background job. If specified, the records to be
      # destroyed will be split into multiple background jobs.
      class_attribute :destroy_association_async_batch_size, instance_writer: false, instance_predicate: false, default: nil

      ##
      # Contains the database configuration - as is typically stored in config/database.yml -
      # as an ActiveRecord::DatabaseConfigurations object.
      #
      # For example, the following database.yml...
      #
      # ```
      # development:
      #   adapter: sqlite3
      #   database: storage/development.sqlite3
      #
      # production:
      #   adapter: sqlite3
      #   database: storage/production.sqlite3
      # ```
      #
      # ...would result in ActiveRecord::Base.configurations to look like this:
      #
      # ```
      # #<ActiveRecord::DatabaseConfigurations:0x00007fd1acbdf800 @configurations=[
      #   #<ActiveRecord::DatabaseConfigurations::HashConfig:0x00007fd1acbded10 @env_name="development",
      #     @name="primary", @config={adapter: "sqlite3", database: "storage/development.sqlite3"}>,
      #   #<ActiveRecord::DatabaseConfigurations::HashConfig:0x00007fd1acbdea90 @env_name="production",
      #     @name="primary", @config={adapter: "sqlite3", database: "storage/production.sqlite3"}>
      # ]>
      # ```
      #
      #: (ActiveRecord::DatabaseConfigurations | Hash[String | Symbol, String | Hash[String | Symbol, top]]) -> void
      def self.configurations=(config)
        @@configurations = ActiveRecord::DatabaseConfigurations.new(config)
      end
      self.configurations = {}

      # Returns a fully resolved ActiveRecord::DatabaseConfigurations object.
      #
      #: () -> ActiveRecord::DatabaseConfigurations
      def self.configurations
        @@configurations
      end

      ##
      # :singleton-method:
      # Force enumeration of all columns in SELECT statements.
      # e.g. `SELECT first_name, last_name FROM ...` instead of `SELECT * FROM ...`
      # This avoids `PreparedStatementCacheExpired` errors when a column is added
      # to the database while the app is running.
      class_attribute :enumerate_columns_in_select_statements, instance_accessor: false, default: false

      class_attribute :belongs_to_required_by_default, instance_accessor: false

      class_attribute :strict_loading_by_default, instance_accessor: false, default: false
      class_attribute :strict_loading_mode, instance_accessor: false, default: :all

      class_attribute :has_many_inversing, instance_accessor: false, default: false

      # Whether a `limit` or an `offset` in an association's scope picks each
      # record's own associated records. An association says so for itself with
      # the `limits_per_record` option.
      class_attribute :limits_per_record_by_default, instance_accessor: false, default: false

      class_attribute :run_commit_callbacks_on_first_saved_instances_in_transaction, instance_accessor: false, default: true

      class_attribute :default_connection_handler, instance_writer: false

      class_attribute :default_role, instance_writer: false

      class_attribute :default_shard, instance_writer: false

      class_attribute :shard_selector, instance_accessor: false, default: nil

      ##
      # :singleton-method:
      #
      # Specifies the attributes that will be included in the output of the #inspect
      # method:
      #
      # ```
      # Post.attributes_for_inspect = [:id, :title]
      # Post.first.inspect #=> "#<Post id: 1, title: "Hello, World!">"
      # ```
      #
      # When set to `:all` inspect will list all the record's attributes:
      #
      # ```
      # Post.attributes_for_inspect = :all
      # Post.first.inspect #=> "#<Post id: 1, title: "Hello, World!", published_at: "2023-10-23 14:28:11 +0000">"
      # ```
      class_attribute :attributes_for_inspect, instance_accessor: false, default: :all

      def self.application_record_class? # :nodoc:
        if ActiveRecord.application_record_class
          self == ActiveRecord.application_record_class
        else
          if defined?(ApplicationRecord) && self == ApplicationRecord
            true
          end
        end
      end

      @filter_attributes = []

      def self.connection_handler
        ActiveSupport::IsolatedExecutionState[:active_record_connection_handler] ||
          ractor_connection_handler ||
          default_connection_handler
      end

      def self.connection_handler=(handler)
        ActiveSupport::IsolatedExecutionState[:active_record_connection_handler] = handler
      end

      def self.ractor_connection_handler # :nodoc:
        ConnectionAdapters::RactorConnectionHandler.instance unless ActiveSupport::Ractors.main?
      end

      def self.asynchronous_queries_session # :nodoc:
        asynchronous_queries_tracker.current_session
      end

      def self.asynchronous_queries_tracker # :nodoc:
        ActiveSupport::IsolatedExecutionState[:active_record_asynchronous_queries_tracker] ||= \
          AsynchronousQueriesTracker.new
      end

      # Returns the symbol representing the current connected role.
      #
      # ```
      # ActiveRecord::Base.connected_to(role: :writing) do
      #   ActiveRecord::Base.current_role #=> :writing
      # end
      #
      # ActiveRecord::Base.connected_to(role: :reading) do
      #   ActiveRecord::Base.current_role #=> :reading
      # end
      # ```
      #
      #: () -> Symbol
      def self.current_role
        connected_to_stack.reverse_each do |hash|
          return hash[:role] if hash[:role] && hash[:klasses].include?(Base)
          return hash[:role] if hash[:role] && hash[:klasses].include?(connection_class_for_self)
        end

        default_role
      end

      # Returns the symbol or integer representing the current connected shard.
      #
      # ```
      # ActiveRecord::Base.connected_to(role: :reading) do
      #   ActiveRecord::Base.current_shard #=> :default
      # end
      #
      # ActiveRecord::Base.connected_to(role: :writing, shard: :one) do
      #   ActiveRecord::Base.current_shard #=> :one
      # end
      # ```
      #
      #: () -> (Symbol | Integer)
      def self.current_shard
        connected_to_stack.reverse_each do |hash|
          return hash[:shard] if hash[:shard] && hash[:klasses].include?(Base)
          return hash[:shard] if hash[:shard] && hash[:klasses].include?(connection_class_for_self)
        end

        default_shard
      end

      # Returns the symbol representing the current setting for
      # preventing writes.
      #
      # ```
      # ActiveRecord::Base.connected_to(role: :reading) do
      #   ActiveRecord::Base.current_preventing_writes #=> true
      # end
      #
      # ActiveRecord::Base.connected_to(role: :writing) do
      #   ActiveRecord::Base.current_preventing_writes #=> false
      # end
      # ```
      #
      #: () -> bool
      def self.current_preventing_writes
        connected_to_stack.reverse_each do |hash|
          return hash[:prevent_writes] if !hash[:prevent_writes].nil? && hash[:klasses].include?(Base)
          return hash[:prevent_writes] if !hash[:prevent_writes].nil? && hash[:klasses].include?(connection_class_for_self)
        end

        false
      end

      # Intended to behave like `.current_preventing_writes` given the class name as input.
      # See PoolConfig and ConnectionHandler::ConnectionDescriptor.
      def self.preventing_writes?(class_name) # :nodoc:
        connected_to_stack.reverse_each do |hash|
          return hash[:prevent_writes] if !hash[:prevent_writes].nil? && hash[:klasses].include?(Base)
          return hash[:prevent_writes] if !hash[:prevent_writes].nil? && hash[:klasses].any? { |klass| klass.name == class_name }
        end

        false
      end

      def self.connected_to_stack # :nodoc:
        if connected_to_stack = ActiveSupport::IsolatedExecutionState[:active_record_connected_to_stack]
          connected_to_stack
        else
          connected_to_stack = Concurrent::Array.new
          ActiveSupport::IsolatedExecutionState[:active_record_connected_to_stack] = connected_to_stack
          connected_to_stack
        end
      end

      def self.connection_class=(b) # :nodoc:
        @connection_class = b
      end

      def self.connection_class # :nodoc:
        @connection_class ||= false
      end

      def self.connection_class? # :nodoc:
        self.connection_class
      end

      def self.connection_class_for_self # :nodoc:
        klass = self

        until klass == Base
          break if klass.connection_class?
          klass = klass.superclass
        end

        klass
      end

      self.default_connection_handler = ConnectionAdapters::ConnectionHandler.new
      self.default_role = ActiveRecord.writing_role
      self.default_shard = :default

      def self.strict_loading_violation!(owner:, reflection:) # :nodoc:
        case ActiveRecord.action_on_strict_loading_violation
        when :raise
          message = reflection.strict_loading_violation_message(owner)
          raise ActiveRecord::StrictLoadingViolationError.new(message)
        when :log
          name = "strict_loading_violation.active_record"
          ActiveSupport::Notifications.instrument(name, owner: owner, reflection: reflection)
        end
      end
    end

    module ClassMethods
      def initialize_find_by_cache # :nodoc:
        ActiveSupport::Ractors[find_by_statement_cache_key] = ActiveSupport::WeakKeyMap.new
      end

      def find_by_statement_cache_key # :nodoc:
        @find_by_statement_cache_key ||= "active_record_find_by_statement_cache_#{object_id}".to_sym
      end

      def find(*ids) # :nodoc:
        # We don't have cache keys for this stuff yet
        return super unless ids.length == 1
        return super if block_given? || primary_key.nil? || scope_attributes?

        id = ids.first

        return super if StatementCache.unsupported_value?(id)

        cached_find_by([primary_key], [id]) ||
          raise(RecordNotFound.new("Couldn't find #{name} with '#{primary_key}'=#{id.inspect}", name, primary_key, id))
      end

      def find_by(*args) # :nodoc:
        return super if scope_attributes?

        hash = args.first
        return super unless Hash === hash

        hash = hash.each_with_object({}) do |(key, value), h|
          key = key.to_s
          key = attribute_aliases[key] || key

          return super if reflect_on_aggregation(key)

          reflection = _reflect_on_association(key)

          if !reflection
            value = value.id if value.respond_to?(:id)
          elsif reflection.belongs_to? && !reflection.polymorphic?
            destination_class = if value.is_a?(Relation)
              value.model
            elsif value.is_a?(Base)
              value.class
            else
              reflection.klass
            end
            route = reflection.association_route(origin_class: self, destination_class: destination_class)
            key = route.origin_key.name
            pkey = route.destination_key.name

            if pkey.is_a?(Array)
              if pkey.all? { |attribute| value.respond_to?(attribute) }
                value = pkey.map do |attribute|
                  if attribute == "id"
                    value.id_value
                  else
                    value.public_send(attribute)
                  end
                end
                return super if value.any? { |component| StatementCache.unsupported_value?(component) }
                composite_primary_key = true
              end
            else
              value = value.public_send(pkey) if value.respond_to?(pkey)
            end
          end

          if !composite_primary_key &&
            (!columns_hash.key?(key) || StatementCache.unsupported_value?(value))
            return super
          end

          h[key] = value
        end

        cached_find_by(hash.keys, hash.values)
      end

      def find_by!(*args) # :nodoc:
        find_by(*args) || where(*args).raise_record_not_found_exception!
      end

      def initialize_generated_modules # :nodoc:
        generated_association_methods
      end

      def generated_association_methods # :nodoc:
        @generated_association_methods ||= begin
          mod = const_set(:GeneratedAssociationMethods, Module.new)
          private_constant :GeneratedAssociationMethods
          include mod

          mod
        end
      end

      # Returns columns which shouldn't be exposed while calling `#inspect`.
      #
      #: () -> Array[Symbol | String | Regexp | Proc]
      def filter_attributes
        if @filter_attributes.nil?
          superclass.filter_attributes
        else
          @filter_attributes
        end
      end

      # Specifies columns which shouldn't be exposed while calling `#inspect`.
      #
      #: (Array[Symbol | String | Regexp | Proc]) -> void
      def filter_attributes=(filter_attributes)
        previous = if @filter_attributes
          self.filter_attributes
        else
          Base.filter_attributes
        end
        changes = filter_attributes - previous
        @filter_attributes = filter_attributes
        @inspection_filter = nil

        FilterAttributeHandler.sensitive_attribute_was_declared(self, changes)
      end

      def inspection_filter # :nodoc:
        if @filter_attributes.nil?
          superclass.inspection_filter
        else
          @inspection_filter ||= begin
            mask = InspectionMask.new(ActiveSupport::ParameterFilter::FILTERED)
            ActiveSupport::ParameterFilter.new(@filter_attributes, mask: mask)
          end
        end
      end

      # Returns a string like 'Post(id:integer, title:string, body:text)'
      def inspect # :nodoc:
        if self == Base || singleton_class?
          super
        elsif abstract_class?
          "#{super}(abstract)"
        elsif !schema_loaded? && !connected?
          "#{super} (call '#{super}.load_schema' to load schema information)"
        elsif table_exists?
          attr_list = attribute_types.map { |name, type| "#{name}: #{type.type}" } * ", "
          "#{super}(#{attr_list})"
        else
          "#{super}(Table doesn't exist)"
        end
      end

      # Returns an instance of `Arel::Table` loaded with the current table name.
      def arel_table # :nodoc:
        @arel_table
      end

      def predicate_builder # :nodoc:
        @predicate_builder || ActiveSupport::Ractors.on_main(self) do
          @predicate_builder ||= PredicateBuilder.new(TableMetadata.new(self, arel_table))
        end
      end

      def type_caster # :nodoc:
        TypeCaster::Map.new(self)
      end

      def cached_find_by_statement(connection, key, &block) # :nodoc:
        schema_context.cached_find_by_statement(connection, key, &block)
      end

      private
        def inherited(subclass)
          super

          # initialize cache at class definition for thread safety
          subclass.initialize_find_by_cache
          unless subclass.base_class?
            klass = self
            until klass.base_class?
              klass.initialize_find_by_cache
              klass = klass.superclass
            end
          end

          subclass.class_eval do
            @arel_table = Arel::Table.new(klass: self)
            @predicate_builder = PredicateBuilder.new(TableMetadata.new(self, @arel_table))
            @inspection_filter = nil
            @filter_attributes ||= nil
            @generated_association_methods ||= nil
          end
        end

        def relation
          relation = Relation.create(self)

          if finder_needs_type_condition? && !ignore_default_scope?
            relation._where!(type_condition)
          else
            relation
          end
        end

        def cached_find_by(keys, values)
          with_connection do |connection|
            statement = cached_find_by_statement(connection, keys) { |params|
              wheres = keys.index_with do |key|
                if key.is_a?(Array)
                  [key.map { params.bind }]
                else
                  params.bind
                end
              end
              where(wheres).limit(1)
            }

            statement.execute(values.flatten, connection).then do |r|
              r.first
            rescue TypeError
              raise ActiveRecord::StatementInvalid
            end
          end
        end
    end

    # New objects can be instantiated as either empty (pass no construction parameter) or pre-set with
    # attributes but not yet saved (pass a hash with key names matching the associated table column names).
    # In both instances, valid attribute keys are determined by the column names of the associated table --
    # hence you can't have attributes that aren't part of the table columns.
    #
    # #### Example
    #
    # ```
    # # Instantiates a single new object
    # User.new(first_name: 'Jamie')
    # ```
    #: (?Hash[untyped, untyped]?) ?{ (self) -> void } -> void
    def initialize(attributes = nil)
      @new_record = true
      @attributes = self.class.attributes_builder.build_from_initialize

      init_internals
      initialize_internals_callback

      super

      yield self if block_given?
      _run_initialize_callbacks
    end

    # Initialize an empty model object from `coder`. `coder` should be
    # the result of previously encoding an Active Record model, using #encode_with.
    #
    # ```
    # class Post < ActiveRecord::Base
    # end
    #
    # old_post = Post.new(title: "hello world")
    # coder = {}
    # old_post.encode_with(coder)
    #
    # post = Post.allocate
    # post.init_with(coder)
    # post.title # => 'hello world'
    # ```
    #: (Psych::Coder | Hash[String, untyped]) ?{ (self) -> void } -> self
    def init_with(coder, &block)
      coder = LegacyYamlAdapter.convert(coder)
      attributes = ActiveModel::AttributeSet::YAMLEncoder.decode(coder, self.class.attribute_types)
      attributes = self.class.attributes_builder.relayout_attributes(attributes)
      init_with_attributes(attributes, coder["new_record"], &block)
    end

    ##
    # Initialize an empty model object from `attributes`.
    # `attributes` should be an attributes object, and unlike the
    # `initialize` method, no assignment calls are made per attribute.
    def init_with_attributes(attributes, new_record = false) # :nodoc:
      @new_record = new_record
      @attributes = attributes

      init_internals

      yield self if block_given?

      _run_find_callbacks
      _run_initialize_callbacks

      self
    end

    ##
    # :method: clone
    # Identical to Ruby's clone method.  This is a "shallow" copy.  Be warned that your attributes are not copied.
    # That means that modifying attributes of the clone will modify the original, since they will both point to the
    # same attributes hash. If you need a copy of your attributes hash, please use the #dup method.
    #
    # ```
    # user = User.first
    # new_user = user.clone
    # user.name               # => "Bob"
    # new_user.name = "Joe"
    # user.name               # => "Joe"
    #
    # user.object_id == new_user.object_id            # => false
    # user.name.object_id == new_user.name.object_id  # => true
    #
    # user.name.object_id == user.dup.name.object_id  # => false
    # ```

    ##
    # :method: dup
    # Duped objects have no id assigned and are treated as new records. Note
    # that this is a "shallow" copy as it copies the object's attributes
    # only, not its associations. The extent of a "deep" copy is application
    # specific and is therefore left to the application to implement according
    # to its need.
    # The dup method does not preserve the timestamps (created|updated)\_(at|on),
    # locking column, and counter cache columns.

    ##
    def initialize_dup(other) # :nodoc:
      @attributes = init_attributes(other)
      @destroyed_by_association = nil
      @marked_for_destruction = false

      _run_initialize_callbacks

      @new_record               = true
      @previously_new_record    = false
      @destroyed                = false
      @_write_log               = nil

      super
    end

    def init_attributes(_) # :nodoc:
      attrs = @attributes.deep_dup

      if primary_key_is_composite?
        @primary_key.each { |key| attrs.reset(key) }
      elsif @primary_key
        attrs.reset(@primary_key)
      end

      attrs
    end

    # Populate `coder` with attributes about this record that should be
    # serialized. The structure of `coder` defined in this method is
    # guaranteed to match the structure of `coder` passed to the #init_with
    # method.
    #
    # Example:
    #
    # ```
    # class Post < ActiveRecord::Base
    # end
    # coder = {}
    # Post.new.encode_with(coder)
    # coder # => {"attributes" => {"id" => nil, ... }}
    # ```
    #
    #: (Psych::Coder | Hash[String, top]) -> void
    def encode_with(coder)
      ActiveModel::AttributeSet::YAMLEncoder.encode(@attributes, coder, self.class.attribute_types)
      coder["new_record"] = new_record?
      coder["active_record_yaml_version"] = 2
    end

    ##
    # :method: slice
    #
    # :call-seq: slice(*methods)
    #
    # Returns a hash of the given methods with their names as keys and returned
    # values as values.
    #
    # ```
    # topic = Topic.new(title: "Budget", author_name: "Jason")
    # topic.slice(:title, :author_name)
    # # => { "title" => "Budget", "author_name" => "Jason" }
    # ```
    #
    #--
    # Implemented by ActiveModel::Access#slice.

    ##
    # :method: values_at
    #
    # :call-seq: values_at(*methods)
    #
    # Returns an array of the values returned by the given methods.
    #
    # ```
    # topic = Topic.new(title: "Budget", author_name: "Jason")
    # topic.values_at(:title, :author_name)
    # # => ["Budget", "Jason"]
    # ```
    #
    #--
    # Implemented by ActiveModel::Access#values_at.

    # Returns true if `comparison_object` is the same exact object, or `comparison_object`
    # is of the same type and `self` has an ID and it is equal to `comparison_object.id`.
    #
    # Note that new records are different from any other record by definition, unless the
    # other record is the receiver itself. Besides, if you fetch existing records with
    # `select` and leave the ID out, you're on your own, this predicate will return false.
    #
    # Note also that destroying a record preserves its ID in the model instance, so deleted
    # models are still comparable.
    #: (top) -> bool
    def ==(comparison_object)
      super ||
        comparison_object.instance_of?(self.class) &&
        primary_key_values_present? &&
        comparison_object.id == id
    end
    alias :eql? :==

    # Delegates to id in order to allow two records of the same type and id to work with something like:
    #
    # ```
    # [ Person.find(1), Person.find(2), Person.find(3) ] & [ Person.find(1), Person.find(4) ] # => [ Person.find(1) ]
    # ```
    #
    #: () -> Integer
    def hash
      id = self.id

      if primary_key_is_composite? ? primary_key_values_present? : id
        [self.class, id].hash
      else
        super
      end
    end

    # Clone and freeze the attributes hash such that associations are still
    # accessible, even on destroyed records, but cloned models will not be
    # frozen.
    #
    #: () -> self
    def freeze
      @attributes = @attributes.clone.freeze
      self
    end

    # Returns `true` if the attributes hash has been frozen.
    #
    #: () -> bool
    def frozen?
      @attributes.frozen?
    end

    # Allows sort on objects
    #
    #: (top) -> Integer?
    def <=>(other_object)
      if other_object.is_a?(self.class)
        to_key <=> other_object.to_key
      else
        super
      end
    end

    def present? # :nodoc:
      true
    end

    def blank? # :nodoc:
      false
    end

    # Returns `true` if the record is read only.
    #
    #: () -> bool
    def readonly?
      @readonly
    end

    # Returns `true` if the record is in strict_loading mode.
    def strict_loading?
      @strict_loading
    end

    # Sets the record to strict_loading mode. This will raise an error
    # if the record tries to lazily load an association.
    #
    # NOTE: Strict loading is disabled during validation in order to let the record validate its association.
    #
    # ```
    # user = User.first
    # user.strict_loading! # => true
    # user.address.city
    # # => ActiveRecord::StrictLoadingViolationError
    # user.comments.to_a
    # # => ActiveRecord::StrictLoadingViolationError
    # ```
    #
    # #### Parameters
    #
    # * `value` - Boolean specifying whether to enable or disable strict loading.
    # * `:mode` - Symbol specifying strict loading mode. Defaults to :all. Using
    #   :n_plus_one_only mode will only raise an error if an association that
    #   will lead to an n plus one query is lazily loaded.
    #
    # #### Examples
    #
    # ```
    # user = User.first
    # user.strict_loading!(false) # => false
    # user.address.city # => "Tatooine"
    # user.comments.to_a # => [#<Comment:0x00...]
    #
    # user.strict_loading!(mode: :n_plus_one_only)
    # user.address.city # => "Tatooine"
    # user.comments.to_a # => [#<Comment:0x00...]
    # user.comments.first.ratings.to_a
    # # => ActiveRecord::StrictLoadingViolationError
    # ```
    def strict_loading!(value = true, mode: :all)
      unless [:all, :n_plus_one_only].include?(mode)
        raise ArgumentError, "The :mode option must be one of [:all, :n_plus_one_only] but #{mode.inspect} was provided."
      end

      @strict_loading_mode = mode
      @strict_loading = value
    end

    attr_reader :strict_loading_mode

    # Returns `true` if the record uses strict_loading with `:n_plus_one_only` mode enabled.
    #
    #: () -> bool
    def strict_loading_n_plus_one_only?
      @strict_loading_mode == :n_plus_one_only
    end

    # Returns `true` if the record uses strict_loading with `:all` mode enabled.
    #
    #: () -> bool
    def strict_loading_all?
      @strict_loading_mode == :all
    end

    # Prevents records from being written to the database:
    #
    # ```
    # customer = Customer.new
    # customer.readonly!
    # customer.save # raises ActiveRecord::ReadOnlyRecord
    #
    # customer = Customer.first
    # customer.readonly!
    # customer.update(name: 'New Name') # raises ActiveRecord::ReadOnlyRecord
    # ```
    #
    # Read-only records cannot be deleted from the database either:
    #
    # ```
    # customer = Customer.first
    # customer.readonly!
    # customer.destroy # raises ActiveRecord::ReadOnlyRecord
    # ```
    #
    # Please, note that the objects themselves are still mutable in memory:
    #
    # ```
    # customer = Customer.new
    # customer.readonly!
    # customer.name = 'New Name' # OK
    # ```
    #
    # but you won't be able to persist the changes.
    #
    #: () -> void
    def readonly!
      @readonly = true
    end

    def connection_handler
      self.class.connection_handler
    end

    # Returns the attributes of the record as a nicely formatted string.
    #
    # ```
    # Post.first.inspect
    # #=> "#<Post id: 1, title: "Hello, World!", published_at: "2023-10-23 14:28:11 +0000">"
    # ```
    #
    # The attributes can be limited by setting `.attributes_for_inspect`.
    #
    # ```
    # Post.attributes_for_inspect = [:id, :title]
    # Post.first.inspect
    # #=> "#<Post id: 1, title: "Hello, World!">"
    # ```
    #
    #: () -> String
    def inspect
      inspect_with_attributes(attributes_for_inspect)
    end

    # Returns all attributes of the record as a nicely formatted string,
    # ignoring `.attributes_for_inspect`.
    #
    # ```
    # Post.first.full_inspect
    # #=> "#<Post id: 1, title: "Hello, World!", published_at: "2023-10-23 14:28:11 +0000">"
    # ```
    #
    #: () -> String
    def full_inspect
      inspect_with_attributes(all_attributes_for_inspect)
    end

    # Takes a PP and prettily prints this record to it, allowing you to get a nice result from `pp record`
    # when pp is required.
    #
    #: (PP) -> void
    def pretty_print(pp)
      return super if custom_inspect_method_defined?
      pp.object_address_group(self) do
        if @attributes
          attr_names = attributes_for_inspect.select { |name| _has_attribute?(name.to_s) }
          pp.seplist(attr_names, proc { pp.text "," }) do |attr_name|
            attr_name = attr_name.to_s
            pp.breakable " "
            pp.group(1) do
              pp.text attr_name
              pp.text ":"
              pp.breakable
              value = attribute_for_inspect(attr_name)
              pp.text value
            end
          end
        else
          pp.breakable " "
          pp.text "not initialized"
        end
      end
    end

    private
      # +Array#flatten+ will call `#to_ary` (recursively) on each of the elements of
      # the array, and then rescues from the possible `NoMethodError`. If those elements are
      # `ActiveRecord::Base`'s, then this triggers the various `method_missing`'s that we have,
      # which significantly impacts upon performance.
      #
      # So we can avoid the `method_missing` hit by explicitly defining `#to_ary` as `nil` here.
      #
      # See also https://tenderlovemaking.com/2011/06/28/til-its-ok-to-return-nil-from-to_ary.html
      def to_ary
        nil
      end

      def init_internals
        @readonly                 = false
        @previously_new_record    = false
        @destroyed                = false
        @marked_for_destruction   = false
        @destroyed_by_association = nil
        @_write_log               = nil

        klass = self.class

        @primary_key         = klass.primary_key
        @strict_loading      = klass.strict_loading_by_default
        @strict_loading_mode = klass.strict_loading_mode

        klass.define_attribute_methods
      end

      def initialize_internals_callback
      end

      def custom_inspect_method_defined?
        self.class.instance_method(:inspect).owner != ActiveRecord::Base.instance_method(:inspect).owner
      end

      class InspectionMask < SimpleDelegator
        # SimpleDelegator#__getobj__ checks on every call that an object
        # was set; the mask always has one, so read the ivar directly.
        attr_reader :delegate_sd_obj
        alias_method :__getobj__, :delegate_sd_obj
        undef_method :delegate_sd_obj

        def pretty_print(pp)
          pp.text __getobj__
        end

        # Delegator defines its own +try+, which would run on the mask
        # instead of on the String.
        def try(...)
          __getobj__.try(...)
        end

        def try!(...)
          __getobj__.try!(...)
        end

        def as_json(options = nil)
          __getobj__.as_json(options)
        end

        def to_json(...)
          __getobj__.to_json(...)
        end

        # Keep the YAML format of the previous DelegateClass-based mask, so
        # masks dumped before can be loaded and the other way around.
        def encode_with(coder)
          coder["delegate_dc_obj"] = __getobj__
        end

        def init_with(coder)
          __setobj__(coder["delegate_dc_obj"])
        end
      end
      private_constant :InspectionMask

      def inspection_filter
        self.class.inspection_filter
      end

      def inspect_with_attributes(attributes_to_list)
        inspection = if @attributes
          attributes_to_list.filter_map do |name|
            name = name.to_s
            if _has_attribute?(name)
              "#{name}: #{attribute_for_inspect(name)}"
            end
          end.join(", ")
        else
          "not initialized"
        end

        "#<#{self.class} #{inspection}>"
      end

      def attributes_for_inspect
        self.class.attributes_for_inspect == :all ? all_attributes_for_inspect : self.class.attributes_for_inspect
      end

      def all_attributes_for_inspect
        return [] unless @attributes

        attribute_names
      end
  end
end
