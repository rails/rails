# frozen_string_literal: true

require "cases/helper"
require "models/default"
require "support/schema_dumping_helper"
require "support/pg_schema_helper"

class SchemaTest < ActiveRecord::PostgreSQLTestCase
  include PGSchemaHelper
  include SchemaDumpingHelper
  self.use_transactional_tests = false

  SCHEMA_NAME = "test_schema"
  SCHEMA2_NAME = "test_schema2"
  TABLE_NAME = "things"
  CAPITALIZED_TABLE_NAME = "Things"
  INDEX_A_NAME = "a_index_things_on_name"
  INDEX_B_NAME = "b_index_things_on_different_columns_in_each_schema"
  INDEX_C_NAME = "c_index_full_text_search"
  INDEX_D_NAME = "d_index_things_on_description_desc"
  INDEX_E_NAME = "e_index_things_on_name_vector"
  INDEX_A_COLUMN = "name"
  INDEX_B_COLUMN_S1 = "email"
  INDEX_B_COLUMN_S2 = "moment"
  INDEX_C_COLUMN = "(to_tsvector('english', coalesce(things.name, '')))"
  INDEX_D_COLUMN = "description"
  INDEX_E_COLUMN = "name_vector"
  COLUMNS = [
    "id integer",
    "name character varying(50)",
    "email character varying(50)",
    "description character varying(100)",
    "name_vector tsvector",
    "moment timestamp without time zone default now()"
  ].freeze
  PK_TABLE_NAME = "table_with_pk"
  UNMATCHED_SEQUENCE_NAME = "unmatched_primary_key_default_value_seq"
  UNMATCHED_PK_TABLE_NAME = "table_with_unmatched_sequence_for_pk"
  PARTITIONED_TABLE = "measurements"
  PARTITIONED_TABLE_INDEX = "index_measurements_on_logdate_and_city_id"

  class Thing1 < ActiveRecord::Base
    self.table_name = "test_schema.things"
  end

  class Thing2 < ActiveRecord::Base
    self.table_name = "test_schema2.things"
  end

  class Thing3 < ActiveRecord::Base
    self.table_name = 'test_schema."things.table"'
  end

  class Thing4 < ActiveRecord::Base
    self.table_name = 'test_schema."Things"'
  end

  class Thing5 < ActiveRecord::Base
    self.table_name = "things"
  end

  class SchemaMigration1 < ActiveRecord::Base
    self.table_name = "test_schema.schema_migrations"
  end

  class SchemaMigration2 < ActiveRecord::Base
    self.table_name = "test_schema2.schema_migrations"
  end

  class Song < ActiveRecord::Base
    self.table_name = "music.songs"
    has_and_belongs_to_many :albums
  end

  class Album < ActiveRecord::Base
    self.table_name = "music.albums"
    has_and_belongs_to_many :songs
    def self.default_scope; where(deleted: false); end
  end

  class ReviewPost < ActiveRecord::Base
    self.table_name = "review_posts"
    belongs_to :parent, class_name: "ReviewPost", optional: true
  end

  def setup
    @connection = ActiveRecord::Base.lease_connection
    @connection.execute "CREATE SCHEMA #{SCHEMA_NAME} CREATE TABLE #{TABLE_NAME} (#{COLUMNS.join(',')})"
    @connection.execute "CREATE TABLE #{SCHEMA_NAME}.\"#{TABLE_NAME}.table\" (#{COLUMNS.join(',')})"
    @connection.execute "CREATE TABLE #{SCHEMA_NAME}.\"#{CAPITALIZED_TABLE_NAME}\" (#{COLUMNS.join(',')})"
    @connection.execute "CREATE SCHEMA #{SCHEMA2_NAME} CREATE TABLE #{TABLE_NAME} (#{COLUMNS.join(',')})"
    @connection.execute "CREATE INDEX #{INDEX_A_NAME} ON #{SCHEMA_NAME}.#{TABLE_NAME}  USING btree (#{INDEX_A_COLUMN});"
    @connection.execute "CREATE INDEX #{INDEX_A_NAME} ON #{SCHEMA2_NAME}.#{TABLE_NAME}  USING btree (#{INDEX_A_COLUMN});"
    @connection.execute "CREATE INDEX #{INDEX_B_NAME} ON #{SCHEMA_NAME}.#{TABLE_NAME}  USING btree (#{INDEX_B_COLUMN_S1});"
    @connection.execute "CREATE INDEX #{INDEX_B_NAME} ON #{SCHEMA2_NAME}.#{TABLE_NAME}  USING btree (#{INDEX_B_COLUMN_S2});"
    @connection.execute "CREATE INDEX #{INDEX_C_NAME} ON #{SCHEMA_NAME}.#{TABLE_NAME}  USING gin (#{INDEX_C_COLUMN});"
    @connection.execute "CREATE INDEX #{INDEX_C_NAME} ON #{SCHEMA2_NAME}.#{TABLE_NAME}  USING gin (#{INDEX_C_COLUMN});"
    @connection.execute "CREATE INDEX #{INDEX_D_NAME} ON #{SCHEMA_NAME}.#{TABLE_NAME}  USING btree (#{INDEX_D_COLUMN} DESC);"
    @connection.execute "CREATE INDEX #{INDEX_D_NAME} ON #{SCHEMA2_NAME}.#{TABLE_NAME}  USING btree (#{INDEX_D_COLUMN} DESC);"
    @connection.execute "CREATE INDEX #{INDEX_E_NAME} ON #{SCHEMA_NAME}.#{TABLE_NAME}  USING gin (#{INDEX_E_COLUMN});"
    @connection.execute "CREATE INDEX #{INDEX_E_NAME} ON #{SCHEMA2_NAME}.#{TABLE_NAME}  USING gin (#{INDEX_E_COLUMN});"
    @connection.execute "CREATE TABLE #{SCHEMA_NAME}.#{PK_TABLE_NAME} (id serial primary key)"
    @connection.execute "CREATE TABLE #{SCHEMA2_NAME}.#{PK_TABLE_NAME} (id serial primary key)"
    @connection.execute "CREATE SEQUENCE #{SCHEMA_NAME}.#{UNMATCHED_SEQUENCE_NAME}"
    @connection.execute "CREATE TABLE #{SCHEMA_NAME}.#{UNMATCHED_PK_TABLE_NAME} (id integer NOT NULL DEFAULT nextval('#{SCHEMA_NAME}.#{UNMATCHED_SEQUENCE_NAME}'::regclass), CONSTRAINT unmatched_pkey PRIMARY KEY (id))"
  end

  teardown do
    @connection.drop_schema SCHEMA2_NAME, if_exists: true
    @connection.drop_schema SCHEMA_NAME, if_exists: true
  end

  def test_schema_names
    schema_names = @connection.schema_names
    assert_includes schema_names, "public"
    assert_includes schema_names, "test_schema"
    assert_includes schema_names, "test_schema2"
    assert_includes schema_names, "hint_plan" if @connection.supports_optimizer_hints?
  end

  def test_create_schema
    @connection.create_schema "test_schema3"
    assert @connection.schema_names.include? "test_schema3"
  ensure
    @connection.drop_schema "test_schema3"
  end

  def test_raise_create_schema_with_existing_schema
    @connection.create_schema "test_schema3"
    assert_raises(ActiveRecord::StatementInvalid) do
      @connection.create_schema "test_schema3"
    end
  ensure
    @connection.drop_schema "test_schema3"
  end

  def test_force_create_schema
    @connection.create_schema "test_schema3"
    assert_queries_match(/DROP SCHEMA IF EXISTS "test_schema3"/) do
      @connection.create_schema "test_schema3", force: true
    end
    assert @connection.schema_names.include?("test_schema3")
  ensure
    @connection.drop_schema "test_schema3"
  end

  def test_create_schema_if_not_exists
    @connection.create_schema "test_schema3"
    assert_queries_match('CREATE SCHEMA IF NOT EXISTS "test_schema3"') do
      @connection.create_schema "test_schema3", if_not_exists: true
    end
    assert @connection.schema_names.include?("test_schema3")
  ensure
    @connection.drop_schema "test_schema3"
  end

  def test_create_schema_raises_if_both_force_and_if_not_exists_provided
    assert_raises(ArgumentError, match: "Options `:force` and `:if_not_exists` cannot be used simultaneously.") do
      @connection.create_schema "test_schema3", force: true, if_not_exists: true
    end
  end

  def test_drop_schema
    begin
      @connection.create_schema "test_schema3"
    ensure
      @connection.drop_schema "test_schema3"
    end
    assert_not_includes @connection.schema_names, "test_schema3"
  end

  def test_drop_schema_if_exists
    @connection.create_schema "some_schema"
    assert_includes @connection.schema_names, "some_schema"
    @connection.drop_schema "some_schema", if_exists: true
    assert_not_includes @connection.schema_names, "some_schema"
  end

  def test_habtm_table_name_with_schema
    create_music_schema

    song = Song.create
    album = song.albums.create
    assert_equal song, Song.includes(:albums).where("albums.id": album.id).first
    assert_equal [album.id], Song.joins(:albums).pluck("albums.id")
    assert_equal [album.id], Song.joins(:albums).pluck("music.albums.id")
  ensure
    ActiveRecord::Base.lease_connection.drop_schema "music", if_exists: true
  end

  def test_includes_ordering_by_schema_qualified_owner_and_association_in_one_string
    create_music_schema
    song = Song.create!
    album = song.albums.create!
    song_without_album = Song.create!

    relation = Song.includes(:albums).order("music.songs.id DESC, music.albums.id ASC")
    assert_match(/LEFT OUTER JOIN/, relation.to_sql)

    songs = relation.to_a
    assert_equal [song_without_album, song], songs
    assert_predicate songs.last.association(:albums), :loaded?
    assert_equal [album], songs.last.albums
  ensure
    @connection.drop_schema "music", if_exists: true
  end

  def test_includes_ordering_by_quoted_schema_qualified_owner
    create_music_schema
    song = Song.create!
    album = song.albums.create!
    other_song = Song.create!

    [
      Arel.sql('"music"."songs"."id" DESC'),
      'music."songs".id DESC NULLS LAST',
      '"music".songs.id DESC',
      "music.songs.id DESC",
    ].each do |order|
      relation = Song.includes(:albums).order(order)
      assert_equal ["music.songs"], relation.references_values, order
      assert_no_match(/JOIN/, relation.to_sql)

      songs = relation.to_a
      assert_equal [other_song, song], songs
      assert_predicate songs.last.association(:albums), :loaded?
      assert_equal [album], songs.last.albums
    end
  ensure
    @connection.drop_schema "music", if_exists: true
  end

  def test_includes_ordering_by_composite_field_on_owner
    @connection.execute <<~SQL
      CREATE TYPE #{SCHEMA_NAME}.review_address AS (score integer);
      CREATE TABLE #{SCHEMA_NAME}.review_posts (
        id integer PRIMARY KEY,
        parent_id integer,
        address #{SCHEMA_NAME}.review_address
      );
      INSERT INTO #{SCHEMA_NAME}.review_posts (id, parent_id, address)
        VALUES (1, NULL, ROW(2)), (2, 1, ROW(1));
    SQL

    with_schema_search_path(SCHEMA_NAME) do
      relation = ReviewPost.includes(:parent).order(Arel.sql("(review_posts.address).score"))
      assert_no_match(/JOIN/, relation.to_sql)

      posts = relation.to_a
      assert_equal [2, 1], posts.map(&:id)
      assert_predicate posts.first.association(:parent), :loaded?
      assert_equal posts.last, posts.first.parent
    end
  end

  def test_drop_schema_with_nonexisting_schema
    assert_raises(ActiveRecord::StatementInvalid) do
      @connection.drop_schema "idontexist"
    end

    assert_nothing_raised do
      @connection.drop_schema "idontexist", if_exists: true
    end
  end

  def test_rename_schema
    @connection.create_schema("test_schema3")
    @connection.rename_schema("test_schema3", "test_schema4")
    assert_not_includes @connection.schema_names, "test_schema3"
    assert_includes @connection.schema_names, "test_schema4"
  ensure
    @connection.drop_schema("test_schema3", if_exists: true)
    @connection.drop_schema("test_schema4", if_exists: true)
  end

  def test_rename_schema_with_nonexisting_schema
    assert_raises(ActiveRecord::StatementInvalid) do
      @connection.rename_schema("idontexist", "neitherdoi")
    end
  end

  def test_rename_schema_with_existing_target_name
    @connection.create_schema("test_schema3")
    @connection.create_schema("test_schema4")
    assert_raises(ActiveRecord::StatementInvalid) do
      @connection.rename_schema("test_schema3", "test_schema4")
    end
  ensure
    @connection.drop_schema("test_schema3", if_exists: true)
    @connection.drop_schema("test_schema4", if_exists: true)
  end

  def test_raise_wrapped_exception_on_bad_prepare
    assert_raises(ActiveRecord::StatementInvalid) do
      @connection.exec_query "select * from developers where id = ?", "sql", [bind_param(1)]
    end
  end

  if ActiveRecord::Base.lease_connection.prepared_statements
    def test_schema_change_with_prepared_stmt
      assert_nothing_raised do
        @connection.exec_query "select * from developers where id = $1", "sql", [bind_param(1)]
        @connection.exec_query "alter table developers add column zomg int", "sql", []
        @connection.exec_query "select * from developers where id = $1", "sql", [bind_param(1)]
      end
      pass
    ensure
      @connection.exec_query("alter table developers drop column if exists zomg", "sql", [])
    end
  end

  def test_data_source_exists?
    [Thing1, Thing2, Thing3, Thing4].each do |klass|
      name = klass.table_name
      assert @connection.data_source_exists?(name), "'#{name}' data_source should exist"
    end
  end

  def test_data_source_exists_when_on_schema_search_path
    with_schema_search_path(SCHEMA_NAME) do
      assert(@connection.data_source_exists?(TABLE_NAME), "data_source should exist and be found")
    end
  end

  def test_data_source_exists_when_not_on_schema_search_path
    with_schema_search_path("PUBLIC") do
      assert_not(@connection.data_source_exists?(TABLE_NAME), "data_source exists but should not be found")
    end
  end

  def test_empty_all_tables_empties_a_table_shadowed_by_a_same_named_one_on_the_search_path
    Thing1.create!(id: 1)
    Thing2.create!(id: 1)

    with_schema_search_path("#{SCHEMA_NAME}, #{SCHEMA2_NAME}") do
      @connection.empty_all_tables
    end

    assert_equal 0, Thing1.count
    assert_equal 0, Thing2.count
  end

  def test_empty_all_tables_keeps_internal_tables_in_every_schema_on_the_search_path
    [SCHEMA_NAME, SCHEMA2_NAME].each do |schema|
      @connection.create_table "#{schema}.#{@connection.pool.schema_migration.table_name}", id: false do |t|
        t.string :version
      end
    end
    SchemaMigration1.create!(version: "1")
    SchemaMigration2.create!(version: "1")

    with_schema_search_path("#{SCHEMA_NAME}, #{SCHEMA2_NAME}") do
      @connection.empty_all_tables
    end

    assert_equal 1, SchemaMigration1.count
    assert_equal 1, SchemaMigration2.count
  end

  def test_empty_all_tables_keeps_internal_tables_with_a_schema_qualified_table_name_prefix
    Thing1.create!(id: 1)
    @connection.create_table("#{SCHEMA2_NAME}.schema_migrations", id: false) { |t| t.string :version }
    SchemaMigration2.create!(version: "1")

    ActiveRecord::Base.with(table_name_prefix: "#{SCHEMA_NAME}.") do
      assert_internal_tables_kept_by_empty_all_tables("#{SCHEMA_NAME}, #{SCHEMA2_NAME}")
    end

    assert_equal 0, Thing1.count
    assert_equal 0, SchemaMigration2.count
  end

  def test_empty_all_tables_keeps_internal_tables_with_a_schema_qualified_table_name_prefix_and_a_suffix
    ActiveRecord::Base.with(table_name_prefix: "#{SCHEMA_NAME}.p_", table_name_suffix: "_s") do
      assert_internal_tables_kept_by_empty_all_tables(SCHEMA_NAME)
    end
  end

  def test_empty_all_tables_keeps_internal_tables_with_a_capitalized_schema_in_table_name_prefix
    @connection.create_schema "Test_Schema"

    ['"Test_Schema".', "Test_Schema."].each do |prefix|
      ActiveRecord::Base.with(table_name_prefix: prefix) do
        assert_internal_tables_kept_by_empty_all_tables('"Test_Schema"')
      end
    end
  ensure
    @connection.drop_schema "Test_Schema", if_exists: true
  end

  def test_data_source_exists_wrong_schema
    assert_not(@connection.data_source_exists?("foo.things"), "data_source should not exist")
  end

  def test_data_source_exists_quoted_names
    [ %("#{SCHEMA_NAME}"."#{TABLE_NAME}"), %(#{SCHEMA_NAME}."#{TABLE_NAME}"), %(#{SCHEMA_NAME}."#{TABLE_NAME}")].each do |given|
      assert(@connection.data_source_exists?(given), "data_source should exist when specified as #{given}")
    end
    with_schema_search_path(SCHEMA_NAME) do
      given = %("#{TABLE_NAME}")
      assert(@connection.data_source_exists?(given), "data_source should exist when specified as #{given}")
    end
  end

  def test_data_source_exists_quoted_table
    with_schema_search_path(SCHEMA_NAME) do
      assert(@connection.data_source_exists?('"things.table"'), "data_source should exist")
    end
  end

  def test_with_schema_prefixed_table_name
    assert_nothing_raised do
      assert_equal COLUMNS, columns("#{SCHEMA_NAME}.#{TABLE_NAME}")
    end
  end

  def test_with_schema_prefixed_capitalized_table_name
    assert_nothing_raised do
      assert_equal COLUMNS, columns("#{SCHEMA_NAME}.#{CAPITALIZED_TABLE_NAME}")
    end
  end

  def test_with_schema_search_path
    assert_nothing_raised do
      with_schema_search_path(SCHEMA_NAME) do
        assert_equal COLUMNS, columns(TABLE_NAME)
      end
    end
  end

  def test_proper_encoding_of_table_name
    assert_equal '"table_name"', @connection.quote_table_name("table_name")
    assert_equal '"table.name"', @connection.quote_table_name('"table.name"')
    assert_equal '"schema_name"."table_name"', @connection.quote_table_name("schema_name.table_name")
    assert_equal '"schema_name"."table.name"', @connection.quote_table_name('schema_name."table.name"')
    assert_equal '"schema.name"."table_name"', @connection.quote_table_name('"schema.name".table_name')
    assert_equal '"schema.name"."table.name"', @connection.quote_table_name('"schema.name"."table.name"')
  end

  def test_where_with_qualified_schema_name
    Thing1.create(id: 1, name: "thing1", email: "thing1@localhost", moment: Time.now)
    assert_equal ["thing1"], Thing1.where("test_schema.things.name": "thing1").map(&:name)
  end

  def test_pluck_with_qualified_schema_name
    Thing1.create(id: 1, name: "thing1", email: "thing1@localhost", moment: Time.now)
    assert_equal ["thing1"], Thing1.pluck(:"test_schema.things.name")
  end

  def test_classes_with_qualified_schema_name
    assert_equal 0, Thing1.count
    assert_equal 0, Thing2.count
    assert_equal 0, Thing3.count
    assert_equal 0, Thing4.count

    Thing1.create(id: 1, name: "thing1", email: "thing1@localhost", moment: Time.now)
    assert_equal 1, Thing1.count
    assert_equal 0, Thing2.count
    assert_equal 0, Thing3.count
    assert_equal 0, Thing4.count

    Thing2.create(id: 1, name: "thing1", email: "thing1@localhost", moment: Time.now)
    assert_equal 1, Thing1.count
    assert_equal 1, Thing2.count
    assert_equal 0, Thing3.count
    assert_equal 0, Thing4.count

    Thing3.create(id: 1, name: "thing1", email: "thing1@localhost", moment: Time.now)
    assert_equal 1, Thing1.count
    assert_equal 1, Thing2.count
    assert_equal 1, Thing3.count
    assert_equal 0, Thing4.count

    Thing4.create(id: 1, name: "thing1", email: "thing1@localhost", moment: Time.now)
    assert_equal 1, Thing1.count
    assert_equal 1, Thing2.count
    assert_equal 1, Thing3.count
    assert_equal 1, Thing4.count
  end

  def test_raise_on_unquoted_schema_name
    assert_raises(ActiveRecord::StatementInvalid) do
      with_schema_search_path "$user,public"
    end
  end

  def test_without_schema_search_path
    assert_raises(ActiveRecord::StatementInvalid) { columns(TABLE_NAME) }
  end

  def test_ignore_nil_schema_search_path
    assert_nothing_raised { with_schema_search_path nil }
  end

  def test_index_name_exists
    with_schema_search_path(SCHEMA_NAME) do
      assert_true @connection.index_name_exists?(TABLE_NAME, INDEX_A_NAME)
      assert_true @connection.index_name_exists?(TABLE_NAME, INDEX_B_NAME)
      assert_true @connection.index_name_exists?(TABLE_NAME, INDEX_C_NAME)
      assert_true @connection.index_name_exists?(TABLE_NAME, INDEX_D_NAME)
      assert_true @connection.index_name_exists?(TABLE_NAME, INDEX_E_NAME)
      assert_true @connection.index_name_exists?(TABLE_NAME, INDEX_E_NAME)
      assert_false @connection.index_name_exists?(TABLE_NAME, "missing_index")

      if supports_partitioned_indexes?
        create_partitioned_table
        create_partitioned_table_index
        assert_true @connection.index_name_exists?(PARTITIONED_TABLE, PARTITIONED_TABLE_INDEX)
      end
    end

    assert_true @connection.index_name_exists?("#{SCHEMA_NAME}.#{TABLE_NAME}", INDEX_A_NAME)
  end

  def test_dump_indexes_for_schema_one
    do_dump_index_tests_for_schema(SCHEMA_NAME, INDEX_A_COLUMN, INDEX_B_COLUMN_S1, INDEX_D_COLUMN, INDEX_E_COLUMN)
  end

  def test_dump_indexes_for_schema_two
    do_dump_index_tests_for_schema(SCHEMA2_NAME, INDEX_A_COLUMN, INDEX_B_COLUMN_S2, INDEX_D_COLUMN, INDEX_E_COLUMN)
  end

  def test_dump_indexes_for_schema_multiple_schemas_in_search_path
    do_dump_index_tests_for_schema("public, #{SCHEMA_NAME}", INDEX_A_COLUMN, INDEX_B_COLUMN_S1, INDEX_D_COLUMN, INDEX_E_COLUMN)
  end

  def test_dump_indexes_for_a_name_in_two_schemas_reads_the_first_on_the_search_path
    do_dump_index_tests_for_schema("#{SCHEMA_NAME}, #{SCHEMA2_NAME}", INDEX_A_COLUMN, INDEX_B_COLUMN_S1, INDEX_D_COLUMN, INDEX_E_COLUMN)
    do_dump_index_tests_for_schema("#{SCHEMA2_NAME}, #{SCHEMA_NAME}", INDEX_A_COLUMN, INDEX_B_COLUMN_S2, INDEX_D_COLUMN, INDEX_E_COLUMN)
  end

  def test_dump_indexes_for_table_with_scheme_specified_in_name
    indexes = @connection.indexes("#{SCHEMA_NAME}.#{TABLE_NAME}")
    assert_equal 5, indexes.size

    if supports_partitioned_indexes?
      create_partitioned_table
      create_partitioned_table_index
      indexes = @connection.indexes("#{SCHEMA_NAME}.#{PARTITIONED_TABLE}")
      assert_equal 1, indexes.size
    end
  end

  def test_with_uppercase_index_name
    @connection.execute "CREATE INDEX \"things_Index\" ON #{SCHEMA_NAME}.things (name)"

    with_schema_search_path SCHEMA_NAME do
      assert_nothing_raised { @connection.remove_index "things", name: "things_Index" }
    end

    if supports_partitioned_indexes?
      create_partitioned_table
      @connection.execute "CREATE INDEX \"#{PARTITIONED_TABLE}_Index\" ON #{SCHEMA_NAME}.#{PARTITIONED_TABLE} (logdate, city_id)"

      with_schema_search_path SCHEMA_NAME do
        assert_nothing_raised { @connection.remove_index PARTITIONED_TABLE, name: "#{PARTITIONED_TABLE}_Index" }
      end
    end
  end

  def test_remove_index_when_schema_specified
    @connection.execute "CREATE INDEX \"things_Index\" ON #{SCHEMA_NAME}.things (name)"
    assert_nothing_raised { @connection.remove_index "things", name: "#{SCHEMA_NAME}.things_Index" }

    @connection.execute "CREATE INDEX \"things_Index\" ON #{SCHEMA_NAME}.things (name)"
    assert_nothing_raised { @connection.remove_index "#{SCHEMA_NAME}.things", name: "things_Index" }

    @connection.execute "CREATE INDEX \"things_Index\" ON #{SCHEMA_NAME}.things (name)"
    assert_nothing_raised { @connection.remove_index "#{SCHEMA_NAME}.things", name: "#{SCHEMA_NAME}.things_Index" }

    @connection.execute "CREATE INDEX \"things_Index\" ON #{SCHEMA_NAME}.things (name)"
    assert_raises(ArgumentError) { @connection.remove_index "#{SCHEMA2_NAME}.things", name: "#{SCHEMA_NAME}.things_Index" }

    if supports_partitioned_indexes?
      create_partitioned_table

      @connection.execute "CREATE INDEX \"#{PARTITIONED_TABLE}_Index\" ON #{SCHEMA_NAME}.#{PARTITIONED_TABLE} (logdate, city_id)"
      assert_nothing_raised { @connection.remove_index PARTITIONED_TABLE, name: "#{SCHEMA_NAME}.#{PARTITIONED_TABLE}_Index" }

      @connection.execute "CREATE INDEX \"#{PARTITIONED_TABLE}_Index\" ON #{SCHEMA_NAME}.#{PARTITIONED_TABLE} (logdate, city_id)"
      assert_nothing_raised { @connection.remove_index "#{SCHEMA_NAME}.#{PARTITIONED_TABLE}", name: "#{PARTITIONED_TABLE}_Index" }

      @connection.execute "CREATE INDEX \"#{PARTITIONED_TABLE}_Index\" ON #{SCHEMA_NAME}.#{PARTITIONED_TABLE} (logdate, city_id)"
      assert_nothing_raised { @connection.remove_index "#{SCHEMA_NAME}.#{PARTITIONED_TABLE}", name: "#{SCHEMA_NAME}.#{PARTITIONED_TABLE}_Index" }

      @connection.execute "CREATE INDEX \"#{PARTITIONED_TABLE}_Index\" ON #{SCHEMA_NAME}.#{PARTITIONED_TABLE} (logdate, city_id)"
      assert_raises(ArgumentError) { @connection.remove_index "#{SCHEMA2_NAME}.#{PARTITIONED_TABLE}", name: "#{SCHEMA_NAME}.#{PARTITIONED_TABLE}_Index" }
    end
  end

  def test_primary_key_with_schema_specified
    [
      %("#{SCHEMA_NAME}"."#{PK_TABLE_NAME}"),
      %(#{SCHEMA_NAME}."#{PK_TABLE_NAME}"),
      %(#{SCHEMA_NAME}.#{PK_TABLE_NAME})
    ].each do |given|
      assert_equal "id", @connection.primary_key(given), "primary key should be found when table referenced as #{given}"
    end
  end

  def test_primary_key_assuming_schema_search_path
    with_schema_search_path("#{SCHEMA_NAME}, #{SCHEMA2_NAME}") do
      assert_equal "id", @connection.primary_key(PK_TABLE_NAME), "primary key should be found"
    end
  end

  def test_primary_keys_exclude_included_columns
    skip("PostgreSQL does not support included columns") unless @connection.supports_index_include?

    table_name = "#{SCHEMA_NAME}.table_with_covering_primary_key"
    @connection.create_table table_name, id: false do |t|
      t.integer :tenant_id, null: false
      t.integer :id, null: false
      t.text :name
      t.index [:tenant_id, :id], unique: true, include: :name, name: "covering_primary_key"
    end
    @connection.execute "ALTER TABLE #{table_name} ADD PRIMARY KEY USING INDEX covering_primary_key"

    assert_equal ["tenant_id", "id"], @connection.primary_keys(table_name)
  end

  def test_table_options_for_a_name_in_two_schemas_reads_the_first_on_the_search_path
    @connection.execute "COMMENT ON TABLE #{SCHEMA_NAME}.#{TABLE_NAME} IS 'in schema one'"
    @connection.execute "COMMENT ON TABLE #{SCHEMA2_NAME}.#{TABLE_NAME} IS 'in schema two'"

    with_schema_search_path("#{SCHEMA_NAME}, #{SCHEMA2_NAME}") do
      assert_equal({ comment: "in schema one" }, @connection.table_options(TABLE_NAME))
    end

    with_schema_search_path("#{SCHEMA2_NAME}, #{SCHEMA_NAME}") do
      assert_equal({ comment: "in schema two" }, @connection.table_options(TABLE_NAME))
    end
  end

  def test_table_options_for_a_name_a_view_shadows_reads_the_view
    @connection.execute "CREATE VIEW #{SCHEMA_NAME}.shadowed AS SELECT 1 AS id"
    @connection.execute "CREATE TABLE #{SCHEMA2_NAME}.shadowed (id integer)"
    @connection.execute "COMMENT ON TABLE #{SCHEMA2_NAME}.shadowed IS 'in schema two'"

    with_schema_search_path("#{SCHEMA_NAME}, #{SCHEMA2_NAME}") do
      assert_empty @connection.table_options("shadowed")
    end

    with_schema_search_path("#{SCHEMA2_NAME}, #{SCHEMA_NAME}") do
      assert_equal({ comment: "in schema two" }, @connection.table_options("shadowed"))
    end
  end

  def test_constraints_for_a_name_in_two_schemas_read_the_first_on_the_search_path
    add_constraints_to_things(SCHEMA_NAME, "one")
    add_constraints_to_things(SCHEMA2_NAME, "two")

    with_schema_search_path("#{SCHEMA_NAME}, #{SCHEMA2_NAME}") do
      assert_equal ["things_fk_one"], @connection.foreign_keys(TABLE_NAME).map(&:name)
      assert_equal ["things_check_one"], @connection.check_constraints(TABLE_NAME).map(&:name)
      assert_equal ["things_unique_one"], @connection.unique_constraints(TABLE_NAME).map(&:name)
      assert_equal ["things_exclusion_one"], @connection.exclusion_constraints(TABLE_NAME).map(&:name)
    end

    with_schema_search_path("#{SCHEMA2_NAME}, #{SCHEMA_NAME}") do
      assert_equal ["things_fk_two"], @connection.foreign_keys(TABLE_NAME).map(&:name)
      assert_equal ["things_check_two"], @connection.check_constraints(TABLE_NAME).map(&:name)
      assert_equal ["things_unique_two"], @connection.unique_constraints(TABLE_NAME).map(&:name)
      assert_equal ["things_exclusion_two"], @connection.exclusion_constraints(TABLE_NAME).map(&:name)
    end
  end

  def test_pk_and_sequence_for_with_schema_specified
    pg_name = ActiveRecord::ConnectionAdapters::PostgreSQL::Name
    [
      %("#{SCHEMA_NAME}"."#{PK_TABLE_NAME}"),
      %("#{SCHEMA_NAME}"."#{UNMATCHED_PK_TABLE_NAME}")
    ].each do |given|
      pk, seq = @connection.pk_and_sequence_for(given)
      assert_equal "id", pk, "primary key should be found when table referenced as #{given}"
      assert_equal pg_name.new(SCHEMA_NAME, "#{PK_TABLE_NAME}_id_seq"), seq, "sequence name should be found when table referenced as #{given}" if given == %("#{SCHEMA_NAME}"."#{PK_TABLE_NAME}")
      assert_equal pg_name.new(SCHEMA_NAME, UNMATCHED_SEQUENCE_NAME), seq, "sequence name should be found when table referenced as #{given}" if given == %("#{SCHEMA_NAME}"."#{UNMATCHED_PK_TABLE_NAME}")
    end
  end

  def test_current_schema
    {
      %('$user',public)                        => "public",
      SCHEMA_NAME                              => SCHEMA_NAME,
      %(#{SCHEMA2_NAME},#{SCHEMA_NAME},public) => SCHEMA2_NAME,
      %(public,#{SCHEMA2_NAME},#{SCHEMA_NAME}) => "public"
    }.each do |given, expect|
      with_schema_search_path(given) { assert_equal expect, @connection.current_schema }
    end
  end

  def test_prepared_statements_with_multiple_schemas
    [SCHEMA_NAME, SCHEMA2_NAME].each do |schema_name|
      with_schema_search_path schema_name do
        Thing5.create(id: 1, name: "thing inside #{SCHEMA_NAME}", email: "thing1@localhost", moment: Time.now)
      end
    end

    [SCHEMA_NAME, SCHEMA2_NAME].each do |schema_name|
      with_schema_search_path schema_name do
        assert_equal 1, Thing5.count
      end
    end
  end

  def test_schema_exists?
    {
      "public"     => true,
      SCHEMA_NAME  => true,
      SCHEMA2_NAME => true,
      "darkside"   => false
    }.each do |given, expect|
      assert_equal expect, @connection.schema_exists?(given)
    end
  end

  def test_reset_column_sequences!
    sequence_name = "#{SCHEMA_NAME}.#{UNMATCHED_SEQUENCE_NAME}"
    @connection.execute "SELECT setval('#{sequence_name}', 123)"
    assert_equal 124, @connection.select_value("SELECT nextval('#{sequence_name}')")
    @connection.reset_column_sequences!([["#{SCHEMA_NAME}.#{UNMATCHED_PK_TABLE_NAME}", "id", sequence_name, nil, 1]])
    assert_equal 1, @connection.select_value("SELECT nextval('#{sequence_name}')")
  end

  def test_reset_column_sequences_with_just_tables
    sequence_name = "#{SCHEMA_NAME}.#{UNMATCHED_SEQUENCE_NAME}"
    @connection.execute "SELECT setval('#{sequence_name}', 123)"
    assert_equal 124, @connection.select_value("SELECT nextval('#{sequence_name}')")
    @connection.reset_column_sequences!([["#{SCHEMA_NAME}.#{UNMATCHED_PK_TABLE_NAME}"]])
    assert_equal 1, @connection.select_value("SELECT nextval('#{sequence_name}')")
  end

  def test_reset_pk_sequence!
    sequence_name = "#{SCHEMA_NAME}.#{UNMATCHED_SEQUENCE_NAME}"
    @connection.execute "SELECT setval('#{sequence_name}', 123)"
    assert_equal 124, @connection.select_value("SELECT nextval('#{sequence_name}')")
    @connection.reset_pk_sequence!("#{SCHEMA_NAME}.#{UNMATCHED_PK_TABLE_NAME}")
    assert_equal 1, @connection.select_value("SELECT nextval('#{sequence_name}')")
  end

  def test_reset_column_sequences_with_quoted_schema
    @connection.execute('CREATE SCHEMA "Test_CamelSchema"')
    @connection.execute('CREATE TABLE "Test_CamelSchema".widgets (id serial primary key)')
    @connection.execute('INSERT INTO "Test_CamelSchema".widgets (id) VALUES (100)')

    @connection.reset_column_sequences!([['"Test_CamelSchema".widgets']])

    next_id = @connection.select_value(%Q{SELECT nextval(pg_get_serial_sequence('"Test_CamelSchema".widgets', 'id'))})
    assert_operator next_id.to_i, :>, 100
  ensure
    @connection.execute('DROP SCHEMA IF EXISTS "Test_CamelSchema" CASCADE')
  end

  def test_reset_pk_sequence_with_a_schema_qualified_name_on_the_search_path
    @connection.create_table("public.widgets_on_search_path")
    widget = Class.new(ActiveRecord::Base) { self.table_name = "public.widgets_on_search_path" }
    widget.create!(id: 100)

    @connection.reset_pk_sequence!(widget.table_name)

    assert_equal 101, widget.create!.id
  ensure
    @connection.drop_table("public.widgets_on_search_path", if_exists: true)
  end

  def test_set_pk_sequence
    table_name = "#{SCHEMA_NAME}.#{PK_TABLE_NAME}"
    _, sequence_name = @connection.pk_and_sequence_for table_name
    @connection.set_pk_sequence! table_name, 123
    assert_equal 124, @connection.select_value("SELECT nextval('#{sequence_name}')")
    @connection.reset_pk_sequence! table_name
  end

  def test_rename_index
    old_name = INDEX_A_NAME
    new_name = "#{old_name}_new"
    @connection.rename_index("#{SCHEMA_NAME}.#{TABLE_NAME}", old_name, new_name)
    assert_false @connection.index_name_exists?("#{SCHEMA_NAME}.#{TABLE_NAME}", old_name)
    assert_true @connection.index_name_exists?("#{SCHEMA_NAME}.#{TABLE_NAME}", new_name)
  end

  def test_dumping_schemas
    with_dump_schemas("test_schema,test_schema2,public") do
      output = dump_all_table_schema(/./)

      assert_no_match %r{create_schema "public"}, output
      assert_match %r{create_schema "test_schema"}, output
      assert_match %r{create_schema "test_schema2"}, output
    end
  end

  private
    def assert_internal_tables_kept_by_empty_all_tables(schema_search_path)
      schema_migration = @connection.pool.schema_migration
      internal_metadata = @connection.pool.internal_metadata

      with_schema_search_path(schema_search_path) do
        schema_migration.create_table
        schema_migration.create_version("1")
        internal_metadata.create_table_and_set_flags("test")

        @connection.empty_all_tables

        assert_equal ["1"], schema_migration.versions
        assert_equal "test", internal_metadata[:environment]
      ensure
        schema_migration.drop_table
        internal_metadata.drop_table
      end
    end

    def create_music_schema
      @connection.drop_schema "music", if_exists: true
      @connection.create_schema "music"
      @connection.execute <<~SQL
        CREATE TABLE music.albums (id serial primary key, deleted boolean default false);
        CREATE TABLE music.songs (id serial primary key);
        CREATE TABLE music.albums_songs (album_id integer, song_id integer);
      SQL
    end

    def add_constraints_to_things(schema_name, suffix)
      @connection.execute <<~SQL
        ALTER TABLE #{schema_name}.#{TABLE_NAME}
          ADD CONSTRAINT things_fk_#{suffix} FOREIGN KEY (id) REFERENCES #{schema_name}.#{PK_TABLE_NAME} (id),
          ADD CONSTRAINT things_check_#{suffix} CHECK (name IS NOT NULL),
          ADD CONSTRAINT things_unique_#{suffix} UNIQUE (email),
          ADD CONSTRAINT things_exclusion_#{suffix} EXCLUDE USING gist (tsrange(moment, moment) WITH &&)
      SQL
    end

    def columns(table_name)
      @connection.send(:column_definitions, table_name).map do |name, type, default|
        "#{name} #{type}" + (default ? " default #{default}" : "")
      end
    end

    def do_dump_index_tests_for_schema(this_schema_name, first_index_column_name, second_index_column_name, third_index_column_name, fourth_index_column_name)
      with_schema_search_path(this_schema_name) do
        indexes = @connection.indexes(TABLE_NAME).sort_by(&:name)
        assert_equal 5, indexes.size

        index_a, index_b, index_c, index_d, index_e = indexes

        do_dump_index_assertions_for_one_index(index_a, INDEX_A_NAME, first_index_column_name)
        do_dump_index_assertions_for_one_index(index_b, INDEX_B_NAME, second_index_column_name)
        do_dump_index_assertions_for_one_index(index_d, INDEX_D_NAME, third_index_column_name)
        do_dump_index_assertions_for_one_index(index_e, INDEX_E_NAME, fourth_index_column_name)

        assert_equal :btree, index_a.using
        assert_equal :btree, index_b.using
        assert_equal :gin,   index_c.using
        assert_equal :btree, index_d.using
        assert_equal :gin,   index_e.using

        assert_equal :desc,  index_d.orders
      end
    end

    def do_dump_index_assertions_for_one_index(this_index, this_index_name, this_index_column)
      assert_equal TABLE_NAME, this_index.table
      assert_equal 1, this_index.columns.size
      assert_equal this_index_column, this_index.columns[0]
      assert_equal this_index_name, this_index.name
    end

    def bind_param(value)
      ActiveRecord::Relation::QueryAttribute.new(nil, value, ActiveRecord::Type::Value.new)
    end

    def create_partitioned_table
      @connection.execute "CREATE TABLE #{SCHEMA_NAME}.\"#{PARTITIONED_TABLE}\" (city_id integer not null, logdate date not null) PARTITION BY LIST (city_id)"
    end

    def create_partitioned_table_index
      @connection.execute "CREATE INDEX #{PARTITIONED_TABLE_INDEX} ON #{SCHEMA_NAME}.#{PARTITIONED_TABLE} (logdate, city_id)"
    end
end

class SchemaForeignKeyTest < ActiveRecord::PostgreSQLTestCase
  include SchemaDumpingHelper
  include PGSchemaHelper

  setup do
    @connection = ActiveRecord::Base.lease_connection
    @connection.create_schema("my_schema")
  end

  teardown do
    @connection.drop_schema("my_schema", if_exists: true)
  end

  def test_dump_foreign_key_targeting_different_schema
    @connection.create_table "my_schema.trains" do |t|
      t.string :name
    end
    @connection.create_table "wagons" do |t|
      t.integer :train_id
    end
    @connection.add_foreign_key "wagons", "my_schema.trains"
    output = dump_table_schema "wagons"
    assert_match %r{\s+add_foreign_key "wagons", "my_schema\.trains"$}, output
  ensure
    @connection.drop_table "wagons", if_exists: true
    @connection.drop_table "my_schema.trains", if_exists: true
  end

  def test_create_foreign_key_same_schema
    @connection.create_table "my_schema.trains"
    @connection.create_table "my_schema.wagons" do |t|
      t.integer :train_id
    end
    @connection.add_foreign_key "my_schema.wagons", "my_schema.trains"
    assert_true @connection.foreign_key_exists?("my_schema.wagons", "my_schema.trains")
  end

  def test_create_foreign_key_different_schemas
    @connection.create_schema "my_other_schema"
    @connection.create_table "my_schema.trains"
    @connection.create_table "my_other_schema.wagons" do |t|
      t.integer :train_id
    end
    @connection.add_foreign_key "my_other_schema.wagons", "my_schema.trains"
    assert_true @connection.foreign_key_exists?("my_other_schema.wagons", "my_schema.trains")
  ensure
    @connection.drop_schema "my_other_schema", if_exists: true
  end

  def test_remove_foreign_key_when_target_is_on_the_search_path
    @connection.create_table "my_schema.trains"
    @connection.create_table "wagons" do |t|
      t.integer :train_id
    end
    @connection.add_foreign_key "wagons", "my_schema.trains"

    with_schema_search_path("public,my_schema") do
      @connection.remove_foreign_key "wagons", to_table: "my_schema.trains"
      assert_empty @connection.foreign_keys("wagons")
    end
  ensure
    @connection.drop_table "wagons", if_exists: true
  end

  def test_foreign_key_exists_when_target_name_needs_quoting
    @connection.create_table "my_schema.Trains"
    @connection.create_table "wagons" do |t|
      t.integer :train_id
    end
    @connection.add_foreign_key "wagons", "my_schema.Trains", column: "train_id"

    ["public", "public,my_schema"].each do |search_path|
      with_schema_search_path(search_path) do
        assert @connection.foreign_key_exists?("wagons", "my_schema.Trains"), "search_path: #{search_path}"
      end
    end
  ensure
    @connection.drop_table "wagons", if_exists: true
  end

  def test_foreign_key_exists_when_default_column_references_another_table
    @connection.create_table "my_schema.trains"
    @connection.create_table "my_schema.engines"
    @connection.create_table "wagons" do |t|
      t.integer :train_id
      t.integer :previous_train_id
    end
    @connection.add_foreign_key "wagons", "my_schema.engines", column: "train_id"
    @connection.add_foreign_key "wagons", "my_schema.trains", column: "previous_train_id"

    assert @connection.foreign_key_exists?("wagons", "my_schema.trains")
  ensure
    @connection.drop_table "wagons", if_exists: true
  end

  def test_foreign_key_does_not_match_a_same_named_table_in_another_schema
    @connection.create_table "my_schema.trains"
    @connection.create_table "public.trains"
    @connection.create_table "wagons" do |t|
      t.integer :train_id
    end
    @connection.add_foreign_key "wagons", "my_schema.trains"

    with_schema_search_path("my_schema,public") do
      assert @connection.foreign_key_exists?("wagons", to_table: "my_schema.trains")
      assert_not @connection.foreign_key_exists?("wagons", to_table: "public.trains")
    end
  ensure
    @connection.drop_table "wagons", if_exists: true
    @connection.drop_table "public.trains", if_exists: true
  end
end

class SchemaIndexOpclassTest < ActiveRecord::PostgreSQLTestCase
  include SchemaDumpingHelper
  include PGSchemaHelper

  setup do
    @connection = ActiveRecord::Base.lease_connection
    @connection.create_table "trains" do |t|
      t.string :name
      t.string :position
      t.text :description
    end
  end

  teardown do
    @connection.drop_table "trains", if_exists: true
  end

  def test_string_opclass_is_dumped
    @connection.execute "CREATE INDEX trains_name_and_description ON trains USING btree(name text_pattern_ops, description text_pattern_ops)"

    output = dump_table_schema "trains"

    assert_match(/opclass: :text_pattern_ops/, output)
  end

  def test_non_default_opclass_is_dumped
    @connection.execute "CREATE INDEX trains_name_and_description ON trains USING btree(name, description text_pattern_ops)"

    output = dump_table_schema "trains"

    assert_match(/opclass: \{ description: :text_pattern_ops \}/, output)
  end

  def test_opclass_class_parsing_on_non_reserved_and_cannot_be_function_or_type_keyword
    @connection.enable_extension("pg_trgm")
    @connection.execute "CREATE INDEX trains_position ON trains USING gin(position gin_trgm_ops)"
    @connection.execute "CREATE INDEX trains_name_and_position ON trains USING btree(name, position text_pattern_ops)"

    output = dump_table_schema "trains"

    assert_match(/opclass: :gin_trgm_ops/, output)
    assert_match(/opclass: \{ position: :text_pattern_ops \}/, output)
  end

  def test_opclass_class_parsing_from_another_schema
    @connection.create_schema("test_schema")
    @connection.enable_extension("pg_trgm", schema: "test_schema")
    @connection.execute "CREATE INDEX trains_position ON trains USING gin(position test_schema.gin_trgm_ops)"

    with_dump_schemas(:schema_search_path) do
      with_schema_search_path("public,test_schema") do
        output = dump_table_schema "trains"

        assert_match(/opclass: :gin_trgm_ops/, output)
      end
    end
  ensure
    @connection.drop_schema("test_schema")
  end
end

class SchemaIndexDefinitionRoundTripTest < ActiveRecord::PostgreSQLTestCase
  include SchemaDumpingHelper

  setup do
    @connection = ActiveRecord::Base.lease_connection
    @connection.create_table "trains" do |t|
      t.string :name
      t.string :position
      t.integer "a,b"
    end
  end

  teardown do
    @connection.drop_table "trains", if_exists: true
  end

  def test_expression_containing_a_where_clause_is_dumped
    assert_index_round_trip "CREATE INDEX trains_index ON trains (coalesce(name, ') WHERE ('))"

    index = @connection.indexes("trains").first
    assert_equal "COALESCE(name, ') WHERE ('::character varying)", index.columns
    assert_nil index.where
  end

  def test_expression_containing_an_include_clause_is_dumped
    assert_index_round_trip "CREATE INDEX trains_index ON trains (coalesce(name, ') INCLUDE (x'))"
  end

  def test_collation_is_dumped
    assert_index_round_trip 'CREATE INDEX trains_index ON trains (name COLLATE "C" DESC)'
  end

  def test_included_columns_are_read_from_the_catalog
    skip unless @connection.supports_index_include?

    assert_index_round_trip 'CREATE INDEX trains_index ON trains (name) INCLUDE (name, "a,b")'
  end

  def test_storage_parameters_do_not_break_the_index_definition
    skip unless @connection.supports_index_include?

    @connection.execute "CREATE INDEX trains_include ON trains (name DESC) INCLUDE (position) WITH (fillfactor = 70)"
    @connection.execute "CREATE INDEX trains_expression ON trains (lower(name)) WITH (fillfactor = 80) WHERE position IS NOT NULL"

    indexes = @connection.indexes("trains").index_by(&:name)
    include_index, expression_index = indexes.values_at("trains_include", "trains_expression")
    assert_equal ["name"], include_index.columns
    assert_equal :desc, include_index.orders
    assert_equal ["position"], include_index.include
    assert_equal "fillfactor='70'", include_index.storage_parameters
    assert_equal "lower((name)::text)", expression_index.columns
    assert_equal '("position" IS NOT NULL)', expression_index.where
    assert_equal "fillfactor='80'", expression_index.storage_parameters
  end

  private
    def assert_index_round_trip(sql)
      @connection.execute sql
      definition = index_definition("trains_index")

      line = dump_table_schema("trains")[/^\s*t\.index (.*)$/, 1]
      @connection.remove_index "trains", name: "trains_index"
      @connection.instance_eval("add_index 'trains', #{line}", __FILE__, __LINE__)

      assert_equal definition, index_definition("trains_index")
      line
    end

    def index_definition(name)
      @connection.select_value("SELECT pg_get_indexdef(#{@connection.quote(name)}::regclass)")
    end
end

class SchemaIndexNullsOrderTest < ActiveRecord::PostgreSQLTestCase
  include SchemaDumpingHelper

  setup do
    @connection = ActiveRecord::Base.lease_connection
    @connection.create_table "trains" do |t|
      t.string :name
      t.text :description
    end
  end

  teardown do
    @connection.drop_table "trains", if_exists: true
  end

  def test_nulls_order_is_dumped
    @connection.execute "CREATE INDEX trains_name_and_description ON trains USING btree(name NULLS FIRST, description)"
    output = dump_table_schema "trains"
    assert_match(/order: \{ name: "NULLS FIRST" \}/, output)
  end

  def test_non_default_order_with_nulls_is_dumped
    @connection.execute "CREATE INDEX trains_name_and_desc ON trains USING btree(name DESC NULLS LAST, description)"
    output = dump_table_schema "trains"
    assert_match(/order: \{ name: "DESC NULLS LAST" \}/, output)
  end
end

class DefaultsUsingMultipleSchemasAndDomainTest < ActiveRecord::PostgreSQLTestCase
  setup do
    @connection = ActiveRecord::Base.lease_connection
    @connection.drop_schema "schema_1", if_exists: true
    @connection.execute "CREATE SCHEMA schema_1"
    @connection.execute "CREATE DOMAIN schema_1.text AS text"
    @connection.execute "CREATE DOMAIN schema_1.varchar AS varchar"
    @connection.execute "CREATE DOMAIN schema_1.bpchar AS bpchar"

    @old_search_path = @connection.schema_search_path
    @connection.schema_search_path = "schema_1, pg_catalog"
    @connection.create_table "defaults" do |t|
      t.text "text_col", default: "some value"
      t.string "string_col", default: "some value"
      t.decimal "decimal_col", default: "3.14159265358979323846"
    end
    Default.reset_column_information
  end

  teardown do
    @connection.schema_search_path = @old_search_path
    @connection.drop_schema "schema_1", if_exists: true
    Default.reset_column_information
  end

  def test_text_defaults_in_new_schema_when_overriding_domain
    assert_equal "some value", Default.new.text_col, "Default of text column was not correctly parsed"
  end

  def test_string_defaults_in_new_schema_when_overriding_domain
    assert_equal "some value", Default.new.string_col, "Default of string column was not correctly parsed"
  end

  def test_decimal_defaults_in_new_schema_when_overriding_domain
    assert_equal BigDecimal("3.14159265358979323846"), Default.new.decimal_col, "Default of decimal column was not correctly parsed"
  end

  def test_bpchar_defaults_in_new_schema_when_overriding_domain
    @connection.execute "ALTER TABLE defaults ADD bpchar_col bpchar DEFAULT 'some value'"
    Default.reset_column_information
    assert_equal "some value", Default.new.bpchar_col, "Default of bpchar column was not correctly parsed"
  end

  def test_text_defaults_after_updating_column_default
    @connection.execute "ALTER TABLE defaults ALTER COLUMN text_col SET DEFAULT 'some text'::schema_1.text"
    assert_equal "some text", Default.new.text_col, "Default of text column was not correctly parsed after updating default using '::text' since postgreSQL will add parens to the default in db"
  end

  def test_default_containing_quote_and_colons
    @connection.execute "ALTER TABLE defaults ALTER COLUMN string_col SET DEFAULT 'foo''::bar'"
    assert_equal "foo'::bar", Default.new.string_col
  end
end

class SchemaWithDotsTest < ActiveRecord::PostgreSQLTestCase
  include PGSchemaHelper

  setup do
    @connection = ActiveRecord::Base.lease_connection
    @connection.create_schema "my.schema"
  end

  teardown do
    @connection.drop_schema "my.schema", if_exists: true
  end

  test "rename_table" do
    with_schema_search_path('"my.schema"') do
      @connection.create_table :posts
      @connection.rename_table :posts, :articles
      assert_equal ["articles"], @connection.tables
    end
  end

  test "Active Record basics" do
    with_schema_search_path('"my.schema"') do
      @connection.create_table :articles do |t|
        t.string :title
      end
      article_class = Class.new(ActiveRecord::Base) do
        self.table_name = '"my.schema".articles'
      end

      article_class.create!(title: "zOMG, welcome to my blorgh!")
      welcome_article = article_class.last
      assert_equal "zOMG, welcome to my blorgh!", welcome_article.title
    end
  end
end

class SchemaJoinTablesTest < ActiveRecord::PostgreSQLTestCase
  def setup
    @connection = ActiveRecord::Base.lease_connection
    @connection.create_schema("test_schema")
  end

  def teardown
    @connection.drop_schema("test_schema", if_exists: true)
  end

  def test_create_join_table
    @connection.create_join_table("test_schema.posts", "test_schema.comments")
    assert @connection.table_exists?("test_schema.comments_posts")
    columns = @connection.columns("test_schema.comments_posts").map(&:name)
    assert_equal ["comment_id", "post_id"], columns.sort

    @connection.drop_join_table("test_schema.posts", "test_schema.comments")
    assert_not @connection.table_exists?("test_schema.comments_posts")
  end
end

class SchemaIndexIncludeColumnsTest < ActiveRecord::PostgreSQLTestCase
  include SchemaDumpingHelper

  def test_schema_dumps_index_included_columns
    index_definition = dump_table_schema("companies").split(/\n/).grep(/t\.index.*company_include_index/).first.strip
    if ActiveRecord::Base.lease_connection.supports_index_include?
      assert_equal 't.index ["firm_id", "type"], name: "company_include_index", include: ["name", "account_id"]', index_definition
    else
      assert_equal 't.index ["firm_id", "type"], name: "company_include_index"', index_definition
    end
  end
end

class SchemaIndexNullsNotDistinctTest < ActiveRecord::PostgreSQLTestCase
  include SchemaDumpingHelper

  setup do
    @connection = ActiveRecord::Base.lease_connection
    @connection.create_table "trains" do |t|
      t.string :name
    end
  end

  teardown do
    @connection.drop_table "trains", if_exists: true
  end

  def test_nulls_not_distinct_is_dumped
    skip("current adapter doesn't support nulls not distinct") unless supports_nulls_not_distinct?

    @connection.execute "CREATE INDEX trains_name ON trains USING btree(name) NULLS NOT DISTINCT"

    output = dump_table_schema "trains"

    assert_match(/nulls_not_distinct: true/, output)
  end

  def test_nulls_distinct_is_dumped
    skip("current adapter doesn't support nulls not distinct") unless supports_nulls_not_distinct?

    @connection.execute "CREATE INDEX trains_name ON trains USING btree(name) NULLS DISTINCT"

    output = dump_table_schema "trains"

    assert_no_match(/nulls_not_distinct/, output)
  end

  def test_nulls_not_set_is_dumped
    @connection.execute "CREATE INDEX trains_name ON trains USING btree(name)"

    output = dump_table_schema "trains"

    assert_no_match(/nulls_not_distinct/, output)
  end
end

class SchemaCreateTableOptionsTest < ActiveRecord::PostgreSQLTestCase
  include SchemaDumpingHelper

  setup do
    @connection = ActiveRecord::Base.connection
  end

  teardown do
    @connection.drop_table "trains", if_exists: true
    @connection.drop_table "transportation_modes", if_exists: true
    @connection.drop_table "vehicles", if_exists: true
  end

  def test_list_partition_options_is_dumped
    options = "PARTITION BY LIST (kind)"

    @connection.create_table "trains", id: false, options: options do |t|
      t.string :name
      t.string :kind
    end

    output = dump_table_schema "trains"

    assert_match("options: \"#{options}\"", output)
  end

  def test_range_partition_options_is_dumped
    options = "PARTITION BY RANGE (created_at)"

    @connection.create_table "trains", id: false, options: options do |t|
      t.string :name
      t.datetime :created_at, null: false
    end

    output = dump_table_schema "trains"

    assert_match("options: \"#{options}\"", output)
  end

  def test_table_options_are_only_read_for_base_tables
    @connection.create_table "trains" do |t|
      t.string :name
    end
    @connection.execute "CREATE VIEW train_names AS SELECT name FROM trains"
    @connection.execute "COMMENT ON VIEW train_names IS 'not a table'"

    assert_empty @connection.table_options("train_names")
  ensure
    @connection.execute "DROP VIEW IF EXISTS train_names"
  end

  def test_inherited_table_options_is_dumped
    @connection.create_table "transportation_modes" do |t|
      t.string :name
      t.string :kind
    end

    options = "INHERITS (transportation_modes)"

    @connection.create_table "trains", options: options

    output = dump_table_schema "trains"

    assert_match("options: \"#{options}\"", output)
  end

  def test_multiple_inherited_table_options_is_dumped
    @connection.create_table "vehicles" do |t|
      t.string :name
    end

    @connection.create_table "transportation_modes" do |t|
      t.string :kind
    end

    options = "INHERITS (vehicles, transportation_modes)"

    @connection.create_table "trains", options: options

    output = dump_table_schema "trains"

    assert_match("options: \"#{options}\"", output)
  end

  def test_inherited_table_options_from_a_schema_off_the_search_path_is_dumped
    @connection.create_schema "transportation"
    @connection.create_table "transportation.transportation_modes" do |t|
      t.string :kind
    end

    options = "INHERITS (transportation.transportation_modes)"

    @connection.create_table "trains", options: options

    output = dump_table_schema "trains"

    assert_match("options: \"#{options}\"", output)
  ensure
    @connection.drop_table "trains", if_exists: true
    @connection.drop_schema "transportation", if_exists: true
  end

  def test_no_partition_options_are_dumped
    @connection.create_table "trains" do |t|
      t.string :name
    end

    output = dump_table_schema "trains"

    assert_no_match("options:", output)
  end
end

class DumpSchemasTest < ActiveRecord::PostgreSQLTestCase
  include SchemaDumpingHelper
  include PGSchemaHelper

  def setup
    @connection = ActiveRecord::Base.connection
    @connection.create_schema("test_schema")
    @connection.create_schema("test_schema2")
    @connection.create_enum("test_schema.test_enum_in_test_schema", ["foo", "bar"])
    @connection.create_enum("test_enum_in_public", ["foo", "bar"])
    @connection.create_table("test_schema.test_table")
    @connection.create_table("test_schema.test_table2") do |t|
      t.integer "test_table_id"
      t.foreign_key "test_schema.test_table"
    end
    # Create a table in test_schema2 and a table in test_schema with a cross-schema foreign key
    @connection.create_table("test_schema2.referenced_table")
    @connection.create_table("test_schema.cross_schema_fk_table") do |t|
      t.integer "referenced_table_id"
      t.foreign_key "test_schema2.referenced_table"
    end
  end

  def teardown
    @connection.drop_schema("test_schema")
    @connection.drop_schema("test_schema2")
    @connection.drop_enum("test_enum_in_public")
  end

  def test_schema_dump_with_dump_schemas_all
    with_dump_schemas(:all) do
      output = dump_all_table_schema

      assert_includes output, 'create_schema "test_schema"'
      assert_not_includes output, 'create_schema "public"'
      assert_includes output, 'create_enum "test_schema.test_enum_in_test_schema"'
      assert_includes output, 'create_enum "test_enum_in_public"'
      assert_not_includes output, 'create_enum "public.test_enum_in_public"'
      assert_includes output, 'create_table "test_schema.test_table"'
      assert_includes output, 'create_table "authors"'
      assert_not_includes output, 'create_table "public.authors"'
      assert_includes output, 'add_foreign_key "test_schema.test_table2", "test_schema.test_table"'
      assert_includes output, 'add_foreign_key "authors", "author_addresses"'
      assert_not_includes output, 'add_foreign_key "public.authors", "public.author_addresses"'
    end
  end

  def test_schema_dump_with_dump_schemas_string
    with_dump_schemas("test_schema") do
      output = dump_all_table_schema

      assert_includes output, 'create_schema "test_schema"'
      assert_not_includes output, 'create_schema "public"'
      assert_includes output, 'create_enum "test_enum_in_test_schema"'
      assert_not_includes output, "test_enum_in_public"
      assert_includes output, 'create_table "test_table"'
      assert_not_includes output, 'create table "authors"'
      assert_includes output, 'add_foreign_key "test_table2", "test_table"'
      assert_not_includes output, 'add_foreign_key "authors", "author_addresses"'
    end
  end

  def test_schema_dump_with_dump_schemas_schema_search_path
    with_dump_schemas(:schema_search_path) do
      with_schema_search_path("'$user',test_schema2,test_schema") do
        output = dump_all_table_schema

        assert_includes output, 'create_schema "test_schema"'
        assert_includes output, 'create_schema "test_schema2"'
        assert_not_includes output, 'create_schema "public"'
        assert_includes output, 'create_enum "test_schema.test_enum_in_test_schema"'
        assert_not_includes output, "test_enum_in_public"
        assert_includes output, 'create_table "test_schema.test_table"'
        assert_includes output, 'create_table "referenced_table"'
        assert_not_includes output, 'create_table "test_schema2.referenced_table"'
        assert_not_includes output, 'create_table "authors"'
        assert_includes output, 'add_foreign_key "test_schema.test_table2", "test_schema.test_table"'
        assert_includes output, 'add_foreign_key "test_schema.cross_schema_fk_table", "test_schema2.referenced_table"'
        assert_not_includes output, "author_addresses"
      end
    end
  end

  def test_schema_dump_with_cross_schema_foreign_key
    with_dump_schemas(:all) do
      output = dump_all_table_schema

      assert_includes output, 'add_foreign_key "test_schema.cross_schema_fk_table", "test_schema2.referenced_table"'
      assert_not_includes output, 'add_foreign_key "test_schema.cross_schema_fk_table", "test_schema.test_schema2.referenced_table"'
    end
  end

  def test_schema_dump_with_unvalidated_check_constraint
    @connection.create_table("test_schema.products") do |t|
      t.integer "price"
      t.check_constraint "price < 100", name: "valid_check"
    end
    @connection.add_check_constraint("test_schema.products", "price > 0", name: "invalid_check", validate: false)

    with_dump_schemas(:all) do
      output = dump_all_table_schema

      assert_includes output, 'add_check_constraint "test_schema.products", "price > 0", name: "invalid_check", validate: false'
      assert_includes output, 't.check_constraint "price < 100", name: "valid_check"'
    end

    with_dump_schemas("test_schema") do
      assert_includes dump_all_table_schema, 'add_check_constraint "products", "price > 0", name: "invalid_check", validate: false'
    end

    with_dump_schemas(:all) do
      with_schema_search_path("test_schema") do
        assert_includes dump_all_table_schema, 'add_check_constraint "products", "price > 0", name: "invalid_check", validate: false'
      end
    end
  end
end
