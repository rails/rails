# frozen_string_literal: true

require "isolation/abstract_unit"
require "rails/command"

class Rails::Command::QueryTest < ActiveSupport::TestCase
  include ActiveSupport::Testing::Isolation

  setup :build_app
  teardown :teardown_app

  setup do
    app_file "db/migrate/20250101000000_create_posts.rb", <<-RUBY
      class CreatePosts < ActiveRecord::Migration::Current
        def change
          create_table :posts do |t|
            t.string :title
            t.text :body
            t.integer :status, default: 0
            t.timestamps
          end
        end
      end
    RUBY

    app_file "db/migrate/20250101000001_create_comments.rb", <<-RUBY
      class CreateComments < ActiveRecord::Migration::Current
        def change
          create_table :comments do |t|
            t.references :post, null: false
            t.text :body
            t.timestamps
          end
        end
      end
    RUBY

    app_file "app/models/post.rb", <<-RUBY
      class Post < ApplicationRecord
        enum :status, { draft: 0, published: 1 }
        has_many :comments
      end
    RUBY

    app_file "app/models/comment.rb", <<-RUBY
      class Comment < ApplicationRecord
        belongs_to :post
      end
    RUBY

    rails "db:migrate"
  end

  test "executes raw SQL" do
    with_readonly_connection do
      data = query_json("--sql", "SELECT 1 AS num")

      assert_equal [ "num" ], data["columns"]
      assert_equal [ [ 1 ] ], data["rows"]
    end
  end

  test "executes AR expression returning a relation" do
    with_readonly_connection do
      data = query_json("Post.all")

      assert_includes data["columns"], "id"
      assert_includes data["columns"], "title"
    end
  end

  test "executes AR expression returning a scalar" do
    with_readonly_connection do
      data = query_json("Post.count")

      assert_equal [ "result" ], data["columns"]
      assert_kind_of Integer, data.dig("rows", 0, 0)
    end
  end

  test "executes AR expression returning a hash" do
    with_readonly_connection do
      data = query_json("{ key: :value }")

      assert_equal [ "key", "value" ], data["columns"]
    end
  end

  test "executes AR expression returning an array" do
    with_readonly_connection do
      data = query_json("[1, 2, 3]")

      assert_equal 3, data.dig("meta", "row_count")
    end
  end

  test "executes AR expression returning a single record" do
    with_readonly_connection do
      rails "runner", 'Post.create!(title: "Test")'

      data = query_json("Post.first")

      assert_includes data["columns"], "title"
      assert_equal "Test", data.dig("rows", 0, data["columns"].index("title"))
    end
  end

  test "executes AR expression returning an array of records" do
    with_readonly_connection do
      rails "runner", '2.times { |i| Post.create!(title: "Post #{i}") }'

      data = query_json("Post.all.to_a")

      assert_equal 2, data.dig("meta", "row_count")
    end
  end

  test "paginates SQL results" do
    with_readonly_connection do
      rails "runner", '3.times { |i| Post.create!(title: "Post #{i}") }'

      data = query_json("--sql", "SELECT * FROM posts ORDER BY id", "--per", "2")

      assert_equal 2, data.dig("meta", "row_count")
      assert data.dig("meta", "has_more")
    end
  end

  test "paginates to page 2 with different results" do
    with_readonly_connection do
      rails "runner", '4.times { |i| Post.create!(title: "Post #{i}") }'

      page1 = query_json("--sql", "SELECT * FROM posts ORDER BY id", "--per", "2", "--page", "1")
      page2 = query_json("--sql", "SELECT * FROM posts ORDER BY id", "--per", "2", "--page", "2")

      assert_not_equal page1["rows"], page2["rows"]
    end
  end

  test "respects a limit set on the relation" do
    with_readonly_connection do
      rails "runner", '3.times { |i| Post.create!(title: "Post #{i}") }'

      data = query_json("Post.limit(1)")

      assert_equal 1, data.dig("meta", "row_count")
      assert_not data.dig("meta", "has_more")
      assert_match(/\bLIMIT 1\b/, data.dig("meta", "sql"))
    end
  end

  test "detects an explicit LIMIT that follows a leading SQL comment" do
    with_readonly_connection do
      data = query_json("--sql", "-- a comment\nSELECT 1 AS num LIMIT 1")

      assert_equal 1, data.dig("meta", "row_count")
      assert_not data.dig("meta", "sql").end_with?("LIMIT 101")
    end
  end

  test "does not double-eval on connection failure" do
    app_file "app/models/counter.rb", <<-RUBY
      class Counter
        FILE = Rails.root.join("tmp/eval_count")
        def self.track
          count = FILE.exist? ? FILE.read.to_i : 0
          FILE.write(count + 1)
          count + 1
        end
      end
    RUBY

    with_readonly_connection do
      query_error("Counter.track; raise ActiveRecord::ConnectionNotEstablished")
    end

    count = File.read(File.join(app_path, "tmp/eval_count")).to_i
    assert_equal 1, count
  end

  test "raises when no read-only connection is configured" do
    output = query_error("--sql", "SELECT 1 AS num")

    assert_match(/read-only connection/i, output)
  end

  test "raises for an AR expression when no read-only connection is configured" do
    output = query_error("Post.all")

    assert_match(/read-only connection/i, output)
  end

  test "raises for explain when no read-only connection is configured" do
    output = query_error("explain", "Post.all")

    assert_match(/read-only connection/i, output)
  end

  test "does not run a write against the primary when no read-only connection is configured" do
    rails "runner", 'Post.create!(title: "Test")'

    output = query_error("--sql", "DELETE FROM posts")
    assert_match(/read-only connection/i, output)

    count = rails("runner", "puts Post.count").strip
    assert_equal "1", count
  end

  test "runs reads against a read-only connection when one is configured" do
    with_readonly_connection do
      rails "runner", 'Post.create!(title: "Test")'

      data = query_json("--sql", "SELECT title FROM posts")
      assert_equal [ [ "Test" ] ], data["rows"]
    end
  end

  test "runs reads through an AR expression on a read-only connection" do
    with_readonly_connection do
      rails "runner", 'Post.create!(title: "Test")'

      data = query_json("Post.count")
      assert_equal [ [ 1 ] ], data["rows"]
    end
  end

  test "still rejects a data-modifying CTE on a read-only connection" do
    with_readonly_connection do
      rails "runner", 'Post.create!(title: "Test")'

      output = query_error("--sql", "WITH deleted AS (DELETE FROM posts RETURNING *) SELECT * FROM deleted")
      assert_match(/readonly|Write query/i, output)

      count = rails("runner", "puts Post.count").strip
      assert_equal "1", count
    end
  end

  test "still rejects multiple statements on a read-only connection" do
    with_readonly_connection do
      rails "runner", 'Post.create!(title: "Test")'

      output = query_error("--sql", "SELECT 1; DELETE FROM posts")
      assert_match(/readonly|Write query/i, output)

      count = rails("runner", "puts Post.count").strip
      assert_equal "1", count
    end
  end

  test "still rejects a write through an AR expression on a read-only connection" do
    with_readonly_connection do
      rails "runner", 'Post.create!(title: "Test")'

      output = query_error("Post.delete_all")
      assert_match(/readonly|Write query/i, output)

      count = rails("runner", "puts Post.count").strip
      assert_equal "1", count
    end
  end

  test "rejects a connection given with --database that is not read-only" do
    output = query_error("--sql", "SELECT 1 AS num", "--database", "primary")

    assert_match(/read-only connection/i, output)
  end

  test "runs reads against a connection given with --database that is read-only" do
    with_readonly_connection do
      rails "runner", 'Post.create!(title: "Test")'

      data = query_json("--sql", "SELECT title FROM posts", "--database", "primary_readonly")
      assert_equal [ [ "Test" ] ], data["rows"]
    end
  end

    # A database.yml with a `primary_readonly` replica, for the block's duration.
    def with_readonly_connection
      path = File.join(app_path, "config/database.yml")
      original = File.read(path)
      database = File.join(app_path, "storage", "development.sqlite3")
      FileUtils.mkdir_p(File.dirname(database))

      File.write(path, <<~YAML)
        development:
          primary:
            adapter: sqlite3
            database: storage/development.sqlite3
          primary_readonly:
            adapter: sqlite3
            database: storage/development.sqlite3
            replica: true
        test:
          primary:
            adapter: sqlite3
            database: storage/test.sqlite3
          primary_readonly:
            adapter: sqlite3
            database: storage/test.sqlite3
            replica: true
      YAML
      yield
    ensure
      File.write(path, original)
    end

    def run_query_command(*args)
      rails "query", *args, allow_failure: true
    end

    def query_json(*args)
      output = run_query_command(*args)
      JSON.parse(output)
    end

    def query_error(*args)
      run_query_command(*args)
    end

    def query_stdin(input, *args)
      Dir.chdir(app_path) do
        IO.popen([ "bin/rails", "query", *args ], "r+") do |io|
          io.write(input)
          io.close_write
          JSON.parse(io.read)
        end
      end
    end

    def record_instrumented_expressions
      app_file "config/initializers/record_queries.rb", <<-RUBY
        ActiveSupport::Notifications.subscribe("query.rails") do |event|
          File.open(Rails.root.join("tmp/instrumented"), "a") { |f| f.puts JSON.generate(event.payload[:expression]) }
        end
      RUBY
    end

    def instrumented_expressions
      File.readlines(File.join(app_path, "tmp/instrumented")).map { |line| JSON.parse(line) }
    end
end
