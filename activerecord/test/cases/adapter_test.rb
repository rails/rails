# frozen_string_literal: true

require "cases/helper"
require "support/connection_helper"
require "models/book"
require "models/post"
require "models/author"
require "models/event"
require "models/arunit2_model"

module ActiveRecord
  class AdapterTest < ActiveRecord::TestCase
    skip_under_ractor_proxy :test_indexes,
      :test_remove_index_when_name_and_wrong_column_name_specified,
      :test_remove_index_when_name_and_wrong_column_name_specified_positional_argument

    def setup
      @connection = ActiveRecord::Base.lease_connection
      @connection.materialize_transactions
    end

    def test_type_map_is_ractor_shareable
      # This is testing internals. Please feel free to remove this test
      # or change it when internals change. The point is to make sure
      # the type map is Ractor shareable.
      @connection.tables.each do |table|
        @connection.columns(table).each do |column|
          assert_ractor_shareable @connection.send(:lookup_cast_type, column.sql_type)
        end
      end
    end

    ##
    # PostgreSQL does not support null bytes in strings
    unless current_adapter?(:PostgreSQLAdapter) ||
        (current_adapter?(:SQLite3Adapter) && !ActiveRecord::Base.lease_connection.prepared_statements)
      def test_update_prepared_statement
        b = Book.create(name: "my \x00 book")
        b.reload
        assert_equal "my \x00 book", b.name
        b.update(name: "my other \x00 book")
        b.reload
        assert_equal "my other \x00 book", b.name
      end
    end

    def test_create_record_with_pk_as_zero
      Book.create(id: 0)
      assert_equal 0, Book.find(0).id
      assert_nothing_raised { Book.destroy(0) }
    end

    def test_valid_column
      @connection.native_database_types.each_key do |type|
        assert @connection.valid_type?(type)
        assert main_ractor_connection(@connection).class.valid_type?(type)
      end
    end

    def test_invalid_column
      assert_not @connection.valid_type?(:foobar)
      assert_not main_ractor_connection(@connection).class.valid_type?(:foobar)
    end

    def test_tables
      tables = @connection.tables
      assert_includes tables, "accounts"
      assert_includes tables, "authors"
      assert_includes tables, "tasks"
      assert_includes tables, "topics"
    end

    def test_table_exists?
      assert @connection.table_exists?("accounts")
      assert @connection.table_exists?(:accounts)
      assert_not @connection.table_exists?("nonexistingtable")
      assert_not @connection.table_exists?("'")
      assert_not @connection.table_exists?(nil)
    end

    def test_data_sources
      data_sources = @connection.data_sources
      assert_includes data_sources, "accounts"
      assert_includes data_sources, "authors"
      assert_includes data_sources, "tasks"
      assert_includes data_sources, "topics"
    end

    def test_data_source_exists?
      assert @connection.data_source_exists?("accounts")
      assert @connection.data_source_exists?(:accounts)
      assert_not @connection.data_source_exists?("nonexistingtable")
      assert_not @connection.data_source_exists?("'")
      assert_not @connection.data_source_exists?(nil)
    end

    def test_indexes
      idx_name = "accounts_idx"

      indexes = @connection.indexes("accounts")
      assert_empty indexes

      @connection.add_index :accounts, :firm_id, name: idx_name
      indexes = @connection.indexes("accounts")
      assert_equal "accounts", indexes.first.table
      assert_equal idx_name, indexes.first.name
      assert_not indexes.first.unique
      assert_equal ["firm_id"], indexes.first.columns
    ensure
      @connection.remove_index(:accounts, name: idx_name) rescue nil
    end

    def test_returns_empty_indexes_for_non_existing_table
      assert_equal [], @connection.indexes("nonexistingtable")
    end

    def test_remove_index_when_name_and_wrong_column_name_specified
      index_name = "accounts_idx"

      @connection.add_index :accounts, :firm_id, name: index_name
      assert_raises ArgumentError do
        @connection.remove_index :accounts, name: index_name, column: :wrong_column_name
      end
    ensure
      @connection.remove_index(:accounts, name: index_name)
    end

    def test_remove_index_when_name_and_wrong_column_name_specified_positional_argument
      index_name = "accounts_idx"

      @connection.add_index :accounts, :firm_id, name: index_name
      assert_raises ArgumentError do
        @connection.remove_index :accounts, :wrong_column_name, name: index_name
      end
    ensure
      @connection.remove_index(:accounts, name: index_name)
    end

    def test_current_database
      if @connection.respond_to?(:current_database)
        assert_equal ARTest.test_configuration_hashes["arunit"]["database"], @connection.current_database
      else
        skip
      end
    end

    test "#exec_query queries with no result set return an empty ActiveRecord::Result" do
      result = @connection.exec_query "INSERT INTO subscribers(nick) VALUES('me')"
      assert_kind_of(ActiveRecord::Result, result)
      assert_empty result.rows
      assert_empty result.columns
    end

    test "#exec_query queries with an empty result set still return the columns" do
      result = @connection.exec_query "SELECT * FROM subscribers WHERE 1=0"
      assert_kind_of(ActiveRecord::Result, result)
      assert_empty result.rows
      assert_not_empty result.columns
    end

    test "#exec_query queries return an ActiveRecord::Result with affected rows" do
      result = @connection.exec_query "INSERT INTO subscribers(nick, name) VALUES('me', 'me'), ('you', 'you')"
      assert_equal 2, result.affected_rows

      update_result = @connection.exec_query "UPDATE subscribers SET name = 'you' WHERE name = 'me'"
      assert_equal 1, update_result.affected_rows

      select_result = @connection.exec_query "SELECT * FROM subscribers"
      assert_not_equal update_result.affected_rows, select_result.affected_rows

      result = @connection.exec_query "DELETE FROM subscribers WHERE name = 'you'"
      assert_equal 2, result.affected_rows

      result = @connection.exec_query "DELETE FROM subscribers WHERE name = 'you'"
      assert_equal 0, result.affected_rows
    end

    if current_adapter?(:Mysql2Adapter, :TrilogyAdapter)
      def test_charset
        assert_not_nil @connection.charset
        assert_not_equal "character_set_database", @connection.charset
        assert_equal @connection.show_variable("character_set_database"), @connection.charset
      end

      def test_collation
        assert_not_nil @connection.collation
        assert_not_equal "collation_database", @connection.collation
        assert_equal @connection.show_variable("collation_database"), @connection.collation
      end

      def test_show_nonexistent_variable_returns_nil
        assert_nil @connection.show_variable("foo_bar_baz")
      end

      def test_not_specifying_database_name_for_cross_database_selects
        assert_nothing_raised do
          db_config = ActiveRecord::Base.configurations.configs_for(env_name: "arunit", name: "primary")
          ActiveRecord::Base.establish_connection(db_config.configuration_hash.except(:database))

          config = ARTest.test_configuration_hashes
          ActiveRecord::Base.lease_connection.execute(
            "SELECT #{config['arunit']['database']}.pirates.*, #{config['arunit2']['database']}.courses.* " \
            "FROM #{config['arunit']['database']}.pirates, #{config['arunit2']['database']}.courses"
          )
        end
      ensure
        ActiveRecord::Base.establish_connection :arunit
      end
    end

    unless in_memory_db? || current_adapter?(:TrilogyAdapter)
      def test_disable_prepared_statements
        original_prepared_statements = ActiveRecord.disable_prepared_statements
        db_config = ActiveRecord::Base.configurations.configs_for(env_name: "arunit", name: "primary")
        ActiveRecord::Base.establish_connection(db_config.configuration_hash.merge(prepared_statements: true))

        assert_predicate ActiveRecord::Base.lease_connection, :prepared_statements?

        ActiveRecord.disable_prepared_statements = true
        ActiveRecord::Base.remove_connection
        ActiveRecord::Base.establish_connection(db_config.configuration_hash.merge(prepared_statements: true))
        assert_not_predicate ActiveRecord::Base.lease_connection, :prepared_statements?
      ensure
        ActiveRecord.disable_prepared_statements = original_prepared_statements
        ActiveRecord::Base.establish_connection :arunit
      end
    end

    unless current_adapter?(:TrilogyAdapter)
      def test_statement_limit_must_be_greater_than_zero_with_prepared_statements
        db_config = ActiveRecord::Base.configurations.configs_for(env_name: "arunit", name: "primary")

        [0, "0", -1, "-1"].each do |statement_limit|
          config = db_config.configuration_hash.merge(statement_limit: statement_limit)

          error = assert_raises(ArgumentError) { db_config.adapter_class.new(config.merge(prepared_statements: true)) }
          assert_match "prepared_statements: false", error.message

          assert_not_predicate db_config.adapter_class.new(config.merge(prepared_statements: false)), :prepared_statements?
        end
      end
    end

    def test_table_alias
      def @connection.test_table_alias_length() 10; end
      class << @connection
        alias_method :old_table_alias_length, :table_alias_length
        alias_method :table_alias_length,     :test_table_alias_length
      end

      assert_equal "posts",      @connection.table_alias_for("posts")
      assert_equal "posts_comm", @connection.table_alias_for("posts_comments")
      assert_equal "dbo_posts",  @connection.table_alias_for("dbo.posts")

      class << @connection
        remove_method :table_alias_length
        alias_method :table_alias_length, :old_table_alias_length
      end
    end

    def test_uniqueness_violations_are_translated_to_specific_exception
      @connection.execute "INSERT INTO subscribers(nick) VALUES('me')"
      error = assert_raises(ActiveRecord::RecordNotUnique) do
        @connection.execute "INSERT INTO subscribers(nick) VALUES('me')"
      end

      assert_not_nil error.cause
    end

    def test_not_null_violations_are_translated_to_specific_exception
      error = assert_raises(ActiveRecord::NotNullViolation) do
        Post.create
      end

      assert_not_nil error.cause
    end

    unless current_adapter?(:SQLite3Adapter)
      def test_value_limit_violations_are_translated_to_specific_exception
        error = assert_raises(ActiveRecord::ValueTooLong) do
          Event.create(title: "abcdefgh")
        end

        assert_not_nil error.cause
      end

      def test_numeric_value_out_of_ranges_on_model_create_are_translated_to_specific_exception
        assert_raises(ActiveModel::RangeError) do
          Book.create(author_id: 9223372036854775808)
        end
      end

      def test_numeric_value_out_of_ranges_on_model_update_are_translated_to_specific_exception
        book = Book.create!
        assert_raises(ActiveModel::RangeError) do
          book.update(author_id: 9223372036854775808)
        end
      end

      def test_numeric_value_out_of_ranges_on_connection_insert_are_translated_to_specific_exception
        error = assert_raises(ActiveRecord::RangeError) do
          Book.lease_connection.insert("INSERT INTO books(author_id) VALUES (9223372036854775808)")
        end

        assert_not_nil error.cause
      end

      def test_numeric_value_out_of_ranges_on_connection_update_are_translated_to_specific_exception
        book = Book.create!
        error = assert_raises(ActiveRecord::RangeError) do
          Book.lease_connection.update("UPDATE books SET author_id = 9223372036854775808 WHERE id = #{book.id}")
        end

        assert_not_nil error.cause
      end
    end

    def test_exceptions_from_notifications_are_not_translated
      original_error = StandardError.new("This StandardError shouldn't get translated")
      subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") { raise original_error }
      actual_error = assert_raises(StandardError) do
        @connection.execute("SELECT * FROM posts")
      end
      assert_equal original_error, actual_error

    ensure
      ActiveSupport::Notifications.unsubscribe(subscriber) if subscriber
    end

    def test_database_related_exceptions_are_translated_to_statement_invalid
      error = assert_raises(ActiveRecord::StatementInvalid) do
        @connection.execute("This is a syntax error")
      end

      assert_instance_of ActiveRecord::StatementInvalid, error
      assert_kind_of Exception, error.cause
    end

    class MockDatabaseError < StandardError
      def result
        0
      end

      def error_number
        0
      end
    end

    def test_translated_exceptions_carry_their_cause_without_an_enclosing_rescue
      native = MockDatabaseError.new("boom")

      translated = @connection.send(:translate_exception_class, native, "SELECT 1", [])

      assert_kind_of ActiveRecord::StatementInvalid, translated
      assert_same native, translated.cause
    end

    def test_supports_datetime_with_precision_is_deprecated
      assert_deprecated(/supports_datetime_with_precision\?/, ActiveRecord.deprecator) do
        assert @connection.supports_datetime_with_precision?
      end
    end

    def test_select_all_always_return_activerecord_result
      result = @connection.select_all "SELECT * FROM posts"
      assert result.is_a?(ActiveRecord::Result)
    end

    if ActiveRecord::Base.lease_connection.prepared_statements
      def test_select_all_insert_update_delete_with_casted_binds
        binds = [Event.type_for_attribute("id").serialize(1)]
        bind_param = Arel::Nodes::BindParam.new(nil)

        id = assert_deprecated(/Passing `binds`/, ActiveRecord.deprecator) do
          @connection.insert("INSERT INTO events(id) VALUES (#{bind_param.to_sql})", nil, nil, nil, nil, binds)
        end
        assert_equal 1, id

        updated = assert_deprecated(/Passing `binds`/, ActiveRecord.deprecator) do
          @connection.update("UPDATE events SET title = 'foo' WHERE id = #{bind_param.to_sql}", nil, binds)
        end
        assert_equal 1, updated

        result = @connection.select_all("SELECT * FROM events WHERE id = #{bind_param.to_sql}", nil, binds)
        assert_equal({ "id" => 1, "title" => "foo" }, result.first)

        deleted = assert_deprecated(/Passing `binds`/, ActiveRecord.deprecator) do
          @connection.delete("DELETE FROM events WHERE id = #{bind_param.to_sql}", nil, binds)
        end
        assert_equal 1, deleted

        result = @connection.select_all("SELECT * FROM events WHERE id = #{bind_param.to_sql}", nil, binds)
        assert_nil result.first
      end

      def test_select_all_insert_update_delete_with_binds
        binds = [Relation::QueryAttribute.new("id", 1, Event.type_for_attribute("id"))]
        bind_param = Arel::Nodes::BindParam.new(nil)

        id = assert_deprecated(/Passing `binds`/, ActiveRecord.deprecator) do
          @connection.insert("INSERT INTO events(id) VALUES (#{bind_param.to_sql})", nil, nil, nil, nil, binds)
        end
        assert_equal 1, id

        updated = assert_deprecated(/Passing `binds`/, ActiveRecord.deprecator) do
          @connection.update("UPDATE events SET title = 'foo' WHERE id = #{bind_param.to_sql}", nil, binds)
        end
        assert_equal 1, updated

        result = @connection.select_all("SELECT * FROM events WHERE id = #{bind_param.to_sql}", nil, binds)
        assert_equal({ "id" => 1, "title" => "foo" }, result.first)

        deleted = assert_deprecated(/Passing `binds`/, ActiveRecord.deprecator) do
          @connection.delete("DELETE FROM events WHERE id = #{bind_param.to_sql}", nil, binds)
        end
        assert_equal 1, deleted

        result = @connection.select_all("SELECT * FROM events WHERE id = #{bind_param.to_sql}", nil, binds)
        assert_nil result.first
      end
    end

    def test_select_methods_passing_a_association_relation
      author = Author.create!(name: "john")
      Post.create!(author: author, title: "foo", body: "bar")
      query = author.posts.where(title: "foo").select(:title)
      assert_equal({ "title" => "foo" }, @connection.select_one(query))
      assert @connection.select_all(query).is_a?(ActiveRecord::Result)
      assert_equal "foo", @connection.select_value(query)
      assert_equal ["foo"], @connection.select_values(query)
    end

    def test_select_methods_passing_a_relation
      Post.create!(title: "foo", body: "bar")
      query = Post.where(title: "foo").select(:title)
      assert_equal({ "title" => "foo" }, @connection.select_one(query))
      assert @connection.select_all(query).is_a?(ActiveRecord::Result)
      assert_equal "foo", @connection.select_value(query)
      assert_equal ["foo"], @connection.select_values(query)
    end

    test "type_to_sql returns a String for unmapped types" do
      assert_equal "special_db_type", @connection.type_to_sql(:special_db_type)
    end

    test "inspect does not show secrets" do
      output = @connection.inspect

      assert_match(/ActiveRecord::ConnectionAdapters::[\w:]+:0x[\da-f]+ env_name="\w+" role=:writing>/, output)
    end

    private
      def assert_ractor_shareable(obj)
        # rubocop:disable Minitest/AssertWithExpectedArgument
        assert(Ractor.shareable?(obj), -> { "Expected #{obj} to be shareable, but it wasn't" })
        # rubocop:enable Minitest/AssertWithExpectedArgument
      end
  end

  class AdapterForeignKeyTest < ActiveRecord::TestCase
    self.use_transactional_tests = false

    fixtures :fk_test_has_pk

    def setup
      @connection = ActiveRecord::Base.lease_connection
    end

    def test_foreign_key_violations_are_translated_to_specific_exception_with_validate_false
      klass_has_fk = Class.new(ActiveRecord::Base) do
        self.table_name = "fk_test_has_fk"
      end

      error = assert_raises(ActiveRecord::InvalidForeignKey) do
        has_fk = klass_has_fk.new
        has_fk.fk_id = 1231231231
        has_fk.save(validate: false)
      end

      assert_not_nil error.cause
    end

    def test_foreign_key_violations_on_insert_are_translated_to_specific_exception
      error = assert_raises(ActiveRecord::InvalidForeignKey) do
        insert_into_fk_test_has_fk
      end

      assert_not_nil error.cause
    end

    def test_foreign_key_violations_on_delete_are_translated_to_specific_exception
      insert_into_fk_test_has_fk fk_id: 1

      error = assert_raises(ActiveRecord::InvalidForeignKey) do
        @connection.execute "DELETE FROM fk_test_has_pk WHERE pk_id = 1"
      end

      assert_not_nil error.cause
    end

    def test_disable_referential_integrity
      assert_nothing_raised do
        @connection.disable_referential_integrity do
          insert_into_fk_test_has_fk
          # should delete created record as otherwise disable_referential_integrity will try to enable constraints
          # after executed block and will fail (at least on Oracle)
          @connection.execute "DELETE FROM fk_test_has_fk"
        end
      end
    end

    private
      def insert_into_fk_test_has_fk(fk_id: 0)
        # Oracle adapter uses prefetched primary key values from sequence and passes them to connection adapter insert method
        if @connection.prefetch_primary_key?
          id_value = @connection.next_sequence_value(@connection.default_sequence_name("fk_test_has_fk", "id"))
          @connection.execute "INSERT INTO fk_test_has_fk (id,fk_id) VALUES (#{id_value},#{fk_id})"
        else
          @connection.execute "INSERT INTO fk_test_has_fk (fk_id) VALUES (#{fk_id})"
        end
      end
  end

  class AdapterTestWithoutTransaction < ActiveRecord::TestCase
    self.use_transactional_tests = false

    fixtures :posts, :authors, :author_addresses

    def setup
      @connection = ActiveRecord::Base.lease_connection
    end

    def test_insert_with_query_cache
      @connection.enable_query_cache!

      count = Post.count

      @connection.insert("INSERT INTO posts(title, body) VALUES ('', '')")

      assert_equal count + 1, Post.count
    ensure
      reset_fixtures("posts")
      @connection.disable_query_cache!
    end

    def test_truncate
      assert_operator Post.count, :>, 0

      @connection.truncate("posts")

      assert_equal 0, Post.count
    ensure
      reset_fixtures("posts")
    end

    def test_truncate_with_query_cache
      @connection.enable_query_cache!

      assert_operator Post.count, :>, 0

      @connection.truncate("posts")

      assert_equal 0, Post.count
    ensure
      reset_fixtures("posts")
      @connection.disable_query_cache!
    end

    def test_truncate_tables
      assert_operator Post.count, :>, 0
      assert_operator Author.count, :>, 0
      assert_operator AuthorAddress.count, :>, 0

      @connection.truncate_tables("author_addresses", "authors", "posts")

      assert_equal 0, Post.count
      assert_equal 0, Author.count
      assert_equal 0, AuthorAddress.count
    ensure
      reset_fixtures("posts", "authors", "author_addresses")
    end

    def test_truncate_tables_with_query_cache
      @connection.enable_query_cache!

      assert_operator Post.count, :>, 0
      assert_operator Author.count, :>, 0
      assert_operator AuthorAddress.count, :>, 0

      @connection.truncate_tables("author_addresses", "authors", "posts")

      assert_equal 0, Post.count
      assert_equal 0, Author.count
      assert_equal 0, AuthorAddress.count
    ensure
      reset_fixtures("posts", "authors", "author_addresses")
      @connection.disable_query_cache!
    end

    def test_empty_all_tables
      assert_operator Post.count, :>, 0
      assert_operator Author.count, :>, 0
      assert_operator AuthorAddress.count, :>, 0

      @connection.empty_all_tables

      assert_equal 0, Post.count
      assert_equal 0, Author.count
      assert_equal 0, AuthorAddress.count
    ensure
      reset_fixtures("posts", "authors", "author_addresses")
    end

    def test_empty_all_tables_with_query_cache
      @connection.enable_query_cache!

      assert_operator Post.count, :>, 0
      assert_operator Author.count, :>, 0
      assert_operator AuthorAddress.count, :>, 0

      @connection.empty_all_tables

      assert_equal 0, Post.count
      assert_equal 0, Author.count
      assert_equal 0, AuthorAddress.count
    ensure
      reset_fixtures("posts", "authors", "author_addresses")
      @connection.disable_query_cache!
    end

    # test resetting sequences in odd tables in PostgreSQL
    if ActiveRecord::Base.lease_connection.respond_to?(:reset_pk_sequence!)
      require "models/movie"
      require "models/subscriber"

      def test_reset_empty_table_with_custom_pk
        Movie.delete_all
        Movie.lease_connection.reset_pk_sequence! "movies"
        assert_equal 1, Movie.create(name: "fight club").id
      end

      def test_reset_table_with_non_integer_pk
        Subscriber.delete_all
        Subscriber.lease_connection.reset_pk_sequence! "subscribers"
        sub = Subscriber.new(name: "robert drake")
        sub.id = "bob drake"
        assert_nothing_raised { sub.save! }
      end
    end

    private
      def reset_fixtures(*fixture_names)
        ActiveRecord::FixtureSet.reset_cache
        # Pass all fixtures at once: on PostgreSQL 18.4+, switching back to `ENFORCED` checks
        # existing rows against the constraint, so loading child fixtures before parents
        # would raise a FK violation.
        ActiveRecord::FixtureSet.create_fixtures(FIXTURES_ROOT, fixture_names)
      end
  end

  class AdapterConnectionTest < ActiveRecord::TestCase
    include ConnectionHelper
    include ActiveRecord::TestCase::WaitForTestHelper

    unless in_memory_db?
      self.use_transactional_tests = false

      fixtures :posts, :authors, :author_addresses

      def setup
        @connection = ActiveRecord::Base.lease_connection
        assert_predicate @connection, :active?
      end

      def teardown
        @connection.reconnect!
        assert_predicate @connection, :active?
        assert_false @connection.transaction_open?
        assert_not raw_transaction_open?(@connection)
      end

      test "reconnect after a disconnect" do
        @connection.disconnect!
        assert_not_predicate @connection, :active?
        @connection.reconnect!
        assert_predicate @connection, :active?
      end

      test "materialized transaction state is reset after a reconnect" do
        @connection.begin_transaction
        assert_true @connection.transaction_open?
        @connection.materialize_transactions
        assert raw_transaction_open?(@connection)
        @connection.reconnect!
        assert_false @connection.transaction_open?
        assert_not raw_transaction_open?(@connection)
      end

      test "materialized transaction state can be restored after a reconnect" do
        @connection.begin_transaction
        assert_true @connection.transaction_open?
        @connection.materialize_transactions
        assert raw_transaction_open?(@connection)
        @connection.reconnect!(restore_transactions: true)
        assert_true @connection.transaction_open?
        assert raw_transaction_open?(@connection)
      end

      test "materialized transaction state is reset after a disconnect" do
        @connection.begin_transaction
        assert_true @connection.transaction_open?
        @connection.materialize_transactions
        assert raw_transaction_open?(@connection)
        @connection.disconnect!
        assert_false @connection.transaction_open?
      end

      test "unmaterialized transaction state is reset after a reconnect" do
        @connection.begin_transaction
        assert_true @connection.transaction_open?
        assert_not raw_transaction_open?(@connection)
        @connection.reconnect!
        assert_false @connection.transaction_open?
        assert_not raw_transaction_open?(@connection)
        @connection.materialize_transactions
        assert_not raw_transaction_open?(@connection)
      end

      test "unmaterialized transaction state can be restored after a reconnect" do
        @connection.begin_transaction
        assert_true @connection.transaction_open?
        assert_not raw_transaction_open?(@connection)
        @connection.reconnect!(restore_transactions: true)
        assert_true @connection.transaction_open?
        assert_not raw_transaction_open?(@connection)
        @connection.materialize_transactions
        assert raw_transaction_open?(@connection)
      end

      test "unmaterialized transaction state is reset after a disconnect" do
        @connection.begin_transaction
        assert_true @connection.transaction_open?
        assert_not raw_transaction_open?(@connection)
        @connection.disconnect!
        assert_false @connection.transaction_open?
      end

      test "active? detects remote disconnection" do
        remote_disconnect @connection
        assert_not_predicate @connection, :active?
      end

      test "active? on a 'clean' recently-used but now-failed connection detects but doesn't fix the problem" do
        remote_disconnect @connection
        @connection.clean! # this simulates a fresh checkout from the pool

        # Clean did not verify / fix the connection
        assert_not_predicate @connection, :active?

        # And nor did the above active? check
        assert_not_predicate @connection, :active?
      end

      test "verify! restores after remote disconnection" do
        remote_disconnect @connection
        @connection.verify!
        assert_predicate @connection, :active?
      end

      test "reconnect! restores after remote disconnection" do
        remote_disconnect @connection
        @connection.reconnect!
        assert_predicate @connection, :active?
      end

      test "querying a 'clean' long-failed connection restores and succeeds" do
        remote_disconnect @connection

        @connection.clean! # this simulates a fresh checkout from the pool

        # Backdate last activity to simulate a connection we haven't used in a while
        @connection.instance_variable_set(:@last_activity, Process.clock_gettime(Process::CLOCK_MONOTONIC) - 5.minutes)

        # Clean did not verify / fix the connection
        assert_not_predicate @connection, :active?

        # Because the connection hasn't been verified since checkout,
        # and the query cannot safely be retried, the connection will be
        # verified before querying.
        Post.delete_all

        assert_predicate @connection, :active?
      end

      test "querying a 'clean' recently-used but now-failed connection skips verification" do
        remote_disconnect @connection

        @connection.clean! # this simulates a fresh checkout from the pool

        # Because the query cannot be retried, and we (mistakenly) believe the
        # connection is still good, the query will fail. This is what we want,
        # because the alternative would be excessive reverification.
        assert_raises(ActiveRecord::AdapterError) do
          Post.delete_all
        end
      end

      test "an unverified connection is discarded rather than verified past the deadline" do
        connection = without_ractor_proxy { ActiveRecord::Base.connection_pool }.send(:new_connection)
        connection.connect!
        connection.instance_variable_set(:@verified, false)
        connection.instance_variable_set(:@last_activity, nil)

        connection.stub(:active?, -> { flunk "active? was called past the deadline" }) do
          ActiveSupport.stub(:deadline, ActiveSupport::Deadline.new(-1)) do
            assert_raises(ActiveRecord::DeadlineExceededError) do
              connection.execute("SELECT 1")
            end
          end
        end
        assert_not_predicate connection, :connected?
      ensure
        connection&.disconnect!
      end

      test "a deadline exceeded while restoring referential integrity discards the connection" do
        connection = without_ractor_proxy { ActiveRecord::Base.connection_pool }.send(:new_connection)
        connection.connect!
        deadline = ActiveSupport::Deadline.new(60)

        ActiveSupport.with_deadline(deadline) do
          connection.disable_referential_integrity do
            # As after a failed statement: the cleanup has to verify the connection first.
            connection.instance_variable_set(:@verified, false)
            connection.instance_variable_set(:@last_activity, nil)
            deadline.close
          end
        rescue ActiveRecord::DeadlineExceededError
          # MySQL skips its cleanup on an inactive connection instead.
        end

        if current_adapter?(:PostgreSQLAdapter) && !connection.supports_enforced_foreign_keys?
          # Its trigger path ignores the deadline.
          assert_predicate connection, :connected?
        else
          assert_not_predicate connection, :connected?
        end
      ensure
        connection&.disconnect!
      end

      test "reset! discards the transactions abandoned past the deadline" do
        connection = without_ractor_proxy { ActiveRecord::Base.connection_pool }.send(:new_connection)
        deadline = ActiveSupport::Deadline.new(60)

        connection.begin_transaction(joinable: false, _lazy: false)
        ActiveSupport.with_deadline(deadline) do
          deadline.close
          assert_raises(ActiveRecord::DeadlineExceededError) { connection.execute("SELECT 1") }
        end
        assert_not connection.transaction_open?

        # Like the teardown of a transactional test whose transaction is gone.
        connection.reset!

        assert_equal 0, connection.open_transactions
        assert_equal 1, connection.select_value("SELECT 1")
      ensure
        connection&.disconnect!
      end

      test "an interrupt while abandoning the connection keeps the abandoned transactions" do
        connection = without_ractor_proxy { ActiveRecord::Base.connection_pool }.send(:new_connection)
        interrupt = Class.new(Exception)
        armed = false
        # Like a rack-timeout or Timeout.timeout interrupt arriving once disconnect! replaced the transactions.
        connection.define_singleton_method(:disconnect!) do
          super()
          if armed
            armed = false
            raise interrupt
          end
        end
        deadline = ActiveSupport::Deadline.new(60)

        connection.transaction do
          connection.materialize_transactions
          ActiveSupport.with_deadline(deadline) do
            deadline.close
            armed = true
            assert_raises(interrupt) { connection.execute("SELECT 1") }
          end

          # The block rescued the interrupt before the transactions were invalidated:
          # its next query must not autocommit on a new connection.
          assert_equal 1, connection.open_transactions
          assert_raises(ActiveRecord::ConnectionNotEstablished) { connection.execute("SELECT 2") }
          raise ActiveRecord::Rollback
        end
      ensure
        connection&.disconnect!
      end

      test "an interrupt before abandoning the connection leaves no transaction open on the server" do
        connection = without_ractor_proxy { ActiveRecord::Base.connection_pool }.send(:new_connection)
        interrupt = Class.new(Exception)
        deadline = ActiveSupport::Deadline.new(60)

        connection.transaction do
          connection.execute("INSERT INTO posts (title, body) VALUES ('abandoned', 'abandoned')")
          # Like a rack-timeout or Timeout.timeout interrupt arriving before the connection was closed.
          armed = true
          connection.define_singleton_method(:disconnect!) do
            if armed
              armed = false
              raise interrupt
            end
            super()
          end

          ActiveSupport.with_deadline(deadline) do
            deadline.close
            assert_raises(interrupt) { connection.execute("SELECT 1") }
          end

          raise ActiveRecord::Rollback
        end

        assert_equal 0, connection.open_transactions
        assert_not raw_transaction_open?(connection)
        assert_equal 0, connection.select_value("SELECT COUNT(*) FROM posts WHERE title = 'abandoned'")
      ensure
        connection&.disconnect!
      end

      test "a retry backoff past a nested deadline abandons the transaction" do
        connection = without_ractor_proxy { ActiveRecord::Base.connection_pool }.send(:new_connection)
        deadline = ActiveSupport::Deadline.new(60)
        connection.define_singleton_method(:perform_query) do |raw_connection, intent|
          if intent.processed_sql == "SELECT 42"
            deadline.close
            raise ActiveRecord::LockWaitTimeout, "lock wait timeout"
          end
          super(raw_connection, intent)
        end

        # The outer transaction has no deadline: only the nested one is exceeded.
        assert_raises(ActiveRecord::DeadlineExceededError) do
          connection.transaction do
            connection.materialize_transactions
            ActiveSupport.with_deadline(deadline) do
              connection.execute("SELECT 42", allow_retry: true)
            rescue ActiveRecord::DeadlineExceededError
            end
          end
        end
        assert_not_predicate connection, :connected?
      ensure
        connection&.disconnect!
      end

      test "a deadline exceeded by a start notification of the restore does not leave verify! with no connection" do
        connection = without_ractor_proxy { ActiveRecord::Base.connection_pool }.send(:new_connection)
        connection.define_singleton_method(:perform_query) do |raw_connection, intent|
          raise ActiveRecord::DeadlineExceededError, "deadline" if intent.processed_sql == "SELECT 42"
          super(raw_connection, intent)
        end

        assert_raises(ActiveRecord::DeadlineExceededError) do
          connection.transaction do
            connection.materialize_transactions
            starts = 0
            subscriber = ActiveSupport::Notifications.subscribe("start_transaction.active_record") do |event|
              if event.payload[:connection].equal?(connection)
                starts += 1
                connection.execute("SELECT 42") if starts == 1
              end
            rescue ActiveRecord::DeadlineExceededError
            end

            connection.instance_variable_set(:@needs_reconnect, true)
            begin
              assert_raises(ActiveRecord::DeadlineExceededError) do
                connection.send(:with_raw_connection, materialize_transactions: false) { |raw| flunk "yielded #{raw.inspect}" }
              end
            ensure
              ActiveSupport::Notifications.unsubscribe(subscriber)
            end
            assert_equal 1, starts
            assert_not_predicate connection, :verified?
          end
        end
      ensure
        connection&.disconnect!
      end

      test "querying a connection marked for reconnect replaces it first" do
        previous_connection_id = connection_id_from_server(@connection)
        @connection.instance_variable_set(:@needs_reconnect, true)
        @connection.clean! # this simulates a fresh checkout from the pool

        assert_predicate @connection, :needs_reconnect?
        assert_predicate Post, :exists?
        assert_not_equal previous_connection_id, connection_id_from_server(@connection)
        assert_not_predicate @connection, :needs_reconnect?
      end

      test "a non-StandardError interrupt marks the connection for re-verification" do
        # A recently-used, verified connection is the state a mid-query interrupt poisons.
        @connection.execute("SELECT 1")
        error = Class.new(Exception)

        assert_raises error do
          @connection.send(:with_raw_connection) do
            raise error
          end
        end

        # It can't be reused on the "verified" flag or the recently-used shortcut, so both
        # are cleared and the connection is re-verified before its next use.
        assert_not_predicate @connection, :verified?
        assert_nil @connection.instance_variable_get(:@last_activity)
      end

      test "quoting a string on a 'clean' failed connection will not prevent reconnecting" do
        remote_disconnect @connection

        @connection.clean! # this simulates a fresh checkout from the pool

        # Backdate last activity to simulate a connection we haven't used in a while
        @connection.instance_variable_set(:@last_activity, Process.clock_gettime(Process::CLOCK_MONOTONIC) - 5.minutes)

        # Clean did not verify / fix the connection
        assert_not_predicate @connection, :active?

        # Quote string will not verify a broken connection (although it may
        # reconnect in some cases)
        Post.lease_connection.quote_string("")

        # Because the connection hasn't been verified since checkout,
        # and the query cannot safely be retried, the connection will be
        # verified before querying.
        Post.delete_all

        assert_predicate @connection, :active?
      end

      test "querying after a failed non-retryable query restores and succeeds" do
        Post.first # Connection verified (and prepared statement pool populated if enabled)

        remote_disconnect @connection

        assert_raises(ActiveRecord::ConnectionFailed) do
          @connection.execute("INSERT INTO posts(title, body) VALUES ('foo', 'bar')")
        end

        assert Post.first # Verifying the connection causes a reconnect and the query succeeds
        assert_predicate @connection, :active?
      end

      test "idempotent SELECT queries allow retries" do
        notifications = capture_notifications("sql.active_record") do
          assert (a = Author.first)
          assert Post.where(id: [1, 2]).first
          assert Post.where(Arel.sql("id IN (1,2)", retryable: true)).first
          assert Post.find(1)
          assert Post.find_by(title: "Welcome to the weblog")
          assert_predicate Post, :exists?
          a.books.to_a
          Author.select(:status).joins(:books).group(:status).to_a
          Author.group(:name).count
          Post.limit(2).count
          Post.limit(2).count(:title)
        end.select { |n| n.payload[:name] != "SCHEMA" }

        assert_equal 11, notifications.length

        notifications.each do |n|
          assert n.payload[:allow_retry], "#{n.payload[:sql]} was not retryable"
        end
      end

      test "query cacheable idempotent SELECT queries allow retries" do
        @connection.enable_query_cache!

        notifications = capture_notifications("sql.active_record") do
          assert_not_nil (a = Author.first)
          assert_not_nil Post.where(id: [1, 2]).first
          assert Post.where(Arel.sql("id IN (1,2)", retryable: true)).first
          assert_not_nil Post.find(1)
          assert_not_nil Post.find_by(title: "Welcome to the weblog")
          assert_predicate Post, :exists?
          a.books.to_a
          Author.select(:status).joins(:books).group(:status).to_a
          Author.group(:name).count
          Post.limit(2).count
          Post.limit(2).count(:title)
        end.select { |n| n.payload[:name] != "SCHEMA" }

        assert_equal 11, notifications.length

        notifications.each do |n|
          assert n.payload[:allow_retry], "#{n.payload[:sql]} was not retryable"
        end
      ensure
        @connection.disable_query_cache!
      end

      test "queries containing SQL fragments do not allow retries" do
        notifications = capture_notifications("sql.active_record") do
          Post.where("1 = 1").to_a
          Post.select("title AS custom_title").first
          Book.find_by("updated_at < ?", 2.weeks.ago)
        end.select { |n| n.payload[:name] != "SCHEMA" }

        assert_equal 3, notifications.length

        notifications.each do |n|
          assert_not n.payload[:allow_retry]
        end
      end

      test "queries containing SQL functions do not allow retries" do
        tags_count_attr = Post.arel_table[:tags_count]
        abs_tags_count = Arel::Nodes::NamedFunction.new("ABS", [tags_count_attr])

        notifications = capture_notifications("sql.active_record") do
          Post.where(abs_tags_count.eq(2)).first
        end.select { |n| n.payload[:name] != "SCHEMA" }

        assert_equal 1, notifications.length

        notifications.each do |n|
          assert_not n.payload[:allow_retry]
        end
      end

      test "transaction restores after remote disconnection" do
        remote_disconnect @connection
        Post.transaction do
          Post.count
        end
        assert_predicate @connection, :active?
      end

      test "active transaction is restored after remote disconnection" do
        assert_operator Post.count, :>, 0
        Post.transaction do
          @connection.materialize_transactions
          remote_disconnect @connection

          # Regular queries are not retryable, so the only abstract operation we can
          # perform here is a direct verify. The outer transaction means using another
          # here would just be a ResetParent.
          @connection.verify!

          Post.delete_all

          assert_equal 0, Post.count
          raise ActiveRecord::Rollback
        end

        # The deletion occurred within the outer transaction (which was then rolled
        # back), and not directly on the freshly-reestablished connection, so the
        # posts are still there:
        assert_operator Post.count, :>, 0
      end

      test "dirty transaction cannot be restored after remote disconnection" do
        invocations = 0
        assert_raises ActiveRecord::ConnectionFailed do
          Post.transaction do
            invocations += 1
            Post.delete_all
            remote_disconnect @connection
            Post.count
          end
        end

        assert_equal 1, invocations # the whole transaction block is not retried

        # After the (outermost) transaction block failed, the connection is
        # ready to reconnect on next use, but hasn't done so yet
        assert_not_predicate @connection, :active?
        assert_operator Post.count, :>, 0
      end

      test "verify! does not drop a dirty transaction after remote disconnection" do
        Post.transaction do
          Post.create!(title: "lost", body: "connection")
          remote_disconnect @connection

          error = assert_raises(ActiveRecord::ConnectionFailed) { @connection.verify! }
          assert_match(/Cannot reconnect inside a transaction that already sent queries/, error.message)
          assert_true @connection.transaction_open?
          assert_not_predicate @connection, :verified?

          assert_raises(ActiveRecord::ConnectionNotEstablished, ActiveRecord::ConnectionFailed) do
            Post.create!(title: "lost", body: "connection")
          end
          raise ActiveRecord::Rollback
        end

        assert_equal 0, Post.where(title: "lost").count
      end

      test "reconnect! restoring transactions does not drop a dirty transaction after remote disconnection" do
        Post.transaction do
          Post.create!(title: "lost", body: "connection")
          remote_disconnect @connection

          assert_raises(ActiveRecord::ConnectionFailed) { @connection.reconnect!(restore_transactions: true) }
          assert_true @connection.transaction_open?

          assert_raises(ActiveRecord::ConnectionNotEstablished, ActiveRecord::ConnectionFailed) do
            Post.create!(title: "lost", body: "connection")
          end
          raise ActiveRecord::Rollback
        end

        assert_equal 0, Post.where(title: "lost").count
      end

      test "verify! in a nested transaction does not drop the dirty transactions after remote disconnection" do
        assert_raises(ActiveRecord::ConnectionFailed) do
          Post.transaction do
            Post.create!(title: "lost", body: "outer")
            Post.transaction(requires_new: true) do
              Post.create!(title: "lost", body: "inner")
              remote_disconnect @connection
              @connection.verify!
              Post.create!(title: "lost", body: "after verify")
            end
          end
        end

        assert_false @connection.transaction_open?
        assert_equal 0, Post.where(title: "lost").count
      end

      test "a pinned connection lost inside a dirty transaction does not autocommit later writes" do
        pool = ActiveRecord::Base.connection_pool

        # As transactional tests use it: the test's transaction sends a query,
        # then the connection is lost and the next query fails.
        pool.pin_connection!(true)
        begin
          connection = pool.lease_connection
          connection.begin_transaction(joinable: false, _lazy: false)
          Post.create!(title: "lost", body: "before")
          remote_disconnect connection
          assert_raises(ActiveRecord::ConnectionNotEstablished, ActiveRecord::ConnectionFailed) do
            Post.create!(title: "lost", body: "failed")
          end

          # Another checkout gets the pinned connection, without a new connection
          # that would let it write outside the test's transaction.
          error = Thread.new do
            pool.with_connection { Post.create!(title: "lost", body: "other checkout") }
            nil
          rescue => error
            error
          end.value
          assert_kind_of ActiveRecord::ActiveRecordError, error

          # Teardown finds the transaction still open and rolls it back.
          assert_true connection.transaction_open?
          connection.rollback_transaction
        ensure
          connection.rollback_transaction if connection&.transaction_open?
          pool.unpin_connection!
        end

        # The next test starts as usual.
        pool.pin_connection!(true)
        begin
          connection = pool.lease_connection
          connection.begin_transaction(joinable: false, _lazy: false)
          assert_equal 1, connection.select_value("SELECT 1")
          connection.rollback_transaction
        ensure
          pool.unpin_connection!
        end

        assert_equal 0, Post.where(title: "lost").count
      end

      test "verify! keeps a dirty transaction on a live connection" do
        Post.transaction do
          Post.create!(title: "kept", body: "connection")
          @connection.verify!
          assert_true @connection.transaction_open?
          raise ActiveRecord::Rollback
        end

        assert_equal 0, Post.where(title: "kept").count
      end

      test "reconnect! without restoring transactions clears a dirty transaction" do
        @connection.begin_transaction
        Post.create!(title: "cleared", body: "connection")
        remote_disconnect @connection

        @connection.reconnect!

        assert_false @connection.transaction_open?
        assert_equal 0, Post.where(title: "cleared").count
      end

      test "connection failures consume the reconnect allowance" do
        budget = ActiveRecord::ConnectionAdapters::RetryBudget.new(
          retries: 2, deadline: nil, reconnectable: true
        )
        failure = ActiveRecord::ConnectionFailed.new("connection failed")

        assert @connection.attempt_retry(failure, budget)
        assert_not_predicate budget, :reconnectable?
        assert_equal 1, budget.attempts_used

        assert_not @connection.attempt_retry(failure, budget)
        assert_equal 1, budget.attempts_used
      end

      test "retries a serialization failure on the same connection" do
        connection = main_ractor_connection(@connection)
        attempts = 0

        connection.send(:with_raw_connection, allow_retry: true) do
          attempts += 1
          raise ActiveRecord::SerializationFailure.new("made-up serialization failure") if attempts == 1
        end

        assert_equal 2, attempts
      end

      test "does not retry a serialization failure when retries are disabled" do
        connection = main_ractor_connection(@connection)
        attempts = 0

        assert_raises(ActiveRecord::SerializationFailure) do
          connection.send(:with_raw_connection) do
            attempts += 1
            raise ActiveRecord::SerializationFailure.new("made-up serialization failure")
          end
        end

        assert_equal 1, attempts
      end

      test "can reconnect and retry queries under limit when retry deadline is set" do
        connection = main_ractor_connection(@connection)
        attempts = 0
        connection.stub(:retry_deadline, 0.1) do
          connection.send(:with_raw_connection, allow_retry: true) do
            if attempts == 0
              attempts += 1
              raise ActiveRecord::ConnectionFailed.new("Something happened to the connection")
            end
          end
        end
      end

      test "does not reconnect and retry queries when retries are disabled" do
        connection = main_ractor_connection(@connection)
        assert_raises(ActiveRecord::ConnectionFailed) do
          attempts = 0
          connection.send(:with_raw_connection) do
            if attempts == 0
              attempts += 1
              raise ActiveRecord::ConnectionFailed.new("Something happened to the connection")
            end
          end
        end
      end

      test "does not reconnect and retry queries that exceed retry deadline" do
        connection = main_ractor_connection(@connection)
        assert_raises(ActiveRecord::ConnectionFailed) do
          attempts = 0
          connection.stub(:retry_deadline, 0.1) do
            connection.send(:with_raw_connection, allow_retry: true) do
              if attempts == 0
                sleep(0.2)
                attempts += 1
                raise ActiveRecord::ConnectionFailed.new("Something happened to the connection")
              end
            end
          end
        end
      end

      test "does not re-send a query whose reconnect ran past the retry deadline" do
        connection = main_ractor_connection(@connection)
        attempts = 0
        connection.singleton_class.define_method(:reconnect) do
          sleep(0.2)
          super()
        end

        assert_raises(ActiveRecord::ConnectionFailed) do
          connection.stub(:retry_deadline, 0.1) do
            connection.send(:with_raw_connection, allow_retry: true) do
              attempts += 1
              raise ActiveRecord::ConnectionFailed.new("Something happened to the connection") if attempts == 1
            end
          end
        end

        assert_equal 1, attempts
      ensure
        connection.singleton_class.remove_method(:reconnect)
      end

      test "does not re-send an intent whose reconnect ran past the retry deadline" do
        connection = main_ractor_connection(@connection)
        attempts = 0
        connection.singleton_class.define_method(:reconnect) do
          sleep(0.2)
          super()
        end
        connection.singleton_class.define_method(:perform_query) do |raw_connection, intent|
          if intent.raw_sql == "SELECT 1 AS retried"
            attempts += 1
            raise ActiveRecord::ConnectionFailed.new("Something happened to the connection") if attempts == 1
          end
          super(raw_connection, intent)
        end

        assert_raises(ActiveRecord::ConnectionFailed) do
          connection.stub(:retry_deadline, 0.1) do
            connection.select_all("SELECT 1 AS retried", "SQL", allow_retry: true).to_a
          end
        end

        assert_equal 1, attempts
      ensure
        connection.singleton_class.remove_method(:reconnect)
        connection.singleton_class.remove_method(:perform_query)
      end

      test "#execute is retryable" do
        initial_connection_id = connection_id_from_server(@connection)

        kill_connection_from_server(initial_connection_id)

        @connection.execute("SELECT 1", allow_retry: true)

        assert_not_equal initial_connection_id, connection_id_from_server(@connection)
      end

      test "disconnect and recover on #configure_connection failure" do
        connection = without_ractor_proxy { ActiveRecord::Base.connection_pool }.send(:new_connection)

        failures = [ActiveRecord::ConnectionFailed.new("Oops"), ActiveRecord::ConnectionFailed.new("Oops 2")]
        connection.singleton_class.define_method(:configure_connection) do
          if error = failures.pop
            raise error
          else
            super()
          end
        end
        assert_raises ActiveRecord::ConnectionFailed do
          connection.exec_query("SELECT 1")
        end

        assert_equal [[1]], connection.exec_query("SELECT 1").rows
        assert_empty failures
      ensure
        connection&.disconnect!
      end

      test "disconnect and recover on #configure_connection timeout" do
        connection = without_ractor_proxy { ActiveRecord::Base.connection_pool }.send(:new_connection)

        slow = [5]
        connection.singleton_class.define_method(:configure_connection) do
          if duration = slow.pop
            sleep duration
          end
          super()
        end

        assert_raises Timeout::Error do
          Timeout.timeout(0.2) do
            connection.exec_query("SELECT 1")
          end
        end

        assert_equal [[1]], connection.exec_query("SELECT 1").rows
        assert_empty slow
      ensure
        connection&.disconnect!
      end

      test "backoff sleeps the delay while the executor deadline leaves time to retry" do
        slept = nil
        budget = ActiveRecord::ConnectionAdapters::RetryBudget.new(
          retries: 5, deadline: nil, reconnectable: false, executor_deadline: ActiveSupport::Deadline.new(60),
        )
        3.times { budget.consume }

        @connection.stub(:sleep, ->(duration) { slept = duration }) do
          @connection.send(:backoff, budget)
        end

        assert_in_delta 0.3, slept
      end

      test "backoff raises rather than sleeping until the executor deadline" do
        budget = ActiveRecord::ConnectionAdapters::RetryBudget.new(
          retries: 5, deadline: nil, reconnectable: false, executor_deadline: ActiveSupport::Deadline.new(0.05),
        )
        3.times { budget.consume }

        @connection.stub(:sleep, ->(_) { flunk "slept past the deadline" }) do
          assert_raises(ActiveRecord::DeadlineExceededError) do
            @connection.send(:backoff, budget)
          end
        end
      end

      test "backoff raises once the executor deadline is exceeded" do
        budget = ActiveRecord::ConnectionAdapters::RetryBudget.new(
          retries: 5, deadline: nil, reconnectable: false, executor_deadline: ActiveSupport::Deadline.new(-1),
        )
        budget.consume

        assert_raises(ActiveRecord::DeadlineExceededError) do
          @connection.send(:backoff, budget)
        end
      end

      # A pooler can accept login and then drop the first real query. configure_connection
      # issues that query through with_raw_connection, which would otherwise reconnect and
      # hand the nested reconnect! a fresh retry budget until the stack overflows.
      test "reconnect! gives up when configure_connection loses the connection" do
        connection = without_ractor_proxy { ActiveRecord::Base.connection_pool }.send(:new_connection)
        retries = 2
        attempts = 0

        connection.stub(:connection_retries, retries) do
          connection.stub(:backoff, ->(_) { }) do
            connection.singleton_class.define_method(:configure_connection) do
              attempts += 1
              with_raw_connection(allow_retry: true, materialize_transactions: false) do
                raise ActiveRecord::ConnectionFailed.new("connection dropped")
              end
            end

            error = assert_raises(ActiveRecord::ConnectionFailed) do
              connection.reconnect!
            end
            assert_equal "connection dropped", error.message
          end
        end

        assert_equal retries + 1, attempts
      ensure
        connection&.disconnect!
      end

      test "reconnect! gives up when a configure_connection query loses the connection" do
        connection = without_ractor_proxy { ActiveRecord::Base.connection_pool }.send(:new_connection)
        retries = 2
        attempts = 0

        connection.stub(:connection_retries, retries) do
          connection.stub(:backoff, ->(_) { }) do
            connection.stub(:perform_query, ->(*) { raise ActiveRecord::ConnectionFailed.new("connection dropped") }) do
              connection.singleton_class.define_method(:configure_connection) do
                attempts += 1
                query_command("SELECT 1", "SCHEMA", allow_retry: true, materialize_transactions: false)
              end

              error = assert_raises(ActiveRecord::ConnectionFailed) do
                connection.reconnect!
              end
              assert_equal "connection dropped", error.message
            end
          end
        end

        assert_equal retries + 1, attempts
      ensure
        connection&.disconnect!
      end

      test "reconnect! restores a materialized transaction when its BEGIN loses the connection" do
        connection = without_ractor_proxy { ActiveRecord::Base.connection_pool }.send(:new_connection)
        connection.begin_transaction
        connection.materialize_transactions
        assert raw_transaction_open?(connection)

        drop_begin_once(connection)
        connection.stub(:backoff, ->(_) { }) do
          connection.reconnect!(restore_transactions: true)
        end

        assert_true connection.transaction_open?
        assert_predicate connection.current_transaction, :materialized?
        assert raw_transaction_open?(connection)
      ensure
        connection&.disconnect!
      end

      test "rollback after a restored transaction lost its BEGIN does not commit" do
        connection = without_ractor_proxy { ActiveRecord::Base.connection_pool }.send(:new_connection)
        count = "SELECT COUNT(*) FROM posts"
        before = connection.select_value(count)

        connection.stub(:backoff, ->(_) { }) do
          connection.transaction do
            connection.materialize_transactions
            drop_begin_once(connection)
            connection.reconnect!(restore_transactions: true)
            connection.insert("INSERT INTO posts (title, body) VALUES ('lost', 'begin')")
            raise ActiveRecord::Rollback
          end
        end

        assert_equal before, connection.select_value(count)
      ensure
        connection&.disconnect!
      end

      test "a block that rescued a reconnect which failed in its restore can nest a transaction" do
        connection = without_ractor_proxy { ActiveRecord::Base.connection_pool }.send(:new_connection)
        count = "SELECT COUNT(*) FROM posts"
        before = connection.select_value(count)

        server_down = false
        connection.singleton_class.define_method(:reconnect) do
          raise ActiveRecord::ConnectionNotEstablished.new("server is down") if server_down
          super()
        end

        connection.stub(:backoff, ->(_) { }) do
          connection.transaction do
            connection.materialize_transactions

            # The query loses the connection, the reconnect loses the BEGIN of
            # its restore, and the server is down for every retry after it.
            drop_query_once(connection, "SELECT 1 AS lost")
            dropped = false
            connection.singleton_class.define_method(:begin_db_transaction) do
              with_raw_connection(allow_retry: true, materialize_transactions: false) do
                unless dropped
                  dropped = server_down = true
                  raise ActiveRecord::ConnectionFailed.new("connection dropped")
                end
              end
              super()
            end
            assert_raises(ActiveRecord::ConnectionNotEstablished) do
              connection.select_all("SELECT 1 AS lost", allow_retry: true)
            end
            server_down = false
            assert_true connection.transaction_open?

            connection.transaction(requires_new: true) do
              connection.insert("INSERT INTO posts (title, body) VALUES ('rescued', 'reconnect')")
            end
            assert raw_transaction_open?(connection)
            raise ActiveRecord::Rollback
          end
        end

        assert_equal before, connection.select_value(count)
      ensure
        connection&.disconnect!
      end

      test "reconnect! restores the transaction stack when configure_connection loses the connection" do
        assert_reconnect_restores_transaction_stack { |connection| fail_configure_once(connection) }
      end

      test "reconnect! restores the transaction stack when a configure_connection query loses the connection" do
        assert_reconnect_restores_transaction_stack { |connection| drop_configure_query_once(connection) }
      end

      test "reconnect! restores a materialized transaction from inside a nested transaction that restarts it" do
        connection = without_ractor_proxy { ActiveRecord::Base.connection_pool }.send(:new_connection)
        connection.begin_transaction
        connection.begin_transaction
        assert_kind_of ActiveRecord::ConnectionAdapters::RestartParentTransaction, connection.current_transaction
        connection.materialize_transactions

        connection.reconnect!(restore_transactions: true)

        assert_equal 2, connection.open_transactions
        assert_predicate connection.current_transaction, :materialized?
        assert raw_transaction_open?(connection)
      ensure
        connection&.disconnect!
      end

      test "rollback after a reconnect inside a nested transaction that restarts its parent does not commit" do
        connection = without_ractor_proxy { ActiveRecord::Base.connection_pool }.send(:new_connection)
        count = "SELECT COUNT(*) FROM posts"
        before = connection.select_value(count)

        connection.transaction do
          connection.transaction(requires_new: true) do
            assert_kind_of ActiveRecord::ConnectionAdapters::RestartParentTransaction, connection.current_transaction
            connection.materialize_transactions
            connection.reconnect!(restore_transactions: true)
          end
          connection.insert("INSERT INTO posts (title, body) VALUES ('nested', 'reconnect')")
          raise ActiveRecord::Rollback
        end

        assert_equal before, connection.select_value(count)
      ensure
        connection&.disconnect!
      end

      test "reconnect! restores a savepoint when its SAVEPOINT loses the connection" do
        connection = without_ractor_proxy { ActiveRecord::Base.connection_pool }.send(:new_connection)
        connection.begin_transaction(joinable: false)
        connection.begin_transaction
        assert_kind_of ActiveRecord::ConnectionAdapters::SavepointTransaction, connection.current_transaction
        connection.materialize_transactions

        drop_savepoint_once(connection)
        connection.stub(:backoff, ->(_) { }) do
          connection.reconnect!(restore_transactions: true)
        end

        assert_equal 2, connection.open_transactions
        assert_predicate connection.current_transaction, :materialized?
        assert raw_transaction_open?(connection)
      ensure
        connection&.disconnect!
      end

      test "reconnect! keeps the transactions when a start notification of the restore writes before its SAVEPOINT loses the connection" do
        connection = without_ractor_proxy { ActiveRecord::Base.connection_pool }.send(:new_connection)
        count = "SELECT COUNT(*) FROM posts"
        before = connection.select_value(count)
        armed = false
        subscriber = ActiveSupport::Notifications.subscribe("start_transaction.active_record") do |event|
          if armed && event.payload[:connection].equal?(connection)
            armed = false
            connection.insert("INSERT INTO posts (title, body) VALUES ('subscriber', 'restore')")
          end
        end

        connection.stub(:backoff, ->(_) { }) do
          error = assert_raises(ActiveRecord::ConnectionNotEstablished) do
            connection.transaction(joinable: false) do
              connection.transaction(requires_new: true) do
                assert_kind_of ActiveRecord::ConnectionAdapters::SavepointTransaction, connection.current_transaction
                connection.materialize_transactions

                drop_savepoint_once(connection)
                armed = true
                # The retry would find the transactions dirty and return without them.
                assert_raises(ActiveRecord::ConnectionFailed) do
                  connection.reconnect!(restore_transactions: true)
                end
                assert_equal 2, connection.open_transactions

                connection.insert("INSERT INTO posts (title, body) VALUES ('block', 'restore')")
              end
            end
          end
          assert_match(/cannot be restored/, error.message)
        end

        assert_equal before, connection.select_value(count)
      ensure
        ActiveSupport::Notifications.unsubscribe(subscriber) if subscriber
        connection&.disconnect!
      end

      test "verify! leaves the connection unverified when a start notification of the restore loses the connection" do
        connection = without_ractor_proxy { ActiveRecord::Base.connection_pool }.send(:new_connection)
        connection.define_singleton_method(:perform_query) do |raw_connection, intent|
          raise ActiveRecord::ConnectionFailed, "lost" if intent.processed_sql == "SELECT 42"
          super(raw_connection, intent)
        end

        connection.transaction(joinable: false) do
          connection.transaction(joinable: false, requires_new: true) do
            connection.materialize_transactions
            connection.transaction(requires_new: true) do
              starts = 0
              subscriber = ActiveSupport::Notifications.subscribe("start_transaction.active_record") do |event|
                if event.payload[:connection].equal?(connection)
                  starts += 1
                  # The restored savepoint's start loses the connection, and the subscriber rescues it.
                  connection.execute("SELECT 42") if starts == 2
                end
              rescue ActiveRecord::ConnectionFailed
              end

              connection.instance_variable_set(:@needs_reconnect, true)
              connection.verify!
              assert_equal 2, starts
              assert_not_predicate connection, :verified?
              raise ActiveRecord::Rollback
            ensure
              ActiveSupport::Notifications.unsubscribe(subscriber) if subscriber
            end
            # The commit reconnects and restores the savepoint before it releases it.
          end
        end

        assert_equal 0, connection.open_transactions
      ensure
        connection&.disconnect!
      end

      test "rollback after a restored savepoint lost its SAVEPOINT does not commit" do
        connection = without_ractor_proxy { ActiveRecord::Base.connection_pool }.send(:new_connection)
        count = "SELECT COUNT(*) FROM posts"
        before = connection.select_value(count)

        connection.stub(:backoff, ->(_) { }) do
          connection.transaction(joinable: false) do
            connection.transaction(requires_new: true) do
              connection.transaction(requires_new: true) do
                assert_kind_of ActiveRecord::ConnectionAdapters::RestartParentTransaction, connection.current_transaction
                connection.select_value("SELECT 1")
                raise ActiveRecord::Rollback
              end
              drop_savepoint_once(connection)
              connection.reconnect!(restore_transactions: true)
              connection.insert("INSERT INTO posts (title, body) VALUES ('lost', 'savepoint')")
            end
            raise ActiveRecord::Rollback
          end
        end

        assert_equal before, connection.select_value(count)
      ensure
        connection&.disconnect!
      end

      test "a retryable query that loses the connection after a named savepoint raises and does not commit" do
        connection = without_ractor_proxy { ActiveRecord::Base.connection_pool }.send(:new_connection)
        count = "SELECT COUNT(*) FROM posts"
        before = connection.select_value(count)

        connection.stub(:backoff, ->(_) { }) do
          assert_raises(ActiveRecord::ConnectionFailed) do
            connection.transaction do
              connection.create_savepoint("first")
              drop_query_once(connection, "SELECT 1 AS lost")
              connection.select_all("SELECT 1 AS lost", allow_retry: true)
              connection.insert("INSERT INTO posts (title, body) VALUES ('lost', 'named savepoint')")
            end
          end
        end

        assert_equal before, connection.select_value(count)
      ensure
        connection&.disconnect!
      end

      test "reconnect! restores a savepoint once after a nested transaction rolled back before any query" do
        connection = without_ractor_proxy { ActiveRecord::Base.connection_pool }.send(:new_connection)
        connection.begin_transaction(joinable: false)
        connection.begin_transaction(joinable: false)
        connection.materialize_transactions
        connection.transaction(requires_new: true) { raise ActiveRecord::Rollback }

        savepoints = capture_savepoints(connection) do
          connection.reconnect!(restore_transactions: true)
        end

        assert_equal ["SAVEPOINT active_record_1"], savepoints
        assert_equal 2, connection.open_transactions
        assert_predicate connection.current_transaction, :materialized?
        assert raw_transaction_open?(connection)
      ensure
        connection&.disconnect!
      end

      test "reconnect! leaves a transaction without a query for the next query to materialize" do
        connection = without_ractor_proxy { ActiveRecord::Base.connection_pool }.send(:new_connection)
        connection.begin_transaction(joinable: false)
        connection.begin_transaction(joinable: false)
        connection.materialize_transactions
        connection.begin_transaction(joinable: false)

        savepoints = capture_savepoints(connection) do
          connection.reconnect!(restore_transactions: true)
        end
        assert_equal ["SAVEPOINT active_record_1"], savepoints
        assert_not_predicate connection.current_transaction, :materialized?

        savepoints = capture_savepoints(connection) do
          connection.materialize_transactions
        end
        assert_equal ["SAVEPOINT active_record_2"], savepoints
        assert_equal 3, connection.open_transactions
        assert raw_transaction_open?(connection)
      ensure
        connection&.disconnect!
      end

      test "the first query of nested transactions on a new connection sends each savepoint once" do
        connection = without_ractor_proxy { ActiveRecord::Base.connection_pool }.send(:new_connection)
        connection.begin_transaction(joinable: false)
        connection.begin_transaction(joinable: false)

        savepoints = capture_savepoints(connection) do
          connection.execute("SELECT 1")
        end

        assert_equal ["SAVEPOINT active_record_1"], savepoints
        assert_equal 2, connection.open_transactions
        assert raw_transaction_open?(connection)
      ensure
        connection&.disconnect!
      end

      test "a nested transaction uses the adapter's create_savepoint" do
        connection = without_ractor_proxy { ActiveRecord::Base.connection_pool }.send(:new_connection)
        connection.singleton_class.define_method(:create_savepoint) do |name = current_savepoint_name|
          query_command("SAVEPOINT #{name} /* overridden */", "TRANSACTION")
        end
        statements = capture_transaction_statements(connection)

        connection.transaction(joinable: false) do
          connection.transaction(requires_new: true) do
            connection.execute("SELECT 1")
          end
        end

        assert_match(/\ABEGIN/i, statements[0])
        assert_equal ["SAVEPOINT active_record_1 /* overridden */", "RELEASE SAVEPOINT active_record_1"], statements[1, 2]
        assert_match(/\ACOMMIT/i, statements[3])
        assert_equal 4, statements.size
      ensure
        ActiveSupport::Notifications.unsubscribe(@subscriber) if @subscriber
        connection&.disconnect!
      end

      test "a block that rescued a failed reconnect releases its savepoint on a connection that has it" do
        connection = without_ractor_proxy { ActiveRecord::Base.connection_pool }.send(:new_connection)
        statements = nil

        connection.stub(:backoff, ->(_) { }) do
          connection.transaction(joinable: false) do
            connection.transaction(requires_new: true) do
              connection.materialize_transactions
              fail_to_reconnect(connection)
              statements = capture_transaction_statements(connection)
            end
          end
        end

        assert_match(/\ABEGIN/i, statements[0])
        assert_equal ["SAVEPOINT active_record_1", "RELEASE SAVEPOINT active_record_1"], statements[1, 2]
        assert_match(/\ACOMMIT/i, statements[3])
        assert_equal 4, statements.size
        assert_not raw_transaction_open?(connection)
      ensure
        ActiveSupport::Notifications.unsubscribe(@subscriber) if @subscriber
        connection&.disconnect!
      end

      test "a block that rescued a failed reconnect commits on a connection that has its transaction" do
        connection = without_ractor_proxy { ActiveRecord::Base.connection_pool }.send(:new_connection)
        statements = nil

        connection.stub(:backoff, ->(_) { }) do
          connection.transaction do
            connection.materialize_transactions
            fail_to_reconnect(connection)
            statements = capture_transaction_statements(connection)
          end
        end

        assert_match(/\ABEGIN/i, statements[0])
        assert_match(/\ACOMMIT/i, statements[1])
        assert_equal 2, statements.size
        assert_not raw_transaction_open?(connection)
      ensure
        ActiveSupport::Notifications.unsubscribe(@subscriber) if @subscriber
        connection&.disconnect!
      end

      test "a query waiting for the lock behind a reconnect runs inside the restored lazy transaction" do
        connection = without_ractor_proxy { ActiveRecord::Base.connection_pool }.send(:new_connection)
        connection.lock_thread = ActiveSupport::IsolatedExecutionState.context
        count = "SELECT COUNT(*) FROM posts"
        before = connection.select_value(count)
        connection.begin_transaction(joinable: false)

        configuring, resume = Queue.new, Queue.new
        connection.singleton_class.define_method(:configure_connection) do
          configuring << true
          resume.pop
          super()
        end

        reconnect = Thread.new { connection.reconnect!(restore_transactions: true) }
        configuring.pop
        writer = Thread.new { connection.execute("INSERT INTO posts (title, body) VALUES ('waited for a reconnect', 'x')") }
        wait_for { writer.status == "sleep" || !writer.alive? }
        resume << true
        reconnect.value
        writer.value

        connection.rollback_transaction
        assert_equal before, connection.select_value(count)
      ensure
        resume&.push(true)
        [reconnect, writer].compact.each do |thread|
          thread.join
        rescue Exception
          nil
        end
        ActiveRecord::Base.lease_connection.execute("DELETE FROM posts WHERE title = 'waited for a reconnect'")
        connection&.disconnect!
      end

      test "rollback after configure_connection lost the connection does not commit" do
        assert_rollback_after_reconnect_does_not_commit { |connection| fail_configure_once(connection) }
      end

      test "rollback after a configure_connection query lost the connection does not commit" do
        assert_rollback_after_reconnect_does_not_commit { |connection| drop_configure_query_once(connection) }
      end
    end

    unless in_memory_db?
      test "suppresses notifications when sql_notifications=false" do
        run_without_connection do |orig_connection|
          ActiveRecord::Base.establish_connection(orig_connection.merge(sql_notifications: false))

          notifications = capture_notifications("sql.active_record") do
            Post.first
          end

          assert_empty notifications
        end
      end

      test "sql_notifications are enabled by default" do
        notifications = capture_notifications("sql.active_record") do
          Post.first
        end

        assert_not_empty notifications
      end
    end

    private
      def capture_savepoints(connection)
        savepoints = []
        subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |*, payload|
          savepoints << payload[:sql] if payload[:connection].equal?(connection) && payload[:sql].start_with?("SAVEPOINT")
        end
        yield
        savepoints
      ensure
        ActiveSupport::Notifications.unsubscribe(subscriber) if subscriber
      end

      def assert_reconnect_restores_transaction_stack
        connection = without_ractor_proxy { ActiveRecord::Base.connection_pool }.send(:new_connection)
        connection.begin_transaction
        connection.materialize_transactions

        yield connection
        connection.stub(:backoff, ->(_) { }) do
          connection.reconnect!(restore_transactions: true)
        end

        assert_true connection.transaction_open?
        assert_predicate connection.current_transaction, :materialized?
        assert raw_transaction_open?(connection)
      ensure
        connection&.disconnect!
      end

      def assert_rollback_after_reconnect_does_not_commit
        connection = without_ractor_proxy { ActiveRecord::Base.connection_pool }.send(:new_connection)
        count = "SELECT COUNT(*) FROM posts"
        before = connection.select_value(count)

        connection.stub(:backoff, ->(_) { }) do
          connection.transaction do
            connection.materialize_transactions
            yield connection
            connection.reconnect!(restore_transactions: true)
            connection.insert("INSERT INTO posts (title, body) VALUES ('lost', 'configure')")
            raise ActiveRecord::Rollback
          end
        end

        assert_equal before, connection.select_value(count)
      ensure
        connection&.disconnect!
      end

      def fail_configure_once(connection)
        failed = false
        connection.singleton_class.define_method(:configure_connection) do
          unless failed
            failed = true
            raise ActiveRecord::ConnectionFailed.new("connection dropped")
          end
          super()
        end
      end

      def drop_configure_query_once(connection)
        dropped = false
        connection.singleton_class.define_method(:configure_connection) do
          with_raw_connection(allow_retry: true, materialize_transactions: false) do
            unless dropped
              dropped = true
              raise ActiveRecord::ConnectionFailed.new("connection dropped")
            end
          end
          super()
        end
      end

      def drop_savepoint_once(connection)
        drop_query_once(connection, "SAVEPOINT")
      end

      def drop_query_once(connection, sql)
        dropped = false
        connection.singleton_class.define_method(:perform_query) do |raw_connection, intent|
          if !dropped && intent.processed_sql.start_with?(sql)
            dropped = true
            raise ActiveRecord::ConnectionFailed.new("connection dropped")
          end
          super(raw_connection, intent)
        end
      end

      # A retryable query loses the connection and no reconnect succeeds; the
      # block rescues the error and goes on in its clean transactions.
      def fail_to_reconnect(connection)
        drop_query = true
        server_down = false
        connection.singleton_class.define_method(:perform_query) do |raw_connection, intent|
          if drop_query
            drop_query = false
            server_down = true
            raise ActiveRecord::ConnectionFailed.new("connection dropped")
          end
          super(raw_connection, intent)
        end
        connection.singleton_class.define_method(:reconnect) do
          raise ActiveRecord::ConnectionNotEstablished.new("server is down") if server_down
          super()
        end

        assert_raises(ActiveRecord::ConnectionNotEstablished) do
          connection.execute("SELECT 1", allow_retry: true)
        end
        assert_not_predicate connection.current_transaction, :dirty?
        server_down = false
      end

      # Collects the transaction statements the connection sends from now on.
      def capture_transaction_statements(connection)
        statements = []
        @subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |*, payload|
          if payload[:connection].equal?(connection) && payload[:sql].match?(/\A(BEGIN|SAVEPOINT|RELEASE|COMMIT|ROLLBACK)/i)
            statements << payload[:sql]
          end
        end
        statements
      end

      def drop_begin_once(connection)
        dropped = false
        connection.singleton_class.define_method(:begin_db_transaction) do
          with_raw_connection(allow_retry: true, materialize_transactions: false) do
            unless dropped
              dropped = true
              raise ActiveRecord::ConnectionFailed.new("connection dropped")
            end
          end
          super()
        end
      end
  end

  class AdapterThreadSafetyTest < ActiveRecord::TestCase
    setup do
      @threads = []
      @connection = ActiveRecord::Base.connection_pool.checkout
      @connection.verify!
    end

    teardown do
      @threads.each(&:kill)
    end

    unless in_memory_db?
      test "#active? is synchronized" do
        threads(2, 25) { @connection.select_all("SELECT 1") }
        threads(2, 25) { @connection.verify! }
        threads(2, 25) { @connection.disconnect! }

        join
        pass
      end

      test "#verify! is synchronized" do
        threads(2, 25) { @connection.verify! }
        threads(2, 25) { @connection.disconnect! }

        join
        pass
      end
    end

    private
      def join
        @threads.shuffle.each(&:join)
      end

      def threads(count, times)
        @threads += count.times.map do
          Thread.new do
            times.times do
              yield
              Thread.pass
            end
          end
        end
      end
  end
