# frozen_string_literal: true

require "active_record/insert_all"

module ActiveRecord
  # Active Record \Persistence
  # ==========================
  module Persistence
    extend ActiveSupport::Concern

    module ClassMethods
      # Creates an object (or multiple objects) and saves it to the database, if validations pass.
      # The resulting object is returned whether the object was saved successfully to the database or not.
      #
      # The `attributes` parameter can be either a Hash or an Array of Hashes. These Hashes describe the
      # attributes on the objects that are to be created.
      #
      # #### Examples
      #
      # ```
      # # Create a single new object
      # User.create(first_name: 'Jamie')
      #
      # # Create an Array of new objects
      # User.create([{ first_name: 'Jamie' }, { first_name: 'Jeremy' }])
      #
      # # Create a single object and pass it into a block to set other attributes.
      # User.create(first_name: 'Jamie') do |u|
      #   u.is_admin = false
      # end
      #
      # # Creating an Array of new objects using a block, where the block is executed for each object:
      # User.create([{ first_name: 'Jamie' }, { first_name: 'Jeremy' }]) do |u|
      #   u.is_admin = false
      # end
      # ```
      def create(attributes = nil, &block)
        if attributes.is_a?(Array)
          attributes.collect { |attr| create(attr, &block) }
        else
          object = new(attributes, &block)
          object.save
          object
        end
      end

      # Creates an object (or multiple objects) and saves it to the database,
      # if validations pass. Raises a RecordInvalid error if validations fail,
      # unlike Base#create.
      #
      # The `attributes` parameter can be either a Hash or an Array of Hashes.
      # These describe which attributes to be created on the object, or
      # multiple objects when given an Array of Hashes.
      def create!(attributes = nil, &block)
        if attributes.is_a?(Array)
          attributes.collect { |attr| create!(attr, &block) }
        else
          object = new(attributes, &block)
          object.save!
          object
        end
      end

      # Builds an object (or multiple objects) and returns either the built object or a list of built
      # objects.
      #
      # The `attributes` parameter can be either a Hash or an Array of Hashes. These Hashes describe the
      # attributes on the objects that are to be built.
      #
      # #### Examples
      #
      # ```
      # # Build a single new object
      # User.build(first_name: 'Jamie')
      #
      # # Build an Array of new objects
      # User.build([{ first_name: 'Jamie' }, { first_name: 'Jeremy' }])
      #
      # # Build a single object and pass it into a block to set other attributes.
      # User.build(first_name: 'Jamie') do |u|
      #   u.is_admin = false
      # end
      #
      # # Building an Array of new objects using a block, where the block is executed for each object:
      # User.build([{ first_name: 'Jamie' }, { first_name: 'Jeremy' }]) do |u|
      #   u.is_admin = false
      # end
      # ```
      def build(attributes = nil, &block)
        if attributes.is_a?(Array)
          attributes.collect { |attr| build(attr, &block) }
        else
          new(attributes, &block)
        end
      end

      # Given an attributes hash, `instantiate` returns a new instance of
      # the appropriate class. Accepts only keys as strings.
      #
      # For example, `Post.all` may return Comments, Messages, and Emails
      # by storing the record's subclass in a `type` attribute. By calling
      # `instantiate` instead of `new`, finder methods ensure they get new
      # instances of the appropriate class for each record.
      #
      # See `ActiveRecord::Inheritance#discriminate_class_for_record` to see
      # how this "single-table" inheritance mapping is implemented.
      #: (Hash[String, untyped] | ActiveModel::IndexedRow, ?Hash[String, ActiveModel::Type::Value]) ?{ (ActiveRecord::Base) -> void } -> ActiveRecord::Base
      def instantiate(attributes, column_types = {}, &block)
        klass = discriminate_class_for_record(attributes)
        builder = klass.attributes_builder
        if attributes.is_a?(Hash)
          attributes = builder.row_from_hash(attributes)
        elsif !klass.equal?(self)
          # Rows are laid out for this class, and +klass+ may be an STI
          # subclass with attributes of its own.
          attributes = builder.relayout(attributes)
        end

        # +column_types+ can override the types of the class's attributes,
        # as well as type the columns it doesn't have.
        indexes = attributes.indexes
        unless column_types.empty?
          builder = builder.with_types(column_types)
          indexes = builder.typed_indexes(indexes, column_types)
        end

        attributes = builder.build_from_row(attributes.row, indexes)
        klass.allocate.init_with_attributes(attributes, &block)
      end

      # Updates an object (or multiple objects) and saves it to the database, if validations pass.
      # The resulting object is returned whether the object was saved successfully to the database or not.
      #
      # #### Parameters
      #
      # * `id` - This should be the id or an array of ids to be updated.
      #   Optional argument, defaults to all records in the relation.
      # * `attributes` - This should be a hash of attributes or an array of hashes.
      #
      # #### Examples
      #
      # ```
      # # Updates one record
      # Person.update(15, user_name: "Samuel", group: "expert")
      #
      # # Updates multiple records
      # people = { 1 => { "first_name" => "David" }, 2 => { "first_name" => "Jeremy" } }
      # Person.update(people.keys, people.values)
      #
      # # Updates multiple records from the result of a relation
      # people = Person.where(group: "expert")
      # people.update(group: "masters")
      # ```
      #
      # Note: Updating a large number of records will run an UPDATE
      # query for each record, which may cause a performance issue.
      # When running callbacks is not needed for each record update,
      # it is preferred to use [update_all](rdoc-ref:Relation#update_all)
      # for updating all records in a single query.
      def update(id = :all, attributes)
        all.update(id, attributes)
      end

      # Updates the object (or multiple objects) just like #update but calls #update! instead
      # of `update`, so an exception is raised if the record is invalid and saving will fail.
      def update!(id = :all, attributes)
        all.update!(id, attributes)
      end

      # Accepts a list of attribute names to be used in the WHERE clause
      # of SELECT / UPDATE / DELETE queries and in the ORDER BY clause for `#first` and `#last` finder methods.
      #
      # ```
      # class Developer < ActiveRecord::Base
      #   query_constraints :company_id, :id
      # end
      #
      # developer = Developer.first
      # # SELECT "developers".* FROM "developers" ORDER BY "developers"."company_id" ASC, "developers"."id" ASC LIMIT 1
      # developer.inspect # => #<Developer id: 1, company_id: 1, ...>
      #
      # developer.update!(name: "Nikita")
      # # UPDATE "developers" SET "name" = 'Nikita' WHERE "developers"."company_id" = 1 AND "developers"."id" = 1
      #
      # # It is possible to update an attribute used in the query_constraints clause:
      # developer.update!(company_id: 2)
      # # UPDATE "developers" SET "company_id" = 2 WHERE "developers"."company_id" = 1 AND "developers"."id" = 1
      #
      # developer.name = "Bob"
      # developer.save!
      # # UPDATE "developers" SET "name" = 'Bob' WHERE "developers"."company_id" = 1 AND "developers"."id" = 1
      #
      # developer.destroy!
      # # DELETE FROM "developers" WHERE "developers"."company_id" = 1 AND "developers"."id" = 1
      #
      # developer.delete
      # # DELETE FROM "developers" WHERE "developers"."company_id" = 1 AND "developers"."id" = 1
      #
      # developer.reload
      # # SELECT "developers".* FROM "developers" WHERE "developers"."company_id" = 1 AND "developers"."id" = 1 LIMIT 1
      # ```
      def query_constraints(*columns_list)
        raise ArgumentError, "You must specify at least one column to be used in querying" if columns_list.empty?

        @query_constraints_definition = columns_list.map { |column| -column.to_s }.freeze
        reload_schema_from_cache
      end

      def has_query_constraints? # :nodoc:
        !!query_constraints_definition
      end

      def query_constraints_list # :nodoc:
        query_constraints_definition || mapped_table.query_constraints_list
      end

      def query_constraints_definition # :nodoc:
        @query_constraints_definition
      end

      # Returns an array of column names to be used in queries. The source of column
      # names is derived from `query_constraints_list` or `primary_key`. This method
      # is for internal use when the primary key is to be treated as an array.
      def composite_query_constraints_list # :nodoc:
        query_constraints_definition || mapped_table.composite_query_constraints_list
      end

      # The ActiveRecord::Key form of `composite_query_constraints_list`.
      def composite_query_constraints_definition # :nodoc:
        mapped_table.composite_query_constraints_definition
      end

      def _insert_record(connection, values, returning) # :nodoc:
        primary_key = self.primary_key

        if prefetch_primary_key? && primary_key
          values[primary_key] ||= _default_attributes[primary_key].with_cast_value(next_sequence_value)
        end

        im = Arel::InsertManager.new(arel_table)

        if values.empty?
          im.insert(connection.empty_insert_statement_value(primary_key))
        else
          im.insert(values.transform_keys { |name| arel_table[name] })
        end

        connection.insert(im, "#{self} Create", returning: returning)
      end

      def _update_record(values, constraints) # :nodoc:
        um = _build_update_manager(values, constraints)

        with_connection do |c|
          c.update(um, "#{self} Update")
        end
      end

      def _update_record_with_result(values, constraints, returning) # :nodoc:
        um = _build_update_manager(values, constraints)

        with_connection do |c|
          c.update_with_result(um, "#{self} Update", returning: returning)
        end
      end

      def _delete_record(constraints) # :nodoc:
        constraints = constraints.map { |name, value| predicate_builder[name, value] }

        default_constraint = build_default_constraint
        constraints << default_constraint if default_constraint

        if current_scope = self.global_current_scope
          constraints << current_scope.where_clause.ast
        end

        dm = Arel::DeleteManager.new(arel_table)
        dm.wheres = constraints

        with_connection do |c|
          c.delete(dm, "#{self} Destroy")
        end
      end

      private
        def inherited(subclass)
          super
          subclass.class_eval do
            @query_constraints_definition = nil
          end
        end

        # Given a class, a row Array and the indexes it's laid out with (see
        # Result#map_rows), `instantiate_instance_of` returns a new instance
        # of the class.
        #: (singleton(ActiveRecord::Base), Array[untyped], Hash[String, Integer] | ActiveModel::IndexedRow::ExtendedIndexes) ?{ (ActiveRecord::Base) -> void } -> ActiveRecord::Base
        def instantiate_instance_of(klass, row, indexes, &block)
          attributes = klass.attributes_builder.build_from_row(row, indexes)
          klass.allocate.init_with_attributes(attributes, &block)
        end

        # Called by `instantiate` to decide which class to use for a new
        # record instance.
        #
        # See +ActiveRecord::Inheritance#discriminate_class_for_record+ for
        # the single-table inheritance discriminator.
        def discriminate_class_for_record(record)
          self
        end

        # Called by `_update_record` and `_delete_record`
        # to build `where` clause from default scopes.
        # Skips empty scopes.
        def build_default_constraint
          return unless default_scopes?(all_queries: true)

          default_where_clause = default_scoped(all_queries: true).where_clause
          default_where_clause.ast unless default_where_clause.empty?
        end

        def _build_update_manager(values, constraints)
          constraints = constraints.map { |name, value| predicate_builder[name, value] }

          default_constraint = build_default_constraint
          constraints << default_constraint if default_constraint

          if current_scope = self.global_current_scope
            constraints << current_scope.where_clause.ast
          end

          Arel::UpdateManager.new(arel_table).tap do |update_manager|
            update_manager.set(values.transform_keys { |name| arel_table[name] })
            update_manager.wheres = constraints
          end
        end
    end

    # Returns true if this object hasn't been saved yet -- that is, a record
    # for the object doesn't exist in the database yet; otherwise, returns false.
    #: () -> bool
    def new_record?
      @new_record
    end

    # Returns true if this object was just created -- that is, prior to the last
    # update or delete, the object didn't exist in the database and new_record? would have
    # returned true.
    #: () -> bool
    def previously_new_record?
      @previously_new_record
    end

    # Returns true if this object was previously persisted but now it has been deleted.
    #: () -> bool
    def previously_persisted?
      !new_record? && destroyed?
    end

    # Returns true if this object has been destroyed, otherwise returns false.
    #: () -> bool
    def destroyed?
      @destroyed
    end

    # Returns true if the record is persisted, i.e. it's not a new record and it was
    # not destroyed, otherwise returns false.
    #: () -> bool
    def persisted?
      !(@new_record || @destroyed)
    end

    ##
    # :call-seq:
    #   save(**options)
    #
    # Saves the model.
    #
    # If the model is new, a record gets created in the database, otherwise
    # the existing record gets updated.
    #
    # By default, save always runs validations. If any of them fail the action
    # is cancelled and #save returns `false`, and the record won't be saved. However, if you supply
    # `validate: false`, validations are bypassed altogether. See
    # ActiveRecord::Validations for more information.
    #
    # By default, #save also sets the `updated_at`/`updated_on` attributes to
    # the current time. However, if you supply `touch: false`, these
    # timestamps will not be updated.
    #
    # There's a series of callbacks associated with #save. If any of the
    # `before_*` callbacks throws `:abort` the action is cancelled and #save
    # returns `false`. See ActiveRecord::Callbacks for further
    # details.
    #
    # Attributes marked as readonly are silently ignored if the record is
    # being updated.
    def save(**options, &block)
      create_or_update(**options, &block)
    rescue ActiveRecord::RecordInvalid
      false
    end

    ##
    # :call-seq:
    #   save!(**options)
    #
    # Saves the model.
    #
    # If the model is new, a record gets created in the database, otherwise
    # the existing record gets updated.
    #
    # By default, #save! always runs validations. If any of them fail
    # ActiveRecord::RecordInvalid gets raised, and the record won't be saved. However, if you supply
    # `validate: false`, validations are bypassed altogether. See
    # ActiveRecord::Validations for more information.
    #
    # By default, #save! also sets the `updated_at`/`updated_on` attributes to
    # the current time. However, if you supply `touch: false`, these
    # timestamps will not be updated.
    #
    # There's a series of callbacks associated with #save!. If any of
    # the `before_*` callbacks throws `:abort` the action is cancelled
    # and #save! raises ActiveRecord::RecordNotSaved. See
    # ActiveRecord::Callbacks for further details.
    #
    # Attributes marked as readonly are silently ignored if the record is
    # being updated.
    #
    # Unless an error is raised, returns true.
    def save!(**options, &block)
      create_or_update(**options, &block) || raise(RecordNotSaved.new("Failed to save the record", self))
    end

    # Deletes the record in the database and freezes this instance to
    # reflect that no changes should be made (since they can't be
    # persisted). Returns the frozen instance.
    #
    # The row is simply removed with an SQL `DELETE` statement on the
    # record's primary key, and no callbacks are executed.
    #
    # Note that this will also delete records marked as [#readonly?](rdoc-ref:Core#readonly?).
    #
    # To enforce the object's `before_destroy` and `after_destroy`
    # callbacks or any `:dependent` association
    # options, use #destroy.
    #
    #: () -> self
    def delete
      _delete_row if persisted?
      _mark_as_destroyed
    end

    # Deletes the record in the database and freezes this instance to reflect
    # that no changes should be made (since they can't be persisted). Returns
    # the frozen instance.
    #
    # There's a series of callbacks associated with #destroy. If the
    # `before_destroy` callback throws `:abort` the action is cancelled
    # and #destroy returns `false`. If a callback raises
    # ActiveRecord::Rollback, #destroy returns `nil`.
    # See ActiveRecord::Callbacks for further details.
    #
    # If this instance is already being destroyed, #destroy does nothing and
    # returns `true`. This happens, for example, when two associations with
    # `dependent: :destroy` point to each other.
    #
    #: () -> (self | bool)?
    def destroy
      _raise_readonly_record_error if readonly?
      destroy_associations
      @_trigger_destroy_callback ||= persisted? && destroy_row > 0
      _mark_as_destroyed
    end

    # Deletes the record in the database and freezes this instance to reflect
    # that no changes should be made (since they can't be persisted). Returns
    # the frozen instance.
    #
    # There's a series of callbacks associated with #destroy!. If the
    # `before_destroy` callback throws `:abort` the action is cancelled
    # and #destroy! raises ActiveRecord::RecordNotDestroyed. The same happens
    # if a callback raises ActiveRecord::Rollback.
    # See ActiveRecord::Callbacks for further details.
    #
    # If this instance is already being destroyed, #destroy! does nothing and
    # returns `true`.
    #
    #: () -> (self | true)
    def destroy!
      destroy || _raise_record_not_destroyed
    end

    # Returns an instance of the specified `klass` with the attributes of the
    # current record. This is mostly useful in relation to single table
    # inheritance (STI) structures where you want a subclass to appear as the
    # superclass. This can be used along with record identification in
    # Action Pack to allow, say, `Client < Company` to do something
    # like render `partial: @client.becomes(Company)` to render that
    # instance using the companies/company partial instead of clients/client.
    #
    # Note: The new instance will share a link to the same attributes as the original class.
    # Therefore the STI column value will still be the same.
    # Any change to the attributes on either instance will affect both instances.
    # This includes any attribute initialization done by the new instance.
    #
    # If you want to change the STI column as well, use #becomes! instead.
    #: [Klass] (Class[Klass]) -> Klass
    def becomes(klass)
      return clone if self.class == klass

      became = klass.allocate
      types = self.class.attribute_types
      retyped = klass.attribute_types.reject { |name, type| types.fetch(name, type) == type }

      became.send(:initialize) do |becoming|
        becoming.instance_variable_set(
          :@attributes,
          ActiveModel::ReindexedAttributeSet.new(@attributes, becoming.instance_variable_get(:@attributes), retyped)
        )
        becoming.instance_variable_set(:@mutations_from_database, @mutations_from_database ||= nil) if retyped.empty?
        becoming.instance_variable_set(:@new_record, new_record?)
        becoming.instance_variable_set(:@previously_new_record, previously_new_record?)
        becoming.instance_variable_set(:@destroyed, destroyed?)
        becoming.instance_variable_set(:@marked_for_destruction, marked_for_destruction?)
        becoming.instance_variable_set(:@readonly, readonly?)
        becoming.instance_variable_set(:@strict_loading, strict_loading?)
        becoming.instance_variable_set(:@strict_loading_mode, strict_loading_mode)
        becoming.errors.copy!(errors)
      end

      @association_cache&.each do |name, assoc|
        next unless assoc.loaded? && assoc.reflection.strict_loading?
        next unless assoc.reflection.equal?(klass.reflect_on_association(name))
        became.association(name).target = assoc.target
      end

      became
    end

    # Wrapper around #becomes that also changes the instance's STI column value.
    # This is especially useful if you want to persist the changed class in your
    # database.
    #
    # Note: The old instance's STI column value will be changed too, as both objects
    # share the same set of attributes.
    #: [Klass] (Class[Klass]) -> Klass
    def becomes!(klass)
      became = becomes(klass)
      sti_type = nil
      if !klass.descends_from_active_record?
        sti_type = klass.sti_name
      end
      became.public_send("#{klass.inheritance_column}=", sti_type)
      became
    end

    # Updates a single attribute and saves the record.
    # This is especially useful for boolean flags on existing records. Also note that
    #
    # * Validation is skipped.
    # * \Callbacks are invoked.
    # * updated_at/updated_on column is updated if that column is available.
    # * Updates all the attributes that are dirty in this object.
    #
    # This method raises an ActiveRecord::ActiveRecordError if the
    # attribute is marked as readonly.
    #
    # Also see #update_column.
    def update_attribute(name, value)
      name = resolve_alias(name.to_s)
      verify_readonly_attribute(name)
      public_send("#{name}=", value)

      save(validate: false)
    end

    # Updates a single attribute and saves the record.
    # This is especially useful for boolean flags on existing records. Also note that
    #
    # * Validation is skipped.
    # * \Callbacks are invoked.
    # * updated_at/updated_on column is updated if that column is available.
    # * Updates all the attributes that are dirty in this object.
    #
    # This method raises an ActiveRecord::ActiveRecordError if the
    # attribute is marked as readonly.
    #
    # If any of the `before_*` callbacks throws `:abort` the action is cancelled
    # and #update_attribute! raises ActiveRecord::RecordNotSaved. See
    # ActiveRecord::Callbacks for further details.
    def update_attribute!(name, value)
      name = resolve_alias(name.to_s)
      verify_readonly_attribute(name)
      public_send("#{name}=", value)

      save!(validate: false)
    end

    # Updates the attributes of the model from the passed-in hash and saves the
    # record, all wrapped in a transaction. If the object is invalid, the saving
    # will fail and false will be returned.
    #
    #: (Hash[String | Symbol, top] | ActionController::Parameters) -> boolish
    def update(attributes)
      # The following transaction covers any possible database side-effects of the
      # attributes assignment. For example, setting the IDs of a child collection.
      with_transaction_returning_status do
        assign_attributes(attributes)
        save
      end
    end

    # Updates its receiver just like #update but calls #save! instead
    # of `save`, so an exception is raised if the record is invalid and saving will fail.
    #
    #: (Hash[String | Symbol, top] | ActionController::Parameters) -> boolish
    def update!(attributes)
      # The following transaction covers any possible database side-effects of the
      # attributes assignment. For example, setting the IDs of a child collection.
      with_transaction_returning_status do
        assign_attributes(attributes)
        save!
      end
    end

    # Equivalent to `update_columns(name => value)`.
    def update_column(name, value, touch: nil)
      update_columns(name => value, touch: touch)
    end

    # Updates the attributes directly in the database issuing an UPDATE SQL
    # statement and sets them in the receiver:
    #
    # ```
    # user.update_columns(last_request_at: Time.current)
    # ```
    #
    # This is the fastest way to update attributes because it goes straight to
    # the database, but take into account that in consequence the regular update
    # procedures are totally bypassed. In particular:
    #
    # * \Validations are skipped.
    # * \Callbacks are skipped.
    # * `updated_at`/`updated_on` are updated if the `touch` option is set to `true`.
    # * However, attributes are serialized with the same rules as ActiveRecord::Relation#update_all
    #
    # This method raises an ActiveRecord::ActiveRecordError when called on new
    # objects, or when at least one of the attributes is marked as readonly.
    #
    # #### Parameters
    #
    # * `:touch` option - Touch the timestamp columns when updating.
    # * If attribute names are passed, they are updated along with `updated_at`/`updated_on` attributes.
    #
    # #### Examples
    #
    # ```
    # # Update a single attribute.
    # user.update_columns(last_request_at: Time.current)
    #
    # # Update with touch option.
    # user.update_columns(last_request_at: Time.current, touch: true)
    # ```

    def update_columns(attributes)
      raise ActiveRecordError, "cannot update a new record" if new_record?
      raise ActiveRecordError, "cannot update a destroyed record" if destroyed?
      _raise_readonly_record_error if readonly?

      attributes = attributes.transform_keys do |key|
        name = resolve_alias(key.to_s)
        verify_readonly_attribute(name) || name
      end

      touch = attributes.delete("touch")
      attributes.with_defaults!(self.class.touch_attributes_for_option(touch))

      _log_write
      update_constraints = _query_constraints_hash

      log_updated_columns(attributes.keys) do
        attributes = attributes.each_with_object({}) do |(k, v), h|
          h[k] = @attributes.write_cast_value(k, v)
          clear_attribute_change(k)
        end

        affected_rows = self.class._update_record(
          attributes,
          update_constraints
        )

        affected_rows == 1
      end
    end

    # Initializes `attribute` to zero if `nil` and adds the value passed as `by` (default is 1).
    # The increment is performed directly on the underlying attribute, no setter is invoked.
    # Only makes sense for number-based attributes. Returns `self`.
    def increment(attribute, by = 1)
      self[attribute] ||= 0
      self[attribute] += by
      self
    end

    # Wrapper around #increment that writes the update to the database.
    # Only `attribute` is updated; the record itself is not saved.
    # This means that any other modified attributes will still be dirty.
    # Validations and callbacks are skipped. Supports the `touch` option from
    # `update_counters`, see that for more.
    #
    # This method raises an ActiveRecord::ActiveRecordError when called on new
    # objects, or when at least one of the attributes is marked as readonly.
    #
    # Returns `self`.
    def increment!(attribute, by = 1, touch: nil)
      raise ActiveRecordError, "cannot update a new record" if new_record?
      raise ActiveRecordError, "cannot update a destroyed record" if destroyed?

      increment(attribute, by)
      change = public_send(attribute) - (public_send(:"#{attribute}_in_database") || 0)

      touch_updates = self.class.touch_attributes_for_option(touch)
      touch = [*touch_updates.keys, time: touch_updates.values.first] if touch
      affected_rows = _increment_row({ attribute => change, touch: touch })

      # Only update the in-memory timestamps when the row was actually updated,
      # otherwise they would drift from the database values.
      if affected_rows > 0
        log_incremented_attribute(resolve_alias(attribute.to_s))
        log_written_attributes(touch_updates.keys)
        touch_updates.each do |name, value|
          _write_attribute(name, value)
          clear_attribute_change(name)
        end
      end

      public_send(:"clear_#{attribute}_change")
      self
    end

    # Initializes `attribute` to zero if `nil` and subtracts the value passed as `by` (default is 1).
    # The decrement is performed directly on the underlying attribute, no setter is invoked.
    # Only makes sense for number-based attributes. Returns `self`.
    def decrement(attribute, by = 1)
      increment(attribute, -by)
    end

    # Wrapper around #decrement that writes the update to the database.
    # Only `attribute` is updated; the record itself is not saved.
    # This means that any other modified attributes will still be dirty.
    # Validations and callbacks are skipped. Supports the `touch` option from
    # `update_counters`, see that for more.
    # Returns `self`.
    def decrement!(attribute, by = 1, touch: nil)
      increment!(attribute, -by, touch: touch)
    end

    # Assigns to `attribute` the boolean opposite of `attribute?`. So
    # if the predicate returns `true` the attribute will become `false`. This
    # method toggles directly the underlying value without calling any setter.
    # Returns `self`.
    #
    # Example:
    #
    # ```
    # user = User.first
    # user.banned? # => false
    # user.toggle(:banned)
    # user.banned? # => true
    # ```
    #
    #: (String | Symbol) -> self
    def toggle(attribute)
      self[attribute] = !public_send("#{attribute}?")
      self
    end

    # Wrapper around #toggle that saves the record. This method differs from
    # its non-bang version in the sense that it passes through the attribute setter.
    # Saving is not subjected to validation checks. Returns `true` if the
    # record could be saved.
    #
    #: (String | Symbol) -> boolish
    def toggle!(attribute)
      toggle(attribute).update_attribute(attribute, self[attribute])
    end

    # Replaces the record attributes with the current values in the database.
    #
    # This method finds the record by its primary key (which could be assigned
    # manually) and modifies the receiver in-place:
    #
    # ```
    # account = Account.new
    # # => #<Account id: nil, email: nil>
    # account.id = 1
    # account.reload
    # # Account Load (1.2ms)  SELECT "accounts".* FROM "accounts" WHERE "accounts"."id" = $1 LIMIT 1  [["id", 1]]
    # # => #<Account id: 1, email: 'account@example.com'>
    # ```
    #
    # Internal state managed by Active Record, such as the associations cache is
    # reset accordingly, but custom instance variables are left as-is.
    #
    # If the record no longer exists in the database ActiveRecord::RecordNotFound
    # is raised. Otherwise, in addition to the in-place modification the method
    # returns `self` for convenience.
    #
    # The optional `:lock` flag option allows you to lock the reloaded record:
    #
    # ```
    # reload(lock: true) # reload with pessimistic locking
    # ```
    #
    # Reloading is commonly used in test suites to test something is actually
    # written to the database, or when some action modifies the corresponding
    # row in the database but not the object in memory:
    #
    # ```
    # assert account.deposit!(25)
    # assert_equal 25, account.credit        # check it is updated in memory
    # assert_equal 25, account.reload.credit # check it is also persisted
    # ```
    #
    # Another common use case is optimistic locking handling:
    #
    # ```
    # def with_optimistic_retry
    #   begin
    #     yield
    #   rescue ActiveRecord::StaleObjectError
    #     begin
    #       # Reload lock_version in particular.
    #       reload
    #     rescue ActiveRecord::RecordNotFound
    #       # If the record is gone there is nothing to do.
    #     else
    #       retry
    #     end
    #   end
    # end
    # ```
    #
    def reload(options = nil)
      self.class.connection_pool.clear_query_cache

      fresh_object = if apply_scoping?(options)
        _find_record((options || {}).merge(all_queries: true))
      else
        self.class.unscoped { _find_record(options) }
      end

      @association_cache = fresh_object.association_cache
      @association_cache.each_value { |association| association.owner = self }
      log_reloaded_attributes(fresh_object.instance_variable_get(:@attributes))
      @attributes = fresh_object.instance_variable_get(:@attributes)
      @new_record = false
      @previously_new_record = false
      @destroyed = false
      self
    end

    # Saves the record with the updated_at/on attributes set to the current time
    # or the time specified.
    # Please note that no validation is performed and only the `after_touch`,
    # `after_commit` and `after_rollback` callbacks are executed.
    #
    # This method can be passed attribute names and an optional time argument.
    # If attribute names are passed, they are updated along with updated_at/on
    # attributes. If no time argument is passed, the current time is used as default.
    #
    # ```
    # product.touch                         # updates updated_at/on with current time
    # product.touch(time: Time.new(2015, 2, 16, 0, 0, 0)) # updates updated_at/on with specified time
    # product.touch(:designed_at)           # updates the designed_at attribute and updated_at/on
    # product.touch(:started_at, :ended_at) # updates started_at, ended_at and updated_at/on attributes
    # ```
    #
    # If used along with [belongs_to](rdoc-ref:Associations::ClassMethods#belongs_to)
    # then `touch` will invoke `touch` method on associated object.
    #
    # ```
    # class Brake < ActiveRecord::Base
    #   belongs_to :car, touch: true
    # end
    #
    # class Car < ActiveRecord::Base
    #   belongs_to :corporation, touch: true
    # end
    #
    # # triggers @brake.car.touch and @brake.car.corporation.touch
    # @brake.touch
    # ```
    #
    # Note that `touch` must be used on a persisted object, or else an
    # ActiveRecordError will be thrown. For example:
    #
    # ```
    # ball = Ball.new
    # ball.touch(:updated_at)   # => raises ActiveRecordError
    # ```
    #
    # When used within a transaction block, the +touch+ method defers the actual database update until the transaction commits.
    # This includes the coalescing of SQL commands to maintain the atomicity of the transaction. However, +after_commit+ callbacks
    # associated with each touch operation are not executed until the entire transaction commits. Moreover, each callback is fired
    # independently, which may result in non-sequential execution, especially noticeable with multiple touch operations within a single
    # transaction.
    #
    # Consider the following scenario using associated models:
    #
    #   class Car < ActiveRecord::Base
    #     has_many :brakes
    #     after_update_commit :log_update
    #
    #     private
    #
    #     def log_update
    #       puts "Car #{id} was updated at #{updated_at}"
    #     end
    #   end
    #
    #   class Brake < ActiveRecord::Base
    #     belongs_to :car, touch: true
    #   end
    #
    #   ActiveRecord::Base.transaction do
    #     Brake.find(1).update(wear: 'moderate') # Assuming this brake belongs to car with id 1
    #     Brake.find(2).update(wear: 'low')      # Assuming this brake also belongs to car with id 1
    #     # The 'touch: true' on the car is triggered by both brake updates,
    #     # but the actual SQL update and the 'log_update' callback execution for the car
    #     # are deferred until the transaction commits.
    #   end
    #
    # After the transaction commits, the +after_commit+ callbacks associated with the touch operations are executed.
    # Due to the coalescing of SQL commands in the transaction, the "Car #{id} was updated at #{updated_at}" log message
    # from the Car's +after_commit+ callback is printed only once. In the context of the example, this callback is
    # triggered after the update of Brake with id 1 and before the update of Brake with id 2 within the same transaction.
    #
    # This specific order occurs because the touch by the first brake update marks the associated car object for update,
    # but the actual database write (and hence the +after_commit+ callback of the Car) doesn't happen until the transaction
    # is committed. When the second brake is updated within the same transaction, the system recognizes that the car is
    # already marked for update, so it doesn't queue up a second update. However, it is crucial to understand that the
    # Car's +after_commit+ callback waits for the transaction to commit, so it executes after the first brake's +after_commit+
    # callback and before the second's.
    #
    # This behavior demonstrates the importance of understanding the sequence of events within transactions, as the
    # +after_commit+ callbacks related to touch operations wait for the entire transaction to complete and don't
    # necessarily follow the sequential order of operations within the transaction block.
    #
    def touch(*names, time: nil)
      _raise_record_not_touched_error unless persisted?
      _raise_readonly_record_error if readonly?

      attribute_names = timestamp_attributes_for_update_in_model
      attribute_names = (attribute_names | names).map! do |name|
        name = resolve_alias(name.to_s)
        verify_readonly_attribute(name)
        name
      end

      unless attribute_names.empty?
        affected_rows = _touch_row(attribute_names, time)
        @_trigger_update_callback = affected_rows == 1
      else
        true
      end
    end

    private
      def init_internals
        super
        @_trigger_destroy_callback = @_trigger_update_callback = nil
        @previously_new_record = false
      end

      def strict_loaded_associations
        return [] unless @association_cache

        @association_cache.find_all do |_, assoc|
          assoc.owner.strict_loading? && !assoc.owner.strict_loading_n_plus_one_only?
        end.map(&:first)
      end

      def _find_record(options)
        all_queries = options ? options[:all_queries] : nil
        base = if all_queries
          self.class.all_queries_scope
        else
          self.class.all
        end
        base = base.preload(strict_loaded_associations)

        if options && options[:lock]
          base.lock(options[:lock]).find_by!(_in_memory_query_constraints_hash)
        else
          base.find_by!(_in_memory_query_constraints_hash)
        end
      end

      def _in_memory_query_constraints_hash
        if self.class.query_constraints_list.nil?
          { @primary_key => id }
        else
          self.class.query_constraints_list.index_with do |column_name|
            attribute(column_name)
          end
        end
      end

      def apply_scoping?(options)
        !(options && options[:unscoped]) &&
          (self.class.default_scopes?(all_queries: true) || self.class.global_current_scope)
      end

      def _query_constraints_hash
        _identity_query_constraints_hash
      end

      def _identity_query_constraints_hash
        if self.class.query_constraints_list.nil?
          { @primary_key => id_in_database }
        else
          self.class.query_constraints_list.index_with do |column_name|
            attribute_in_database(column_name)
          end
        end
      end

      def _mark_as_destroyed
        @previously_new_record = false
        @destroyed = true
        freeze
      end

      # A hook to be overridden by association modules.
      def destroy_associations
      end

      def destroy_row
        _delete_row
      end

      def _delete_row
        self.class._delete_record(_query_constraints_hash)
      end

      # Counters are updated atomically, so the optimistic locking predicate is
      # not needed here; the row is still identified by its query constraints.
      # Returns the number of affected rows.
      def _increment_row(counters)
        self.class.all_queries_scope._where!(_identity_query_constraints_hash).update_counters(counters)
      end

      def _touch_row(attribute_names, time)
        time ||= current_time_from_proper_timezone

        attribute_names.each do |attr_name|
          _write_attribute(attr_name, time)
        end

        _update_row(attribute_names, "touch")
      end

      def _update_row(attribute_names, attempted_action = "update")
        _update_row_with_constraints(attribute_names, _query_constraints_hash)
      end

      def _update_row_with_constraints(attribute_names, constraints)
        returning_columns = self.class.with_connection do |c|
          if c.supports_update_returning?
            self.class._returning_columns_for_update(c).select { |name| _has_attribute?(name) }
          else
            []
          end
        end

        if returning_columns.present?
          result = self.class._update_record_with_result(
            attributes_with_values(attribute_names),
            constraints,
            returning_columns
          )

          returning_values = result.rows.first

          if returning_values.present?
            log_written_attributes(returning_columns)
            returning_columns.zip(returning_values).each do |column, value|
              @attributes.write_from_user(column, type_for_attribute(column).deserialize(value))
              attribute_names << column
            end
          end

          result.affected_rows
        else
          self.class._update_record(
            attributes_with_values(attribute_names),
            constraints
          )
        end
      end

      def create_or_update(**, &block)
        _raise_readonly_record_error if readonly?
        return false if destroyed?
        result = new_record? ? _create_record(&block) : _update_record(&block)
        result != false
      end

      # Updates the associated record with values matching those of the instance attributes.
      # Returns the number of affected rows.
      def _update_record(attribute_names = self.attribute_names)
        attribute_names = attributes_for_update(attribute_names)

        if attribute_names.empty?
          affected_rows = 0
          @_trigger_update_callback = true
        else
          affected_rows = _update_row(attribute_names)
          @_trigger_update_callback = affected_rows == 1
        end

        @previously_new_record = false

        yield(self) if block_given?

        affected_rows
      end

      # Creates a record with values matching those of the instance attributes
      # and returns its id.
      def _create_record(attribute_names = self.attribute_names)
        attribute_names = attributes_for_create(attribute_names)

        self.class.with_connection do |connection|
          returning_columns = self.class._returning_columns_for_insert(connection)

          returning_values = self.class._insert_record(
            connection,
            attributes_with_values(attribute_names),
            returning_columns
          )

          returning_columns.zip(returning_values).each do |column, value|
            _write_attribute(column, type_for_attribute(column).deserialize(value)) if !_read_attribute(column)
          end if returning_values
        end

        @new_record = false
        @previously_new_record = true

        yield(self) if block_given?

        id
      end

      def verify_readonly_attribute(name)
        raise ActiveRecordError, "#{name} is marked as readonly" if self.class.readonly_attribute?(name)
      end

      def _raise_record_not_destroyed
        @_association_destroy_exception ||= nil
        key = self.class.primary_key
        raise @_association_destroy_exception || RecordNotDestroyed.new("Failed to destroy #{self.class} with #{key}=#{id}", self)
      ensure
        @_association_destroy_exception = nil
      end

      def _raise_readonly_record_error
        raise ReadOnlyRecord, "#{self.class} is marked as readonly"
      end

      def _raise_record_not_touched_error
        raise ActiveRecordError, <<~MSG.squish
          Cannot touch on a new or destroyed record object. Consider using
          persisted?, new_record?, or destroyed? before touching.
        MSG
      end
  end
end
