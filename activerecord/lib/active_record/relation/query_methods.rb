# frozen_string_literal: true

require "active_record/relation/from_clause"
require "active_record/relation/query_attribute"
require "active_record/relation/where_clause"
require "active_support/core_ext/array/wrap"

module ActiveRecord
  module QueryMethods
    include ActiveModel::ForbiddenAttributesProtection

    # `WhereChain` objects act as placeholder for queries in which `where` does not have any parameter.
    # In this case, `where` can be chained to return a new relation.
    class WhereChain
      def initialize(scope) # :nodoc:
        @scope = scope
      end

      # Returns a new relation expressing WHERE + NOT condition according to
      # the conditions in the arguments.
      #
      # #not accepts conditions as a string, array, or hash. See QueryMethods#where for
      # more details on each format.
      #
      # ```
      # User.where.not("name = 'Jon'")
      # # SELECT * FROM users WHERE NOT (name = 'Jon')
      #
      # User.where.not(["name = ?", "Jon"])
      # # SELECT * FROM users WHERE NOT (name = 'Jon')
      #
      # User.where.not(name: "Jon")
      # # SELECT * FROM users WHERE name != 'Jon'
      #
      # User.where.not(name: nil)
      # # SELECT * FROM users WHERE name IS NOT NULL
      #
      # User.where.not(name: %w(Ko1 Nobu))
      # # SELECT * FROM users WHERE name NOT IN ('Ko1', 'Nobu')
      #
      # User.where.not(name: "Jon", role: "admin")
      # # SELECT * FROM users WHERE NOT (name = 'Jon' AND role = 'admin')
      # ```
      #
      # If there is a non-nil condition on a nullable column in the hash condition, the records that have
      # nil values on the nullable column won't be returned.
      #
      # ```
      # User.create!(nullable_country: nil)
      # User.where.not(nullable_country: "UK")
      # # SELECT * FROM users WHERE NOT (nullable_country = 'UK')
      # # => []
      # ```
      def not(opts, *rest)
        where_clause = @scope.send(:build_where_clause, opts, rest)

        @scope.where_clause += where_clause.invert

        @scope
      end

      # Returns a new relation with joins and where clause to identify
      # associated relations.
      #
      # For example, posts that are associated to a related author:
      #
      # ```
      # Post.where.associated(:author)
      # # SELECT "posts".* FROM "posts"
      # # INNER JOIN "authors" ON "authors"."id" = "posts"."author_id"
      # # WHERE "authors"."id" IS NOT NULL
      # ```
      #
      # Additionally, multiple relations can be combined. This will return posts
      # associated to both an author and any comments:
      #
      # ```
      # Post.where.associated(:author, :comments)
      # # SELECT "posts".* FROM "posts"
      # # INNER JOIN "authors" ON "authors"."id" = "posts"."author_id"
      # # INNER JOIN "comments" ON "comments"."post_id" = "posts"."id"
      # # WHERE "authors"."id" IS NOT NULL AND "comments"."id" IS NOT NULL
      # ```
      #
      # You can define join type in the scope and `associated` will not use `JOIN` by default.
      #
      # ```
      # Post.left_joins(:author).where.associated(:author)
      # # SELECT "posts".* FROM "posts"
      # # LEFT OUTER JOIN "authors" ON "authors"."id" = "posts"."author_id"
      # # WHERE "authors"."id" IS NOT NULL
      #
      # Post.left_joins(:comments).where.associated(:author)
      # # SELECT "posts".* FROM "posts"
      # # INNER JOIN "authors" ON "authors"."id" = "posts"."author_id"
      # # LEFT OUTER JOIN "comments" ON "comments"."post_id" = "posts"."id"
      # # WHERE "authors"."id" IS NOT NULL
      # ```
      #
      # With `config.active_record.where_association_uses_subquery` enabled, the
      # association is matched with a semi join instead, so that the result set
      # isn't multiplied by the number of associated records:
      #
      # ```
      # Post.where.associated(:comments)
      # # SELECT "posts".* FROM "posts"
      # # WHERE EXISTS (SELECT 1 FROM "comments" WHERE "comments"."post_id" = "posts"."id")
      # ```
      #
      # The associated table is then not joined. Conditions on it go in a block
      # instead, which narrows the subquery. A block matches the association
      # with the subquery whether the config is enabled or not, since a
      # condition it holds cannot be expressed as a join:
      #
      # ```
      # Post.where.associated(:comments) { where(approved: true) }
      # # SELECT "posts".* FROM "posts"
      # # WHERE EXISTS (
      # #   SELECT 1 FROM "comments"
      # #   WHERE "comments"."post_id" = "posts"."id" AND "comments"."approved" = TRUE
      # # )
      # ```
      #
      # The block is evaluated on a relation of the associated model, so a scope
      # of its own can be called in it.
      def associated(*associations, &block)
        check_association_block(associations, &block)

        associations.each do |association|
          reflection = scope_association_reflection(association)

          if block || ActiveRecord.where_association_uses_subquery
            @scope.where!(semi_join(reflection, &block))
            next
          end

          unless @scope.joins_values.include?(reflection.name) || @scope.left_outer_joins_values.include?(reflection.name)
            @scope.joins!(association)
          end

          association_conditions = reflection.association_primary_key_definition.index_with(nil)
          self.not(association_where_key(reflection, association) => association_conditions)
        end

        @scope
      end

      # Returns a new relation with left outer joins and where clause to identify
      # missing relations.
      #
      # For example, posts that are missing a related author:
      #
      # ```
      # Post.where.missing(:author)
      # # SELECT "posts".* FROM "posts"
      # # LEFT OUTER JOIN "authors" ON "authors"."id" = "posts"."author_id"
      # # WHERE "authors"."id" IS NULL
      # ```
      #
      # Additionally, multiple relations can be combined. This will return posts
      # that are missing both an author and any comments:
      #
      # ```
      # Post.where.missing(:author, :comments)
      # # SELECT "posts".* FROM "posts"
      # # LEFT OUTER JOIN "authors" ON "authors"."id" = "posts"."author_id"
      # # LEFT OUTER JOIN "comments" ON "comments"."post_id" = "posts"."id"
      # # WHERE "authors"."id" IS NULL AND "comments"."id" IS NULL
      # ```
      #
      # With `config.active_record.where_association_uses_subquery` enabled, the
      # association is matched with an anti join instead, which asks whether the
      # record has an associated record rather than whether a given row of the
      # join has one:
      #
      # ```
      # Post.where.missing(:comments)
      # # SELECT "posts".* FROM "posts"
      # # WHERE NOT (EXISTS (SELECT 1 FROM "comments" WHERE "comments"."post_id" = "posts"."id"))
      # ```
      #
      # The associated table is then not joined. Conditions on it go in a block
      # instead, which narrows the subquery, so that a record matches when it
      # has no associated record the block matches. A block matches the
      # association with the subquery whether the config is enabled or not:
      #
      # ```
      # Post.where.missing(:comments) { where(approved: true) }
      # # SELECT "posts".* FROM "posts"
      # # WHERE NOT (EXISTS (
      # #   SELECT 1 FROM "comments"
      # #   WHERE "comments"."post_id" = "posts"."id" AND "comments"."approved" = TRUE
      # # ))
      # ```
      def missing(*associations, &block)
        check_association_block(associations, &block)

        associations.each do |association|
          reflection = scope_association_reflection(association)

          if block || ActiveRecord.where_association_uses_subquery
            @scope._where!(anti_join(reflection, &block))
            next
          end

          @scope.left_outer_joins!(association)
          association_conditions = reflection.association_primary_key_definition.index_with(nil)
          @scope._where!(association_where_key(reflection, association) => association_conditions)
        end

        @scope
      end

      private
        # Matches the association with a correlated `EXISTS` subquery:
        #
        #   EXISTS (SELECT 1 FROM "comments" WHERE "comments"."post_id" = "posts"."id")
        def semi_join(reflection, &block)
          association_subquery(reflection, &block).exists
        end

        # Matches the association with a correlated `NOT EXISTS` subquery:
        #
        #   NOT (EXISTS (SELECT 1 FROM "comments" WHERE "comments"."post_id" = "posts"."id"))
        def anti_join(reflection, &block)
          semi_join(reflection, &block).not
        end

        def association_subquery(reflection, &block)
          # Unscoped so that a default scope joining another table doesn't put
          # its own join first.
          relation = @scope.model.unscoped.joins(reflection.name)

          if block
            scope = Relation.create(reflection.klass)
            relation = relation.merge(scope.instance_exec(&block) || scope)
          end

          arel = relation.arel
          join_sources = arel.join_sources
          join = join_sources.shift

          subquery = Arel::SelectManager.new(join.left)
          subquery.project(Arel::Nodes::SqlLiteral.new("1", retryable: true, preparable: true))
          subquery.join_sources.concat(join_sources)
          subquery.where(join.right.expr)
          arel.constraints.each { |constraint| subquery.where(constraint) }

          subquery
        end

        # The block narrows the subquery the association is matched with, so it
        # applies to one association, not to each of several.
        def check_association_block(associations, &block)
          return if !block || associations.one?

          raise ArgumentError, "`where.associated` and `where.missing` take a block for a single association, got #{associations.size}."
        end

        def scope_association_reflection(association)
          model = @scope.model
          reflection = model._reflect_on_association(association)
          unless reflection
            raise ArgumentError.new("An association named `:#{association}` does not exist on the model `#{model.name}`.")
          end
          reflection
        end

        # The key is also the name the join asks to be aliased to, so it decides
        # which table the condition reads.
        #
        # An association with a custom `:class_name` is joined under its own
        # name, which conditions on the association refer to.
        #
        # Otherwise the association's table name is preferred, because it leaves
        # the join unaliased and a scope merged from the associated model resolves
        # against it. It only fails to name the join when something else already
        # holds that table, and the association name aliases the join apart.
        def association_where_key(reflection, association)
          if association.to_s != @scope.table.name && (reflection.options[:class_name] || association_table_taken?(reflection))
            association
          else
            reflection.table_name
          end
        end

        def association_table_taken?(reflection)
          return true if reflection.table_name == @scope.table.name

          (@scope.joins_values | @scope.left_outer_joins_values).any? do |name|
            next false unless name.is_a?(Symbol) && name != reflection.name
            other = @scope.model._reflect_on_association(name)
            other && other.table_name == reflection.table_name
          end
        end
    end

    # The joins of a relation, grouped by how they are built into the query.
    #
    # `named_joins` are association names, built into one join dependency rooted
    # at the model. `stashed_joins` are join dependencies that are built already,
    # joined in that order after it. `leading_joins` and `join_nodes` are Arel
    # nodes, joined before and after both.
    JoinBuckets = Data.define(:leading_joins, :named_joins, :stashed_joins, :join_nodes, :join_type) # :nodoc:

    # The values passed to QueryMethods#joins and QueryMethods#left_outer_joins,
    # sorted by what they are.
    JoinValues = Data.define(:association_names, :join_dependencies, :cte_names, :nodes) # :nodoc:

    FROZEN_EMPTY_ARRAY = [].freeze
    FROZEN_EMPTY_HASH = {}.freeze

    Relation::VALUE_METHODS.each do |name|
      method_name, default =
        case name
        when *Relation::MULTI_VALUE_METHODS
          ["#{name}_values", "FROZEN_EMPTY_ARRAY"]
        when *Relation::SINGLE_VALUE_METHODS
          ["#{name}_value", name == :create_with ? "FROZEN_EMPTY_HASH" : "nil"]
        when *Relation::CLAUSE_METHODS
          ["#{name}_clause", name == :from ? "Relation::FromClause.empty" : "Relation::WhereClause.empty"]
        end

      class_eval <<-CODE, __FILE__, __LINE__ + 1
        def #{method_name}                     # def includes_values
          @values.fetch(:#{name}, #{default})  #   @values.fetch(:includes, FROZEN_EMPTY_ARRAY)
        end                                    # end

        def #{method_name}=(value)             # def includes_values=(value)
          assert_modifiable!                   #   assert_modifiable!
          @values[:#{name}] = value            #   @values[:includes] = value
        end                                    # end
      CODE
    end

    alias extensions extending_values

    # Specify associations `args` to be eager loaded to prevent N + 1 queries.
    # A separate query is performed for each association, unless a join is
    # required by conditions.
    #
    # For example:
    #
    # ```
    # users = User.includes(:address).limit(5)
    # users.each do |user|
    #   user.address.city
    # end
    #
    # # SELECT "users".* FROM "users" LIMIT 5
    # # SELECT "addresses".* FROM "addresses" WHERE "addresses"."id" IN (1,2,3,4,5)
    # ```
    #
    # Instead of loading the 5 addresses with 5 separate queries, all addresses
    # are loaded with a single query.
    #
    # Loading the associations in a separate query will often result in a
    # performance improvement over a simple join, as a join can result in many
    # rows that contain redundant data and it performs poorly at scale.
    #
    # You can also specify multiple associations. Each association will result
    # in an additional query:
    #
    # ```
    # User.includes(:address, :friends).to_a
    # # SELECT "users".* FROM "users"
    # # SELECT "addresses".* FROM "addresses" WHERE "addresses"."id" IN (1,2,3,4,5)
    # # SELECT "friends".* FROM "friends" WHERE "friends"."user_id" IN (1,2,3,4,5)
    # ```
    #
    # Loading nested associations is possible using a Hash:
    #
    # ```
    # User.includes(:address, friends: [:address, :followers])
    # ```
    #
    # ### Conditions
    #
    # If you want to add string conditions to your included models, you'll have
    # to explicitly reference them. For example:
    #
    # ```
    # User.includes(:posts).where('posts.name = ?', 'example').to_a
    # ```
    #
    # Will throw an error, but this will work:
    #
    # ```
    # User.includes(:posts).where('posts.name = ?', 'example').references(:posts).to_a
    # # SELECT "users"."id" AS t0_r0, ... FROM "users"
    # #   LEFT OUTER JOIN "posts" ON "posts"."user_id" = "users"."id"
    # #   WHERE "posts"."name" = ?  [["name", "example"]]
    # ```
    #
    # As the `LEFT OUTER JOIN` already contains the posts, the second query for
    # the posts is no longer performed.
    #
    # Note that #includes works with association names while #references needs
    # the actual table name.
    #
    # If you pass the conditions via a Hash, you don't need to call #references
    # explicitly, as #where references the tables for you. For example, this
    # will work correctly:
    #
    # ```
    # User.includes(:posts).where(posts: { name: 'example' })
    # ```
    #
    # NOTE: Conditions affect both sides of an association. For example, the
    # above code will return only users that have a post named "example",
    # *and will only include posts named "example"*, even when a
    # matching user has other additional posts.
    def includes(*args)
      check_if_method_has_arguments!(__callee__, args)
      spawn._includes!(args)
    end

    def includes!(*args) = _includes!(args) # :nodoc:

    def _includes!(args) # :nodoc:
      assert_no_join_alias!(:includes, args)
      self.includes_values |= args
      self
    end

    def all # :nodoc:
      spawn
    end

    # Specify associations `args` to be eager loaded using a `LEFT OUTER JOIN`.
    # Performs a single query joining all specified associations. For example:
    #
    # ```
    # users = User.eager_load(:address).limit(5)
    # users.each do |user|
    #   user.address.city
    # end
    #
    # # SELECT "users"."id" AS t0_r0, "users"."name" AS t0_r1, ... FROM "users"
    # #   LEFT OUTER JOIN "addresses" ON "addresses"."id" = "users"."address_id"
    # #   LIMIT 5
    # ```
    #
    # Instead of loading the 5 addresses with 5 separate queries, all addresses
    # are loaded with a single joined query.
    #
    # Loading multiple and nested associations is possible using Hashes and Arrays,
    # similar to #includes:
    #
    # ```
    # User.eager_load(:address, friends: [:address, :followers])
    # # SELECT "users"."id" AS t0_r0, "users"."name" AS t0_r1, ... FROM "users"
    # #   LEFT OUTER JOIN "addresses" ON "addresses"."id" = "users"."address_id"
    # #   LEFT OUTER JOIN "friends" ON "friends"."user_id" = "users"."id"
    # #   ...
    # ```
    #
    # NOTE: Loading the associations in a join can result in many rows that
    # contain redundant data and it performs poorly at scale.
    def eager_load(*args)
      check_if_method_has_arguments!(__callee__, args)
      spawn._eager_load!(args)
    end

    def eager_load!(*args) = _eager_load!(args) # :nodoc:

    def _eager_load!(args) # :nodoc:
      assert_no_join_alias!(:eager_load, args)
      self.eager_load_values |= args
      self
    end

    # Specify associations `args` to be eager loaded using separate queries.
    # A separate query is performed for each association.
    #
    # ```
    # users = User.preload(:address).limit(5)
    # users.each do |user|
    #   user.address.city
    # end
    #
    # # SELECT "users".* FROM "users" LIMIT 5
    # # SELECT "addresses".* FROM "addresses" WHERE "addresses"."id" IN (1,2,3,4,5)
    # ```
    #
    # Instead of loading the 5 addresses with 5 separate queries, all addresses
    # are loaded with a separate query.
    #
    # Loading multiple and nested associations is possible using Hashes and Arrays,
    # similar to #includes:
    #
    # ```
    # User.preload(:address, friends: [:address, :followers])
    # # SELECT "users".* FROM "users"
    # # SELECT "addresses".* FROM "addresses" WHERE "addresses"."id" IN (1,2,3,4,5)
    # # SELECT "friends".* FROM "friends" WHERE "friends"."user_id" IN (1,2,3,4,5)
    # # SELECT ...
    # ```
    def preload(*args)
      check_if_method_has_arguments!(__callee__, args)
      spawn._preload!(args)
    end

    def preload!(*args) = _preload!(args) # :nodoc:

    def _preload!(args) # :nodoc:
      assert_no_join_alias!(:preload, args)
      self.preload_values |= args
      self
    end

    # Extracts a named `association` from the relation. The named association is first preloaded,
    # then the individual association records are collected from the relation. Like so:
    #
    # ```
    # account.memberships.extract_associated(:user)
    # # => Returns collection of User records
    # ```
    #
    # This is short-hand for:
    #
    # ```
    # account.memberships.preload(:user).collect(&:user)
    # ```
    def extract_associated(association)
      preload(association).collect(&association)
    end

    # Use to indicate that the given `table_names` are referenced by an SQL string,
    # and should therefore be +JOIN+ed in any query rather than loaded separately.
    # This method only works in conjunction with #includes.
    # See #includes for more details.
    #
    # ```
    # User.includes(:posts).where("posts.name = 'foo'")
    # # Doesn't JOIN the posts table, resulting in an error.
    #
    # User.includes(:posts).where("posts.name = 'foo'").references(:posts)
    # # Query now knows the string references posts, so adds a JOIN
    # ```
    def references(*table_names)
      check_if_method_has_arguments!(__callee__, table_names)
      spawn._references!(table_names)
    end

    def references!(*table_names) = _references!(table_names) # :nodoc:

    def _references!(table_names) # :nodoc:
      self.references_values |= table_names unless table_names.empty?
      self
    end

    # Works in two unique ways.
    #
    # First: takes a block so it can be used just like `Array#select`.
    #
    # ```
    # Model.all.select { |m| m.field == value }
    # ```
    #
    # This will build an array of objects from the database for the scope,
    # converting them into an array and iterating through them using
    # `Array#select`.
    #
    # Second: Modifies the SELECT statement for the query so that only certain
    # fields are retrieved:
    #
    # ```
    # Model.select(:field)
    # # => [#<Model id: nil, field: "value">]
    # ```
    #
    # Although in the above example it looks as though this method returns an
    # array, it actually returns a relation object and can have other query
    # methods appended to it, such as the other methods in ActiveRecord::QueryMethods.
    #
    # The argument to the method can also be an array of fields.
    #
    # ```
    # Model.select(:field, :other_field, :and_one_more)
    # # => [#<Model id: nil, field: "value", other_field: "value", and_one_more: "value">]
    # ```
    #
    # The argument also can be a hash of fields and aliases.
    #
    # ```
    # Model.select(models: { field: :alias, other_field: :other_alias })
    # # => [#<Model id: nil, alias: "value", other_alias: "value">]
    #
    # Model.select(models: [:field, :other_field])
    # # => [#<Model id: nil, field: "value", other_field: "value">]
    # ```
    #
    # You can also use one or more strings, which will be used unchanged as SELECT fields.
    #
    # ```
    # Model.select('field AS field_one', 'other_field AS field_two')
    # # => [#<Model id: nil, field_one: "value", field_two: "value">]
    # ```
    #
    # If an alias was specified, it will be accessible from the resulting objects:
    #
    # ```
    # Model.select('field AS field_one').first.field_one
    # # => "value"
    # ```
    #
    # Accessing attributes of an object that do not have fields retrieved by a select
    # except `id` will throw ActiveModel::MissingAttributeError:
    #
    # ```
    # Model.select(:field).first.other_field
    # # => ActiveModel::MissingAttributeError: missing attribute 'other_field' for Model
    # ```
    def select(*fields)
      if block_given?
        if fields.any?
          raise ArgumentError, "`select' with block doesn't take arguments."
        end

        return super()
      end

      check_if_method_has_arguments!(__callee__, fields, "Call `select' with at least one field.")

      spawn._select!(*fields)
    end

    def _select!(*fields) # :nodoc:
      self.select_values |= process_select_args(fields)
      self
    end

    # Add a Common Table Expression (CTE) that you can then reference within another SELECT statement.
    #
    # Note: CTE's are only supported in MySQL for versions 8.0 and above. You will not be able to
    # use CTE's with MySQL 5.7.
    #
    # ```
    # Post.with(posts_with_tags: Post.where("tags_count > ?", 0))
    # # => ActiveRecord::Relation
    # # WITH posts_with_tags AS (
    # #   SELECT * FROM posts WHERE (tags_count > 0)
    # # )
    # # SELECT * FROM posts
    # ```
    #
    # You can also pass an array of sub-queries to be joined in a +UNION ALL+.
    #
    # ```
    # Post.with(posts_with_tags_or_comments: [Post.where("tags_count > ?", 0), Post.where("comments_count > ?", 0)])
    # # => ActiveRecord::Relation
    # # WITH posts_with_tags_or_comments AS (
    # #  (SELECT * FROM posts WHERE (tags_count > 0))
    # #  UNION ALL
    # #  (SELECT * FROM posts WHERE (comments_count > 0))
    # # )
    # # SELECT * FROM posts
    # ```
    #
    # Once you define Common Table Expression you can use custom `FROM` value or `JOIN` to reference it.
    #
    # ```
    # Post.with(posts_with_tags: Post.where("tags_count > ?", 0)).from("posts_with_tags AS posts")
    # # => ActiveRecord::Relation
    # # WITH posts_with_tags AS (
    # #  SELECT * FROM posts WHERE (tags_count > 0)
    # # )
    # # SELECT * FROM posts_with_tags AS posts
    #
    # Post.with(posts_with_tags: Post.where("tags_count > ?", 0)).joins("JOIN posts_with_tags ON posts_with_tags.id = posts.id")
    # # => ActiveRecord::Relation
    # # WITH posts_with_tags AS (
    # #   SELECT * FROM posts WHERE (tags_count > 0)
    # # )
    # # SELECT * FROM posts JOIN posts_with_tags ON posts_with_tags.id = posts.id
    # ```
    #
    # It is recommended to pass a query as ActiveRecord::Relation. If that is not possible
    # and you have verified it is safe for the database, you can pass it as SQL literal
    # using `Arel`.
    #
    # ```
    # Post.with(popular_posts: Arel.sql("... complex sql to calculate posts popularity ..."))
    # ```
    #
    # Great caution should be taken to avoid SQL injection vulnerabilities. This method should not
    # be used with unsafe values that include unsanitized input.
    #
    # To add multiple CTEs just pass multiple key-value pairs
    #
    # ```
    # Post.with(
    #   posts_with_comments: Post.where("comments_count > ?", 0),
    #   posts_with_tags: Post.where("tags_count > ?", 0)
    # )
    # ```
    #
    # or chain multiple `.with` calls
    #
    # ```
    # Post
    #   .with(posts_with_comments: Post.where("comments_count > ?", 0))
    #   .with(posts_with_tags: Post.where("tags_count > ?", 0))
    # ```
    def with(*args)
      raise ArgumentError, "ActiveRecord::Relation#with does not accept a block" if block_given?
      check_if_method_has_arguments!(__callee__, args)
      spawn._with!(process_with_args(args))
    end

    # Like #with, but modifies relation in place.
    def with!(*args) = _with!(process_with_args(args)) # :nodoc:

    def _with!(args) # :nodoc:
      self.with_values |= args
      self
    end

    # Add a recursive Common Table Expression (CTE) that you can then reference within another SELECT statement.
    #
    # ```
    # Post.with_recursive(post_and_replies: [Post.where(id: 42), Post.joins('JOIN post_and_replies ON posts.in_reply_to_id = post_and_replies.id')])
    # # => ActiveRecord::Relation
    # # WITH RECURSIVE post_and_replies AS (
    # #   (SELECT * FROM posts WHERE id = 42)
    # #   UNION ALL
    # #   (SELECT * FROM posts JOIN post_and_replies ON posts.in_reply_to_id = post_and_replies.id)
    # # )
    # # SELECT * FROM posts
    # ```
    #
    # See #with for more information.
    def with_recursive(*args)
      check_if_method_has_arguments!(__callee__, args)
      spawn._with_recursive!(process_with_args(args))
    end

    # Like #with_recursive but modifies the relation in place.
    def with_recursive!(*args) = _with_recursive!(process_with_args(args)) # :nodoc:

    def _with_recursive!(args) # :nodoc:
      self.with_values |= args
      self.with_recursive_value = true
      self
    end

    # Allows you to change a previously set select statement.
    #
    # ```
    # Post.select(:title, :body)
    # # SELECT `posts`.`title`, `posts`.`body` FROM `posts`
    #
    # Post.select(:title, :body).reselect(:created_at)
    # # SELECT `posts`.`created_at` FROM `posts`
    # ```
    #
    # This is short-hand for `unscope(:select).select(fields)`.
    # Note that we're unscoping the entire select statement.
    def reselect(*args)
      check_if_method_has_arguments!(__callee__, args)
      spawn._reselect!(args)
    end

    # Same as #reselect but operates on relation in-place instead of copying.
    def reselect!(*args) = _reselect!(args) # :nodoc:

    def _reselect!(args) # :nodoc:
      self.select_values = process_select_args(args)
      self
    end

    # Allows to specify a group attribute:
    #
    # ```
    # User.group(:name)
    # # SELECT "users".* FROM "users" GROUP BY name
    # ```
    #
    # Returns an array with distinct records based on the `group` attribute:
    #
    # ```
    # User.select([:id, :name])
    # # => [#<User id: 1, name: "Oscar">, #<User id: 2, name: "Oscar">, #<User id: 3, name: "Foo">]
    #
    # User.group(:name)
    # # => [#<User id: 3, name: "Foo", ...>, #<User id: 2, name: "Oscar", ...>]
    #
    # User.group('name AS grouped_name, age')
    # # => [#<User id: 3, name: "Foo", age: 21, ...>, #<User id: 2, name: "Oscar", age: 21, ...>, #<User id: 5, name: "Foo", age: 23, ...>]
    # ```
    #
    # Passing in an array of attributes to group by is also supported.
    #
    # ```
    # User.select([:id, :first_name]).group(:id, :first_name).first(3)
    # # => [#<User id: 1, first_name: "Bill">, #<User id: 2, first_name: "Earl">, #<User id: 3, first_name: "Beto">]
    # ```
    def group(*args)
      check_if_method_has_arguments!(__callee__, args)
      spawn._group!(args)
    end

    def group!(*args) = _group!(args) # :nodoc:

    def _group!(args) # :nodoc:
      self.group_values |= args
      self
    end

    # Allows you to change a previously set group statement.
    #
    # ```
    # Post.group(:title, :body)
    # # SELECT `posts`.* FROM `posts` GROUP BY `posts`.`title`, `posts`.`body`
    #
    # Post.group(:title, :body).regroup(:title)
    # # SELECT `posts`.* FROM `posts` GROUP BY `posts`.`title`
    # ```
    #
    # This is short-hand for `unscope(:group).group(fields)`.
    # Note that we're unscoping the entire group statement.
    def regroup(*args)
      check_if_method_has_arguments!(__callee__, args)
      spawn._regroup!(args)
    end

    # Same as #regroup but operates on relation in-place instead of copying.
    def regroup!(*args) = _regroup!(args) # :nodoc:

    def _regroup!(args) # :nodoc:
      args.uniq!
      self.group_values = args
      self
    end

    # Applies an `ORDER BY` clause to a query.
    #
    # #order accepts arguments in one of several formats.
    #
    # ### symbols
    #
    # The symbol represents the name of the column you want to order the results by.
    #
    # ```
    # User.order(:name)
    # # SELECT "users".* FROM "users" ORDER BY "users"."name" ASC
    # ```
    #
    # By default, the order is ascending. If you want descending order, you can
    # map the column name symbol to `:desc`.
    #
    # ```
    # User.order(email: :desc)
    # # SELECT "users".* FROM "users" ORDER BY "users"."email" DESC
    # ```
    #
    # Multiple columns can be passed this way, and they will be applied in the order specified.
    #
    # ```
    # User.order(:name, email: :desc)
    # # SELECT "users".* FROM "users" ORDER BY "users"."name" ASC, "users"."email" DESC
    # ```
    #
    # ### strings
    #
    # Strings are passed directly to the database, allowing you to specify
    # simple SQL expressions.
    #
    # This could be a source of SQL injection, so only strings composed of plain
    # column names and simple `function(column_name)` expressions
    # with optional `ASC`/`DESC` modifiers are allowed.
    #
    # ```
    # User.order('name')
    # # SELECT "users".* FROM "users" ORDER BY name
    #
    # User.order('name DESC')
    # # SELECT "users".* FROM "users" ORDER BY name DESC
    #
    # User.order('name DESC, email')
    # # SELECT "users".* FROM "users" ORDER BY name DESC, email
    # ```
    #
    # ### Arel
    #
    # If you need to pass in complicated expressions that you have verified
    # are safe for the database, you can use Arel.
    #
    # ```
    # User.order(Arel.sql('end_date - start_date'))
    # # SELECT "users".* FROM "users" ORDER BY end_date - start_date
    # ```
    #
    # Custom query syntax, like JSON columns for PostgreSQL, is supported in this way.
    #
    # ```
    # User.order(Arel.sql("payload->>'kind'"))
    # # SELECT "users".* FROM "users" ORDER BY payload->>'kind'
    # ```
    def order(*args)
      check_if_method_has_arguments!(__callee__, args) do
        sanitize_order_arguments(args)
      end
      spawn._order!(preprocess_order_args(args))
    end

    # Same as #order but operates on relation in-place instead of copying.
    def order!(*args) = _order!(preprocess_order_args(args)) # :nodoc:

    def _order!(args) # :nodoc:
      _references!(column_references(args))
      self.order_values |= args
      self
    end

    # Applies an `ORDER BY` clause based on a given `column`,
    # ordered and filtered by a specific set of `values`.
    #
    # ```
    # User.in_order_of(:id, [1, 5, 3])
    # # SELECT "users".* FROM "users"
    # #   WHERE "users"."id" IN (1, 5, 3)
    # #   ORDER BY CASE
    # #     WHEN "users"."id" = 1 THEN 1
    # #     WHEN "users"."id" = 5 THEN 2
    # #     WHEN "users"."id" = 3 THEN 3
    # #   END ASC
    # ```
    #
    # To group values together, an array can be passed as a value.
    #
    # ```
    # User.in_order_of(:id, [[1, 5], 3])
    # # SELECT "users".* FROM "users"
    # #   WHERE "users"."id" IN (1, 5, 3)
    # #   ORDER BY CASE
    # #     WHEN "users"."id" IN (1, 5) THEN 1
    # #     WHEN "users"."id" = 3 THEN 2
    # #   END ASC
    # ```
    #
    # `column` can point to an enum column; the actual query generated may be different depending
    # on the database adapter and the column definition.
    #
    # ```
    # class Conversation < ActiveRecord::Base
    #   enum :status, [ :active, :archived ]
    # end
    #
    # Conversation.in_order_of(:status, [:archived, :active])
    # # SELECT "conversations".* FROM "conversations"
    # #   WHERE "conversations"."status" IN (1, 0)
    # #   ORDER BY CASE
    # #     WHEN "conversations"."status" = 1 THEN 1
    # #     WHEN "conversations"."status" = 0 THEN 2
    # #   END ASC
    # ```
    #
    # `values` can also include `nil`.
    #
    # ```
    # Conversation.in_order_of(:status, [nil, :archived, :active])
    # # SELECT "conversations".* FROM "conversations"
    # #   WHERE ("conversations"."status" IN (1, 0) OR "conversations"."status" IS NULL)
    # #   ORDER BY CASE
    # #     WHEN "conversations"."status" IS NULL THEN 1
    # #     WHEN "conversations"."status" = 1 THEN 2
    # #     WHEN "conversations"."status" = 0 THEN 3
    # #   END ASC
    # ```
    #
    # `filter` can be set to `false` to include all results instead of only the ones specified in `values`.
    #
    # ```
    # Conversation.in_order_of(:status, [:archived, :active], filter: false)
    # # SELECT "conversations".* FROM "conversations"
    # #   ORDER BY CASE
    # #     WHEN "conversations"."status" = 1 THEN 1
    # #     WHEN "conversations"."status" = 0 THEN 2
    # #     ELSE 3
    # #   END ASC
    # ```
    def in_order_of(column, values, filter: true)
      model.disallow_raw_sql!([column], permit: model.adapter_class.column_name_with_order_matcher)
      if values.empty?
        return filter ? spawn.none! : spawn
      end

      spawn._in_order_of!(column, values, filter)
    end

    def _in_order_of!(column, values, filter) # :nodoc:
      if column.is_a?(Arel::Nodes::SqlLiteral)
        arel_column = column
      else
        arel_column = order_column(column.to_s)

        type_caster =
          if arel_column.is_a?(Arel::Nodes::SqlLiteral)
            model.type_caster.type_for_attribute(column)
          else
            arel_column.type_caster
          end

        values = cast_values_for_in_order_of(values, type_caster)

        if arel_column.is_a?(PredicateBuilder::ComparisonAttribute)
          values = comparison_values_for_in_order_of(values, arel_column)
        end
        if values.empty?
          return filter ? none! : self
        end
      end

      _references!(column_references([arel_column]))
      _order!([model.adapter_class.build_order_for_value_position(arel_column, values, filter: filter)])

      if filter
        values = values.flatten(1)

        where_clause =
          if values.include?(nil)
            arel_column.in(values.compact).or(arel_column.eq(nil))
          else
            arel_column.in(values)
          end

        _where!(where_clause)
      end

      self
    end

    # Replaces any existing order defined on the relation with the specified order.
    #
    # ```
    # User.order(email: :desc).reorder(id: :asc) # generated SQL has 'ORDER BY users.id ASC'
    # ```
    #
    # Subsequent calls to order on the same relation will be appended. For example:
    #
    # ```
    # User.order(email: :desc).reorder(id: :asc).order(name: :asc)
    # ```
    #
    # generates a query with `ORDER BY users.id ASC, users.name ASC`.
    def reorder(*args)
      check_if_method_has_arguments!(__callee__, args) do
        sanitize_order_arguments(args)
      end
      spawn._reorder!(preprocess_order_args(args))
    end

    # Same as #reorder but operates on relation in-place instead of copying.
    def reorder!(*args) = _reorder!(preprocess_order_args(args)) # :nodoc:

    def _reorder!(args) # :nodoc:
      _references!(column_references(args))
      args.uniq!
      self.reordering_value = true
      self.order_values = args
      self.fallback_order_values = []
      self
    end

    # Defines a fallback order used when no explicit order is specified.
    #
    # ```
    # User.fallback_order(email: :desc) # generated SQL has 'ORDER BY users.email DESC'
    # ```
    #
    # Calls to order take precedence over the fallback order. For example:
    #
    # ```
    # User.fallback_order(email: :desc).order(id: :asc).order(name: :asc)
    # ```
    #
    # generates a query with 'ORDER BY users.id ASC, users.name ASC'.
    def fallback_order(*args)
      check_if_method_has_arguments!(__callee__, args) do
        sanitize_order_arguments(args)
      end
      spawn._fallback_order!(preprocess_order_args(args))
    end

    # Same as #fallback_order but operates on relation in-place instead of copying.
    def fallback_order!(*args) = _fallback_order!(preprocess_order_args(args)) # :nodoc:

    def _fallback_order!(args) # :nodoc:
      _references!(column_references(args))
      args.uniq!
      self.fallback_order_values = args
      self
    end

    # The explicit order values, or the fallback values if there are none.
    def effective_order_values # :nodoc:
      orders = order_values
      orders = orders.compact_blank unless orders.empty?
      if orders.empty? && !fallback_order_values.empty?
        orders = fallback_order_values.compact_blank
      end
      orders
    end

    VALID_UNSCOPING_VALUES = Set.new([:where, :select, :group, :order, :fallback_order, :lock,
                                     :limit, :offset, :joins, :left_outer_joins, :annotate,
                                     :includes, :eager_load, :preload, :from, :readonly,
                                     :having, :optimizer_hints, :with, :distinct_on]).freeze

    # Removes an unwanted relation that is already defined on a chain of relations.
    # This is useful when passing around chains of relations and would like to
    # modify the relations without reconstructing the entire chain.
    #
    # ```
    # User.order(email: :desc).unscope(:order) == User.all
    # ```
    #
    # The method arguments are symbols which correspond to the names of the methods
    # which should be unscoped. The valid arguments are given in VALID_UNSCOPING_VALUES.
    # The method can also be called with multiple arguments. For example:
    #
    # ```
    # User.order(email: :desc).select(:id).where(name: "John")
    #     .unscope(:order, :select, :where) == User.all
    # ```
    #
    # One can additionally pass a hash as an argument to unscope specific `:where` values.
    # This is done by passing a hash with a single key-value pair. The key should be
    # `:where` and the value should be the where value to unscope. For example:
    #
    # ```
    # User.where(name: "John", active: true).unscope(where: :name)
    #     == User.where(active: true)
    # ```
    #
    # To unscope conditions on another table, qualify the column with the table name.
    #
    # ```
    # User.joins(:posts).where(posts: { published: true }).unscope(where: { posts: :published })
    #     == User.joins(:posts)
    #
    # User.joins(:posts).where(posts: { published: true }).unscope(where: "posts.published")
    #     == User.joins(:posts)
    # ```
    #
    # This method is similar to #except, but unlike #except,
    # it persists across merges:
    #
    # ```
    # User.order(:email).merge(User.except(:order))
    #     == User.order(:email)
    #
    # User.order(:email).merge(User.unscope(:order))
    #     == User.all
    # ```
    #
    # This means it can be used in association definitions:
    #
    # ```
    # has_many :comments, -> { unscope(where: :trashed) }
    # ```
    #
    def unscope(*args)
      check_if_method_has_arguments!(__callee__, args)
      spawn._unscope!(args)
    end

    def unscope!(*args) = _unscope!(args) # :nodoc:

    def _unscope!(args) # :nodoc:
      self.unscope_values |= args

      args.each do |scope|
        case scope
        when Symbol
          scope = :left_outer_joins if scope == :left_joins
          if !VALID_UNSCOPING_VALUES.include?(scope)
            raise ArgumentError, "Called unscope() with invalid unscoping argument ':#{scope}'. Valid arguments are :#{VALID_UNSCOPING_VALUES.to_a.join(", :")}."
          end
          assert_modifiable!
          @values.delete(scope)
          @values.delete(:with_recursive) if scope == :with
        when Hash
          scope.each do |key, target_value|
            if key != :where
              raise ArgumentError, "Hash arguments in .unscope(*args) must have :where as the key."
            end

            target_values = resolve_arel_attributes(Array.wrap(target_value))
            except_clause = where_clause.except(*target_values)
            warn_unscope_of_other_tables(target_values, except_clause)
            self.where_clause = except_clause
          end
        else
          raise ArgumentError, "Unrecognized scoping: #{args.inspect}. Use .unscope(where: :attribute_name) or .unscope(:order), for example."
        end
      end

      self
    end

    def table_name_qualified_unscope_values
      self.unscope_values.map do |scope|
        case scope
        when Hash
          scope.transform_values do |target_value|
            if target_value.is_a?(Array)
              target_value.map { |value| qualify_attribute_with_table_name(value) }
            else
              qualify_attribute_with_table_name(target_value)
            end
          end
        else
          scope
        end
      end
    end

    # Performs JOINs on `args`. The given symbol(s) should match the name of
    # the association(s).
    #
    # ```
    # User.joins(:posts)
    # # SELECT "users".*
    # # FROM "users"
    # # INNER JOIN "posts" ON "posts"."user_id" = "users"."id"
    # ```
    #
    # Multiple joins:
    #
    # ```
    # User.joins(:posts, :account)
    # # SELECT "users".*
    # # FROM "users"
    # # INNER JOIN "posts" ON "posts"."user_id" = "users"."id"
    # # INNER JOIN "accounts" ON "accounts"."id" = "users"."account_id"
    # ```
    #
    # Nested joins:
    #
    # ```
    # User.joins(posts: [:comments])
    # # SELECT "users".*
    # # FROM "users"
    # # INNER JOIN "posts" ON "posts"."user_id" = "users"."id"
    # # INNER JOIN "comments" ON "comments"."post_id" = "posts"."id"
    # ```
    #
    # You can use strings in order to customize your joins:
    #
    # ```
    # User.joins("LEFT JOIN bookmarks ON bookmarks.bookmarkable_type = 'Post' AND bookmarks.user_id = users.id")
    # # SELECT "users".* FROM "users" LEFT JOIN bookmarks ON bookmarks.bookmarkable_type = 'Post' AND bookmarks.user_id = users.id
    # ```
    #
    # ### Table aliases
    #
    # A table that is joined more than once is given an alias, which depends
    # on the other joins of the query. To choose the alias instead, give it
    # with the `_as` key in the hash of the association:
    #
    # ```
    # User.joins(manager: { _as: :boss }).where(boss: { status: :active })
    # # SELECT "users".*
    # # FROM "users"
    # # INNER JOIN "users" AS "boss" ON "boss"."id" = "users"."manager_id"
    # # WHERE "boss"."status" = 1
    # ```
    #
    # Conditions on the alias are conditions on the attributes of the
    # associated model, so the `status` enum above is cast to its value.
    #
    # The alias is used as it is given, whatever else is joined, which makes
    # it possible to join the same association more than once:
    #
    # ```
    # Post.joins({ tags: { _as: :t1 } }, { tags: { _as: :t2 } })
    #     .where(t1: { name: "ruby" }, t2: { name: "rails" })
    # # SELECT "posts".*
    # # FROM "posts"
    # # INNER JOIN "taggings" AS "t1_join" ON "t1_join"."post_id" = "posts"."id"
    # # INNER JOIN "tags" AS "t1" ON "t1"."id" = "t1_join"."tag_id"
    # # INNER JOIN "taggings" AS "t2_join" ON "t2_join"."post_id" = "posts"."id"
    # # INNER JOIN "tags" AS "t2" ON "t2"."id" = "t2_join"."tag_id"
    # # WHERE "t1"."name" = 'ruby' AND "t2"."name" = 'rails'
    # ```
    #
    # The tables a `:through` association goes through are named after the
    # alias, as above, and conditions on those names are conditions on the
    # attributes of their models too. When the association goes through more
    # than one table, they are numbered from the associated table back to the
    # model: `t1_join` is the table joined to `t1`, the one before it is
    # `t1_join_2`, and so on. These names follow the definition of the
    # association, and what is said of an alias below applies to them as well.
    #
    # Associations nested under an aliased one go in the same hash, and can be
    # given an alias too:
    #
    # ```
    # User.joins(manager: { _as: :boss, manager: { _as: :grand_boss } })
    # User.joins(manager: { _as: :boss, posts: :comments })
    # ```
    #
    # An alias is made of lowercase letters, digits and underscores. Since it
    # is never changed, an ArgumentError is raised when the query is built if
    # it is also the name of another table of the query, or a name that a
    # condition on the model refers to already: an association or a column.
    #
    # A join with an alias is only referred to by its alias:
    # `where(manager: { ... })` is not a condition on the join above. A
    # condition has to be added after the join it refers to, otherwise its
    # values cannot be cast, and an ArgumentError is raised when the query is
    # built:
    #
    # ```
    # User.where(boss: { status: :active }).joins(manager: { _as: :boss })
    # # => ArgumentError
    # ```
    #
    # NOTE: Conditions given as an SQL string in the scope of the association
    # refer to the table by its name, so they do not apply to the alias.
    #
    # `_as` is supported by #joins and #left_outer_joins. #includes, #preload
    # and #eager_load raise an ArgumentError when given one.
    def joins(*args)
      check_if_method_has_arguments!(__callee__, args)
      spawn._joins!(args)
    end

    def joins!(*args) = _joins!(args) # :nodoc:

    def _joins!(args) # :nodoc:
      self.joins_values |= args
      self
    end

    # Performs LEFT OUTER JOINs on `args`:
    #
    # ```
    # User.left_outer_joins(:posts)
    # # SELECT "users".* FROM "users" LEFT OUTER JOIN "posts" ON "posts"."user_id" = "users"."id"
    # ```
    #
    # As with #joins, the table of an association can be given an alias with
    # the `_as` key:
    #
    # ```
    # User.left_outer_joins(posts: { _as: :articles }).where(articles: { id: nil })
    # # SELECT "users".* FROM "users" LEFT OUTER JOIN "posts" AS "articles" ON "articles"."user_id" = "users"."id"
    # # WHERE "articles"."id" IS NULL
    # ```
    #
    def left_outer_joins(*args)
      check_if_method_has_arguments!(__callee__, args)
      spawn._left_outer_joins!(args)
    end
    alias :left_joins :left_outer_joins

    def left_outer_joins!(*args) = _left_outer_joins!(args) # :nodoc:

    def _left_outer_joins!(args) # :nodoc:
      self.left_outer_joins_values |= args
      self
    end

    # Returns a new relation, which is the result of filtering the current relation
    # according to the conditions in the arguments.
    #
    # #where accepts conditions in one of several formats. In the examples below, the resulting
    # SQL is given as an illustration; the actual query generated may be different depending
    # on the database adapter.
    #
    # ### \String
    #
    # A single string, without additional arguments, is passed to the query
    # constructor as an SQL fragment, and used in the where clause of the query.
    #
    # ```
    # Client.where("orders_count = '2'")
    # # SELECT * from clients where orders_count = '2';
    # ```
    #
    # Note that building your own string from user input may expose your application
    # to injection attacks if not done properly. As an alternative, it is recommended
    # to use one of the following methods.
    #
    # ### \Array
    #
    # If an array is passed, then the first element of the array is treated as a template, and
    # the remaining elements are inserted into the template to generate the condition.
    # Active Record takes care of building the query to avoid injection attacks, and will
    # convert from the ruby type to the database type where needed. Elements are inserted
    # into the string in the order in which they appear.
    #
    # ```
    # User.where(["name = ? and email = ?", "Joe", "joe@example.com"])
    # # SELECT * FROM users WHERE name = 'Joe' AND email = 'joe@example.com';
    # ```
    #
    # Alternatively, you can use named placeholders in the template, and pass a hash as the
    # second element of the array. The names in the template are replaced with the corresponding
    # values from the hash.
    #
    # ```
    # User.where(["name = :name and email = :email", { name: "Joe", email: "joe@example.com" }])
    # # SELECT * FROM users WHERE name = 'Joe' AND email = 'joe@example.com';
    # ```
    #
    # This can make for more readable code in complex queries.
    #
    # Lastly, you can use sprintf-style % escapes in the template. This works slightly differently
    # than the previous methods; you are responsible for ensuring that the values in the template
    # are properly quoted. The values are passed to the connector for quoting, but the caller
    # is responsible for ensuring they are enclosed in quotes in the resulting SQL. After quoting,
    # the values are inserted using the same escapes as the Ruby core method `Kernel::sprintf`.
    #
    # ```
    # User.where(["name = '%s' and email = '%s'", "Joe", "joe@example.com"])
    # # SELECT * FROM users WHERE name = 'Joe' AND email = 'joe@example.com';
    # ```
    #
    # If #where is called with multiple arguments, these are treated as if they were passed as
    # the elements of a single array.
    #
    # ```
    # User.where("name = :name and email = :email", { name: "Joe", email: "joe@example.com" })
    # # SELECT * FROM users WHERE name = 'Joe' AND email = 'joe@example.com';
    # ```
    #
    # When using strings to specify conditions, you can use any operator available from
    # the database. While this provides the most flexibility, you can also unintentionally introduce
    # dependencies on the underlying database. If your code is intended for general consumption,
    # test with multiple database backends.
    #
    # ### \Hash
    #
    # #where will also accept a hash condition, in which the keys are fields and the values
    # are values to be searched for.
    #
    # Fields can be symbols or strings. Values can be single values, arrays, or ranges.
    #
    # ```
    # User.where(name: "Joe", email: "joe@example.com")
    # # SELECT * FROM users WHERE name = 'Joe' AND email = 'joe@example.com'
    #
    # User.where(name: ["Alice", "Bob"])
    # # SELECT * FROM users WHERE name IN ('Alice', 'Bob')
    #
    # User.where(created_at: (Time.now.midnight - 1.day)..Time.now.midnight)
    # # SELECT * FROM users WHERE (created_at BETWEEN '2012-06-09 07:00:00.000000' AND '2012-06-10 07:00:00.000000')
    # ```
    #
    # In the case of a belongs_to relationship, an association key can be used
    # to specify the model if an ActiveRecord object is used as the value.
    #
    # ```
    # author = Author.find(1)
    #
    # # The following queries will be equivalent:
    # Post.where(author: author)
    # Post.where(author_id: author)
    # ```
    #
    # This also works with polymorphic belongs_to relationships:
    #
    # ```
    # treasure = Treasure.create(name: 'gold coins')
    # treasure.price_estimates << PriceEstimate.create(price: 125)
    #
    # # The following queries will be equivalent:
    # PriceEstimate.where(estimate_of: treasure)
    # PriceEstimate.where(estimate_of_type: 'Treasure', estimate_of_id: treasure)
    # ```
    #
    # Hash conditions may also be specified in a tuple-like syntax. Hash keys may be
    # an array of columns with an array of tuples as values.
    #
    # ```
    # Article.where([:author_id, :id] => [[15, 1], [15, 2]])
    # # SELECT * FROM articles WHERE author_id = 15 AND id = 1 OR author_id = 15 AND id = 2
    # ```
    #
    # ### Joins
    #
    # If the relation is the result of a join, you may create a condition which uses any of the
    # tables in the join. For string and array conditions, use the table name in the condition.
    #
    # ```
    # User.joins(:posts).where("posts.created_at < ?", Time.now)
    # ```
    #
    # For hash conditions, you can either use the table name in the key, or use a sub-hash.
    #
    # ```
    # User.joins(:posts).where("posts.published" => true)
    # User.joins(:posts).where(posts: { published: true })
    # ```
    #
    # ### No Argument
    #
    # If no argument is passed, #where returns a new instance of WhereChain, that
    # can be chained with WhereChain#not, WhereChain#missing, or WhereChain#associated.
    #
    # Chaining with WhereChain#not:
    #
    # ```
    # User.where.not(name: "Jon")
    # # SELECT * FROM users WHERE name != 'Jon'
    # ```
    #
    # Chaining with WhereChain#associated:
    #
    # ```
    # Post.where.associated(:author)
    # # SELECT "posts".* FROM "posts"
    # # INNER JOIN "authors" ON "authors"."id" = "posts"."author_id"
    # # WHERE "authors"."id" IS NOT NULL
    # ```
    #
    # Chaining with WhereChain#missing:
    #
    # ```
    # Post.where.missing(:author)
    # # SELECT "posts".* FROM "posts"
    # # LEFT OUTER JOIN "authors" ON "authors"."id" = "posts"."author_id"
    # # WHERE "authors"."id" IS NULL
    # ```
    #
    # ### Blank Condition
    #
    # If the condition is any blank-ish object, then #where is a no-op and returns
    # the current relation.
    def where(*args)
      if args.empty?
        WhereChain.new(spawn)
      elsif args.length == 1 && args.first.blank?
        self
      else
        spawn._where!(args.shift, args)
      end
    end

    def where!(opts, *rest) = _where!(opts, rest) # :nodoc:

    def _where!(opts, rest = FROZEN_EMPTY_ARRAY) # :nodoc:
      self.where_clause += build_where_clause(opts, rest)
      self
    end

    # Allows you to change a previously set where condition for a given attribute, instead of appending to that condition.
    #
    # ```
    # Post.where(trashed: true).where(trashed: false)
    # # WHERE `trashed` = true AND `trashed` = false
    #
    # Post.where(trashed: true).rewhere(trashed: false)
    # # WHERE `trashed` = false
    #
    # Post.where(active: true).where(trashed: true).rewhere(trashed: false)
    # # WHERE `active` = true AND `trashed` = false
    # ```
    #
    # This is short-hand for `unscope(where: conditions.keys).where(conditions)`.
    # Note that unlike reorder, we're only unscoping the named conditions -- not the entire where statement.
    def rewhere(conditions)
      return unscope(:where) if conditions.nil?

      scope = spawn
      where_clause = scope.build_where_clause(conditions)

      scope.unscope!(where: where_clause.extract_attributes)
      scope.where_clause += where_clause
      scope
    end

    # Allows you to invert an entire where clause instead of manually applying conditions.
    #
    # ```
    # class User
    #   scope :active, -> { where(accepted: true, locked: false) }
    # end
    #
    # User.where(accepted: true)
    # # WHERE `accepted` = true
    #
    # User.where(accepted: true).invert_where
    # # WHERE `accepted` != true
    #
    # User.active
    # # WHERE `accepted` = true AND `locked` = false
    #
    # User.active.invert_where
    # # WHERE NOT (`accepted` = true AND `locked` = false)
    # ```
    #
    # Be careful because this inverts all conditions before `invert_where` call.
    #
    # ```
    # class User
    #   scope :active, -> { where(accepted: true, locked: false) }
    #   scope :inactive, -> { active.invert_where } # Do not attempt it
    # end
    #
    # # It also inverts `where(role: 'admin')` unexpectedly.
    # User.where(role: 'admin').inactive
    # # WHERE NOT (`role` = 'admin' AND `accepted` = true AND `locked` = false)
    # ```
    #
    #: () -> ActiveRecord::Relation
    def invert_where
      spawn.invert_where!
    end

    def invert_where! # :nodoc:
      self.where_clause = where_clause.invert
      self
    end

    # Checks whether the given relation is structurally compatible with this relation, to determine
    # if it's possible to use the #and and #or methods without raising an error. Structurally
    # compatible is defined as: they must be scoping the same model, and they must differ only by #where
    # (if no #group has been defined) or #having (if a #group is present).
    #
    # ```
    # Post.where(id: 1).structurally_compatible?(Post.where(author_id: 3))
    # # => true
    #
    # Post.joins(:comments).structurally_compatible?(Post.joins(:author))
    # # => false
    # ```
    #
    # Since #and and #or are focused on combining where-like clauses, a multi-value clause that
    # this relation sets and the other one leaves unset is not counted as a difference.
    #
    # ```
    # Post.joins(:comments).structurally_compatible?(Post.where(id: 1))
    # # => true
    # ```
    #
    #: (ActiveRecord::Relation) -> bool
    def structurally_compatible?(other)
      structurally_incompatible_values_for(other).empty?
    end

    # Returns a new relation, which is the logical intersection of this relation and the one passed
    # as an argument.
    #
    # The two relations must be structurally compatible: they must be scoping the same model, and
    # they must differ only by #where (if no #group has been defined) or #having (if a #group is
    # present).
    #
    # ```
    # Post.where(id: [1, 2]).and(Post.where(id: [2, 3]))
    # # SELECT `posts`.* FROM `posts` WHERE `posts`.`id` IN (1, 2) AND `posts`.`id` IN (2, 3)
    # ```
    #
    def and(other)
      if other.is_a?(Relation)
        spawn.and!(other)
      else
        raise ArgumentError, "You have passed #{other.class.name} object to #and. Pass an ActiveRecord::Relation object instead."
      end
    end

    def and!(other) # :nodoc:
      incompatible_values = structurally_incompatible_values_for(other)

      unless incompatible_values.empty?
        raise ArgumentError, "Relation passed to #and must be structurally compatible. Incompatible values: #{incompatible_values}"
      end

      self.where_clause |= other.where_clause
      self.having_clause |= other.having_clause
      self.references_values |= other.references_values

      self
    end

    # Returns a new relation, which is the logical union of this relation and the one passed as an
    # argument.
    #
    # The two relations must be structurally compatible: they must be scoping the same model, and
    # they must differ only by #where (if no #group has been defined) or #having (if a #group is
    # present).
    #
    # ```
    # Post.where(id: 1).or(Post.where(author_id: 3))
    # # SELECT `posts`.* FROM `posts` WHERE (`posts`.`id` = 1 OR `posts`.`author_id` = 3)
    # ```
    #
    def or(other)
      if other.is_a?(Relation)
        if @none
          other.spawn
        else
          spawn.or!(other)
        end
      else
        raise ArgumentError, "You have passed #{other.class.name} object to #or. Pass an ActiveRecord::Relation object instead."
      end
    end

    def or!(other) # :nodoc:
      incompatible_values = structurally_incompatible_values_for(other)

      unless incompatible_values.empty?
        raise ArgumentError, "Relation passed to #or must be structurally compatible. Incompatible values: #{incompatible_values}"
      end

      self.where_clause = where_clause.or(other.where_clause)
      self.having_clause = having_clause.or(other.having_clause)
      self.references_values |= other.references_values

      self
    end

    # Allows to specify a HAVING clause. Note that you can't use HAVING
    # without also specifying a GROUP clause.
    #
    # ```
    # Order.having('SUM(price) > 30').group(:user_id)
    # ```
    def having(opts, *rest)
      opts.blank? ? self : spawn._having!(opts, rest)
    end

    def having!(opts, *rest) = _having!(opts, rest) # :nodoc:

    def _having!(opts, rest = FROZEN_EMPTY_ARRAY) # :nodoc:
      self.having_clause += build_having_clause(opts, rest)
      self
    end

    # Specifies a limit for the number of records to retrieve.
    #
    # ```
    # User.limit(10) # generated SQL has 'LIMIT 10'
    #
    # User.limit(10).limit(20) # generated SQL has 'LIMIT 20'
    # ```
    def limit(value)
      spawn.limit!(value)
    end

    def limit!(value) # :nodoc:
      value = Integer(value) unless value.nil?
      self.limit_value = value
      self
    end

    # Specifies the number of rows to skip before returning rows.
    #
    # ```
    # User.offset(10) # generated SQL has "OFFSET 10"
    # ```
    #
    # Should be used with order.
    #
    # ```
    # User.offset(10).order(name: :asc)
    # ```
    def offset(value)
      spawn.offset!(value)
    end

    def offset!(value) # :nodoc:
      value = Integer(value) unless value.nil?
      self.offset_value = value
      self
    end

    # Specifies locking settings (default to `true`).
    #
    # ```
    # Account.lock.find(1) # SELECT ... FOR UPDATE
    # Account.lock("FOR UPDATE NOWAIT") # database-specific SQL clause
    # Account.lock(:no_key_update).find(1) # SELECT ... FOR NO KEY UPDATE
    # ```
    #
    # Passing a `Symbol` requests a named lock strength, resolved by the
    # database adapter when the SQL is generated:
    #
    # * `:update` - `FOR UPDATE`, the default row lock on PostgreSQL and MySQL.
    # * `:no_key_update` - `FOR NO KEY UPDATE`, exclusive against other writers,
    #   but does not block `FOR KEY SHARE`, so `INSERT`s into tables with a
    #   foreign key referencing the locked row are not blocked (PostgreSQL only).
    # * `:share` - `FOR SHARE` / `LOCK IN SHARE MODE`, a shared lock that blocks
    #   writers (PostgreSQL, MySQL).
    # * `:key_share` - `FOR KEY SHARE`, the weakest lock, which blocks only
    #   key-modifying writes and `DELETE` (PostgreSQL only).
    #
    # PostgreSQL and MySQL raise `ArgumentError` for an unsupported strength.
    # SQLite ignores all lock clauses, including unknown lock strengths.
    # For more information on locking, please see
    # ActiveRecord::Locking.
    def lock(locks = true)
      spawn.lock!(locks)
    end

    def lock!(locks = true) # :nodoc:
      case locks
      when String, Symbol, TrueClass, NilClass
        self.lock_value = locks || true
      else
        self.lock_value = false
      end

      self
    end

    # Returns a chainable relation with zero records.
    #
    # The returned relation implements the Null Object pattern. It is an
    # object with defined null behavior and always returns an empty array of
    # records without querying the database.
    #
    # Any subsequent condition chained to the returned relation will continue
    # generating an empty relation and will not fire any query to the database.
    #
    # Used in cases where a method or scope could return zero records but the
    # result needs to be chainable.
    #
    # For example:
    #
    # ```
    # @posts = current_user.visible_posts.where(name: params[:name])
    # # the visible_posts method is expected to return a chainable Relation
    #
    # def visible_posts
    #   case role
    #   when 'Country Manager'
    #     Post.where(country: country)
    #   when 'Reviewer'
    #     Post.published
    #   when 'Bad User'
    #     Post.none # It can't be chained if [] is returned.
    #   end
    # end
    # ```
    #
    #: () -> ActiveRecord::Relation
    def none
      spawn.none!
    end

    def none! # :nodoc:
      unless @none
        _where!("1=0")
        @none = true
      end
      self
    end

    def null_relation? # :nodoc:
      @none
    end

    # Mark a relation as readonly. Attempting to update a record will result in
    # an error.
    #
    # ```
    # users = User.readonly
    # users.first.save
    # # => ActiveRecord::ReadOnlyRecord: User is marked as readonly
    # ```
    #
    # To make a readonly relation writable, pass `false`.
    #
    # ```
    # users = users.readonly(false)
    # users.first.save
    # # => true
    # ```
    def readonly(value = true)
      spawn.readonly!(value)
    end

    def readonly!(value = true) # :nodoc:
      self.readonly_value = value
      self
    end

    # Sets the returned relation to strict_loading mode. This will raise an error
    # if the record tries to lazily load an association.
    #
    # ```
    # user = User.strict_loading.first
    # user.comments.to_a
    # # => ActiveRecord::StrictLoadingViolationError
    # ```
    def strict_loading(value = true)
      spawn.strict_loading!(value)
    end

    def strict_loading!(value = true) # :nodoc:
      self.strict_loading_value = value
      self
    end

    # Sets attributes to be used when creating new records from a
    # relation object.
    #
    # ```
    # users = User.where(name: 'Oscar')
    # users.new.name # => 'Oscar'
    #
    # users = users.create_with(name: 'DHH')
    # users.new.name # => 'DHH'
    # ```
    #
    # You can pass `nil` to #create_with to reset attributes:
    #
    # ```
    # users = users.create_with(nil)
    # users.new.name # => 'Oscar'
    # ```
    def create_with(value)
      spawn.create_with!(value)
    end

    def create_with!(value) # :nodoc:
      if value
        value = sanitize_forbidden_attributes(value)
        self.create_with_value = create_with_value.merge(value)
      else
        self.create_with_value = FROZEN_EMPTY_HASH
      end

      self
    end

    # Specifies the table from which the records will be fetched. For example:
    #
    # ```
    # Topic.select('title').from('posts')
    # # SELECT title FROM posts
    # ```
    #
    # Can accept other relation objects. For example:
    #
    # ```
    # Topic.select('title').from(Topic.approved)
    # # SELECT title FROM (SELECT * FROM topics WHERE approved = 't') subquery
    # ```
    #
    # Passing a second argument (string or symbol), creates the alias for the SQL from clause. Otherwise the alias "subquery" is used:
    #
    # ```
    # Topic.select('a.title').from(Topic.approved, :a)
    # # SELECT a.title FROM (SELECT * FROM topics WHERE approved = 't') a
    # ```
    #
    # It does not add multiple arguments to the SQL from clause. The last `from` chained is the one used:
    #
    # ```
    # Topic.select('title').from(Topic.approved).from(Topic.inactive)
    # # SELECT title FROM (SELECT topics.* FROM topics WHERE topics.active = 'f') subquery
    # ```
    #
    # For multiple arguments for the SQL from clause, you can pass a string with the exact elements in the SQL from list:
    #
    # ```
    # color = "red"
    # Color
    #   .from("colors c, JSONB_ARRAY_ELEMENTS(colored_things) AS colorvalues(colorvalue)")
    #   .where("colorvalue->>'color' = ?", color)
    #   .select("c.*").to_a
    # # SELECT c.*
    # # FROM colors c, JSONB_ARRAY_ELEMENTS(colored_things) AS colorvalues(colorvalue)
    # # WHERE (colorvalue->>'color' = 'red')
    # ```
    def from(value, subquery_name = nil)
      spawn.from!(value, subquery_name)
    end

    def from!(value, subquery_name = nil) # :nodoc:
      self.from_clause = Relation::FromClause.new(value, subquery_name)
      self
    end

    # Specifies whether the records should be unique or not. For example:
    #
    # ```
    # User.select(:name)
    # # Might return two records with the same name
    #
    # User.select(:name).distinct
    # # Returns 1 record per distinct name
    #
    # User.select(:name).distinct.distinct(false)
    # # You can also remove the uniqueness
    # ```
    def distinct(value = true)
      spawn.distinct!(value)
    end

    # Like #distinct, but modifies relation in place.
    def distinct!(value = true) # :nodoc:
      self.distinct_value = value
      self
    end

    # Keeps only the first record of each set of records with the same values
    # in the given columns, in the order of the relation.
    #
    #   Message.order(:user_id, created_at: :desc).distinct_on(:user_id)
    #   # Returns the latest message of each user
    #
    # The order must start with the same columns. PostgreSQL uses `DISTINCT ON`;
    # other databases use the `ROW_NUMBER()` window function instead.
    #
    # Finders, calculations, batches and #reverse_order work on the records
    # `distinct_on` keeps, while conditions chained with #where apply before it
    # picks them:
    #
    #   messages = Message.order(:user_id, created_at: :desc).distinct_on(:user_id)
    #   messages.find_by(read: false)  # The latest message of a user, if it is unread
    #   messages.where(read: false)    # The latest unread message of each user
    #
    # #reverse_order returns a relation over the records `distinct_on` keeps,
    # so methods chained after it, like #where, apply to those records:
    #
    #   messages.reverse_order.where(read: false) # The latest messages that are unread
    #
    # Finders and calculations query the records `distinct_on` keeps from a
    # subquery, so they can only use the columns it selects: not a column of a
    # joined table, nor one a custom select leaves out.
    #
    #   messages.joins(:user).maximum("users.created_at") # Raises
    #   messages.select(:id, :user_id).find_by(read: false) # Raises
    #
    # `distinct_on` can't be combined with #distinct or #lock.
    def distinct_on(*args)
      check_if_method_has_arguments!(:distinct_on, args)
      spawn.distinct_on!(*args)
    end

    # Like #distinct_on, but modifies relation in place.
    def distinct_on!(*args) # :nodoc:
      self.distinct_on_values |= args
      self
    end

    # Used to extend a scope with additional methods, either through
    # a module or through a block provided.
    #
    # The object returned is a relation, which can be further extended.
    #
    # ### Using a \Module
    #
    # ```
    # module Pagination
    #   def page(number)
    #     # pagination code goes here
    #   end
    # end
    #
    # scope = Model.all.extending(Pagination)
    # scope.page(params[:page])
    # ```
    #
    # You can also pass a list of modules:
    #
    # ```
    # scope = Model.all.extending(Pagination, SomethingElse)
    # ```
    #
    # ### Using a Block
    #
    # ```
    # scope = Model.all.extending do
    #   def page(number)
    #     # pagination code goes here
    #   end
    # end
    # scope.page(params[:page])
    # ```
    #
    # You can also use a block and a module list:
    #
    # ```
    # scope = Model.all.extending(Pagination) do
    #   def per_page(number)
    #     # pagination code goes here
    #   end
    # end
    # ```
    def extending(*modules, &block)
      if modules.any? || block
        spawn._extending!(modules, &block)
      else
        self
      end
    end

    def extending!(*modules, &block) = _extending!(modules, &block) # :nodoc:

    def _extending!(modules, &block) # :nodoc:
      return self if modules.empty? && !block

      modules << Module.new(&block) if block
      modules.flatten!

      self.extending_values |= modules
      extend(*extending_values) if extending_values.any?

      self
    end

    # Specify optimizer hints to be used in the SELECT statement.
    #
    # Example (for MySQL):
    #
    # ```
    # Topic.optimizer_hints("MAX_EXECUTION_TIME(50000)", "NO_INDEX_MERGE(topics)")
    # # SELECT /*+ MAX_EXECUTION_TIME(50000) NO_INDEX_MERGE(topics) */ `topics`.* FROM `topics`
    # ```
    #
    # Example (for PostgreSQL with pg_hint_plan):
    #
    # ```
    # Topic.optimizer_hints("SeqScan(topics)", "Parallel(topics 8)")
    # # SELECT /*+ SeqScan(topics) Parallel(topics 8) */ "topics".* FROM "topics"
    # ```
    def optimizer_hints(*args)
      check_if_method_has_arguments!(__callee__, args)
      spawn._optimizer_hints!(args)
    end

    def optimizer_hints!(*args) = _optimizer_hints!(args) # :nodoc:

    def _optimizer_hints!(args) # :nodoc:
      self.optimizer_hints_values |= args
      self
    end

    # A global hint is read in a top-level `SELECT` alone, which a subquery is
    # not: MySQL warns and leaves it be, so only the local ones go in one.
    def drop_global_optimizer_hints! # :nodoc:
      return self if optimizer_hints_values.empty?

      _global, local = model.adapter_class.partition_optimizer_hints(optimizer_hints_values)
      self.optimizer_hints_values = local
      self
    end

    # Reverse the existing order clause on the relation.
    #
    # ```
    # User.order(name: :asc).reverse_order # generated SQL has 'ORDER BY users.name DESC'
    # ```
    #
    #: () -> ActiveRecord::Relation
    def reverse_order
      if distinct_on_values.any?
        # Reversing the order inside DISTINCT ON would keep the last row of
        # each group, so reverse the order of the rows it keeps instead.
        distinct_on_rows.order!(reverse_sql_order(effective_order_values))
      else
        spawn.reverse_order!
      end
    end

    def reverse_order! # :nodoc:
      orders = order_values.compact_blank
      fallback_orders = fallback_order_values.compact_blank

      if orders.empty? && fallback_orders.any?
        self.fallback_order_values = reverse_sql_order(fallback_orders)
      else
        self.order_values = reverse_sql_order(orders)
      end
      self
    end

    def skip_query_cache!(value = true) # :nodoc:
      self.skip_query_cache_value = value
      self
    end

    def skip_preloading! # :nodoc:
      self.skip_preloading_value = true
      self
    end

    def skip_limits_per_record! # :nodoc:
      self.skip_limits_per_record_value = true
      self
    end

    # Adds an SQL comment to queries generated from this relation. For example:
    #
    # ```
    # User.annotate("selecting user names").select(:name)
    # # SELECT "users"."name" FROM "users" /* selecting user names */
    #
    # User.annotate("selecting", "user", "names").select(:name)
    # # SELECT "users"."name" FROM "users" /* selecting */ /* user */ /* names */
    # ```
    #
    # The SQL block comment delimiters, "/\*" and "\*/", will be added automatically.
    #
    # Some escaping is performed, however untrusted user input should not be used.
    def annotate(*args)
      check_if_method_has_arguments!(__callee__, args)
      spawn._annotate!(args)
    end

    # Like #annotate, but modifies relation in place.
    def annotate!(*args) = _annotate!(args) # :nodoc:

    def _annotate!(args) # :nodoc:
      self.annotate_values |= args
      self
    end

    def uniq!(name) # :nodoc:
      ActiveRecord.deprecator.warn(<<~MSG.squish)
        `ActiveRecord::Relation#uniq!` is deprecated and will be removed in
        Rails 8.3. It was added in Rails 6.1 as part of the migration path
        toward Rails 7.0's default deduplication of multi-value query
        methods, which is no longer necessary now that deduplication is
        applied automatically.
      MSG
      if values = @values[name]
        values.uniq! if values.is_a?(Array) && !values.empty?
      end
      self
    end

    # Excludes the specified record (or collection of records) from the resulting
    # relation. For example:
    #
    # ```
    # Post.excluding(post)
    # # SELECT "posts".* FROM "posts" WHERE "posts"."id" != 1
    #
    # Post.excluding(post_one, post_two)
    # # SELECT "posts".* FROM "posts" WHERE "posts"."id" NOT IN (1, 2)
    #
    # Post.excluding(Post.drafts)
    # # SELECT "posts".* FROM "posts" WHERE "posts"."id" NOT IN (3, 4, 5)
    # ```
    #
    # This can also be called on associations. As with the above example, either
    # a single record of collection thereof may be specified:
    #
    # ```
    # post = Post.find(1)
    # comment = Comment.find(2)
    # post.comments.excluding(comment)
    # # SELECT "comments".* FROM "comments" WHERE "comments"."post_id" = 1 AND "comments"."id" != 2
    # ```
    #
    # This is short-hand for `.where.not(id: post.id)` and `.where.not(id: [post_one.id, post_two.id])`.
    #
    # An `ArgumentError` will be raised if either no records are
    # specified, or if any of the records in the collection (if a collection
    # is passed in) are not instances of the same model that the relation is
    # scoping.
    def excluding(*records)
      relations = records.extract! { |element| element.is_a?(Relation) }
      records.flatten!(1)
      records.compact!

      unless records.all?(model) && relations.all? { |relation| relation.model == model }
        raise ArgumentError, "You must only pass a single or collection of #{model.name} objects to ##{__callee__}."
      end

      spawn.excluding!(records + relations.flat_map(&:ids))
    end
    alias :without :excluding

    def excluding!(records) # :nodoc:
      self.where_clause += build_where_clause(primary_key => records).invert
      self
    end

    # Returns the Arel object associated with the relation.
    def arel(aliases = nil) # :nodoc:
      @arel ||= build_arel(aliases)
    end

    def construct_join_dependency(associations, join_type) # :nodoc:
      ActiveRecord::Associations::JoinDependency.new(
        model, table, associations, join_type
      )
    end

    # The columns the `select` names, or `nil` where it names anything more.
    # Empty where it names none, which reads every column.
    def selected_columns # :nodoc:
      columns = arel_columns(select_values, references: false)
      columns if columns.all? { |column| Arel::Attributes::Attribute === column }
    end

    # A `DISTINCT` rolls the rows up after a window function numbers them, so
    # it goes as a group of the columns it reads. These keys group the rows
    # too, so that what one of them stands for is one key's.
    def group_rows_by(keys) # :nodoc:
      relation = self
      if distinct_value
        columns = selected_columns.presence || model.column_names.map { |name| table[name] }
        relation = except(:distinct).group(*columns)
      end
      return relation if relation.group_values.empty?

      keys -= relation.group_values
      keys.empty? ? relation : relation.group(*keys)
    end

    # Whether #group_rows_by can roll the rows up the way a `DISTINCT` does.
    # A group orders by what it rolls up to, which the order has to name.
    def groupable_distinct? # :nodoc:
      return true unless distinct_value
      return false unless group_values.empty?
      return false unless columns = selected_columns

      names = columns.map { |column| column.name.to_s }
      effective_order_values.all? do |value|
        value = value.expr if Arel::Nodes::Ordering === value
        next false unless Arel::Attributes::Attribute === value
        next false unless value.relation.name == table.name

        names.empty? || names.include?(value.name.to_s)
      end
    end

    protected
      def distinct_on_subquery # :nodoc:
        # DISTINCT ON keeps the first row of each group in the order of the
        # relation, so conditions, orders or aggregates added to it change which
        # rows it keeps. Query the rows it keeps from a subquery instead.
        model.unscoped.from(self, model.table_name)
      end

      def distinct_on_rows # :nodoc:
        # Like distinct_on_subquery, carrying over only what decides how the
        # records are loaded. The records get the columns the subquery selects.
        relation = only(:preload, :includes, :readonly, :strict_loading, :extending).from(self, model.table_name)
        relation = relation.preload(eager_load_values) if eager_load_values.any?
        relation
      end

      def build_subquery(subquery_alias, select_value) # :nodoc:
        global_hints, local_hints = model.adapter_class.partition_optimizer_hints(optimizer_hints_values)
        subquery = except(:optimizer_hints).optimizer_hints!(*local_hints).arel.as(subquery_alias)

        Arel::SelectManager.new(subquery).project(select_value).tap do |arel|
          arel.optimizer_hints(*global_hints) unless global_hints.empty?
        end
      end

      def build_where_clause(opts, rest = FROZEN_EMPTY_ARRAY) # :nodoc:
        opts = sanitize_forbidden_attributes(opts)

        if opts.is_a?(Array)
          opts, *rest = opts
        end

        case opts
        when String
          if rest.empty?
            parts = [Arel.sql(opts)]
          else
            parts = [model.bound_sql_literal_for(opts.to_s, rest)]
          end
        when Hash
          attribute_aliases = model.attribute_aliases

          opts = opts.transform_keys do |key|
            if key.is_a?(Array)
              key.map do |k|
                k = k.to_s
                attribute_aliases[k] || k
              end
            else
              key = key.to_s
              attribute_aliases[key] || key
            end
          end
          opts = predicate_builder.convert_dot_notation_to_hash(opts)

          if (references = PredicateBuilder.references(opts))
            self.references_values |= references
          end

          parts = predicate_builder.expand_from_hash(opts) do |table_name|
            lookup_table_klass_from_join_dependencies(table_name)
          end
        when Arel::Nodes::Node
          parts = [opts]
        else
          raise ArgumentError, "Unsupported argument type: #{opts} (#{opts.class})"
        end

        Relation::WhereClause.new(parts)
      end
      alias :build_having_clause :build_where_clause

      def async! # :nodoc:
        @async = true
        self
      end

      def arel_columns(columns, references: true) # :nodoc:
        columns.flat_map do |field|
          case field
          when Symbol, String
            arel_column(field, references: references)
          when Proc
            field.call
          when Hash
            arel_columns_from_hash(field, references: references)
          else
            field
          end
        end
      end

    private
      def async
        spawn.async!
      end

      # A join with an explicit alias is only found by its alias, and by the
      # names made from it for the tables a through association goes through.
      def lookup_table_klass_from_join_dependencies(table_name, explicit_aliases_only: false)
        each_join_dependencies(build_join_dependencies(eager_loaded: false)) do |join|
          if join.alias_name
            klass = join.explicit_table_klass(table_name)
            return klass if klass
          elsif !explicit_aliases_only && table_name == join.table_name
            return join.base_klass
          end
        end

        # Only `joins` and `left_outer_joins` take an alias, so there is none to
        # find in the associations that are eager loaded.
        return if explicit_aliases_only || (eager_load_values.empty? && includes_values.empty?)

        each_join_dependencies do |join|
          return join.base_klass if !join.alias_name && table_name == join.table_name
        end
        nil
      end

      def lookup_klass_from_explicit_join_alias(table_name)
        return if joins_values.empty? && left_outer_joins_values.empty?

        lookup_table_klass_from_join_dependencies(table_name, explicit_aliases_only: true)
      end

      def each_join_dependencies(join_dependencies = build_join_dependencies, &block)
        join_dependencies.each do |join_dependency|
          join_dependency.each(&block)
        end
      end

      def build_join_dependencies(eager_loaded: true)
        joins = joins_values | left_outer_joins_values
        if eager_loaded
          joins |= eager_load_values unless eager_load_values.empty?
          joins |= includes_values unless includes_values.empty?
        end

        values = classify_join_values(joins)
        [construct_join_dependency(values.association_names, nil), *values.join_dependencies]
      end

      def assert_modifiable!
        raise UnmodifiableRelation if @loaded || @arel
      end

      def build_arel(aliases)
        arel = Arel::SelectManager.new(table)

        join_orders = []
        build_joins(arel.join_sources, aliases, join_orders)

        arel.where(where_clause.ast) unless where_clause.empty?
        arel.having(having_clause.ast) unless having_clause.empty?
        arel.take(build_cast_value("LIMIT", limit_value)) if limit_value
        arel.skip(build_cast_value("OFFSET", offset_value.to_i)) if offset_value
        arel.group(*arel_columns(group_values)) unless group_values.empty?

        build_order(arel, join_orders)
        build_with(arel)
        build_select(arel)

        arel.optimizer_hints(*optimizer_hints_values) unless optimizer_hints_values.empty?
        arel.comment(*annotate_values) unless annotate_values.empty?
        if distinct_on_values.empty?
          arel.distinct(distinct_value)
        elsif distinct_value
          raise ArgumentError, "Cannot combine distinct with distinct_on"
        elsif lock_value
          # PostgreSQL refuses FOR UPDATE with DISTINCT ON, as the rows it
          # keeps don't belong to one row of the table. Refuse it on every
          # database rather than lock every row the emulation picks from.
          raise ArgumentError, "Cannot combine lock with distinct_on"
        else
          arel.distinct_on(*arel_columns(distinct_on_values))
        end
        arel.from(build_from) unless from_clause.empty?
        if lock_value
          # Like a lock on the distinct_on relation itself.
          raise ArgumentError, "Cannot combine lock with distinct_on" if from_distinct_on?
          arel.lock(lock_value)
        end

        arel
      end

      def build_cast_value(name, value)
        ActiveModel::Attribute.with_cast_value(name, value, Type.default_value)
      end

      def build_from
        opts = from_clause.value
        name = from_clause.name&.to_s || "subquery"
        case opts
        when Relation
          if opts.eager_loading?
            opts = opts.send(:apply_join_dependency)
          end
          opts.arel.as(name)
        when Arel::Nodes::Union, Arel::Nodes::UnionAll,
             Arel::Nodes::Intersect, Arel::Nodes::Except
          opts.as(name)
        else
          opts
        end
      end

      def cte_join?(join_name)
        Symbol === join_name && with_values.any? { _1.key?(join_name) }
      end

      # Sorts the values passed to #joins and #left_outer_joins by what they are:
      # association names to build a join dependency from, join dependencies
      # merged in from a relation of another model, names of CTEs the relation
      # defines, and Arel nodes.
      def classify_join_values(values)
        association_names = []
        join_dependencies = []
        cte_names = []
        nodes = []

        values.each do |value|
          case value
          when Symbol
            if cte_join?(value)
              cte_names << value
            else
              association_names << value
            end
          when Hash, Array
            association_names << value
          when ActiveRecord::Associations::JoinDependency
            join_dependencies << value
          else
            nodes << value
          end
        end

        JoinValues.new(association_names, join_dependencies, cte_names, nodes)
      end

      def build_join_buckets
        leading_joins = []
        join_nodes = []

        unless left_outer_joins_values.empty?
          left_values = classify_join_values(left_outer_joins_values)
          raise ArgumentError, "only Hash, Symbol and Array are allowed" unless left_values.nodes.empty?

          left_values.cte_names.each do |cte_name|
            join_nodes << build_with_join_node(cte_name, Arel::Nodes::OuterJoin)
          end

          left_joins = left_values.association_names
          stashed_left_joins = left_values.join_dependencies

          if joins_values.empty?
            return JoinBuckets.new(leading_joins, left_joins, stashed_left_joins, join_nodes, Arel::Nodes::OuterJoin)
          end

          stashed_outer_join = construct_join_dependency(left_joins, Arel::Nodes::OuterJoin)
        end

        joins = joins_values.dup
        if joins.last.is_a?(ActiveRecord::Associations::JoinDependency)
          stashed_eager_load = joins.pop if joins.last.base_klass == model
        end

        joins.each_with_index do |join, i|
          joins[i] = Arel::Nodes::StringJoin.new(Arel.sql(join.strip)) if join.is_a?(String)
        end

        while joins.first.is_a?(Arel::Nodes::Join)
          join_node = joins.shift
          if !join_node.is_a?(Arel::Nodes::LeadingJoin) && (stashed_eager_load || stashed_left_joins)
            join_nodes << join_node
          else
            leading_joins << join_node
          end
        end

        values = classify_join_values(joins)

        values.cte_names.each do |cte_name|
          join_nodes << build_with_join_node(cte_name)
        end

        values.nodes.each do |node|
          raise "unknown class: %s" % node.class.name unless node.is_a?(Arel::Nodes::Join)
          join_nodes << node
        end

        named_joins = values.association_names
        stashed_inner_joins = values.join_dependencies

        # The join dependencies rooted at the model never depend on another join,
        # while the ones merged in from a relation of another model join to the
        # tables they bring in, so those come first. The `left_joins` one comes
        # before the eager load one, so it gets the unaliased table name that
        # conditions like `where(comments: ...)` refer to, as with `joins`.
        stashed_joins = [
          stashed_outer_join, stashed_eager_load, *stashed_inner_joins, *stashed_left_joins
        ].compact

        JoinBuckets.new(leading_joins, named_joins, stashed_joins, join_nodes, Arel::Nodes::InnerJoin)
      end

      def build_joins(join_sources, aliases = nil, orders = nil)
        return join_sources if joins_values.empty? && left_outer_joins_values.empty?

        buckets = build_join_buckets

        leading_joins = buckets.leading_joins
        join_nodes    = buckets.join_nodes

        join_sources.concat(leading_joins) unless leading_joins.empty?

        unless buckets.named_joins.empty? && buckets.stashed_joins.empty?
          alias_tracker = alias_tracker(leading_joins + join_nodes, aliases)
          join_dependency = construct_join_dependency(buckets.named_joins, buckets.join_type)

          if join_dependency.explicit_aliases? || buckets.stashed_joins.any?(&:explicit_aliases?)
            validate_explicit_join_aliases([join_dependency, *buckets.stashed_joins])
          end

          join_sources.concat(join_dependency.join_constraints(buckets.stashed_joins, alias_tracker, references_values))
          orders&.concat(alias_tracker.orders)
        end

        join_sources.concat(join_nodes) unless join_nodes.empty?
        join_sources
      end

      # Raises for the table aliases given with `_as` that conditions on the
      # relation cannot refer to. The aliases that clash with the name of a
      # joined table are found by the alias tracker, as the joins are made.
      def validate_explicit_join_aliases(join_dependencies)
        alias_names = []
        table_names = []

        join_dependencies.each do |join_dependency|
          next unless join_dependency.explicit_aliases?

          base_klass = join_dependency.base_klass

          join_dependency.each_aliased_join do |join, direct|
            alias_names << join.alias_name

            # Conditions can also be on the tables a through association goes
            # through, by the names made from the alias.
            join.explicit_table_names.each do |name|
              table_names << name

              # A hash condition is on the model of the relation, and one merged
              # in from a relation of another model was built on that model.
              conflict = explicit_join_alias_conflict(base_klass, join, name, direct)
              conflict ||= explicit_join_alias_conflict(model, join, name, false) unless model == base_klass
              next unless conflict

              made_from = " made from the alias '#{join.alias_name}'" unless name == join.alias_name

              raise ArgumentError,
                "The table alias '#{name}'#{made_from} given with `_as` is #{conflict}, " \
                "so conditions on '#{name}' would not refer to the join. Use a different alias."
            end
          end
        end

        if (from_name = from_clause.name) && table_names.include?(from_name.to_s)
          given = alias_names.include?(from_name.to_s) ? "given" : "made from an alias given"

          raise ArgumentError,
            "The table alias '#{from_name}' #{given} with `_as` is also the name given to `from`."
        end

        # A hash condition on a table that no association and no join is known
        # by gets its values cast by the columns of a table of that name. One
        # on an alias, or on a name made from it, was therefore built before
        # the alias was joined, and is not cast as an attribute of the model:
        # an enum label would be sent to the database as a string.
        [where_clause, having_clause].each do |clause|
          clause.each_nested_attribute do |attribute|
            relation = attribute.relation

            if relation.is_a?(Arel::Table) && !relation.klass && relation.able_to_type_cast? &&
                table_names.include?(relation.name)
              raise ArgumentError,
                "The condition on '#{relation.name}.#{attribute.name}' was built before '#{relation.name}' " \
                "was joined with `_as`, so its values cannot be cast. " \
                "Call `where` and `having` after `joins` or `left_outer_joins`."
            end
          end
        end
      end

      # Returns what `where(name => { ... })` on `klass` resolves to before the
      # joins of the relation are looked at, if anything. `name` is the alias
      # of `join` or a name made from it.
      def explicit_join_alias_conflict(klass, join, name, direct)
        reflection = klass._reflect_on_association(name) ||
          klass._reflect_on_association(name.singularize)

        if reflection
          # The association can be aliased as itself, since a condition on its
          # name is then a condition on the join.
          unless direct && name == join.alias_name && reflection == join.reflection
            "the name of the association '#{reflection.name}' of #{klass.name}"
          end
        elsif klass.columns_hash.key?(name)
          "the name of a column of #{klass.name}"
        elsif klass.attribute_aliases.key?(name)
          "the name of an attribute alias of #{klass.name}"
        end
      end

      # Raises when an alias is given with `_as` to a method that does not
      # support it. This runs on every call of the loading methods, so it only
      # goes into what can hold the key.
      def assert_no_join_alias!(method_name, associations)
        case associations
        when Hash
          if associations.key?(:_as) || associations.key?("_as")
            raise ArgumentError,
              "`_as` is only supported by `joins` and `left_outer_joins`, not by `#{method_name}`."
          end

          associations.each_value do |nested|
            assert_no_join_alias!(method_name, nested) if nested.is_a?(Hash) || nested.is_a?(Array)
          end
        when Array
          associations.each do |association|
            if association.is_a?(Hash) || association.is_a?(Array)
              assert_no_join_alias!(method_name, association)
            end
          end
        end
      end

      def build_select(arel)
        return arel.project(*arel_columns(select_values)) if select_values.any?

        context = model.schema_context
        if context.ignored_columns.any? || model.enumerate_columns_in_select_statements || context.only_columns.any?
          arel.project(*context.mapped_table.column_names.map { |field| table[field] })
        else
          arel.projections << table[Arel.star]
        end
      end

      def build_with(arel)
        return if with_values.empty?

        with_statements = with_values.map do |with_value|
          build_with_value_from_hash(with_value)
        end

        with_recursive_value ? arel.with(:recursive, with_statements) : arel.with(with_statements)
      end

      def build_with_value_from_hash(hash)
        hash.map do |name, value|
          Arel::Nodes::TableAlias.new(build_with_expression_from_value(value), name)
        end
      end

      def build_with_expression_from_value(value, nested = false)
        case value
        when Arel::Nodes::SqlLiteral, Arel::Nodes::BoundSqlLiteral
          Arel::Nodes::Grouping.new(value)
        when ActiveRecord::Relation
          if nested
            value.arel.ast
          else
            value.arel
          end
        when Arel::SelectManager then value
        when Array
          return build_with_expression_from_value(value.first, false) if value.size == 1

          parts = value.map do |query|
            build_with_expression_from_value(query, true)
          end

          parts.reduce do |result, value|
            Arel::Nodes::UnionAll.new(result, value)
          end
        else
          raise ArgumentError, "Unsupported argument type: `#{value}` #{value.class}"
        end
      end

      def build_with_join_node(name, kind = Arel::Nodes::InnerJoin)
        with_table = Arel::Table.new(name: name)

        table.join(with_table, kind).on(
          with_table[model.model_name.to_s.foreign_key].eq(table[model.primary_key])
        ).join_sources.first
      end

      def arel_columns_from_hash(fields, references: true)
        fields.flat_map do |table_name, columns|
          table_name = table_name.name if table_name.is_a?(Symbol)
          case columns
          when Symbol, String
            arel_column_with_table(table_name, columns, references: references)
          when Array
            columns.map do |column|
              arel_column_with_table(table_name, column, references: references)
            end
          else
            raise TypeError, "Expected Symbol, String or Array, got: #{columns.class}"
          end
        end
      end

      def arel_column_with_table(table_name, column_name, references: true)
        self.references_values |= [Arel.sql(table_name, retryable: true)] if references

        if column_name.is_a?(Symbol) || !column_name.match?(/\W/)
          predicate_builder.resolve_arel_attribute(table_name, column_name) do
            lookup_table_klass_from_join_dependencies(table_name)
          end
        else
          Arel.sql("#{model.adapter_class.quote_table_name(table_name)}.#{column_name}")
        end
      end

      def arel_column(field, references: true)
        field = field.name if is_symbol = field.is_a?(Symbol)

        field = model.attribute_aliases[field] || field
        from = from_clause.name || from_clause.value

        if model.columns_hash.key?(field) && (!from || table_name_matches?(from))
          table[field]
        elsif /\A(?<table>(?:\w+\.)?\w+)\.(?<column>\w+)\z/ =~ field
          arel_column_with_table(table, column, references: references)
        elsif block_given?
          yield field
        elsif Arel.arel_node?(field)
          field
        elsif is_symbol
          Arel.sql(model.adapter_class.quote_table_name(field), retryable: true)
        else
          Arel.sql(field)
        end
      end

      def table_name_matches?(from)
        table_name = Regexp.escape(table.name)
        quoted_table_name = Regexp.escape(model.adapter_class.quote_table_name(table.name))
        /(?:\A|(?<!FROM)\s)(?:\b#{table_name}\b|#{quoted_table_name})(?!\.)/i.match?(from.to_s)
      end

      def reverse_sql_order(order_query)
        if order_query.empty?
          order_columns = _order_columns
          if !order_columns.empty?
            return order_columns.map { |column| predicate_builder.predicate_attribute(table[column]).desc }
          end

          raise IrreversibleOrderError, <<~MSG.squish
            Relation has no order values, and #{model} has no order columns to use as a default.
            Set at least one of `implicit_order_column`, or `primary_key` on the model when no
            `order `is specified on the relation.
          MSG
        end

        order_query.flat_map do |o|
          case o
          when Arel::Attribute
            o.desc
          when Arel::Nodes::Ordering
            o.reverse
          when Arel::Nodes::NodeExpression
            o.desc
          when String
            if does_not_support_reverse?(o)
              raise IrreversibleOrderError, "Order #{o.inspect} cannot be reversed automatically"
            end
            o.split(",").map! do |s|
              s.strip!
              s.gsub!(/\sasc\Z/i, " DESC") || s.gsub!(/\sdesc\Z/i, " ASC") || (s << " DESC")
            end
          else
            o
          end
        end
      end

      def does_not_support_reverse?(order)
        # Account for String subclasses like Arel::Nodes::SqlLiteral that
        # override methods like #count.
        order = String.new(order) unless order.instance_of?(String)

        # Uses SQL function with multiple arguments.
        (order.include?(",") && order.split(",").find { |section| section.count("(") != section.count(")") }) ||
          # Uses "nulls first" like construction.
          /\bnulls\s+(?:first|last)\b/i.match?(order)
      end

      def build_order(arel, join_orders)
        orders = effective_order_values

        # A `DISTINCT` query cannot order by a column it does not keep, and
        # the numbers a join asks for are not ones to select. One row stands
        # for many under an aggregate, which no order of a join's tells apart.
        orders += join_orders unless join_orders.empty? || distinct_value || aggregate_select?

        arel.order(*orders) unless orders.empty?
      end

      def aggregate_select?
        select_values.any? { |value| Arel::Nodes::Function === value }
      end

      VALID_DIRECTIONS = Set.new([:asc, :desc, :ASC, :DESC,
                          "asc", "desc", "ASC", "DESC"]).freeze # :nodoc:

      def validate_order_args(args)
        args.each do |arg|
          next unless arg.is_a?(Hash)
          arg.each do |_key, value|
            if value.is_a?(Hash)
              validate_order_args([value])
            elsif VALID_DIRECTIONS.exclude?(value)
              raise ArgumentError,
                "Direction \"#{value}\" is invalid. Valid directions are: #{VALID_DIRECTIONS.to_a.inspect}"
            end
          end
        end
      end

      def flattened_args(args)
        args.flat_map { |e| (e.is_a?(Hash) || e.is_a?(Array)) ? flattened_args(e.to_a) : e }
      end

      def preprocess_order_args(order_args)
        model.disallow_raw_sql!(
          flattened_args(order_args),
          permit: model.adapter_class.column_name_with_order_matcher
        )

        validate_order_args(order_args)

        # if a symbol is given we prepend the quoted table name
        order_args.map! do |arg|
          case arg
          when Symbol
            order_column(arg.to_s).asc
          when Hash
            arg.map do |key, value|
              if value.is_a?(Hash)
                value.map do |field, dir|
                  order_column([key.to_s, field.to_s].join(".")).public_send(dir.downcase)
                end
              else
                case key
                when Arel::Nodes::SqlLiteral, Arel::Nodes::Node, Arel::Attribute
                  key.public_send(value.downcase)
                else
                  order_column(key.to_s).public_send(value.downcase)
                end
              end
            end
          else
            arg
          end
        end.flatten!

        order_args
      end

      def sanitize_order_arguments(order_args)
        order_args.map! do |arg|
          model.sanitize_sql_for_order(arg)
        end
      end

      def column_references(columns)
        references = nil

        columns.each do |column|
          column = column.expr if column.is_a?(Arel::Nodes::Ordering)

          table_name =
            case column
            when Arel::Attribute
              column.relation.name unless column.relation == table
            when String
              extract_table_name_from(column)
            end

          if table_name
            (references ||= []) << Arel.sql(table_name, retryable: true)
          end
        end

        references || FROZEN_EMPTY_ARRAY
      end

      # Match a single schema-qualified order term, such as `music.songs.name DESC`
      # or `"music"."songs"."name"`, to extract `music.songs`. Order lists and
      # expressions like `(review_posts.address).score` use the prefix match instead.
      SCHEMA_QUALIFIED_ORDER_COLUMN = /
        \A
        (?<schema>(?<identifier>[A-Za-z_]\w*|"\w+"|`\w+`))\.  # schema
        (?<table>\g<identifier>)\.                            # table
        \g<identifier>                                        # column
        (?:::\w+)?                                            # optional ::type cast
        (?:\s+COLLATE\s+(?:\w+|"\w+"))?                       # optional COLLATE
        (?:\s+(?:ASC|DESC))?                                  # optional ASC or DESC
        (?:\s+NULLS\s+(?:FIRST|LAST))?                        # optional NULLS FIRST or LAST
        \z
      /ix # :nodoc:

      # The fallback captures the leading name before a dot, such as `songs`
      # in `songs.name DESC`.
      ORDER_TABLE_REFERENCE_PREFIX = /^\W?([A-Za-z_]\w*)\W?\./ # :nodoc:

      def extract_table_name_from(string)
        if (match = string.match(SCHEMA_QUALIFIED_ORDER_COLUMN))
          "#{match[:schema].delete('"`')}.#{match[:table].delete('"`')}"
        else
          # Keep the prefix fallback for order lists: a later term can refer to
          # an association that still needs a JOIN, even if the first names the owner.
          string.match(ORDER_TABLE_REFERENCE_PREFIX) && $1
        end
      end

      def order_column(field)
        column = arel_column(field, references: false) do |attr_name|
          if attr_name == "count" && !group_values.empty?
            table[attr_name]
          else
            Arel.sql(model.adapter_class.quote_table_name(attr_name), retryable: true)
          end
        end

        if column.is_a?(Arel::Attributes::Attribute)
          predicate_builder.predicate_attribute(column)
        else
          column
        end
      end

      def resolve_arel_attributes(attrs)
        attrs.flat_map do |attr|
          case attr
          when Arel::Predications
            attr
          when Hash
            attr.flat_map do |table, columns|
              table = table.to_s
              Array(columns).map do |column|
                predicate_builder.resolve_arel_attribute(table, column) do
                  lookup_klass_from_explicit_join_alias(table)
                end
              end
            end
          else
            attr = attr.to_s
            if attr.include?(".")
              table, column = attr.split(".", 2)
              predicate_builder.resolve_arel_attribute(table, column) do
                lookup_klass_from_explicit_join_alias(table)
              end
            else
              attr
            end
          end
        end
      end

      def warn_unscope_of_other_tables(target_values, except_clause)
        return unless target_values.any?(String)

        qualified_values = target_values.map { |value| String === value ? table[value] : value }
        removed = where_clause.except(*qualified_values) - except_clause
        return if removed.empty?

        columns = removed.extract_attributes.filter_map do |attr|
          "#{attr.relation.name}.#{attr.name}" if attr.is_a?(Arel::Attributes::Attribute)
        end.uniq
        example = columns.first || "other_table.column"

        ActiveRecord.deprecator.warn(<<~MSG.squish)
          Unscoping an unqualified column with `unscope(where: ...)` also removes
          conditions on other tables (#{columns.join(", ")}).
          This behavior is deprecated and in Rails 8.3 `unscope(where: ...)` will
          only remove conditions on the `#{table.name}` table for unqualified columns.
          To remove conditions on other tables, qualify the column with the table name
          (e.g. `unscope(where: "#{example}")`).
        MSG
      end

      def qualify_attribute_with_table_name(attr)
        case attr
        when Symbol, String
          attr.to_s.include?(".") ? attr : table[attr]
        else
          attr
        end
      end

      # Checks to make sure that the arguments are not blank. Note that if some
      # blank-like object were initially passed into the query method, then this
      # method will not raise an error.
      #
      # Example:
      #
      # ```
      # Post.references()   # raises an error
      # Post.references([]) # does not raise an error
      # ```
      #
      # This particular method should be called with a method_name (\__callee__) and the args
      # passed into that method as an input. For example:
      #
      # def references(*args)
      #
      # ```
      # check_if_method_has_arguments!(__callee__, args)
      # ...
      # ```
      #
      # end
      def check_if_method_has_arguments!(method_name, args, message = nil)
        if args.blank?
          raise ArgumentError, message || "The method .#{method_name}() must contain arguments."
        else
          yield args if block_given?

          args.flatten!
          args.compact_blank!
        end
      end

      def process_select_args(fields)
        fields.flat_map do |field|
          if field.is_a?(Hash)
            arel_column_aliases_from_hash(field)
          else
            field
          end
        end
      end

      def cast_values_for_in_order_of(values, type_caster)
        bad_value = Symbol # use some object that can not be a valid value

        values = values.map do |value|
          if value.is_a?(Array)
            cast_values_for_in_order_of(value, type_caster).without(bad_value)
          else
            serialized = type_caster.serialize(value) if type_caster.serializable?(value)

            if value.nil?
              nil
            elsif !serialized.nil?
              Arel::Nodes::Quoted.new(serialized)
            else
              bad_value
            end
          end
        end

        values.reject { |v| v == bad_value || (v.is_a?(Array) && v.empty?) }
      end

      def comparison_values_for_in_order_of(values, column)
        values.map do |value|
          if value.is_a?(Array)
            comparison_values_for_in_order_of(value, column)
          elsif value.nil?
            nil
          else
            column.comparison_expression(Arel::Nodes.build_quoted(value))
          end
        end
      end

      def arel_column_aliases_from_hash(fields)
        fields.flat_map do |key, columns_aliases|
          table_name = key.is_a?(Symbol) ? key.name : key
          case columns_aliases
          when Hash
            columns_aliases.map do |column, column_alias|
              arel_column_with_table(table_name, column)
                .as(model.adapter_class.quote_column_name(column_alias.to_s))
            end
          when Array
            columns_aliases.map do |column|
              arel_column_with_table(table_name, column)
            end
          when String, Symbol
            arel_column(key)
              .as(model.adapter_class.quote_column_name(columns_aliases.to_s))
          end
        end
      end

      def process_with_args(args)
        args.flat_map do |arg|
          raise ArgumentError, "Unsupported argument type: #{arg} #{arg.class}" unless arg.is_a?(Hash)
          arg.map { |k, v| { k => v } }
        end
      end

      STRUCTURAL_VALUE_METHODS = (
        Relation::VALUE_METHODS -
        [:extending, :where, :having, :unscope, :references, :annotate, :optimizer_hints]
      ).freeze # :nodoc:
      STRUCTURAL_VALUE_METHOD_LOOKUP = STRUCTURAL_VALUE_METHODS.index_with(true).freeze # :nodoc:

      def structurally_incompatible_values_for(other)
        values = other.values

        # A value set on neither relation can't differ, so only the values set
        # on either one are compared. When one differs, every incompatible
        # value is collected, in order, for the error message.
        if structurally_incompatible_key?(@values, values) || structurally_incompatible_key?(values, values)
          STRUCTURAL_VALUE_METHODS.select { |method| structurally_incompatible_value?(method, values) }
        else
          []
        end
      end

      def structurally_incompatible_key?(set_values, values)
        set_values.each_key do |method|
          return true if STRUCTURAL_VALUE_METHOD_LOOKUP[method] && structurally_incompatible_value?(method, values)
        end
        false
      end

      def structurally_incompatible_value?(method, values)
        v1, v2 = @values[method], values[method]

        # `and`/`or` are focused to combine where-like clauses, so it relaxes
        # the difference when other's multi values are uninitialized.
        # Likewise, `with_recursive` is relaxed when other's CTEs are not recursive.
        return false if (v1.is_a?(Array) || method == :with_recursive) && v2.nil?
        # Skip `==` for shared values: comparing a relation held in a value can load its records.
        return false if v1.equal?(v2)

        !(v1 == v2)
      end
  end
end
