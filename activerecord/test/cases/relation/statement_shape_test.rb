# frozen_string_literal: true

require "cases/helper"
require "models/author"
require "models/post"
require "models/topic"
require "models/reply"
require "models/book"
require "models/comment"
require "models/category"
require "models/categorization"
require "models/member"
require "models/tag"
require "models/tagging"

module ActiveRecord
  class StatementShapeTest < ActiveRecord::TestCase
    fixtures :authors, :author_addresses, :posts, :topics, :books, :comments, :categories, :categorizations

    SHAPES = {
      all: -> { Topic.all },
      equality: ->(i) { Topic.where(id: 1 + i) },
      nil: -> { Topic.where(parent_id: nil) },
      not_nil: -> { Topic.where.not(parent_id: nil) },
      not: ->(i) { Topic.where.not(id: 1 + i) },
      nand: ->(i) { Topic.where.not(id: 1 + i, approved: true) },
      list: ->(i) { Topic.where(id: [1, 2 + i]) },
      list_of_one: ->(i) { Topic.where(id: [1 + i]) },
      long_list: ->(i) { Topic.where(id: (1 + i..70).to_a) },
      empty_list: -> { Topic.where(id: []) },
      list_with_nil: ->(i) { Topic.where(parent_id: [1 + i, nil]) },
      not_in_list: ->(i) { Topic.where.not(id: [1, 2 + i]) },
      range: ->(i) { Topic.where(id: 1..(2 + i)) },
      exclusive_range: ->(i) { Topic.where(id: 1...(2 + i)) },
      endless_range: ->(i) { Topic.where(id: (1 + i)..) },
      beginless_range: ->(i) { Topic.where(id: ..(1 + i)) },
      out_of_range: ->(i) { Topic.where(id: 2**70 + i) },
      partly_out_of_range: ->(i) { Topic.where(id: [1 + i, 2**70]) },
      string: ->(i) { Topic.where(title: "it's ? #{i}") },
      time: ->(i) { Topic.where(written_on: Time.utc(2000 + i)..) },
      sql: -> { Topic.where("id > 1") },
      bound_sql: ->(i) { Topic.where("id > ? AND title <> ?", i, "it's ?") },
      bound_sql_with_list: ->(i) { Topic.where("id IN (?)", [1, 2 + i]) },
      named_bound_sql: ->(i) { Topic.where("id > :id", id: i) },
      or: ->(i) { Topic.where(id: 1 + i).or(Topic.where(id: 3)) },
      order: ->(i) { Topic.where(id: 1 + i).order(:title, id: :desc) },
      sql_order: -> { Topic.order("title DESC") },
      raw_order: -> { Topic.order(Arel.sql("id % 2"), :id) },
      reversed: -> { Topic.order(:title).reverse_order },
      limit: ->(i) { Topic.order(:id).limit(1 + i) },
      offset: ->(i) { Topic.order(:id).limit(2).offset(i) },
      distinct: -> { Topic.distinct },
      select: -> { Topic.select(:id, :title) },
      select_alias: -> { Topic.select(:heading) },
      select_sql: -> { Topic.select("id AS other_id") },
      annotated: ->(i) { Topic.where(id: 1 + i).annotate("hi #{i}") },
      grouped: -> { Topic.select(:approved).group(:approved) },
      joined: ->(i) { Author.joins(:posts).where(posts: { id: 1 + i }) },
      joined_twice: ->(i) { Post.joins(:author, :comments, :author).where(id: 1 + i) },
      joined_nested: ->(i) { Author.joins(posts: [:comments, { taggings: :tag }]).where(comments: { id: 1 + i }) },
      joined_through: ->(i) { Author.joins(:categories).where(categories: { id: 1 + i }).order(:name) },
      joined_to_itself: ->(i) { Topic.joins(:replies).where(id: 1 + i) },
      joined_sql: -> { Post.joins("INNER JOIN authors ON authors.id = posts.author_id") },
      left_joined: ->(i) { Author.left_joins(:posts).where(posts: { id: [nil, 1 + i] }) },
      joined_and_left_joined: ->(i) { Post.joins(:author).left_joins(:comments).where(authors: { id: 1 + i }) },
      joined_table_order: -> { Author.joins(:posts).order(Post.arel_table[:id].desc) },
      merged: ->(i) { Author.joins(:posts).merge(Post.where(id: 1 + i).order(:title)) },
      merged_joins: ->(i) { Author.joins(:posts).merge(Post.joins(:comments).where(id: 1 + i)) },
      through_scope: ->(i) { Author.find(1).comments.where(id: 1 + i) },
      joined_and_included: ->(i) { Post.joins(:author).includes(:comments).where(id: 1 + i) },
      eager_loaded: ->(i) { Post.joins(:author).eager_load(:comments).where(id: 1 + i) },
      default_scope_and_sti: ->(i) { Reply.where(id: 1 + i) },
      star_attribute: -> { Topic.select(Topic.arel_table[Arel.star]) },
      select_qualified: -> { Post.joins(:author).select("authors.id", :"posts.title") },
      select_hash: -> { Post.joins(:author).select(posts: [:id, :title], authors: { name: :author_name }) },
      select_qualified_alias: -> { Topic.select("topics.heading") },
      associated: -> { Post.where.associated(:author) },
      missing: -> { Post.where.missing(:comments) },
      in_order_of: -> { Topic.in_order_of(:id, [2, 1]) },
      merged_empty: ->(i) { Topic.where(id: 1 + i).merge(Topic.all) },
      merged_condition: ->(i) { Topic.where(id: 1).merge(Topic.where(id: 1 + i)) },
      other_encoding: -> { Topic.order(Arel.sql("title = '#{"é" * 70}'").encode("ISO-8859-1")) },
      blank_order: -> { Topic.order("") },
      symbol_attribute: ->(i) { Topic.where(Arel::Attributes::Attribute.new(Topic.arel_table, :id).eq(1 + i)) },
    }.freeze

    SHAPES.each do |name, shape|
      build = ->(i) { shape.arity == 0 ? shape.call : shape.call(i) }

      test "SQL and binds are those of the AST for #{name}" do
        assert_same_queries(build, &:to_a)
      end

      test "SQL and binds are those of the AST for #{name} without prepared statements" do
        Topic.lease_connection.unprepared_statement { assert_same_queries(build, &:to_a) }
      end

      test "SQL and binds of update_all and delete_all are those of the AST for #{name}" do
        update = -> r { r.update_all(r.model.columns.last.name => nil) }

        [update, :delete_all.to_proc].each do |operation|
          write = -> r { result_or_error(r, rollback: true, &operation) }
          assert_same_queries(build, &write)
          Topic.lease_connection.unprepared_statement { assert_same_queries(build, &write) }
        end
      end
    end

    # A value a relation gets in the future needs an example here, and has to
    # become part of the shape if it changes the SQL.
    VALUES = {
      includes: -> r { r.includes(:replies) },
      eager_load: -> r { r.eager_load(:replies) },
      preload: -> r { r.preload(:replies) },
      select: -> r { r.select(:id) },
      group: -> r { r.group(:id) },
      order: -> r { r.order(:title) },
      fallback_order: -> r { r.dup.tap { |copy| copy.fallback_order_values = [Topic.arel_table[:title].desc] } },
      joins: -> r { r.joins(:replies) },
      left_outer_joins: -> r { r.left_outer_joins(:replies) },
      references: -> r { r.includes(:replies).references(:replies_topics) },
      extending: -> r { r.extending(Module.new { def build_arel(...) = super.take(1) }) },
      unscope: -> r { Topic.where(id: 1).merge(r.unscope(where: :id)) },
      optimizer_hints: -> r { r.optimizer_hints("SeqScan(topics)") },
      annotate: -> r { r.annotate("hi") },
      with: -> r { r.with(t: Topic.where(id: 1)) },
      distinct_on: -> r { r.distinct_on(:title).order(:title) },
      limit: -> r { r.limit(1) },
      offset: -> r { r.limit(1).offset(1) },
      lock: -> r { r.lock },
      readonly: -> r { r.readonly },
      reordering: -> r { r.order(:title).reorder(:id) },
      strict_loading: -> r { r.strict_loading },
      reverse_order: -> r { r.reverse_order },
      distinct: -> r { r.distinct },
      create_with: -> r { r.create_with(title: "x") },
      skip_query_cache: -> r { r.spawn.skip_query_cache! },
      with_recursive: -> r { r.with_recursive(t: [Topic.where(id: 1), Topic.where(id: 2)]) },
      where: -> r { r.where(id: 1) },
      having: -> r { r.group(:id).having("id > 1") },
      from: -> r { r.from(Topic.where(id: 1), :topics) },
    }.freeze

    test "each value of a relation has an example" do
      assert_equal Relation::VALUE_METHODS.sort, VALUES.keys.sort
    end

    VALUES.each do |name, change|
      test "SQL and binds are those of the AST when #{name} is added to a relation that ran" do
        2.times { Topic.all.to_a }
        assert_same_queries(->(_) { change.call(Topic.all) }) { |relation| result_or_error(relation) }
      end
    end

    test "SQL and binds of exists?, pluck and calculations are those of the AST" do
      build = ->(i) { Topic.where(id: (1 + i)..).order(:id) }

      [
        -> r { r.exists? }, -> r { r.exists?(3) }, -> r { r.exists?(title: "x") },
        -> r { r.pluck(:id) }, -> r { r.pluck(:id, :title) }, -> r { r.pluck(Arel.sql("id + 1")) }, -> r { r.ids },
        -> r { r.reorder(nil).count }, -> r { r.reorder(nil).distinct.count(:title) }, -> r { r.limit(2).count },
        -> r { r.reorder(nil).sum(:id) }, -> r { r.reorder(nil).minimum(:id) },
        -> r { r.reorder(nil).maximum(:written_on) }, -> r { r.reorder(nil).average(:id) },
      ].each do |operation|
        assert_same_queries(build, &operation)
        Topic.lease_connection.unprepared_statement { assert_same_queries(build, &operation) }
      end
    end

    [Author, Post, Comment, Category, Categorization, Member, Topic, Tagging].each do |model|
      test "SQL and binds of joining each association of #{model} are those of the AST" do
        model._reflections.each_key do |name|
          [
            -> r { r.joins(name) }, -> r { r.left_joins(name) },
            -> r { r.joins(name).tap(&:skip_limits_per_record!) },
          ].each do |join|
            assert_same_queries(->(_) { join.(model.unscoped).order(model.arel_table[model.primary_key]).limit(1) }) do |relation|
              result_or_error(relation)
            end
          end
        end
      end
    end

    test "joins are remembered" do
      assert_not_nil shape_of(Category.joins(:categorizations).where(categorizations: { id: 1 }))
      assert_not_nil shape_of(Categorization.joins(:author, category: { categorizations: :author }))
      assert_not_nil shape_of(Author.find(1).categories.where(id: 1))
      assert_not_equal shape_of(Category.joins(:categorizations)), shape_of(Category.left_joins(:categorizations))
      assert_not_equal shape_of(Categorization.joins(category: :categorizations)), shape_of(Categorization.joins(:category))
    end

    test "a joined model that gets a default scope or another table is read again" do
      post = Class.new(ActiveRecord::Base) do
        self.table_name = "posts"
        self.inheritance_column = nil
        def self.name = "ScopedPost"
      end
      author = Class.new(ActiveRecord::Base) do
        self.table_name = "authors"
        def self.name = "Author"
      end
      author.has_many :posts, anonymous_class: post, foreign_key: :author_id
      sql = -> { 2.times.map { capture_sql { author.joins(:posts).to_a }.first }.uniq }

      plain = sql.call
      post.send(:default_scope) { where(id: 1) }
      scoped = sql.call
      post.default_scopes = []
      post.table_name = "comments"
      moved = sql.call
      author.belongs_to :posts, anonymous_class: post, foreign_key: :author_address_id
      replaced = sql.call

      assert_equal [1, 1, 1, 1], [plain, scoped, moved, replaced].map(&:size)
      assert_equal 4, [plain, scoped, moved, replaced].uniq.size
    end

    test "joins of a model with its own default_scoped are not remembered" do
      author = Class.new(ActiveRecord::Base) do
        self.table_name = "authors"
        def self.name = "Author"
      end
      post = Class.new(ActiveRecord::Base) do
        self.table_name = "posts"
        self.inheritance_column = nil
      end
      post.belongs_to :author, anonymous_class: author, foreign_key: :author_id
      sql = -> { capture_sql { post.joins(:author).to_a }.first }

      plain = sql.call
      name = nil
      author.define_singleton_method(:default_scoped) { |*args, **options| super(*args, **options).where(name: name) }

      assert_equal 3, [plain, *%w(David Mary).map { |value| name = value; sql.call + value }].uniq.size
      assert_nil shape_of(post.joins(:author))
    end

    test "joins of deprecated associations are not remembered, as each is reported" do
      klass = Class.new(ActiveRecord::Base) do
        self.table_name = "authors"
        def self.name = "Author"
        has_many :posts, foreign_key: :author_id, deprecated: true
      end
      assert_nil shape_of(klass.joins(:posts))
    end

    test "relations with simple conditions are remembered, others are not" do
      assert_equal shape_of(Topic.where(id: 1)), shape_of(Topic.where(id: 2))
      assert_not_equal shape_of(Topic.where(id: 1)), shape_of(Topic.where(id: nil))
      assert_not_equal shape_of(Topic.where(id: 1)), shape_of(Topic.where(id: [1, 2]))
      assert_not_nil shape_of(Topic.select(:id).where(id: 1.., title: "a").order(id: :desc).limit(1).offset(2))

      assert_nil shape_of(Topic.where(id: 1).or(Topic.where(id: 2)))
      assert_nil shape_of(Topic.where(id: Topic.select(:id)))
      assert_nil shape_of(Topic.where("id > 1"))
      assert_nil shape_of(Topic.group(:id))
      assert_nil shape_of(Topic.lock)
    end

    test "text in SQL can't make two shapes equal" do
      assert_not_equal shape_of(Topic.select("id\1s\5title")), shape_of(Topic.select("id", "title"))
    end

    test "columns are read again after they change" do
      klass = Class.new(ActiveRecord::Base) { self.table_name = "topics" }
      2.times { assert_includes klass.where(id: 1).first.attributes, "title" }

      klass.ignored_columns = ["title"]
      2.times { assert_not_includes klass.where(id: 1).first.attributes, "title" }

      klass.table_name = "books"
      2.times { assert_includes klass.where(id: 1).first.attributes, "isbn" }
    end

    test "enumerate_columns_in_select_statements is respected" do
      klass = Class.new(ActiveRecord::Base) { self.table_name = "topics" }
      star = capture_sql { klass.where(id: 1).to_a }.first
      klass.enumerate_columns_in_select_statements = true
      columns = capture_sql { klass.where(id: 1).to_a }.first

      assert_match(/\*/, star)
      assert_no_match(/\*/, columns)
    end

    test "an alias of a column that changes is read again" do
      klass = Class.new(ActiveRecord::Base) { self.table_name = "topics" }
      columns = %w(title author_name).map do |column|
        klass.alias_attribute :subject, column
        2.times.map { klass.select(:subject, "subject").to_a.first.attributes.keys }
      end

      assert_equal [[%w(title id)] * 2, [%w(author_name id)] * 2].map { |c| c.map(&:sort) }, columns.map { |c| c.map(&:sort) }
    end

    test "build_arel overridden by the relation is respected" do
      klass = Class.new(ActiveRecord::Base) { self.table_name = "books" }
      klass.where(id: [1, 2]).to_a
      override = Module.new { def build_arel(...) = super.take(1) }

      2.times { assert_equal 1, klass.where(id: [1, 2]).extending(override).to_a.size }

      klass.where(id: [1, 2]).delete_all
      klass.insert_all!([{ id: 1 }, { id: 2 }])
      assert_equal 1, klass.where(id: [1, 2]).extending(override).delete_all
    end

    test "an arel changed before the query runs is respected" do
      2.times do
        relation = Topic.where(id: [1, 2])
        relation.arel.take(1)
        assert_equal 1, relation.to_a.size
      end
    end

    test "the number of remembered statements is limited" do
      connection = Topic.lease_connection
      limit = ConnectionAdapters::DatabaseStatements.const_get(:COMPILED_STATEMENTS_LIMIT)
      (limit + 5).times { |i| connection.compile_once("test #{i}", []) { nil } }

      assert_operator connection.instance_variable_get(:@compiled_statements).size, :<=, limit
    ensure
      connection.instance_variable_get(:@compiled_statements).clear
    end

    private
      def result_or_error(relation, rollback: false, &operation)
        result = nil
        # A failed query aborts the transaction on PostgreSQL.
        relation.model.transaction(requires_new: true) do
          result = operation ? operation.call(relation) : relation.to_a
          raise ActiveRecord::Rollback if rollback
        end
        result
      rescue => error
        [error.class, error.message]
      end

      # Runs the queries several times, with other values, and compares
      # them to the ones of relations whose AST was built.
      def assert_same_queries(build)
        3.times do |i|
          actual = queries { yield build.call(i) }
          expected = queries { without_shapes { yield build.call(i) } }
          assert_equal expected, actual
        end
      end

      def without_shapes
        shapes = [:add_select, :add_update, :add_delete].index_with { |name| Relation::StatementShape.instance_method(name) }
        shapes.each_key { |name| redefine_shape(name) { |*| false } }
        yield
      ensure
        shapes.each { |name, original| redefine_shape(name, original) }
      end

      def redefine_shape(name, method = nil, &block)
        Relation::StatementShape.silence_redefinition_of_method(name)
        Relation::StatementShape.define_method(name, method || block)
      end

      def queries(&block)
        queries = []
        callback = ->(*, payload) do
          next if payload[:name] == "SCHEMA"
          binds = payload[:binds].map { |bind| bind.is_a?(ActiveModel::Attribute) ? [bind.class, bind.name, bind.value_for_database] : bind }
          queries << payload.slice(:name, :sql, :allow_retry, :statement_name, :row_count).merge(binds: binds, casted: payload[:type_casted_binds])
        end
        result = ActiveSupport::Notifications.subscribed(callback, "sql.active_record", &block)
        result = result.map(&:attributes) if result.is_a?(Array) && result.first.is_a?(ActiveRecord::Base)
        result = result.sort_by(&:to_s) if result.is_a?(Array) # Many of the queries don't order their rows.
        [queries, result]
      end

      def shape_of(relation)
        shape = Relation::StatementShape.new(Topic.lease_connection, relation.table)
        shape.key if shape.add_select(relation.model, relation.values)
      end
  end
end