end

if ActiveRecord::Base.lease_connection.supports_advisory_locks?
  class AdvisoryLocksEnabledTest < ActiveRecord::TestCase
    include ConnectionHelper

    def test_advisory_locks_enabled?
      assert_predicate ActiveRecord::Base.lease_connection, :advisory_locks_enabled?

      run_without_connection do |orig_connection|
        ActiveRecord::Base.establish_connection(
          orig_connection.merge(advisory_locks: false)
        )

        assert_not ActiveRecord::Base.lease_connection.advisory_locks_enabled?

        ActiveRecord::Base.establish_connection(
          orig_connection.merge(advisory_locks: true)
        )

        assert_predicate ActiveRecord::Base.lease_connection, :advisory_locks_enabled?
      end
    end
  end
end

if ActiveRecord::Base.lease_connection.savepoint_errors_invalidate_transactions?
  class InvalidateTransactionTest < ActiveRecord::TestCase
    self.use_transactional_tests = false

    def test_invalidates_transaction_on_rollback_error
      @invalidated = false
      connection = ActiveRecord::Base.lease_connection

      assert_raises(ActiveRecord::TransactionAborted) do
        connection.transaction do
          connection.send(:with_raw_connection) do |raw_connection|
            raw_connection.query("ROLLBACK")
            raise ActiveRecord::Deadlocked, "made-up deadlock"
          end

        rescue ActiveRecord::Deadlocked => error
          flunk("Rescuing wrong error") unless error.message == "made-up deadlock"

          @invalidated = connection.current_transaction.invalidated?
        end
      end

      # asserting outside of the transaction to make sure we actually reach the end of the test
      # and perform the assertion
      assert @invalidated
    end

    def test_does_not_retry_a_serialization_failure_inside_a_transaction
      @attempts = 0
      connection = ActiveRecord::Base.lease_connection

      assert_raises(ActiveRecord::TransactionAborted) do
        connection.transaction do
          connection.send(:with_raw_connection, allow_retry: true) do |raw_connection|
            @attempts += 1
            raw_connection.query("ROLLBACK")
            raise ActiveRecord::SerializationFailure, "made-up serialization failure"
          end

        rescue ActiveRecord::SerializationFailure => error
          flunk("Rescuing wrong error") unless error.message == "made-up serialization failure"
        end
      end

      assert_equal 1, @attempts
    end

    def test_rescued_nested_transaction_after_rollback_error_commits_nothing
      connection = ActiveRecord::Base.lease_connection
      connection.create_table(:invalidated_rows, force: true) { |t| t.integer :value }
      error = nil

      queries = capture_sql do
        error = assert_raises(ActiveRecord::TransactionAborted) do
          connection.transaction do
            connection.insert("INSERT INTO invalidated_rows (value) VALUES (100)")

            begin
              connection.transaction(requires_new: true) do
                assert_kind_of ActiveRecord::ConnectionAdapters::SavepointTransaction, connection.current_transaction
                connection.send(:with_raw_connection) do |raw_connection|
                  # Like MySQL on a deadlock: roll back the whole transaction, then raise.
                  raw_connection.query("ROLLBACK")
                  raise ActiveRecord::Deadlocked, "made-up deadlock"
                end
              end
            rescue ActiveRecord::Deadlocked
            end

            assert_raises(ActiveRecord::TransactionAborted) { connection.select_value("SELECT 1") }
            assert_raises(ActiveRecord::TransactionAborted) { connection.transaction(requires_new: true) { } }
            assert_raises(ActiveRecord::TransactionAborted) { connection.insert("INSERT INTO invalidated_rows (value) VALUES (200)") }
          end
        end
      end

      assert_not_includes queries, "COMMIT"
      assert_instance_of ActiveRecord::Deadlocked, error.cause
      assert_equal 0, connection.open_transactions
      assert_includes connection.pool.connections, connection
      assert_empty connection.select_values("SELECT value FROM invalidated_rows")
    ensure
      connection&.drop_table(:invalidated_rows, if_exists: true)
    end

    def test_rollback_error_in_a_nested_transaction_restarts_a_parent_that_ran_no_queries
      connection = ActiveRecord::Base.lease_connection
      connection.create_table(:invalidated_rows, force: true) { |t| t.integer :value }
      rescued = nil

      queries = capture_sql do
        connection.transaction do
          connection.materialize_transactions

          begin
            connection.transaction(requires_new: true) do
              assert_kind_of ActiveRecord::ConnectionAdapters::RestartParentTransaction, connection.current_transaction
              connection.insert("INSERT INTO invalidated_rows (value) VALUES (100)")
              begin
                connection.send(:with_raw_connection) do |raw_connection|
                  raw_connection.query("ROLLBACK")
                  raise ActiveRecord::Deadlocked, "made-up deadlock"
                end
              rescue ActiveRecord::Deadlocked
                assert_raises(ActiveRecord::TransactionAborted) { connection.insert("INSERT INTO invalidated_rows (value) VALUES (150)") }
                raise
              end
            end
          rescue ActiveRecord::Deadlocked => error
            rescued = error
          end

          assert_not_predicate connection.transaction_manager, :aborted?
          connection.insert("INSERT INTO invalidated_rows (value) VALUES (200)")
        end
      end

      assert_equal "made-up deadlock", rescued&.message
      assert_includes queries, "ROLLBACK AND CHAIN"
      assert_includes queries, "COMMIT"
      assert_equal [200], connection.select_values("SELECT value FROM invalidated_rows")
    ensure
      connection&.drop_table(:invalidated_rows, if_exists: true)
    end

    def test_rollback_error_in_a_savepoint_inside_a_restart_parent_restarts_the_outer_transaction
      connection = ActiveRecord::Base.lease_connection
      connection.create_table(:invalidated_rows, force: true) { |t| t.integer :value }
      rescued = nil

      queries = capture_sql do
        connection.transaction do
          connection.materialize_transactions

          begin
            connection.transaction(requires_new: true) do
              assert_kind_of ActiveRecord::ConnectionAdapters::RestartParentTransaction, connection.current_transaction
              connection.insert("INSERT INTO invalidated_rows (value) VALUES (100)")

              begin
                connection.transaction(requires_new: true) do
                  assert_kind_of ActiveRecord::ConnectionAdapters::SavepointTransaction, connection.current_transaction
                  connection.send(:with_raw_connection) do |raw_connection|
                    raw_connection.query("ROLLBACK")
                    raise ActiveRecord::Deadlocked, "made-up deadlock"
                  end
                end
              rescue ActiveRecord::Deadlocked
                assert_raises(ActiveRecord::TransactionAborted) { connection.insert("INSERT INTO invalidated_rows (value) VALUES (150)") }
                raise
              end
            end
          rescue ActiveRecord::Deadlocked => error
            rescued = error
          end

          assert_not_predicate connection.transaction_manager, :aborted?
          connection.insert("INSERT INTO invalidated_rows (value) VALUES (200)")
        end
      end

      assert_equal "made-up deadlock", rescued&.message
      assert_includes queries, "ROLLBACK AND CHAIN"
      assert_includes queries, "COMMIT"
      assert_equal [200], connection.select_values("SELECT value FROM invalidated_rows")
    ensure
      connection&.drop_table(:invalidated_rows, if_exists: true)
    end

    def test_write_from_a_restart_notification_after_a_rollback_error_stays_in_the_restarted_transaction
      connection = ActiveRecord::Base.lease_connection
      connection.create_table(:invalidated_rows, force: true) { |t| t.integer :value }
      subscriber = ActiveSupport::Notifications.subscribe("transaction.active_record") do |event|
        if event.payload[:connection].equal?(connection) && event.payload[:outcome] == :restart
          connection.insert("INSERT INTO invalidated_rows (value) VALUES (100)")
        end
      end

      connection.transaction do
        connection.materialize_transactions

        begin
          connection.transaction(requires_new: true) do
            assert_kind_of ActiveRecord::ConnectionAdapters::RestartParentTransaction, connection.current_transaction
            connection.send(:with_raw_connection) do |raw_connection|
              raw_connection.query("ROLLBACK")
              raise ActiveRecord::Deadlocked, "made-up deadlock"
            end
          end
        rescue ActiveRecord::Deadlocked
        end

        raise ActiveRecord::Rollback
      end

      assert_empty connection.select_values("SELECT value FROM invalidated_rows")
    ensure
      ActiveSupport::Notifications.unsubscribe(subscriber) if subscriber
      connection&.drop_table(:invalidated_rows, if_exists: true)
    end

    def test_statement_after_a_rollback_error_in_a_start_notification_raises_transaction_aborted
      connection = ActiveRecord::Base.lease_connection
      connection.create_table(:invalidated_rows, force: true) { |t| t.integer :value }
      subscriber = ActiveSupport::Notifications.subscribe("start_transaction.active_record") do |event|
        if event.payload[:connection].equal?(connection)
          connection.send(:with_raw_connection) do |raw_connection|
            raw_connection.query("ROLLBACK")
            raise ActiveRecord::Deadlocked, "made-up deadlock"
          end
        end
      rescue ActiveRecord::Deadlocked
      end

      error = assert_raises(ActiveRecord::TransactionAborted) do
        connection.transaction do
          connection.insert("INSERT INTO invalidated_rows (value) VALUES (100)")
        end
      end

      assert_instance_of ActiveRecord::Deadlocked, error.cause
      ActiveSupport::Notifications.unsubscribe(subscriber)
      subscriber = nil
      assert_empty connection.select_values("SELECT value FROM invalidated_rows")
    ensure
      ActiveSupport::Notifications.unsubscribe(subscriber) if subscriber
      connection&.drop_table(:invalidated_rows, if_exists: true)
    end

    def test_statement_after_a_rollback_error_in_a_start_notification_of_a_restore_raises_transaction_aborted
      connection = ActiveRecord::Base.lease_connection
      connection.create_table(:invalidated_rows, force: true) { |t| t.integer :value }
      armed = false
      subscriber = ActiveSupport::Notifications.subscribe("start_transaction.active_record") do |event|
        if armed && event.payload[:connection].equal?(connection)
          armed = false
          connection.send(:with_raw_connection) do |raw_connection|
            raw_connection.query("ROLLBACK")
            raise ActiveRecord::Deadlocked, "made-up deadlock"
          end
        end
      rescue ActiveRecord::Deadlocked
      end

      error = assert_raises(ActiveRecord::TransactionAborted) do
        connection.transaction do
          connection.materialize_transactions

          # The connection is lost in a clean transaction: the next statement reconnects and restores it.
          connection.instance_variable_set(:@needs_reconnect, true)
          armed = true
          connection.insert("INSERT INTO invalidated_rows (value) VALUES (100)")
        end
      end

      assert_instance_of ActiveRecord::Deadlocked, error.cause
      assert_empty connection.select_values("SELECT value FROM invalidated_rows")
    ensure
      ActiveSupport::Notifications.unsubscribe(subscriber) if subscriber
      connection&.drop_table(:invalidated_rows, if_exists: true)
    end

    def test_commit_after_a_rollback_error_in_a_start_notification_of_a_restore_raises_transaction_aborted
      connection = ActiveRecord::Base.lease_connection
      armed = false
      subscriber = ActiveSupport::Notifications.subscribe("start_transaction.active_record") do |event|
        if armed && event.payload[:connection].equal?(connection)
          armed = false
          connection.send(:with_raw_connection) do |raw_connection|
            raw_connection.query("ROLLBACK")
            raise ActiveRecord::Deadlocked, "made-up deadlock"
          end
        end
      rescue ActiveRecord::Deadlocked
      end

      error = assert_raises(ActiveRecord::TransactionAborted) do
        connection.transaction do
          connection.materialize_transactions

          # The connection is lost in a clean transaction: the commit reconnects and restores it.
          connection.instance_variable_set(:@verified, false)
          connection.instance_variable_set(:@last_activity, nil)
          connection.instance_variable_set(:@needs_reconnect, true)
          armed = true
        end
      end

      assert_instance_of ActiveRecord::Deadlocked, error.cause
      assert_equal 0, connection.open_transactions
    ensure
      ActiveSupport::Notifications.unsubscribe(subscriber) if subscriber
    end

    def test_reconnect_after_a_rollback_error_in_a_savepoint_does_not_restore_the_aborted_transaction
      connection = ActiveRecord::Base.lease_connection
      connection.create_table(:invalidated_rows, force: true) { |t| t.integer :value }

      queries = capture_sql do
        assert_raises(ActiveRecord::TransactionAborted) do
          connection.transaction(joinable: false) do
            connection.transaction(requires_new: true) do
              assert_kind_of ActiveRecord::ConnectionAdapters::SavepointTransaction, connection.current_transaction
              connection.insert("INSERT INTO invalidated_rows (value) VALUES (100)")
              connection.send(:with_raw_connection) do |raw_connection|
                raw_connection.query("ROLLBACK")
                raise ActiveRecord::Deadlocked, "made-up deadlock"
              end
            end
          rescue ActiveRecord::Deadlocked
            # The savepoint's rollback leaves the outer transaction clean, so a reconnect could restore it.
            connection.instance_variable_set(:@needs_reconnect, true)
            connection.send(:with_raw_connection, materialize_transactions: false) { }
          end
        end
      end

      assert_equal 1, queries.count("BEGIN")

      # A BEGIN restored onto the new connection would keep this write from other connections.
      connection.insert("INSERT INTO invalidated_rows (value) VALUES (200)")
      other = ActiveRecord::Base.connection_pool.checkout
      assert_equal [200], other.select_values("SELECT value FROM invalidated_rows")
    ensure
      ActiveRecord::Base.connection_pool.checkin(other) if other
      connection&.drop_table(:invalidated_rows, if_exists: true)
    end

    def test_nested_transaction_rescue_still_sees_deadlocked_when_parent_is_a_restartable_savepoint
      connection = ActiveRecord::Base.lease_connection
      rescued = nil

      assert_raises(ActiveRecord::TransactionAborted) do
        connection.transaction do
          connection.select_value("SELECT 1")

          connection.transaction(requires_new: true) do
            assert_kind_of ActiveRecord::ConnectionAdapters::SavepointTransaction, connection.current_transaction

            connection.transaction(requires_new: true) do
              assert_kind_of ActiveRecord::ConnectionAdapters::RestartParentTransaction, connection.current_transaction
              connection.send(:with_raw_connection) do |raw_connection|
                raw_connection.query("ROLLBACK")
                raise ActiveRecord::Deadlocked, "made-up deadlock"
              end
            end
          rescue ActiveRecord::Deadlocked => error
            rescued = error
          end
        end
      end

      assert_equal "made-up deadlock", rescued&.message
    end

    def test_query_while_a_rollback_error_propagates_raises_transaction_aborted
      connection = ActiveRecord::Base.lease_connection

      error = assert_raises(ActiveRecord::TransactionAborted) do
        connection.transaction do
          connection.send(:with_raw_connection) do |raw_connection|
            raw_connection.query("ROLLBACK")
            raise ActiveRecord::Deadlocked, "made-up deadlock"
          end
        ensure
          connection.select_value("SELECT 1")
        end
      end

      assert_instance_of ActiveRecord::Deadlocked, error.cause
      assert_equal 0, connection.open_transactions
    end

    def test_query_in_after_rollback_of_a_nested_transaction_raises_transaction_aborted
      connection = ActiveRecord::Base.lease_connection
      connection.create_table(:invalidated_rows, force: true) { |t| t.integer :value }
      model = Class.new(ActiveRecord::Base) do
        self.table_name = "invalidated_rows"
        after_rollback { self.class.lease_connection.select_value("SELECT 1") }
      end

      error = assert_raises(ActiveRecord::TransactionAborted) do
        connection.transaction do
          connection.select_value("SELECT 1")

          connection.transaction(requires_new: true) do
            assert_kind_of ActiveRecord::ConnectionAdapters::SavepointTransaction, connection.current_transaction
            model.create!(value: 1)
            connection.send(:with_raw_connection) do |raw_connection|
              raw_connection.query("ROLLBACK")
              raise ActiveRecord::Deadlocked, "made-up deadlock"
            end
          end
        end
      end

      assert_instance_of ActiveRecord::Deadlocked, error.cause
    ensure
      connection&.drop_table(:invalidated_rows, if_exists: true)
    end

    def test_after_all_transactions_commit_in_an_invalidated_transaction_drops_the_block
      connection = ActiveRecord::Base.lease_connection
      called = 0

      assert_raises(ActiveRecord::TransactionAborted) do
        connection.transaction do
          connection.send(:with_raw_connection) do |raw_connection|
            raw_connection.query("ROLLBACK")
            raise ActiveRecord::Deadlocked, "made-up deadlock"
          end
        rescue ActiveRecord::Deadlocked
          assert_predicate connection.current_transaction, :invalidated?
          ActiveRecord.after_all_transactions_commit { called += 1 }
          assert_equal 0, called
        end
      end

      assert_equal 0, called
    end

    def test_after_all_transactions_commit_drops_the_block_when_one_of_two_databases_is_aborted
      connection = ActiveRecord::Base.lease_connection
      called = 0

      ARUnit2Model.transaction do
        assert_raises(ActiveRecord::TransactionAborted) do
          connection.transaction do
            connection.send(:with_raw_connection) do |raw_connection|
              raw_connection.query("ROLLBACK")
              raise ActiveRecord::Deadlocked, "made-up deadlock"
            end
          rescue ActiveRecord::Deadlocked
            assert_predicate connection.current_transaction, :aborted?
            assert_not_predicate ARUnit2Model.lease_connection.current_transaction, :aborted?
            ActiveRecord.after_all_transactions_commit { called += 1 }
          end
        end
      end

      assert_equal 0, called
    end

    def test_advisory_lock_released_in_an_invalidated_transaction_stays_held
      connection = ActiveRecord::Base.lease_connection
      lock_name = "invalidated_transaction_test_lock"

      error = assert_raises(ActiveRecord::TransactionAborted) do
        connection.transaction do
          connection.get_advisory_lock(lock_name)
          connection.send(:with_raw_connection) do |raw_connection|
            raw_connection.query("ROLLBACK")
            raise ActiveRecord::Deadlocked, "made-up deadlock"
          end
        ensure
          connection.release_advisory_lock(lock_name)
        end
      end

      assert_instance_of ActiveRecord::Deadlocked, error.cause
      assert connection.release_advisory_lock(lock_name), "the lock should still be held after the block"
    end
  end
end
