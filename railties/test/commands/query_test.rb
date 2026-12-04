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
    data = query_json("--sql", "SELECT 1 AS num")

    assert_equal [ "num" ], data["columns"]
    assert_equal [ [ 1 ] ], data["rows"]
  end

  test "executes AR expression returning a relation" do
    data = query_json("Post.all")

    assert_includes data["columns"], "id"
    assert_includes data["columns"], "title"
  end

  test "executes AR expression returning a scalar" do
    data = query_json("Post.count")

    assert_equal [ "result" ], data["columns"]
    assert_kind_of Integer, data.dig("rows", 0, 0)
  end

  test "paginates SQL results" do
    rails "runner", '3.times { |i| Post.create!(title: "Post #{i}") }'

    data = query_json("--sql", "SELECT * FROM posts ORDER BY id", "--per", "2")

    assert_equal 2, data.dig("meta", "row_count")
    assert data.dig("meta", "has_more")
  end

  test "paginates to page 2 with different results" do
    rails "runner", '4.times { |i| Post.create!(title: "Post #{i}") }'

    page1 = query_json("--sql", "SELECT * FROM posts ORDER BY id", "--per", "2", "--page", "1")
    page2 = query_json("--sql", "SELECT * FROM posts ORDER BY id", "--per", "2", "--page", "2")

    assert_not_equal page1["rows"], page2["rows"]
  end

  test "respects a limit set on the relation" do
    rails "runner", '3.times { |i| Post.create!(title: "Post #{i}") }'

    data = query_json("Post.limit(1)")

    assert_equal 1, data.dig("meta", "row_count")
    assert_not data.dig("meta", "has_more")
    assert_match(/\bLIMIT 1\b/, data.dig("meta", "sql"))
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

    query_error("Counter.track; raise ActiveRecord::ConnectionNotEstablished")

    count = File.read(File.join(app_path, "tmp/eval_count")).to_i
    assert_equal 1, count
  end

  test "prevents writes" do
    output = query_error("--sql", "INSERT INTO posts (title) VALUES ('test')")

    assert_match(/readonly|Write query/i, output)
  end

  test "preserves an existing SQLite query-only setting" do
    require "rails/commands/query/query_command"

    connection = Object.new
    def connection.adapter_name
      "SQLite"
    end
    def connection.select_value(sql)
      raise "unexpected query: #{sql}" unless sql == "PRAGMA query_only"
      1
    end
    statements = []
    connection.define_singleton_method(:execute) { |sql| statements << sql }

    command = Rails::Command::QueryCommand.allocate
    command.send(:with_readonly_sql_connection, connection) {}

    assert_equal ["PRAGMA query_only = ON", "PRAGMA query_only = ON"], statements
  end

  test "prevents writes via data-modifying CTE in raw SQL" do
    rails "runner", '2.times { |i| Post.create!(title: "Post #{i}") }'

    output = query_error("--sql", "WITH doomed AS (SELECT 'LIMIT') DELETE FROM posts")

    assert_match(/readonly|read.only/i, output)
    assert_equal 2, query_json("--sql", "SELECT COUNT(*) AS count FROM posts").dig("rows", 0, 0)
  end

  test "does not execute statements following the first raw SQL statement" do
    rails "runner", '2.times { |i| Post.create!(title: "Post #{i}") }'

    query_error("--sql", "SELECT 1; DELETE FROM posts")

    assert_equal 2, query_json("--sql", "SELECT COUNT(*) AS count FROM posts").dig("rows", 0, 0)
  end

  test "prevents writes via AR expression" do
    rails "runner", 'Post.create!(title: "Test")'

    output = query_error("Post.delete_all")
    assert_match(/readonly|Write query/i, output)

    count = rails("runner", "puts Post.count").strip
    assert_equal "1", count
  end

  test "prevents writes via AR expression on a single record" do
    rails "runner", 'Post.create!(title: "Test")'

    output = query_error("Post.first.update!(title: \"changed\")")
    assert_match(/readonly|Write query/i, output)

    title = rails("runner", "puts Post.first.title").strip
    assert_equal "Test", title
  end

  test "prevents writes via AR expression on explain" do
    rails "runner", 'Post.create!(title: "Test")'

    query_error("explain", "Post.delete_all")

    count = rails("runner", "puts Post.count").strip
    assert_equal "1", count
  end

  test "json format handles nil values" do
    data = query_json("--sql", "SELECT NULL AS val")

    assert_nil data.dig("rows", 0, 0)
  end

  test "schema lists tables" do
    data = query_json("schema")

    assert_includes data["rows"].map(&:first), "posts"
  end

  test "schema shows table detail" do
    data = query_json("schema", "posts")

    assert_equal "posts", data["table"]
    assert_includes data["columns"].map { |col| col["name"] }, "id"
    assert_includes data["columns"].map { |col| col["name"] }, "title"
  end

  test "schema shows enums" do
    data = query_json("schema", "posts")

    assert_equal({ "draft" => 0, "published" => 1 }, data.dig("enums", "status"))
  end

  test "models lists AR models with associations" do
    data = query_json("models")
    post = data.find { |m| m["model"] == "Post" }

    assert_equal "posts", post["table_name"]
    assert_equal "has_many", post["associations"].first["type"]
    assert_equal "comments", post["associations"].first["name"]
  end

  test "schema shows associations" do
    data = query_json("schema", "comments")

    belongs_to = data["associations"].find { |a| a["name"] == "post" }
    assert_equal "belongs_to", belongs_to["type"]
    assert_equal "Post", belongs_to["class_name"]
    assert_equal "post_id", belongs_to["foreign_key"]
  end

  test "executes AR expression returning a hash" do
    data = query_json("Post.column_names.index_with { |c| c.upcase }")

    assert_equal [ "key", "value" ], data["columns"]
    assert data["rows"].any?
  end

  test "executes AR expression returning an array" do
    rails "runner", 'Post.create!(title: "Test")'
    data = query_json("Post.pluck(:title)")

    assert_includes data["columns"], "column_0"
    assert_includes data["rows"].flatten, "Test"
  end

  test "executes AR expression returning a single record" do
    rails "runner", 'Post.create!(title: "Test")'
    data = query_json("Post.first")

    assert_includes data["columns"], "id"
    assert_includes data["columns"], "title"
    assert_equal 1, data["rows"].length
    assert_equal "Test", data["rows"][0][data["columns"].index("title")]
  end

  test "executes AR expression returning an array of records" do
    rails "runner", '2.times { |i| Post.create!(title: "Post #{i}") }'
    data = query_json("Post.first(2)")

    assert_includes data["columns"], "id"
    assert_includes data["columns"], "title"
    assert_equal 2, data["rows"].length

    title_index = data["columns"].index("title")
    titles = data["rows"].map { |r| r[title_index] }
    assert_equal [ "Post 0", "Post 1" ], titles
  end

  test "explain with sql flag" do
    data = query_json("explain", "--sql", "SELECT * FROM posts")

    assert data["columns"].any?
    assert data["rows"].any?
  end

  test "per option is clamped to bounds" do
    rails "runner", '3.times { |i| Post.create!(title: "Post #{i}") }'

    data = query_json("--sql", "SELECT * FROM posts ORDER BY id", "--per", "0")
    assert_operator data.dig("meta", "row_count"), :>=, 1

    data = query_json("--sql", "SELECT * FROM posts ORDER BY id", "--per", "99999")
    assert_equal 3, data.dig("meta", "row_count")
  end

  test "detects an explicit LIMIT that follows a leading SQL comment" do
    rails "runner", '3.times { |i| Post.create!(title: "Post #{i}") }'

    data = query_json("--sql", "-- a leading comment\nSELECT * FROM posts ORDER BY id LIMIT 2")

    assert_equal 2, data["rows"].length
  end

  test "explain shows query plan" do
    data = query_json("explain", "Post.where(status: 0)")

    assert data["columns"].any?
    assert data["rows"].any?
  end

  test "handles NameError gracefully" do
    output = query_error("NonexistentModel.all")

    assert_match(/uninitialized constant/, output)
  end

  test "handles SyntaxError gracefully" do
    output = query_error("Post.where(")
    data = JSON.parse(output)

    assert data["error"]
  end

  test "schema errors for nonexistent table" do
    output = query_error("schema", "nonexistent_xyz")

    assert_match(/does not exist/, output)
  end

  test "instruments the expression it runs" do
    record_instrumented_expressions

    query_json("Post.count")
    query_json("schema", "posts")
    query_json("models")

    assert_equal [ "Post.count", "schema posts", "models" ], instrumented_expressions
  end

  test "instruments an expression read from stdin" do
    record_instrumented_expressions

    query_stdin("Post.where(status: :draft).count", "-")
    query_stdin("Post.count")
    query_stdin("Post.where(status: :draft)", "explain", "-")

    assert_equal [ "Post.where(status: :draft).count", "Post.count", "explain Post.where(status: :draft)" ], instrumented_expressions
  end

  test "shows help with no arguments" do
    output = run_query_command("-h")

    assert_match(/query/, output)
  end

  private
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
