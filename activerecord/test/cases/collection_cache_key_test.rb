# frozen_string_literal: true

require "cases/helper"
require "models/author"
require "models/computer"
require "models/developer"
require "models/mentor"
require "models/project"
require "models/topic"
require "models/post"
require "models/comment"
require "models/ship"
require "models/cpk"

module ActiveRecord
  class CollectionCacheKeyTest < ActiveRecord::TestCase
    fixtures :developers, :projects, :developers_projects, :topics, :comments, :posts, :authors

    test "collection_cache_key on model" do
      assert_match(/\Adevelopers\/query-(\h+)-(\d+)-(\d+)\z/, Developer.collection_cache_key)
    end

    test "cache_key for relation" do
      developers = Developer.where(salary: 100000).order(updated_at: :desc)
      last_developer_timestamp = developers.first.updated_at

      assert_match(/\Adevelopers\/query-(\h+)-(\d+)-(\d+)\z/, developers.cache_key)

      /\Adevelopers\/query-(\h+)-(\d+)-(\d+)\z/ =~ developers.cache_key

      assert_equal ActiveSupport::Digest.hexdigest(developers.to_sql), $1
      assert_equal developers.count.to_s, $2
      assert_equal last_developer_timestamp.to_fs(ActiveRecord::Base.cache_timestamp_format), $3
    end

    test "cache_key for relation with limit" do
      developers = Developer.where(salary: 100000).order(updated_at: :desc, id: :asc).limit(5)
      last_developer_timestamp = developers.first.updated_at

      assert_match(/\Adevelopers\/query-(\h+)-(\d+)-(\d+)-(\h+)\z/, developers.cache_key)

      /\Adevelopers\/query-(\h+)-(\d+)-(\d+)-(\h+)\z/ =~ developers.cache_key

      assert_equal ActiveSupport::Digest.hexdigest(developers.to_sql), $1
      assert_equal developers.count.to_s, $2
      assert_equal last_developer_timestamp.to_fs(ActiveRecord::Base.cache_timestamp_format), $3
      assert_equal ActiveSupport::Digest.hexdigest(developers.map { |developer| [developer.id.to_s] }.inspect), $4
    end

    test "cache_key for relation with custom select and limit" do
      developers = Developer.where(salary: 100000).order(updated_at: :desc, id: :asc).limit(5)
      developers_with_select = developers.select("developers.*")
      last_developer_timestamp = developers.first.updated_at

      assert_match(/\Adevelopers\/query-(\h+)-(\d+)-(\d+)-(\h+)\z/, developers_with_select.cache_key)

      /\Adevelopers\/query-(\h+)-(\d+)-(\d+)-(\h+)\z/ =~ developers_with_select.cache_key

      assert_equal ActiveSupport::Digest.hexdigest(developers_with_select.to_sql), $1
      assert_equal developers.count.to_s, $2
      assert_equal last_developer_timestamp.to_fs(ActiveRecord::Base.cache_timestamp_format), $3
      assert_equal ActiveSupport::Digest.hexdigest(developers.map { |developer| [developer.id.to_s] }.inspect), $4
    end

    test "cache_key for loaded relation" do
      developers = Developer.where(salary: 100000).order(updated_at: :desc, id: :asc).limit(5).load
      last_developer_timestamp = developers.first.updated_at

      assert_match(/\Adevelopers\/query-(\h+)-(\d+)-(\d+)-(\h+)\z/, developers.cache_key)

      /\Adevelopers\/query-(\h+)-(\d+)-(\d+)-(\h+)\z/ =~ developers.cache_key

      assert_equal ActiveSupport::Digest.hexdigest(developers.to_sql), $1
      assert_equal developers.count.to_s, $2
      assert_equal last_developer_timestamp.to_fs(ActiveRecord::Base.cache_timestamp_format), $3
    end

    test "cache_key for a loaded relation with a NULL timestamp matches the unloaded key" do
      with_timestamp = Topic.create!(title: "with timestamp")
      without_timestamp = Topic.create!(title: "without timestamp")
      Topic.where(id: without_timestamp.id).update_all(updated_at: nil)

      relation = -> { Topic.where(id: [with_timestamp.id, without_timestamp.id]) }

      assert_equal relation.call.cache_key, relation.call.load.cache_key
    end

    test "cache_key for relation with table alias" do
      table_alias = Developer.arel_table.alias("omg_developers")

      developers = ActiveRecord::Relation.create(Developer, table: table_alias)
      developers = developers.where(salary: 100000).order(updated_at: :desc)
      last_developer_timestamp = developers.first.updated_at

      assert_match(/\Adevelopers\/query-(\h+)-(\d+)-(\d+)\z/, developers.cache_key)

      /\Adevelopers\/query-(\h+)-(\d+)-(\d+)\z/ =~ developers.cache_key

      assert_equal ActiveSupport::Digest.hexdigest(developers.to_sql), $1
      assert_equal developers.count.to_s, $2
      assert_equal last_developer_timestamp.to_fs(ActiveRecord::Base.cache_timestamp_format), $3
    end

    test "cache_key for relation with includes" do
      comments = Comment.includes(:post).where("posts.type": "Post")
      assert_match(/\Acomments\/query-(\h+)-(\d+)-(\d+)\z/, comments.cache_key)
    end

    test "cache_key for loaded relation with includes" do
      comments = Comment.includes(:post).where("posts.type": "Post").load
      assert_match(/\Acomments\/query-(\h+)-(\d+)-(\d+)\z/, comments.cache_key)
    end

    test "cache_key with eager_load counts each record once" do
      developers = Developer.eager_load(:projects)
      with_projects = developers.where("projects.name": ["Active Record", "Active Controller"])

      [
        developers,
        developers.order("projects.name"),
        developers.order(:id).limit(2),
        with_projects,
        with_projects.order("projects.name", :id).limit(2),
      ].each do |relation|
        assert_equal relation.spawn.load.cache_key, relation.cache_key
      end
    end

    test "cache_key with eager_load and a composite primary key counts each record once" do
      order = Cpk::Order.create!(shop_id: 1)
      order.books.create!(id: [1, 100], title: "a")
      order.books.create!(id: [1, 101], title: "b")

      orders = Cpk::Order.eager_load(:books).where("cpk_books.title": ["a", "b"])

      assert_equal orders.spawn.load.cache_key, orders.cache_key
    end

    test "cache_key with eager_load leaves out unreferenced joins" do
      developers = Developer.eager_load(:projects)

      with_collection_cache_versioning do
        [developers, developers.order(:id).limit(2)].each do |relation|
          queries = capture_sql { relation.cache_version }

          assert_equal 1, queries.size
          assert_no_match(/JOIN/, queries.first)
        end
      end
    end

    test "cache_version with eager_load, distinct and a limit is the same before and after loading" do
      developers = Developer.eager_load(:mentor).distinct.order(:salary).limit(10)

      with_collection_cache_versioning do
        [:salary, "salary", "developers.salary"].each do |column|
          relation = developers.select(column, :mentor_id, :updated_at)

          assert_equal relation.spawn.load.cache_version, relation.cache_version
        end
      end
    end

    test "cache_key with joins and distinct counts each record once" do
      developers = Developer.joins(:projects).distinct

      [
        developers,
        developers.order(:name),
        developers.select("developers.*", "projects.name AS project_name"),
        developers.eager_load(:projects),
      ].each do |relation|
        assert_equal relation.spawn.load.cache_key, relation.cache_key
      end
    end

    test "cache_key with distinct and an order on a joined table" do
      developers = Developer.joins(:projects).distinct

      assert_equal developers.cache_key[/-\d+-\d+\z/], developers.order("projects.name").cache_key[/-\d+-\d+\z/]
    end

    test "cache_key with distinct and without joins doesn't need a subquery" do
      with_collection_cache_versioning do
        [Developer.distinct, Developer.distinct.includes(:projects)].each do |relation|
          queries = capture_sql { relation.cache_version }

          assert_equal 1, queries.size
          assert_no_match(/subquery_for_cache_key/, queries.first)
          assert_equal relation.spawn.load.cache_version, relation.cache_version
        end
      end
    end

    test "cache_key with distinct and group" do
      developers = Developer.select(:salary).group(:salary).distinct

      assert_match(/\Adevelopers\/query-(\h+)-(\d+)-(\d+)\z/, developers.cache_key)
    end

    test "insert_all will update cache_key" do
      skip unless supports_insert_on_duplicate_skip?

      developers = Developer.all
      cache_key = developers.cache_key

      developers.insert_all([{ name: "Alice" }, { name: "Bob" }])

      assert_not_equal cache_key, developers.cache_key
    end

    test "upsert_all will update cache_key" do
      skip unless supports_insert_on_duplicate_update?

      developers = Developer.all
      cache_key = developers.cache_key

      developers.upsert_all([{ id: 1, name: "Alice" }, { id: 2, name: "Bob" }])

      assert_not_equal cache_key, developers.cache_key
    end

    test "update_all will update cache_key" do
      developers = Developer.where(name: "David")
      cache_key = developers.cache_key

      developers.update_all(updated_at: Time.now.utc)

      assert_not_equal cache_key, developers.cache_key
    end

    test "update_all with includes will update cache_key" do
      developers = Developer.includes(:projects).where("projects.name": "Active Record")
      cache_key = developers.cache_key

      developers.update_all(updated_at: Time.now.utc)

      assert_not_equal cache_key, developers.cache_key
    end

    test "delete_all will update cache_key" do
      developers = Developer.where(name: "David")
      cache_key = developers.cache_key

      developers.delete_all

      assert_not_equal cache_key, developers.cache_key
    end

    test "delete_all with includes will update cache_key" do
      developers = Developer.includes(:projects).where("projects.name": "Active Record")
      cache_key = developers.cache_key

      developers.delete_all

      assert_not_equal cache_key, developers.cache_key
    end

    test "destroy_all will update cache_key" do
      developers = Developer.where(name: "David")
      cache_key = developers.cache_key

      developers.destroy_all

      assert_not_equal cache_key, developers.cache_key
    end

    test "it triggers at most one query" do
      developers = Developer.where(name: "David")

      assert_queries_count(1) { developers.cache_key }
      assert_no_queries { developers.cache_key }
    end

    test "it doesn't trigger any query if the relation is already loaded" do
      developers = Developer.where(name: "David").load
      assert_no_queries { developers.cache_key }
    end

    test "it doesn't trigger any query if collection_cache_versioning is enabled" do
      with_collection_cache_versioning do
        developers = Developer.where(name: "David")
        assert_no_queries { developers.cache_key }
      end
    end

    test "relation cache_key changes when the sql query changes" do
      developers = Developer.where(name: "David")
      other_relation = Developer.where(name: "David").where("1 = 1")

      assert_not_equal developers.cache_key, other_relation.cache_key
    end

    test "cache_key for empty relation" do
      developers = Developer.where(name: "Non Existent Developer")
      assert_match(/\Adevelopers\/query-(\h+)-0\z/, developers.cache_key)
    end

    test "cache_key with custom timestamp column" do
      topics = Topic.where("title like ?", "%Topic%")
      last_topic_timestamp = topics(:fifth).written_on.utc.to_fs(:usec)
      assert_match(last_topic_timestamp, topics.cache_key(:written_on))
    end

    test "cache_key with unknown timestamp column" do
      topics = Topic.where("title like ?", "%Topic%")
      assert_raises(ActiveRecord::StatementInvalid) { topics.cache_key(:published_at) }
    end

    test "collection proxy provides a cache_key" do
      developers = projects(:active_record).developers
      assert_match(/\Adevelopers\/query-(\h+)-(\d+)-(\d+)\z/, developers.cache_key)
    end

    test "cache_key for loaded collection with zero size" do
      Comment.delete_all
      posts = Post.includes(:comments)
      empty_loaded_collection = posts.first.comments

      assert_match(/\Acomments\/query-(\h+)-0\z/, empty_loaded_collection.cache_key)
    end

    test "cache_key for queries with offset which return 0 rows" do
      developers = Developer.offset(20)
      assert_match(/\Adevelopers\/query-(\h+)-0\z/, developers.cache_key)
    end

    test "cache_key with a relation having selected columns" do
      developers = Developer.select(:salary)

      assert_match(/\Adevelopers\/query-(\h+)-(\d+)-(\d+)\z/, developers.cache_key)
    end

    test "cache_key with a relation having distinct and order" do
      developers = Developer.distinct.order(:salary).limit(5)

      assert_match(/\Adevelopers\/query-(\h+)-(\d+)-(\d+)-(\h+)\z/, developers.cache_key)
      assert_not_predicate developers, :loaded?
    end

    test "cache_key with a relation having custom select and order" do
      developers = Developer.select("name AS dev_name").order("dev_name DESC").limit(5)

      assert_match(/\Adevelopers\/query-(\h+)-(\d+)-(\d+)-(\h+)\z/, developers.cache_key)
    end

    test "cache_key with a relation having fallback_order" do
      developers = Developer.where(salary: 100000).fallback_order(:name)

      queries = capture_sql do
        assert_match(/\Adevelopers\/query-(\h+)-(\d+)-(\d+)\z/, developers.cache_key)
      end

      assert_equal 1, queries.length
      assert_no_match(/ORDER BY/, queries.first)
    end

    test "cache_key should be stable when using collection_cache_versioning" do
      with_collection_cache_versioning do
        developers = Developer.where(salary: 100000)

        assert_match(/\Adevelopers\/query-(\h+)\z/, developers.cache_key)

        /\Adevelopers\/query-(\h+)\z/ =~ developers.cache_key

        assert_equal ActiveSupport::Digest.hexdigest(developers.to_sql), $1
      end
    end

    test "cache_version for relation" do
      with_collection_cache_versioning do
        developers = Developer.where(salary: 100000).order(updated_at: :desc)
        last_developer_timestamp = developers.first.updated_at

        assert_match(/(\d+)-(\d+)\z/, developers.cache_version)

        /(\d+)-(\d+)\z/ =~ developers.cache_version

        assert_equal developers.count.to_s, $1
        assert_equal last_developer_timestamp.to_fs(ActiveRecord::Base.cache_timestamp_format), $2
      end
    end

    test "cache_version of a page changes when its records change" do
      with_collection_cache_versioning do
        page = -> { Developer.order(:salary, :id).limit(3).offset(1) }
        updated_at = Developer.maximum(:updated_at)
        Developer.update_all(updated_at: updated_at)
        Developer.order(:id).each.with_index { |developer, index| developer.update_columns(salary: 100 + index) }

        {
          "delete" => -> { Developer.order(:salary).first.delete },
          "insert" => -> { Developer.create!(name: "First", salary: 50_000, updated_at: updated_at).update_columns(salary: 1) },
          "move" => -> { page.().first.update_columns(salary: page.().last.salary + 1) }
        }.each do |name, change|
          before = page.().cache_version
          assert_equal before, page.().load.cache_version, name
          assert_equal before, page.().cache_version, name

          change.call

          assert_not_equal before, page.().cache_version, name
          assert_equal page.().load.cache_version, page.().cache_version, name
        end
      end
    end

    test "cache_version of a relation with only an offset changes when its records change" do
      with_collection_cache_versioning do
        relation = -> { Developer.order(:salary, :id).offset(1) }
        updated_at = Developer.maximum(:updated_at)
        Developer.update_all(updated_at: updated_at)
        Developer.order(:id).each.with_index { |developer, index| developer.update_columns(salary: 100 + index) }

        before = relation.().cache_version
        relation.().first.update_columns(salary: 1, updated_at: updated_at + 1.minute)

        assert_not_equal before, relation.().cache_version
      end
    end

    test "cache_version of a page keeps the values of composite ids apart" do
      with_collection_cache_versioning do
        composite = Class.new(Developer) do
          self.table_name = "developers"
          self.primary_key = [:name, :id]
        end
        first, second, third = Developer.order(:id).limit(3).ids
        Developer.update_all(updated_at: Developer.maximum(:updated_at))

        versions = [
          { second => "x,#{first},2", third => "y" },
          { first => "x", third => "2,#{second},y" }
        ].map do |names|
          names.each { |id, name| Developer.where(id: id).update_all(name: name) }
          composite.where(id: names.keys).order(:id).limit(2).cache_version
        end

        assert_not_equal(*versions)
      end
    end

    test "cache_version of a page is the same loaded and unloaded" do
      with_collection_cache_versioning do
        composite = Class.new(Developer) do
          self.table_name = "developers"
          self.primary_key = [:name, :id]
        end
        Developer.first.projects = Project.first(2)

        {
          Developer.order(:id).limit(3) => 1,
          Developer.order(:id).limit(3).distinct => 1,
          Developer.order(:id).limit(3).select(:id, :updated_at) => 1,
          Developer.joins(:projects).order(:id, "projects.id").limit(3) => 1,
          Developer.eager_load(:projects).order(:id).limit(3) => 1,
          Developer.eager_load(:projects).order("projects.name DESC", :id).limit(3) => 2,
          composite.order(:id).limit(3) => 1,
        }.each do |relation, queries|
          version = assert_queries_count(queries) { relation.dup.cache_version }

          assert_match(/\A3-\d+-\h+\z/, version)
          assert_equal relation.dup.load.cache_version, version, relation.to_sql
        end
      end
    end

    test "cache_version of a disable_joins association with an offset is the same loaded and unloaded" do
      with_collection_cache_versioning do
        comments = authors(:david).no_joins_comments_of_posts_ordered_by_default.all
        version = comments.offset(1).cache_version

        assert_equal comments.offset(1).load.cache_version, version
        assert_not_equal comments.reorder(:id).offset(1).cache_version, version

        comments.cache_version
        assert_not_predicate comments, :loaded?
      end
    end

    test "cache_version of a page without records to identify" do
      with_collection_cache_versioning do
        assert_equal "0", Developer.order(:id).limit(3).offset(1000).cache_version
        assert_equal "0", Developer.none.limit(3).cache_version
        assert_match(/\A2-\d+\z/, Developer.select(:salary).distinct.order(:salary).limit(2).cache_version)
        assert_match(/\A2-\d+\z/, Developer.select(:salary, :updated_at).group(:salary, :updated_at).order(:salary).limit(2).cache_version)

        without_primary_key = Class.new(Developer) do
          self.table_name = "developers"
          self.primary_key = nil
        end
        assert_match(/\A2-\d+\z/, without_primary_key.order(:name).limit(2).cache_version)
      end
    end

    test "reset will reset cache_version" do
      with_collection_cache_versioning do
        developers = Developer.all

        assert_equal Developer.all.cache_version, developers.cache_version

        Developer.update_all(updated_at: Time.now.utc + 1.second)
        developers.reset

        assert_equal Developer.all.cache_version, developers.cache_version
      end
    end

    test "cache_key_with_version contains key and version regardless of collection_cache_versioning setting" do
      key_with_version_1 = Developer.all.cache_key_with_version
      assert_match(/\Adevelopers\/query-(\h+)-(\d+)-(\d+)\z/, key_with_version_1)

      with_collection_cache_versioning do
        key_with_version_2 = Developer.all.cache_key_with_version
        assert_equal(key_with_version_1, key_with_version_2)
      end
    end

    def with_collection_cache_versioning(value = true)
      @old_collection_cache_versioning = ActiveRecord::Base.collection_cache_versioning
      ActiveRecord::Base.collection_cache_versioning = value
      yield
    ensure
      ActiveRecord::Base.collection_cache_versioning = @old_collection_cache_versioning
    end
  end
end
