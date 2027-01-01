# frozen_string_literal: true

require "active_support/core_ext/string/filters"

module ActiveRecord
  module FinderMethods
    ONE_AS_ONE = "1 AS one" # :nodoc:
    ONE_AS_ONE_LITERAL = Arel::Nodes::SqlLiteral.new(ONE_AS_ONE, retryable: true, preparable: true).freeze # :nodoc:

    # Find by id - This can either be a specific id (ID), a list of ids (ID, ID, ID), or an array of ids ([ID, ID, ID]).
    # `ID` refers to an "identifier". For models with a single-column primary key, `ID` will be a single value,
    # and for models with a composite primary key, it will be an array of values.
    # If one or more records cannot be found for the requested ids, then ActiveRecord::RecordNotFound will be raised.
    # If the primary key is an integer, find by id coerces its arguments by using `to_i`.
    #
    # ```
    # Person.find(1)          # returns the object for ID = 1
    # Person.find("1")        # returns the object for ID = 1
    # Person.find("31-sarah") # returns the object for ID = 31
    # Person.find(1, 2, 6)    # returns an array for objects with IDs in (1, 2, 6)
    # Person.find([7, 17])    # returns an array for objects with IDs in (7, 17), or with composite primary key [7, 17]
    # Person.find([1])        # returns an array for the object with ID = 1
    # Person.where(administrator: 1).order(created_on: :desc).find(1)
    # ```
    #
    # #### Find a record for a composite primary key model
    #
    # ```
    # TravelRoute.primary_key = [:origin, :destination]
    #
    # TravelRoute.find(["Ottawa", "London"])
    # # => #<TravelRoute origin: "Ottawa", destination: "London">
    #
    # TravelRoute.find([["Paris", "Montreal"]])
    # # => [#<TravelRoute origin: "Paris", destination: "Montreal">]
    #
    # TravelRoute.find(["New York", "Las Vegas"], ["New York", "Portland"])
    # # => [
    # #      #<TravelRoute origin: "New York", destination: "Las Vegas">,
    # #      #<TravelRoute origin: "New York", destination: "Portland">
    # #    ]
    #
    # TravelRoute.find([["Berlin", "London"], ["Barcelona", "Lisbon"]])
    # # => [
    # #      #<TravelRoute origin: "Berlin", destination: "London">,
    # #      #<TravelRoute origin: "Barcelona", destination: "Lisbon">
    # #    ]
    # ```
    #
    # NOTE: The returned records are in the same order as the ids you provide.
    # If you want the results to be sorted by database, you can use ActiveRecord::QueryMethods#where
    # method and provide an explicit ActiveRecord::QueryMethods#order option.
    # But ActiveRecord::QueryMethods#where method doesn't raise ActiveRecord::RecordNotFound.
    #
    # #### Find with lock
    #
    # Example for find with a lock: Imagine two concurrent transactions:
    # each will read `person.visits == 2`, add 1 to it, and save, resulting
    # in two saves of `person.visits = 3`. By locking the row, the second
    # transaction has to wait until the first is finished; we get the
    # expected `person.visits == 4`.
    #
    # ```
    # Person.transaction do
    #   person = Person.lock(true).find(1)
    #   person.visits += 1
    #   person.save!
    # end
    # ```
    #
    # #### Variations of #find
    #
    # ```
    # Person.where(name: 'Spartacus', rating: 4)
    # # returns a chainable list (which can be empty).
    #
    # Person.find_by(name: 'Spartacus', rating: 4)
    # # returns the first item or nil.
    #
    # Person.find_or_initialize_by(name: 'Spartacus', rating: 4)
    # # returns the first item or returns a new instance (requires you call .save to persist against the database).
    #
    # Person.find_or_create_by(name: 'Spartacus', rating: 4)
    # # returns the first item or creates it and returns it.
    # ```
    #
    # #### Alternatives for #find
    #
    # ```
    # Person.where(name: 'Spartacus', rating: 4).exists?(conditions = :none)
    # # returns a boolean indicating if any record with the given conditions exist.
    #
    # Person.where(name: 'Spartacus', rating: 4).select("field1, field2, field3")
    # # returns a chainable list of instances with only the mentioned fields.
    #
    # Person.where(name: 'Spartacus', rating: 4).ids
    # # returns an Array of ids.
    #
    # Person.where(name: 'Spartacus', rating: 4).pluck(:field1, :field2)
    # # returns an Array of the required fields.
    # ```
    #
    # #### Edge Cases
    #
    # ```
    # Person.find(37)          # raises ActiveRecord::RecordNotFound exception if the record with the given ID does not exist.
    # Person.find([37])        # raises ActiveRecord::RecordNotFound exception if the record with the given ID in the input array does not exist.
    # Person.find(nil)         # raises ActiveRecord::RecordNotFound exception if the argument is nil.
    # Person.find([])          # returns an empty array if the argument is an empty array.
    # Person.find              # raises ActiveRecord::RecordNotFound exception if the argument is not provided.
    # ```
    def find(*args)
      return super if block_given?
      return distinct_on_rows.find(*args) if distinct_on_values.any?
      find_with_ids(*args)
    end

    # Finds the first record matching the specified conditions. There
    # is no implied ordering so if order matters, you should specify it
    # yourself.
    #
    # If no record is found, returns `nil`.
    #
    # ```
    # Post.find_by name: 'Spartacus', rating: 4
    # Post.find_by "published_at < ?", 2.weeks.ago
    # ```
    def find_by(arg, *args)
      return distinct_on_rows.find_by(arg, *args) if distinct_on_values.any?
      where(arg, *args).take
    end

    # Like #find_by, except that if no record is found, raises
    # an ActiveRecord::RecordNotFound error.
    def find_by!(arg, *args)
      return distinct_on_rows.find_by!(arg, *args) if distinct_on_values.any?
      where(arg, *args).take!
    end

    # Gives a record (or N records if a parameter is supplied) without any implied
    # order. The order will depend on the database implementation.
    # If an order is supplied it will be respected.
    #
    # ```
    # Person.take # returns an object fetched by SELECT * FROM people LIMIT 1
    # Person.take(5) # returns 5 objects fetched by SELECT * FROM people LIMIT 5
    # Person.where("name LIKE ?", "%#{name}").take
    # ```
    def take(limit = nil)
      limit ? find_take_with_limit(limit) : find_take
    end

    # Same as #take but raises ActiveRecord::RecordNotFound if no record
    # is found. Note that #take! accepts no arguments.
    #
    #: () -> ActiveRecord::Base
    def take!
      take || raise_record_not_found_exception!
    end

    # Finds the sole matching record. Raises ActiveRecord::RecordNotFound if no
    # record is found. Raises ActiveRecord::SoleRecordExceeded if more than one
    # record is found.
    #
    # ```
    # Product.where(["price = ?", price]).sole
    # ```
    #
    #: () -> ActiveRecord::Base
    def sole
      found, undesired = take(2)

      if found.nil?
        raise_record_not_found_exception!
      elsif undesired.nil?
        found
      else
        raise ActiveRecord::SoleRecordExceeded.new(self)
      end
    end

    # Finds the sole matching record. Raises ActiveRecord::RecordNotFound if no
    # record is found. Raises ActiveRecord::SoleRecordExceeded if more than one
    # record is found.
    #
    # ```
    # Product.find_sole_by(["price = ?", price])
    # ```
    def find_sole_by(arg, *args)
      return distinct_on_rows.find_sole_by(arg, *args) if distinct_on_values.any?
      where(arg, *args).sole
    end

    # Find the first record (or first N records if a parameter is supplied).
    # If no order is defined it will order by primary key.
    #
    # ```
    # Person.first # returns the first object fetched by SELECT * FROM people ORDER BY people.id LIMIT 1
    # Person.where(user_name: user_name).first
    # Person.order(created_on: :desc).offset(5).first
    # Person.first(3) # returns the first three objects fetched by SELECT * FROM people ORDER BY people.id LIMIT 3
    # ```
    #
    def first(limit = nil)
      if limit
        find_nth_with_limit(0, limit)
      else
        find_nth 0
      end
    end

    # Same as #first but raises ActiveRecord::RecordNotFound if no record
    # is found. Note that #first! accepts no arguments.
    #
    #: () -> ActiveRecord::Base
    def first!
      first || raise_record_not_found_exception!
    end

    # Find the last record (or last N records if a parameter is supplied).
    # If no order is defined it will order by primary key.
    #
    # ```
    # Person.last # returns the last object fetched by SELECT * FROM people
    # Person.where(user_name: user_name).last
    # Person.order(created_on: :desc).offset(5).last
    # Person.last(3) # returns the last three objects fetched by SELECT * FROM people.
    # ```
    #
    # Take note that in that last case, the results are sorted in ascending order:
    #
    # ```
    # [#<Person id:2>, #<Person id:3>, #<Person id:4>]
    # ```
    #
    # and not:
    #
    # ```
    # [#<Person id:4>, #<Person id:3>, #<Person id:2>]
    # ```
    def last(limit = nil)
      return find_last(limit) if loaded? || has_limit_or_offset? || distinct_on_values.any?

      result = ordered_relation.limit(limit)
      result = result.reverse_order!

      limit ? result.reverse : result.first
    end

    # Same as #last but raises ActiveRecord::RecordNotFound if no record
    # is found. Note that #last! accepts no arguments.
    #
    #: () -> ActiveRecord::Base
    def last!
      last || raise_record_not_found_exception!
    end

    # Find the second record.
    # If no order is defined it will order by primary key.
    #
    # ```
    # Person.second # returns the second object fetched by SELECT * FROM people
    # Person.offset(3).second # returns the second object from OFFSET 3 (which is OFFSET 4)
    # Person.where(user_name: user_name).second
    # ```
    #
    #: () -> ActiveRecord::Base?
    def second
      find_nth 1
    end

    # Same as #second but raises ActiveRecord::RecordNotFound if no record
    # is found.
    #
    #: () -> ActiveRecord::Base
    def second!
      second || raise_record_not_found_exception!
    end

    # Find the third record.
    # If no order is defined it will order by primary key.
    #
    # ```
    # Person.third # returns the third object fetched by SELECT * FROM people
    # Person.offset(3).third # returns the third object from OFFSET 3 (which is OFFSET 5)
    # Person.where(user_name: user_name).third
    # ```
    #
    #: () -> ActiveRecord::Base?
    def third
      find_nth 2
    end

    # Same as #third but raises ActiveRecord::RecordNotFound if no record
    # is found.
    #
    #: () -> ActiveRecord::Base
    def third!
      third || raise_record_not_found_exception!
    end

    # Find the fourth record.
    # If no order is defined it will order by primary key.
    #
    # ```
    # Person.fourth # returns the fourth object fetched by SELECT * FROM people
    # Person.offset(3).fourth # returns the fourth object from OFFSET 3 (which is OFFSET 6)
    # Person.where(user_name: user_name).fourth
    # ```
    #
    #: () -> ActiveRecord::Base?
    def fourth
      find_nth 3
    end

    # Same as #fourth but raises ActiveRecord::RecordNotFound if no record
    # is found.
    #
    #: () -> ActiveRecord::Base
    def fourth!
      fourth || raise_record_not_found_exception!
    end

    # Find the fifth record.
    # If no order is defined it will order by primary key.
    #
    # ```
    # Person.fifth # returns the fifth object fetched by SELECT * FROM people
    # Person.offset(3).fifth # returns the fifth object from OFFSET 3 (which is OFFSET 7)
    # Person.where(user_name: user_name).fifth
    # ```
    #
    #: () -> ActiveRecord::Base?
    def fifth
      find_nth 4
    end

    # Same as #fifth but raises ActiveRecord::RecordNotFound if no record
    # is found.
    #
    #: () -> ActiveRecord::Base
    def fifth!
      fifth || raise_record_not_found_exception!
    end

    # Find the forty-second record. Also known as accessing "the reddit".
    # If no order is defined it will order by primary key.
    #
    # ```
    # Person.forty_two # returns the forty-second object fetched by SELECT * FROM people
    # Person.offset(3).forty_two # returns the forty-second object from OFFSET 3 (which is OFFSET 44)
    # Person.where(user_name: user_name).forty_two
    # ```
    #
    #: () -> ActiveRecord::Base?
    def forty_two
      find_nth 41
    end

    # Same as #forty_two but raises ActiveRecord::RecordNotFound if no record
    # is found.
    #
    #: () -> ActiveRecord::Base
    def forty_two!
      forty_two || raise_record_not_found_exception!
    end

    # Find the third-to-last record.
    # If no order is defined it will order by primary key.
    #
    # ```
    # Person.third_to_last # returns the third-to-last object fetched by SELECT * FROM people
    # Person.offset(3).third_to_last # returns the third-to-last object from OFFSET 3
    # Person.where(user_name: user_name).third_to_last
    # ```
    #
    #: () -> ActiveRecord::Base?
    def third_to_last
      find_nth_from_last 3
    end

    # Same as #third_to_last but raises ActiveRecord::RecordNotFound if no record
    # is found.
    #
    #: () -> ActiveRecord::Base
    def third_to_last!
      third_to_last || raise_record_not_found_exception!
    end

    # Find the second-to-last record.
    # If no order is defined it will order by primary key.
    #
    # ```
    # Person.second_to_last # returns the second-to-last object fetched by SELECT * FROM people
    # Person.offset(3).second_to_last # returns the second-to-last object from OFFSET 3
    # Person.where(user_name: user_name).second_to_last
    # ```
    #
    #: () -> ActiveRecord::Base?
    def second_to_last
      find_nth_from_last 2
    end

    # Same as #second_to_last but raises ActiveRecord::RecordNotFound if no record
    # is found.
    #
    #: () -> ActiveRecord::Base
    def second_to_last!
      second_to_last || raise_record_not_found_exception!
    end

    # Returns true if a record exists in the table that matches the `id` or
    # conditions given, or false otherwise. The argument can take six forms:
    #
    # * Integer - Finds the record with this primary key.
    # * String - Finds the record with a primary key corresponding to this
    #   string (such as `'5'`).
    # * Array - Finds the record that matches these `where`-style conditions
    #   (such as `['name LIKE ?', "%#{query}%"]`).
    # * Hash - Finds the record that matches these `where`-style conditions
    #   (such as `{name: 'David'}`).
    # * `false` - Returns always `false`.
    # * No args - Returns `false` if the relation is empty, `true` otherwise.
    #
    # For more information about specifying conditions as a hash or array,
    # see the Conditions section in the introduction to ActiveRecord::Base.
    #
    # Note: You can't pass in a condition as a string (like <tt>name =
    # 'Jamie'</tt>), since it would be sanitized and then queried against
    # the primary key column, like `id = 'name = \'Jamie\''`.
    #
    # ```
    # Person.exists?(5)
    # Person.exists?('5')
    # Person.exists?('name LIKE ?', "%#{query}%")
    # Person.exists?(['name LIKE ?', "%#{query}%"])
    # Person.exists?(id: [1, 4, 8])
    # Person.exists?(name: 'David')
    # Person.exists?(false)
    # Person.exists?
    # Person.where(name: 'Spartacus', rating: 4).exists?
    # ```
    def exists?(conditions = :none)
      return false if @none

      if Base === conditions
        raise ArgumentError, <<-MSG.squish
          You are passing an instance of ActiveRecord::Base to `exists?`.
          Please pass the id of the object by calling `.id`.
        MSG
      end

      return false if !conditions || limit_value == 0

      if distinct_on_values.any?
        return distinct_on_subquery.exists?(conditions)
      end

      if eager_loading?
        # The joins can return several rows for a record, but the offset skips records.
        records = spawn.reselect!(*primary_key).distinct! if offset_value && group_values.empty? && limits_records?
        relation = construct_relation_for_exists(records || self, conditions)

        # Otherwise the offset skips joined rows, as a has_one can match several too.
        own = relation.without_eager_load if records || !offset_value
        relation = own || relation.apply_join_dependency(eager_loading: false)
      else
        relation = construct_relation_for_exists(self, conditions)
      end
      return false if relation.where_clause.contradiction?

      skip_query_cache_if_necessary do
        with_connection do |c|
          c.select_rows(relation.arel, "#{model.name} Exists?").size == 1
        end
      end
    end

    # Returns `true` if the relation contains the given record or `false` otherwise.
    #
    # No query is performed if the relation is loaded; the given record is
    # compared to the records in memory. If the relation is unloaded, an
    # efficient existence query is performed, as in #exists?.
    #
    #: (top) -> bool
    def include?(record)
      # The existing implementation relies on receiving an Active Record instance as the input parameter named record.
      # Any non-Active Record object passed to this implementation is guaranteed to return `false`.
      return false unless record.is_a?(model)

      if loaded? || offset_value || limit_value || having_clause.any?
        records.include?(record)
      else
        exists?(record.class.primary_key_definition.where_hash(record.id))
      end
    end

    alias :member? :include?

    # This method is called whenever no records are found with either a single
    # id or multiple ids and raises an ActiveRecord::RecordNotFound exception.
    #
    # The error message is different depending on whether a single id or
    # multiple ids are provided. If multiple ids are provided, then the number
    # of results obtained should be provided in the `result_size` argument and
    # the expected number of results should be provided in the `expected_size`
    # argument.
    def raise_record_not_found_exception!(ids = nil, result_size = nil, expected_size = nil, key = primary_key, not_found_ids = nil) # :nodoc:
      conditions = " [#{arel.where_sql(model)}]" unless where_clause.empty?

      name = model.name

      if ids.nil?
        error = +"Couldn't find #{name}"
        error << " with#{conditions}" if conditions
        raise RecordNotFound.new(error, name, key)
      elsif Array.wrap(ids).size == 1
        id = Array.wrap(ids)[0]
        error = "Couldn't find #{name} with '#{key}'=#{id.inspect}#{conditions}"
        raise RecordNotFound.new(error, name, key, ids)
      else
        error = +"Couldn't find all #{name.pluralize} with '#{key}': "
        error << "(#{ids.map(&:inspect).join(", ")})#{conditions} (found #{result_size} results, but was looking for #{expected_size})."
        error << " Couldn't find #{name.pluralize(not_found_ids.size)} with #{key.to_s.pluralize(not_found_ids.size)} #{not_found_ids.map(&:inspect).join(', ')}." if not_found_ids
        raise RecordNotFound.new(error, name, key, ids)
      end
    end

    protected
      def distinct_relation_for_primary_key # :nodoc:
        limited_ids = skip_query_cache_if_necessary do
          model.with_connection do |conn|
            order_source = order_columns_source

            limited =
              if own = without_removable_joins(order_source == :function ? :own : order_source)
                own.select_values = Array(primary_key)
                own
              elsif order_source == :function
                distinct_by_group
              elsif order_source == :joined && conn.supports_window_functions?
                distinct_by_row_number
              else
                primary_key_columns = Array(primary_key).map do |column|
                  conn.visitor.compile(table[column])
                end

                orders = effective_order_values.map { |order| inline_order_binds(conn, order) }
                values = conn.columns_for_distinct(primary_key_columns, orders)

                relation = reselect(values).distinct!
                relation.order_values = orders
                relation
              end

            conn.select_rows(limited.arel, "SQL").map do |results|
              results.last(Array(primary_key).length) # ignores order values for MySQL and PostgreSQL
            end
          end
        end

        relation = except(:limit, :offset)

        if limited_ids.empty?
          relation.none!
        else
          grouped_ids = limited_ids.group_by { |*prefix, _| prefix }.map { |prefix, ids| [*prefix, ids.map(&:last)] }
          relation._where!(Array(primary_key) => grouped_ids)
        end
      end

      def apply_join_dependency(eager_loading: group_values.empty?) # :nodoc:
        join_dependency = construct_join_dependency(
          eager_load_values | includes_values, Arel::Nodes::OuterJoin
        )
        relation = except(:includes, :eager_load, :preload).joins!(join_dependency)

        if eager_loading && limit_needs_distinct_records?(join_dependency)
          if limited_to_one_record_by_primary_key?
            relation.limit!(nil)
          else
            relation = relation.distinct_relation_for_primary_key
          end
        end

        if block_given?
          yield relation, join_dependency
        else
          relation
        end
      end

    private
      def construct_relation_for_exists(relation, conditions)
        conditions = sanitize_forbidden_attributes(conditions)

        if relation.distinct_value && relation.offset_value
          relation = relation.except(:order, :fallback_order).limit!(1)
        else
          relation = relation.except(:select, :distinct, :order, :fallback_order)._select!(ONE_AS_ONE_LITERAL).limit!(1)
        end

        case conditions
        when Array, Hash
          relation._where!(conditions) unless conditions.empty?
        else
          relation._where!(primary_key => conditions) unless conditions == :none
        end

        relation
      end

      # The order is in the SELECT too, where PostgreSQL has to find the same
      # expression. A bind parameter would get another number in each of them.
      def inline_order_binds(conn, order)
        case order
        when String, Arel::Attributes::Attribute
          order
        when Arel::Nodes::Ordering
          order.class.new(inline_order_binds(conn, order.expr))
        else
          Arel.sql(conn.unprepared_statement { conn.to_sql(order) })
        end
      end

      # Merge the joined rows of each record before the order calls a function, as
      # DISTINCT does not merge rows that got different values from RANDOM().
      def distinct_by_group
        order_columns = effective_order_values.flat_map do |order|
          order = order.expr while order.is_a?(Arel::Nodes::Ordering)
          next order if order.is_a?(Arel::Attributes::Attribute)

          order = model.with_connection { |c| c.visitor.compile(order) } unless order.is_a?(String)
          # Each term is a column or a function here, with an optional direction.
          order.split(",").map { |term| term[/\A\s*([^\s(]+)(?:\s|\z)/, 1] }
        end

        except(:distinct).reselect!(*primary_key).group!(*primary_key, *order_columns.compact)
      end

      # Number the joined rows in the order of the relation and put each record
      # at the position of its first row, so that the limit counts records.
      def distinct_by_row_number
        group_by_row_number(except(:distinct).reselect!(*primary_key), Array(primary_key))
      end

      # `DISTINCT` can't be ordered by a column it doesn't select: PostgreSQL and
      # MySQL reject it, and SQLite takes the value of any of the merged rows.
      def distinct_values_by_row_number
        return if group_values.any? || lock_value || select_values.empty? || select_values.any?(Proc)

        selected = arel_columns(select_values, references: false)
        columns = selected.map { |column| column.is_a?(Arel::Nodes::As) ? column.left : column }
        return unless columns.all?(Arel::Attributes::Attribute)

        orders = effective_order_values.map do |order|
          order = order.expr while order.is_a?(Arel::Nodes::Ordering)
          order
        end
        return if orders.none? { |order| order.is_a?(Arel::Attributes::Attribute) && !columns.include?(order) }
        return unless model.with_connection(&:supports_window_functions?)

        joined_rows = Arel::Table.new(name: "joined_rows")
        names = columns.each_index.map { |i| joined_rows["__column_#{i}"] }
        rows = except(:distinct).reselect!(*columns.zip(names).map { |column, name| column.as(name.name) })

        relation = group_by_row_number(rows, names)
        relation.select_values = names.zip(selected).map do |name, column|
          name.as(column.is_a?(Arel::Nodes::As) ? column.right : model.adapter_class.quote_column_name(column.name))
        end
        relation
      end

      # Puts the rows with the same values at the position of the first of them.
      def group_by_row_number(relation, names)
        global_hints, local_hints = model.adapter_class.partition_optimizer_hints(optimizer_hints_values)

        relation = relation.except(:limit, :offset, :optimizer_hints).optimizer_hints!(*local_hints)
        ast = relation.arel.ast

        window = Arel::Nodes::Window.new
        window.orders = ast.orders
        ast.orders = []
        ast.cores.first.projections << window.row_number("__row_number")

        # Not named after the table, as an alias can't be qualified with a schema.
        joined_rows = Arel::Nodes::TableAlias.new(Arel::Nodes::Grouping.new(ast), "joined_rows")

        Relation.create(model, table: joined_rows)._select!(*names).group!(*names)
          .order!(joined_rows["__row_number"].minimum).limit!(limit_value).offset!(offset_value)
          .optimizer_hints!(*global_hints)
      end

      # An `IN` subquery loads nothing from the joined tables, so unless it refers
      # to them, it can do without them, and have the limit itself.
      def subquery_without_joins
        return unless own_columns?(select_values)

        # Without a limit, the order doesn't change which records there are.
        relation = has_limit_or_offset? ? self : except(:order, :fallback_order)
        relation.without_eager_load
      end

      # With a value for the primary key, all the joined rows are of one record.
      def limited_to_one_record_by_primary_key?
        return false if offset_value || !limit_value.is_a?(Integer) || limit_value < 1

        values = where_clause.to_h(table.name, equality_only: true)
        primary_key && Array(primary_key).none? { |column| values[column].nil? }
      end

      def limit_needs_distinct_records?(join_dependency)
        # DISTINCT ON keeps one joined row per group, so the limit already counts records.
        has_limit_or_offset? && distinct_on_values.empty? && !(
          using_limitable_reflections?(join_dependency.reflections) && using_limitable_joins?
        )
      end

      # With DISTINCT, a limit or an offset counts distinct values, unless it has
      # to count the records of a joined collection.
      def limits_distinct_values?
        distinct_value && has_limit_or_offset? && !limits_records?
      end

      def limits_records?
        apply_join_dependency(eager_loading: false) { |_, join_dependency| limit_needs_distinct_records?(join_dependency) }
      end

      def using_limitable_reflections?(reflections)
        reflections.none?(&:collection?)
      end

      # Whether the joins of the relation itself keep it to one row per record,
      # so that a limit can be applied to the query the eager load joins into.
      def using_limitable_joins?
        joins = classify_join_values(joins_values)
        left_outer_joins = classify_join_values(left_outer_joins_values)

        # A CTE is joined on the model's foreign key, so it can match many rows.
        # It is not an association either, so it has no reflection to look at.
        return false unless joins.cte_names.empty? && left_outer_joins.cte_names.empty?

        using_limitable_reflections?(
          construct_join_dependency(
            joins.association_names + left_outer_joins.association_names, nil
          ).reflections
        )
      end

      def find_with_ids(*ids)
        raise UnknownPrimaryKey.new(model) if primary_key.nil?

        first_item = ids.first
        return [] if first_item.is_a?(Array) && first_item.empty?

        expects_array = model.primary_key_definition.expects_multiple_ids?(first_item)

        ids = first_item if expects_array

        ids = ids.compact.uniq

        model_name = model.name

        case ids.size
        when 0
          error_message = "Couldn't find #{model_name} without an ID"
          raise RecordNotFound.new(error_message, model_name, primary_key)
        when 1
          result = find_one(ids.first)
          expects_array ? [ result ] : result
        else
          find_some(ids)
        end
      end

      def find_one(id)
        if ActiveRecord::Base === id
          raise ArgumentError, <<-MSG.squish
            You are passing an instance of ActiveRecord::Base to `find`.
            Please pass the id of the object by calling `.id`.
          MSG
        end

        relation = where(model.primary_key_definition.where_hash(id))

        record = relation.take

        raise_record_not_found_exception!(id, 0, 1) unless record

        record
      end

      def find_some(ids)
        return find_some_ordered(ids) unless effective_order_values.present?

        expected_size =
          if limit_value && ids.size > limit_value
            limit_value
          else
            ids.size
          end

        # 11 ids with limit 3, offset 9 should give 2 results.
        if offset_value
          if ids.size <= offset_value
            return []
          elsif ids.size - offset_value < expected_size
            expected_size = ids.size - offset_value
          end
        end

        relation = where(primary_key => ids)
        relation = relation.select(model.primary_key_definition.arel_columns(table)) unless select_values.empty?
        result = relation.to_a

        if result.size == expected_size
          result
        else
          raise_record_not_found_exception!(ids, result.size, expected_size)
        end
      end

      def find_some_ordered(ids)
        ids = ids.slice(offset_value || 0, limit_value || ids.size) || []
        return [] if ids.empty?

        relation = except(:limit, :offset)
        relation = relation.where(primary_key => ids)
        relation = relation.select(model.primary_key_definition.arel_columns(table)) unless select_values.empty?
        result = relation.records

        if result.size == ids.size
          result.in_order_of(:id, ids.map { |id| cast_primary_key(id) })
        else
          raise_record_not_found_exception!(ids, result.size, ids.size)
        end
      end

      def cast_primary_key(id)
        model.primary_key_definition.cast(id, model)
      end

      def find_take
        if loaded?
          records.first
        else
          @take ||= limit(1).records.first
        end
      end

      def find_take_with_limit(limit)
        if loaded?
          records.take(limit)
        else
          limit(limit).to_a
        end
      end

      def find_nth(index)
        @offsets ||= {}
        @offsets[index] ||= find_nth_with_limit(index, 1).first
      end

      def find_nth_with_limit(index, limit)
        if loaded?
          records[index, limit] || []
        else
          relation = ordered_relation

          if relation.limit_value
            limit = [relation.limit_value - index, limit].min
          end

          if limit > 0
            relation = relation.offset((relation.offset_value || 0) + index) unless index.zero?
            relation.limit(limit).to_a
          else
            []
          end
        end
      end

      def find_nth_from_last(index)
        if loaded?
          records[-index]
        else
          relation = ordered_relation

          if relation.order_values.empty? || relation.has_limit_or_offset? || relation.distinct_on_values.any?
            relation.records[-index]
          else
            relation.reverse_order.offset(index - 1).first
          end
        end
      end

      def find_last(limit)
        limit ? records.last(limit) : records.last
      end

      def ordered_relation
        if order_values.empty?
          if fallback_order_values.present?
            return order(fallback_order_values)
          end

          order_columns = _order_columns
          if !order_columns.empty?
            # Ordering by other columns inside DISTINCT ON would change the rows it keeps.
            relation = distinct_on_values.any? ? distinct_on_rows : self
            orders = order_columns.map { |column| predicate_builder.predicate_attribute(table[column]).asc }
            return relation.spawn._order!(orders)
          end

          raise MissingRequiredOrderError, <<~MSG.squish
            Relation has no order values, and #{model} has no order columns to use as a default.
            Set at least one of `implicit_order_column`, `query_constraints` or `primary_key` on
            the model when no `order `is specified on the relation.
          MSG
        else
          self
        end
      end

      def _order_columns
        columns = Array(model.implicit_order_column)

        return columns.compact if columns.length.positive? && columns.last.nil?

        columns += Array(model.query_constraints_list || model.primary_key)

        columns.uniq.compact
      end
  end
end
