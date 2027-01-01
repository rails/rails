# frozen_string_literal: true

require "cases/helper"
require "active_support/testing/ractors_assertions"
require "models/course"
require "models/topic"

module ActiveRecord
  module ConnectionAdapters
    class RactorConnectionHandlingTest < ActiveRecord::TestCase
      include ActiveSupport::Testing::RactorsAssertions
      include ActiveSupport::Testing::Isolation

      self.use_transactional_tests = false

      setup do
        create_widgets_table
      end

      teardown do
        RactorConnectionHandler::Proxy.checkin_all_connections
        drop_widgets_table
        ActiveRecord::Base.connection_handler.clear_active_connections!
      end

      if !in_memory_db? && RUBY_VERSION >= "4.0"
        class ErrorResponseTest < RactorConnectionHandlingTest
          def test_rebuilds_active_record_errors_with_the_remote_error_as_cause
            original = raised { raise ActiveRecord::StatementInvalid.new("boom", sql: "SELECT 1") }
            response = RactorConnectionHandler::Proxy::ErrorResponse.new(original)
            assert_ractor_shareable(response)

            pool = Object.new
            error = response.exception(connection_pool: pool)
            assert_instance_of ActiveRecord::StatementInvalid, error
            assert_equal "boom", error.message
            assert_equal "SELECT 1", error.sql
            assert_same pool, error.connection_pool
            assert_equal original.backtrace, error.backtrace.first(original.backtrace.size)

            remote = error.cause
            assert_instance_of RactorConnectionHandler::Proxy::RemoteError, remote
            assert_equal ActiveRecord::StatementInvalid, remote.error_class
            assert_equal "boom", remote.message
            assert_equal original.backtrace, remote.backtrace
            assert_nil remote.cause
          end

          def test_rebuilds_only_errors_whose_state_is_plain_data
            error = RactorConnectionHandler::Proxy::ErrorResponse.new(raised { {}.fetch(:ractor_probe) }).exception
            assert_instance_of KeyError, error
            assert_equal "key not found: :ractor_probe", error.message

            error = RactorConnectionHandler::Proxy::ErrorResponse.new(raised { raise Errno::ECONNREFUSED, "db" }).exception
            assert_instance_of RactorConnectionHandler::Proxy::RemoteError, error
            assert_equal Errno::ECONNREFUSED, error.error_class
            assert_equal "Connection refused - db", error.message

            stateless = Class.new(StandardError)
            error = RactorConnectionHandler::Proxy::ErrorResponse.new(raised { raise stateless, "plain" }).exception
            assert_instance_of stateless, error

            stateful = raised { raise stateless, "connection lost" }
            stateful.instance_variable_set(:@connection, Mutex.new)
            error = RactorConnectionHandler::Proxy::ErrorResponse.new(stateful).exception
            assert_instance_of RactorConnectionHandler::Proxy::RemoteError, error
            assert_equal stateless, error.error_class
            assert_equal "connection lost", error.message
            assert_not error.instance_variable_defined?(:@connection)

            unshareable = ActiveRecord::ActiveRecordError.new("pinned")
            unshareable.instance_variable_set(:@lock, Mutex.new)
            assert_raises(Ractor::Error) { RactorConnectionHandler::Proxy::ErrorResponse.new(unshareable) }
          end

          def test_rebuilds_classes_with_custom_constructors
            response = RactorConnectionHandler::Proxy::ErrorResponse.new(
              ActiveRecord::MismatchedForeignKey.new(
                message: "fk mismatch", sql: "ALTER TABLE widgets", query_parser: ->(sql) { { table: sql } }
              )
            )
            assert_ractor_shareable(response)

            error = response.exception
            assert_instance_of ActiveRecord::MismatchedForeignKey, error
            assert_match(/fk mismatch/, error.message)
            assert_equal "ALTER TABLE widgets", error.sql

            query_parser = error.instance_variable_get(:@query_parser)
            assert_ractor_shareable(query_parser)
            assert_predicate query_parser, :lambda?
            assert_equal({ table: "widgets" }, query_parser.call("widgets"))
          end

          def test_transports_the_cause_chain
            driver_error_class = Class.new(StandardError)
            original = raised do
              raise driver_error_class, "no such table"
            rescue => driver_error
              raise ActiveRecord::StatementInvalid.new("boom", sql: "SELECT 1"), cause: driver_error
            end

            response = RactorConnectionHandler::Proxy::ErrorResponse.new(original)
            assert_ractor_shareable(response)

            error = response.exception
            assert_instance_of ActiveRecord::StatementInvalid, error
            assert_equal ActiveRecord::StatementInvalid, error.cause.error_class

            driver_error = error.cause.cause
            assert_instance_of RactorConnectionHandler::Proxy::RemoteError, driver_error
            assert_equal driver_error_class, driver_error.error_class
            assert_equal "no such table", driver_error.message
            assert_equal original.cause.backtrace, driver_error.backtrace
            assert_nil driver_error.cause
          end

          private
            def raised
              yield
              flunk "expected the block to raise"
            rescue => error
              error
            end
        end

        class ProxyConnectionPoolTest < RactorConnectionHandlingTest
          def test_lease_connection_checks_out_once_and_marks_sticky
            pool = proxy_pool

            assert_not pool.active_connection?
            assert pool.permanent_lease?

            conn = pool.lease_connection
            assert_kind_of RactorConnectionHandler::AbstractProxyAdapter, conn
            assert pool.active_connection?
            assert_not pool.permanent_lease?

            assert_same conn, pool.lease_connection
          end

          def test_release_connection_returns_connection_and_clears_lease
            pool = proxy_pool
            pool.lease_connection

            assert pool.release_connection
            assert_not pool.active_connection?
            assert pool.permanent_lease?

            assert_not pool.release_connection
          end

          def test_unpin_releases_the_main_pool_that_was_pinned
            reading = RactorConnectionHandler.instance.establish_connection(main_pool.db_config, role: :reading)
            setup_shared_connection_pool
            reading.pin_connection!(false)
            reading.unpin_connection!

            assert_equal 0, main_pool.stat[:busy]
          ensure
            teardown_shared_connection_pool
            RactorConnectionHandler.instance.remove_connection_pool("ActiveRecord::Base", role: :reading)
          end

          if Process.respond_to?(:fork)
            def test_unpin_in_a_forked_child_skips_the_discarded_main_pool
              pool = proxy_pool
              pool.pin_connection!(false)

              pid = fork do
                pool.unpin_connection!
                exit!(0)
              rescue Exception
                exit!(1)
              end
              Process.wait(pid)

              assert_predicate $?, :success?
            ensure
              pool.unpin_connection!
            end
          end

          def test_with_connection_yields_and_releases_when_not_sticky
            pool = proxy_pool

            yielded = nil
            pool.with_connection { |c| yielded = c }

            assert_kind_of RactorConnectionHandler::AbstractProxyAdapter, yielded
            assert_not pool.active_connection?
          end

          def test_with_connection_keeps_lease_when_already_sticky
            pool = proxy_pool
            conn = pool.lease_connection

            pool.with_connection { |c| assert_same conn, c }

            assert pool.active_connection?
          end

          def test_with_connection_prevent_permanent_checkout_releases_a_lease_taken_inside
            pool = proxy_pool

            pool.with_connection(prevent_permanent_checkout: true) do |c|
              assert_same c, pool.lease_connection
            end

            assert_not pool.active_connection?
          end

          def test_with_connection_prevent_permanent_checkout_wont_clear_sticky_lease_set_before_by_lease_connection
            pool = proxy_pool
            pool.release_connection
            assert_not pool.active_connection?

            leased_connection = nil
            pool.with_connection do |connection|
              leased_connection = pool.lease_connection
              assert_same connection, leased_connection

              pool.with_connection(prevent_permanent_checkout: true) do |inner_connection|
                assert_same leased_connection, inner_connection
              end

              # NOTE: do not call #lease_connection here: it would set
              # sticky = true again and hide the bug.
              assert pool.active_connection?
            end

            assert pool.active_connection?
            assert_same leased_connection, pool.lease_connection
          ensure
            pool.release_connection
          end

          def test_query_cache_toggles_and_block_forms_restore_previous_state
            pool = proxy_pool
            assert_not pool.query_cache_enabled
            assert pool.dirties_query_cache

            pool.enable_query_cache { assert pool.query_cache_enabled }
            assert_not pool.query_cache_enabled

            pool.enable_query_cache!
            assert pool.query_cache_enabled

            pool.disable_query_cache { assert_not pool.query_cache_enabled }
            assert pool.query_cache_enabled

            pool.disable_query_cache!
            assert_not pool.query_cache_enabled
          end

          def test_with_pool_transaction_isolation_level_is_a_noop_without_a_default_level
            pool = proxy_pool

            ActiveRecord.with_transaction_isolation_level(nil) do
              observed = :not_yielded
              pool.with_pool_transaction_isolation_level(:serializable, false) do
                observed = pool.pool_transaction_isolation_level
              end
              assert_nil observed
            end
          end

          def test_with_pool_transaction_isolation_level_sets_and_restores
            pool = proxy_pool

            ActiveRecord.with_transaction_isolation_level(:read_committed) do
              observed = nil
              pool.with_pool_transaction_isolation_level(:serializable, false) do
                observed = pool.pool_transaction_isolation_level
              end
              assert_equal :serializable, observed
              assert_nil pool.pool_transaction_isolation_level
            end
          end

          def test_with_pool_transaction_isolation_level_raises_when_transaction_open_and_level_differs
            pool = proxy_pool

            ActiveRecord.with_transaction_isolation_level(:read_committed) do
              pool.pool_transaction_isolation_level = :serializable
              assert_raises(ActiveRecord::TransactionIsolationError) do
                pool.with_pool_transaction_isolation_level(:read_committed, true) { }
              end
              assert_equal :serializable, pool.pool_transaction_isolation_level
            end
          end
        end

        class HandlerTest < RactorConnectionHandlingTest
          def test_connection_pool_list_returns_ractor_pools
            pools = RactorConnectionHandler.instance.connection_pool_list
            assert pools.all? { |p| p.is_a?(RactorConnectionHandler::ProxyConnectionPool) }
            assert_includes pools.map { |p| p.db_config.name }, "primary"
          end

          def test_retrieve_connection_pool_mirrors_the_main_pool
            pool = proxy_pool
            assert_equal "primary", pool.db_config.name
            assert_equal :writing, pool.role
            assert_equal :default, pool.shard
            assert_equal ["ActiveRecord::Base", :writing, :default, main_pool.pool_config.pool_token], pool.key
          end

          def test_unknown_connection_name_has_no_pool_and_is_not_connected
            handler = RactorConnectionHandler.instance
            assert_nil handler.retrieve_connection_pool("Nonexistent::Base")
            assert_not handler.connected?("Nonexistent::Base")
          end

          def test_establish_connection_reuses_the_main_pool_for_a_config_copy
            pool_before = main_pool
            pool = RactorConnectionHandler.instance.establish_connection(pool_before.db_config)

            assert_equal ["ActiveRecord::Base", :writing, :default, pool_before.pool_config.pool_token], pool.key
            assert_same pool_before, main_pool
          end

          def test_clear_active_connections_releases_retrieved_connections
            handler = RactorConnectionHandler.instance
            assert_kind_of RactorConnectionHandler::AbstractProxyAdapter, handler.retrieve_connection("ActiveRecord::Base")
            assert_true handler.active_connections?
            assert handler.connected?("ActiveRecord::Base")

            handler.clear_active_connections!
            assert_false handler.active_connections?
          end
        end

        class ProxyAdapterTest < RactorConnectionHandlingTest
          def test_reports_concrete_adapter_behavior
            real = ActiveRecord::Base.lease_connection
            conn = proxy_connection

            assert_equal real.adapter_name, conn.adapter_name
            assert_equal real.quote("it's"), conn.quote("it's")
            assert_equal real.quote_column_name("name"), conn.quote_column_name("name")
            assert_equal real.quote_table_name("a.b"), conn.quote_table_name("a.b")
            assert_equal real.supports_insert_returning?, conn.supports_insert_returning?
            assert_equal real.supports_lateral_joins?, conn.supports_lateral_joins?
            assert_equal real.supports_savepoints?, conn.supports_savepoints?
            assert_equal real.supports_values_table?, conn.supports_values_table?
            assert_equal real.high_precision_current_timestamp, conn.high_precision_current_timestamp
          end

          def test_main_operations_do_not_freeze_the_deadline_of_the_caller
            deadline = ActiveSupport::Deadline.new(60)
            ActiveSupport.with_deadline(deadline) { RactorConnectionHandler::Proxy.main_operation { } }

            assert_not_predicate deadline, :frozen?
          end

          def test_caches_capability_lookups
            conn = proxy_connection
            calls = 0
            main_side.define_singleton_method(:supports_ractor_probe?) { calls += 1; true }

            assert conn.supports_ractor_probe?
            assert conn.supports_ractor_probe?
            assert_equal 1, calls
          end

          def test_quoted_name_caches_stop_at_the_entry_and_byte_limits
            conn = proxy_connection
            calls = Hash.new(0)
            main_side.singleton_class.prepend(Module.new do
              define_method(:quote_column_name) { |name| calls[:column] += 1; super(name) }
              define_method(:quote_table_name) { |name| calls[:table] += 1; super(name) }
            end)

            stub_const(Quoting::ClassMethods, :QUOTED_NAMES_CACHE_LIMIT, 1) do
              %i[column table].each do |kind|
                quote = ->(name) { conn.public_send(:"quote_#{kind}_name", name) }

                2.times { assert_includes quote.("é" * 512), "é" * 512 }
                assert_equal 2, calls[kind]

                2.times { assert_includes quote.("cached_#{kind}"), "cached_#{kind}" }
                assert_equal 3, calls[kind]

                2.times { assert_includes quote.("uncached_#{kind}"), "uncached_#{kind}" }
                assert_equal 5, calls[kind]
              end
            end
          end

          def test_health_methods_reflect_underlying_connection
            conn = proxy_connection

            assert conn.connected?
            assert conn.active?
            assert_same conn, conn.verify!

            conn.release_connection
            assert_not conn.connected?
            assert_not conn.active?
          end

          def test_pinned_connection_is_marked_proxied_until_released
            conn = proxy_connection
            pinned = main_side

            assert_predicate pinned, :proxied?

            conn.release_connection
            assert_not_predicate pinned, :proxied?
          end

          def test_stale_pinned_connection_does_not_reconnect_away_an_open_transaction
            conn = proxy_connection
            pinned = main_side
            reconnect = ->(**) { raise "the concrete adapter must not reconnect a token-pinned connection on its own" }

            pinned.stub(:reconnect!, reconnect) do
              conn.transaction do
                conn.insert(Arel.sql("INSERT INTO #{widgets_table} (name, price) VALUES ('first', 1)"))

                pinned.instance_variable_set(:@verified, false)
                pinned.instance_variable_set(:@last_activity, nil)
                pinned.stub(:active?, false) do
                  conn.insert(Arel.sql("INSERT INTO #{widgets_table} (name, price) VALUES ('second', 2)"))
                end
              end
            end

            assert_equal ["first", "second"], conn.select_values("SELECT name FROM #{widgets_table} ORDER BY id")
          end

          def test_checkout_does_not_connect_until_first_use
            main_pool.disconnect!
            conn = proxy_connection

            assert_not_predicate main_side, :connected?
            conn.transaction { }
            assert_not_predicate main_side, :connected?

            assert_equal 42, conn.select_value("SELECT 42")
            assert_predicate main_side, :connected?
          end

          def test_checkout_does_not_verify_a_recently_used_connection
            proxy_pool.with_connection { |conn| conn.select_value("SELECT 1") }
            pinned = main_pool.connections.sole

            pinned.stub(:active?, -> { flunk "a recently used connection should not be verified" }) do
              proxy_pool.with_connection do |conn|
                assert_same pinned, main_side
                assert_equal 42, conn.select_value("SELECT 42")
              end
            end
          end

          def test_first_use_reconnects_a_connection_that_died_while_idle
            proxy_pool.with_connection { |conn| conn.select_value("SELECT 1") }
            pinned = main_pool.connections.sole
            close_connection(pinned)
            pinned.instance_variable_set(:@last_activity, nil)

            proxy_pool.with_connection do |conn|
              assert_equal 42, conn.select_value("SELECT 42")
            end
          end

          def test_savepoints_are_mirrored_by_main_side_transactions
            conn = proxy_connection

            conn.transaction do
              conn.transaction(requires_new: true) do
                conn.insert(Arel.sql("INSERT INTO #{widgets_table} (name, price) VALUES ('inner', 1)"))
                assert_equal 2, main_side.open_transactions
              end
              assert_equal 1, main_side.open_transactions
            end

            assert_equal 0, main_side.open_transactions
            assert_equal ["inner"], conn.select_values("SELECT name FROM #{widgets_table}")
          end

          def test_savepoint_rollback_on_an_inactive_connection_keeps_the_main_side_in_step
            conn = proxy_connection

            conn.transaction do
              main_side.stub(:active?, false) do
                conn.transaction(requires_new: true) do
                  conn.insert(Arel.sql("INSERT INTO #{widgets_table} (name, price) VALUES ('inner', 1)"))
                  raise ActiveRecord::Rollback
                end
              end

              assert_equal 1, main_side.open_transactions
            end

            assert_equal 0, main_side.open_transactions
          end

          def test_remote_schema_change_prevents_restoring_the_transaction
            conn = proxy_connection
            skip "DDL ends the transaction" unless conn.supports_ddl_transactions?

            conn.transaction do
              conn.add_column(widgets_table, :ractor_probe, :integer)
              close_connection(main_side)

              assert_raises(ActiveRecord::ConnectionNotEstablished, ActiveRecord::ConnectionFailed) do
                conn.select_all("SELECT 42", nil, [], allow_retry: true)
              end
              raise ActiveRecord::Rollback
            end
          end

          def test_query_after_the_main_side_reset_the_transaction_does_not_run_outside_it
            conn = proxy_connection

            assert_raises(ActiveRecord::ConnectionNotEstablished) do
              conn.transaction do
                conn.insert(Arel.sql("INSERT INTO #{widgets_table} (name, price) VALUES ('first', 1)"))
                main_side.disconnect!
                conn.insert(Arel.sql("INSERT INTO #{widgets_table} (name, price) VALUES ('second', 2)"))
              end
            end

            assert_equal [], main_pool.with_connection { |c| c.select_values("SELECT name FROM #{widgets_table}") }
          end

          def test_transaction_invalidated_by_the_server_is_ended_on_the_main_side
            conn = proxy_connection
            pinned = main_side

            pinned.stub(:savepoint_errors_invalidate_transactions?, true) do
              assert_raises(ActiveRecord::Deadlocked) do
                conn.transaction do
                  conn.insert(Arel.sql("INSERT INTO #{widgets_table} (name, price) VALUES ('doomed', 1)"))
                  with_server_side_deadlock_on_next_query(pinned) do
                    conn.select_value("SELECT 1")
                  end
                end
              end
            end

            assert_equal 0, pinned.open_transactions
            conn.transaction do
              conn.insert(Arel.sql("INSERT INTO #{widgets_table} (name, price) VALUES ('after', 2)"))
            end
            assert_equal ["after"], main_pool.with_connection { |c| c.select_values("SELECT name FROM #{widgets_table}") }
          end

          def test_failed_commit_is_rolled_back_on_the_main_side
            conn = proxy_connection
            pinned = main_side
            failing_commit = -> { raise ActiveRecord::StatementInvalid, "made-up commit failure" }

            error = assert_raises(ActiveRecord::StatementInvalid) do
              pinned.stub(:commit_db_transaction, failing_commit) do
                conn.transaction do
                  conn.insert(Arel.sql("INSERT INTO #{widgets_table} (name, price) VALUES ('uncommitted', 1)"))
                end
              end
            end

            assert_equal "made-up commit failure", error.message
            assert_equal 0, pinned.open_transactions
            assert_not raw_transaction_open?(pinned)
            assert_equal [], conn.select_values("SELECT name FROM #{widgets_table}")
          end

          def test_failed_savepoint_release_is_rolled_back_on_the_main_side
            conn = proxy_connection
            pinned = main_side
            failing_release = ->(*) { raise ActiveRecord::StatementInvalid, "made-up release failure" }

            conn.transaction do
              conn.insert(Arel.sql("INSERT INTO #{widgets_table} (name, price) VALUES ('outer', 1)"))

              assert_raises(ActiveRecord::StatementInvalid) do
                pinned.stub(:release_savepoint, failing_release) do
                  conn.transaction(requires_new: true) do
                    conn.insert(Arel.sql("INSERT INTO #{widgets_table} (name, price) VALUES ('inner', 2)"))
                  end
                end
              end

              assert_equal 1, pinned.open_transactions
            end

            assert_equal ["outer"], conn.select_values("SELECT name FROM #{widgets_table}")
          end

          def test_savepoint_rolled_back_by_before_commit_is_rolled_back_on_the_main_side
            conn = proxy_connection
            pinned = main_side

            conn.transaction do
              conn.insert(Arel.sql("INSERT INTO #{widgets_table} (name, price) VALUES ('outer', 1)"))

              conn.transaction(requires_new: true, joinable: false) do
                conn.transaction(requires_new: true) do
                  conn.insert(Arel.sql("INSERT INTO #{widgets_table} (name, price) VALUES ('inner', 2)"))
                  conn.current_transaction.before_commit { raise ActiveRecord::Rollback }
                end

                assert_equal 2, pinned.open_transactions
              end

              assert_equal 1, pinned.open_transactions
            end

            assert_equal ["outer"], conn.select_values("SELECT name FROM #{widgets_table}")
          end

          def test_execute_returns_materialized_result
            result = proxy_connection.execute("SELECT 1 AS one")
            assert_kind_of ActiveRecord::Result, result
            assert_equal [[1]], result.rows
          end

          def test_select_all_preserves_concrete_column_types
            conn = proxy_connection
            conn.insert(Arel.sql("INSERT INTO #{widgets_table} (name, price) VALUES ('w', 5)"))

            sql = "SELECT id, name FROM #{widgets_table}"
            result = conn.select_all(sql)
            direct = ActiveRecord::Base.lease_connection.select_all(sql)

            assert_equal direct.column_types, result.column_types
            if (expected = direct.column_types["id"])
              assert_equal expected.type, result.column_types["id"].type
            end
          end

          if current_adapter?(:SQLite3Adapter)
            def test_insert_returns_generated_id_read_from_the_connection
              conn = proxy_connection
              raw_connection = main_side.instance_variable_get(:@raw_connection)
              read_last_id = ->(_result) { raw_connection.last_insert_row_id }

              id = conn.stub(:supports_insert_returning?, false) do
                main_side.stub(:last_inserted_id, read_last_id) do
                  conn.insert(Arel.sql("INSERT INTO #{widgets_table} (name, price) VALUES ('no_returning', 3)"))
                end
              end

              assert_kind_of Integer, id
              assert_equal id, conn.select_value("SELECT id FROM #{widgets_table} WHERE name = 'no_returning'")
            end
          end

          def test_exec_query_casts_binds_with_concrete_adapter
            conn = proxy_connection
            skip unless conn.prepared_statements
            conn.insert(Arel.sql("INSERT INTO #{widgets_table} (name, price) VALUES ('cheap', 1)"))
            conn.insert(Arel.sql("INSERT INTO #{widgets_table} (name, price) VALUES ('dear', 10)"))

            rows = conn.exec_query(
              "SELECT name FROM #{widgets_table} WHERE price > #{bind_placeholder(1)}", "SQL",
              [Relation::QueryAttribute.new("price", 5, Type::Integer.new)]
            ).rows
            assert_equal [["dear"]], rows
          end

          def test_arel_compilation_uses_token_pinned_connection
            conn = proxy_connection
            table = Arel::Table.new(name: widgets_table)
            manager = table.project(table[:id]).lock(Arel.sql("FOR UPDATE"))

            sql = conn.to_sql(manager)

            if current_adapter?(:SQLite3Adapter)
              assert_no_match(/FOR UPDATE/, sql)
            else
              assert_match(/FOR UPDATE/, sql)
            end

            assert_equal 1, main_pool.connections.size
          end

          def test_nested_savepoint_rollback_preserves_outer_transaction
            conn = proxy_connection

            conn.transaction do
              conn.insert(Arel.sql("INSERT INTO #{widgets_table} (name, price) VALUES ('outer', 1)"))
              conn.transaction(requires_new: true) do
                conn.insert(Arel.sql("INSERT INTO #{widgets_table} (name, price) VALUES ('inner', 2)"))
                raise ActiveRecord::Rollback
              end
            end

            assert_equal ["outer"], conn.select_values("SELECT name FROM #{widgets_table}")
          end

          def test_connection_failure_is_not_retried_without_allow_retry
            conn = proxy_connection

            with_connection_closed_on_next_query(main_side) do
              assert_raises(ActiveRecord::ConnectionNotEstablished, ActiveRecord::ConnectionFailed) do
                conn.select_all("SELECT 42")
              end
            end

            assert_equal 1, conn.select_value("SELECT 1")
          end

          def test_allow_retry_reconnects_a_dead_connection_and_restores_clean_transaction_state
            conn = proxy_connection
            pinned = main_side

            conn.transaction do
              conn.materialize_transactions

              with_connection_closed_on_next_query(pinned) do
                assert_equal [[42]], conn.select_all("SELECT 42", nil, [], allow_retry: true).rows
              end

              assert pinned.transaction_open?
              conn.insert(Arel.sql("INSERT INTO #{widgets_table} (name, price) VALUES ('retried', 1)"))
            end

            assert_equal ["retried"], conn.select_values("SELECT name FROM #{widgets_table}")
          end

          def test_allow_retry_does_not_retry_inside_a_dirty_transaction
            conn = proxy_connection
            pinned = main_side

            assert_raises(ActiveRecord::ConnectionNotEstablished, ActiveRecord::ConnectionFailed) do
              conn.transaction do
                conn.insert(Arel.sql("INSERT INTO #{widgets_table} (name, price) VALUES ('doomed', 1)"))

                with_connection_closed_on_next_query(pinned) do
                  conn.select_all("SELECT 42", nil, [], allow_retry: true)
                end
              end
            end

            assert_equal [], proxy_connection.select_values("SELECT name FROM #{widgets_table}")
          end

          def test_commit_raises_when_the_pool_disconnected_the_pinned_connection_mid_transaction
            conn = proxy_connection
            pinned = main_side

            assert_raises(ActiveRecord::ConnectionNotEstablished) do
              conn.transaction do
                conn.insert(Arel.sql("INSERT INTO #{widgets_table} (name, price) VALUES ('lost', 1)"))
                main_pool.disconnect!
                assert_not pinned.transaction_open?
              end
            end

            assert_not conn.transaction_open?
            assert_equal [], main_pool.with_connection { |c| c.select_values("SELECT name FROM #{widgets_table}") }
          end

          def test_close_returns_connection_to_pool_and_clears_lease
            pool = proxy_pool
            conn = pool.lease_connection

            conn.close

            assert_not pool.active_connection?
            assert_not conn.connected?
            assert_empty RactorConnectionHandler::Proxy.connections

            assert_equal 1, pool.lease_connection.select_value("SELECT 1")
          end

          def test_throw_away_removes_connection_from_both_pools
            conn = proxy_pool.checkout
            pinned = main_side

            conn.throw_away!

            assert_not conn.connected?
            assert_empty RactorConnectionHandler::Proxy.connections
            assert_not_includes main_pool.connections, pinned
          end

          private
            def main_side
              RactorConnectionHandler::Proxy.connections.values.first
            end

            def close_connection(connection)
              connection.instance_variable_get(:@raw_connection).close
            end

            # Closes the connection as the next query starts, so the query fails
            # partway through, instead of the connection being found closed (and
            # reconnected) beforehand.
            def with_connection_closed_on_next_query(connection, &block)
              perform_query = connection.method(:perform_query)
              closed = false
              close_once = ->(raw_connection, intent) do
                unless closed
                  closed = true
                  raw_connection.close
                end
                perform_query.call(raw_connection, intent)
              end

              connection.stub(:perform_query, close_once, &block)
            end

            # Emulates a server that aborts the whole transaction on deadlock, as
            # MySQL does, before reporting the error.
            def with_server_side_deadlock_on_next_query(connection, &block)
              perform_query = connection.method(:perform_query)
              deadlocked = false
              deadlock_once = ->(raw_connection, intent) do
                unless deadlocked
                  deadlocked = true
                  if current_adapter?(:SQLite3Adapter)
                    raw_connection.execute("ROLLBACK")
                  else
                    raw_connection.query("ROLLBACK")
                  end
                  raise ActiveRecord::Deadlocked, "made-up deadlock"
                end
                perform_query.call(raw_connection, intent)
              end

              connection.stub(:perform_query, deadlock_once, &block)
            end

            def bind_placeholder(position)
              current_adapter?(:PostgreSQLAdapter) ? "$#{position}" : "?"
            end
        end

        class WorkerRactorTest < RactorConnectionHandlingTest
          # Executors can't run on a worker Ractor yet, so this stands in for one
          # whose deadline only the worker sees, like a request it is serving.
          WorkerOnlyExecutor = Data.define(:ends_at) do
            def deadline
              return ActiveSupport::Deadline::Null if Ractor.main?

              ActiveSupport::Deadline.new(ends_at - Process.clock_gettime(Process::CLOCK_MONOTONIC))
            end
          end

          def test_connection_checkout_respects_the_worker_deadline
            outcome = with_worker_deadline(-1) do
              on_ractor do
                pool = ConnectionAdapters::RactorConnectionHandler.instance.retrieve_connection_pool("ActiveRecord::Base")
                pool.with_connection { "checked out" }
              rescue => e
                e.class.name
              end
            end

            assert_equal "ActiveRecord::DeadlineExceededError", outcome
          end

          def test_query_past_the_worker_deadline_raises
            outcome = on_ractor do
              ActiveSupport.with_deadline(ActiveSupport::Deadline.new(60)) do
                pool = ConnectionAdapters::RactorConnectionHandler.instance.retrieve_connection_pool("ActiveRecord::Base")
                pool.with_connection do |conn|
                  ActiveSupport.deadline.close
                  conn.select_value("SELECT 1")
                rescue => e
                  e.class.name
                end
              end
            end

            assert_equal "ActiveRecord::DeadlineExceededError", outcome
          end

          def test_commit_past_the_worker_deadline_is_rolled_back
            table = widgets_table
            outcome = on_ractor(table) do |widgets|
              ActiveSupport.with_deadline(ActiveSupport::Deadline.new(60)) do
                pool = ConnectionAdapters::RactorConnectionHandler.instance.retrieve_connection_pool("ActiveRecord::Base")
                pool.with_connection do |conn|
                  conn.transaction do
                    conn.insert(Arel.sql("INSERT INTO #{widgets} (name, price) VALUES ('late', 1)"))
                    ActiveSupport.deadline.close
                  end
                  "committed"
                rescue => e
                  e.class.name
                end
              end
            end

            assert_equal "ActiveRecord::DeadlineExceededError", outcome
            assert_equal 0, ActiveRecord::Base.lease_connection.select_value("SELECT COUNT(*) FROM #{widgets_table} WHERE name = 'late'")
          end

          class WorkerRactorOnlyModel < ActiveRecord::Base
            self.table_name = "topics"
          end

          setup do
            Ractor.make_shareable(ActiveRecord.query_transformers)
            Ractor.make_shareable(ActiveRecord.schema_ignored_tables)
            install_shareable_notifications_snapshot
          end

          def test_select_value_through_automatic_handler
            result = on_ractor do
              ActiveRecord::Base.with_connection { |conn| conn.select_value("SELECT 41 + 1") }
            end
            assert_equal 42, result
          end

          if supports_explain_generic_plan?
            def test_explain_generic_plan_leaves_parameters_in_the_plan
              plan = on_ractor do
                ActiveRecord::Base.with_connection do |conn|
                  conn.explain("SELECT * FROM topics WHERE id = $1", [1], [:generic_plan])
                end
              end

              assert_includes plan, "(id = $1)"
            end
          end

          def test_all_open_transactions_sees_a_worker_side_transaction
            outside, inside = on_ractor do
              [
                ActiveRecord.all_open_transactions.size,
                ActiveRecord::Base.transaction do
                  ActiveRecord::Base.lease_connection.select_value("SELECT 1")
                  ActiveRecord.all_open_transactions.size
                end,
              ]
            end

            assert_equal 0, outside
            assert_equal 1, inside
          end

          def test_all_open_transactions_sees_a_transaction_on_a_pinned_connection
            seen = on_ractor do
              pool = ActiveRecord::Base.connection_pool
              pool.pin_connection!(false)
              begin
                Thread.new { ActiveRecord::Base.transaction { ActiveRecord.all_open_transactions.size } }.value
              ensure
                pool.unpin_connection!
              end
            end

            assert_equal 1, seen
          end

          def test_transaction_commit_rollback_and_generated_id
            table = widgets_table
            kept_id, committed, rolled_back = on_ractor(table) do |widgets|
              pool = ConnectionAdapters::RactorConnectionHandler.instance.retrieve_connection_pool("ActiveRecord::Base")
              pool.with_connection do |conn|
                inserted_id = conn.transaction do
                  conn.insert(Arel.sql("INSERT INTO #{widgets} (name, price) VALUES ('kept', 1)"))
                end
                conn.transaction do
                  conn.insert(Arel.sql("INSERT INTO #{widgets} (name, price) VALUES ('gone', 2)"))
                  raise ActiveRecord::Rollback
                end
                [
                  inserted_id,
                  conn.select_value("SELECT COUNT(*) FROM #{widgets} WHERE name = 'kept'"),
                  conn.select_value("SELECT COUNT(*) FROM #{widgets} WHERE name = 'gone'"),
                ]
              end
            end

            assert_kind_of Integer, kept_id
            assert_equal kept_id, ActiveRecord::Base.lease_connection.select_value("SELECT id FROM #{widgets_table} WHERE name = 'kept'")
            assert_equal 1, committed
            assert_equal 0, rolled_back
          end

          def test_database_errors_cross_the_boundary_with_their_class_and_remote_cause
            driver = driver_error_namespace

            error_class, message, sql, pool_is_workers, cause_chain = on_ractor do
              pool = ConnectionAdapters::RactorConnectionHandler.instance.retrieve_connection_pool("ActiveRecord::Base")
              pool.with_connection do |conn|
                conn.select_value("SELECT * FROM nonexistent_ractor_table")
                ["no error"]
              rescue => e
                chain = []
                cause = e.cause
                while cause
                  chain << [cause.class.name, cause.error_class.name, cause.message]
                  cause = cause.cause
                end
                [e.class.name, e.message, e.sql, e.connection_pool.equal?(pool), chain]
              end
            end

            assert_equal "ActiveRecord::StatementInvalid", error_class
            assert_match(/nonexistent_ractor_table/, message)
            assert_equal "SELECT * FROM nonexistent_ractor_table", sql
            assert pool_is_workers

            remote_error = RactorConnectionHandler::Proxy::RemoteError.name
            translated, driver_error = cause_chain
            assert_equal 2, cause_chain.size
            assert_equal [remote_error, "ActiveRecord::StatementInvalid"], translated.first(2)
            assert_equal remote_error, driver_error[0]
            assert_equal driver, driver_error[1].split("::").first
            assert_match(/nonexistent_ractor_table/, driver_error[2])
          end

          def test_schema_statement_rendering_raises
            error_class, message = on_ractor do
              pool = ConnectionAdapters::RactorConnectionHandler.instance.retrieve_connection_pool("ActiveRecord::Base")
              pool.with_connection do |conn|
                conn.schema_creation.accept(:ractor_ddl_probe)
                ["no error"]
              rescue => e
                [e.class.name, e.message]
              end
            end

            assert_equal "ActiveRecord::ActiveRecordError", error_class
            assert_match(/main Ractor/, message)
          end

          def test_query_emits_one_worker_side_notification_with_transformers_applied_once
            transformer = Ractor.shareable_lambda(self: nil) { |sql, _adapter| sql + " /* transformed */" }
            ActiveRecord.query_transformers = Ractor.make_shareable([transformer])

            sqls = on_ractor do
              events = []
              ActiveSupport::Notifications.subscribe("sql.active_record") { |event| events << event.payload[:sql] }
              pool = ConnectionAdapters::RactorConnectionHandler.instance.retrieve_connection_pool("ActiveRecord::Base")
              pool.with_connection { |conn| conn.select_value("SELECT 482731") }
              events.grep(/482731/)
            end

            assert_equal 1, sqls.length
            assert_equal 1, sqls.first.scan("/* transformed */").length
          end

          def test_query_emits_no_main_side_notification
            main_events = []
            ActiveSupport::Notifications.subscribe("sql.active_record") { |event| main_events << event.payload[:sql] }
            # Subscribing re-recorded an unshareable snapshot.
            install_shareable_notifications_snapshot

            on_ractor do
              pool = ConnectionAdapters::RactorConnectionHandler.instance.retrieve_connection_pool("ActiveRecord::Base")
              pool.with_connection { |conn| conn.select_value("SELECT 482731") }
              nil
            end

            assert_empty main_events.grep(/482731/)
          end

          def test_multiple_databases_pin_to_the_selected_pool
            ARUnit2Model.lease_connection.select_value("SELECT COUNT(*) FROM courses")
            ActiveRecord::Base.connection_handler.clear_active_connections!

            course_count, courses_known_to_secondary, courses_known_to_primary = on_ractor do
              handler = ConnectionAdapters::RactorConnectionHandler.instance
              secondary_pool = handler.retrieve_connection_pool("ARUnit2Model")
              primary_pool = handler.retrieve_connection_pool("ActiveRecord::Base")

              [
                secondary_pool.with_connection { |conn| conn.select_value("SELECT COUNT(*) FROM courses") },
                secondary_pool.schema_cache.data_source_exists?("courses"),
                primary_pool.schema_cache.data_source_exists?("courses"),
              ]
            end

            assert_kind_of Integer, course_count
            assert courses_known_to_secondary
            assert_not courses_known_to_primary
          end

          def test_schema_cache_fills_locally_through_the_proxied_connection
            table = widgets_table
            column_names, primary_key, index_names, exists, missing, version, second_lookup_cached = on_ractor(table) do |widgets|
              pool = ConnectionAdapters::RactorConnectionHandler.instance.retrieve_connection_pool("ActiveRecord::Base")
              cache = pool.schema_cache
              columns = cache.columns(widgets)

              [
                columns.map(&:name),
                cache.primary_keys(widgets),
                cache.indexes(widgets).map(&:name),
                cache.data_source_exists?(widgets),
                cache.data_source_exists?("#{widgets}_missing"),
                cache.version,
                cache.columns(widgets).equal?(columns),
              ]
            end

            assert_equal %w[id name price], column_names
            assert_equal "id", primary_key
            assert_equal [], index_names
            assert exists
            assert_not missing
            assert_kind_of Integer, version
            assert second_lookup_cached
          end

          def test_establish_connection_accepts_a_hash_or_a_config_object
            database_path = File.join(Dir.tmpdir, "ractor_connection_handling_test_#{Process.pid}.sqlite3")

            selected, adapter_class_name = on_ractor(database_path) do |path|
              handler = ConnectionAdapters::RactorConnectionHandler.instance
              from_hash = handler.establish_connection({ "adapter" => "sqlite3", "database" => path }, owner_name: "RactorEstablishedFromHash")
              config = DatabaseConfigurations::HashConfig.new("arunit", "ractor_established", "adapter" => "sqlite3", "database" => path)
              from_config = handler.establish_connection(config, owner_name: "RactorEstablishedFromConfig")

              values = [from_hash, from_config].map do |pool|
                pool.with_connection { |conn| conn.select_value("SELECT 7") }
              end
              [values, from_config.db_config.adapter_class.name]
            end

            assert_equal [7, 7], selected
            assert_equal "ActiveRecord::ConnectionAdapters::SQLite3Adapter", adapter_class_name
          ensure
            File.delete(database_path) if File.exist?(database_path)
          end

          def test_establish_connection_raises_adapter_not_found_on_invalid_adapter
            error_classes = on_ractor do
              handler = ConnectionAdapters::RactorConnectionHandler.instance
              config = DatabaseConfigurations::HashConfig.new("arunit", "ractor_invalid_adapter", "adapter" => "ridiculous")

              [config, { "adapter" => "ridiculous" }].map do |invalid_config|
                handler.establish_connection(invalid_config, owner_name: "RactorInvalidAdapter")
                nil
              rescue => error
                error.class.name
              end
            end

            assert_equal ["ActiveRecord::AdapterNotFound", "ActiveRecord::AdapterNotFound"], error_classes
          end

          def test_model_entry_points_work_with_and_without_main_ractor_warmup
            expected = Topic.count

            assert_equal expected, on_ractor { Topic.count }
            assert_equal expected, on_ractor { WorkerRactorOnlyModel.count }
          end

          def test_lists_and_serializes_attributes_of_records_loaded_on_a_ractor
            table = widgets_table
            model = Class.new(ActiveRecord::Base) do
              self.table_name = table
              def self.name = "RactorWidget"
            end
            model.create!(name: "first", price: 5)

            row_sql = "SELECT * FROM #{table}"
            partial_sql = "SELECT id, name FROM #{table}"

            record = model.find_by_sql(row_sql).first
            partial = model.find_by_sql(partial_sql).first
            expected = [record.attribute_names, record.to_json, partial.attribute_names, partial.to_json] * 2

            actual = on_ractor(model, row_sql, partial_sql) do |model, row_sql, partial_sql|
              lazy = model.find_by_sql(row_sql).first
              lazy_partial = model.find_by_sql(partial_sql).first
              frozen = model.find_by_sql(row_sql).first.freeze
              frozen_partial = model.find_by_sql(partial_sql).first.freeze

              [
                lazy.attribute_names, lazy.to_json, lazy_partial.attribute_names, lazy_partial.to_json,
                frozen.attribute_names, frozen.to_json, frozen_partial.attribute_names, frozen_partial.to_json,
              ]
            end

            assert_equal expected, actual
          end

          def test_quotes_names_without_a_connection_on_a_ractor
            table = widgets_table
            model = Class.new(ActiveRecord::Base) { self.table_name = table }
            quote = ActiveSupport::Ractors.shareable_proc(self: nil) do |model|
              adapter_class = model.adapter_class
              [model.quoted_table_name, adapter_class.quote_table_name("a.b"), adapter_class.quote_column_name("a.b")]
            end

            assert_equal quote.(model), on_ractor(model, &quote)
          end

          def test_queries_with_quoted_aliases_on_a_ractor
            table = widgets_table
            model = Class.new(ActiveRecord::Base) do
              self.table_name = table
              def self.name = "RactorWidget"
            end
            model.create!([{ name: "a", price: 1 }, { name: "a", price: 2 }, { name: "b", price: 3 }])

            result = on_ractor(model) do |model|
              [
                model.group(:name).count,
                model.group(:name).sum(:price),
                model.select(name: :label).order(:label).map(&:label),
                model.from(model.quoted_table_name).order(price: :desc).pluck(:price),
              ]
            end

            assert_equal [{ "a" => 2, "b" => 1 }, { "a" => 3, "b" => 3 }, ["a", "a", "b"], [3, 2, 1]], result
          end

          def test_defines_attribute_methods_of_a_model_first_used_on_a_ractor
            table = widgets_table
            parent = Class.new(ActiveRecord::Base) do
              self.table_name = table
              self.inheritance_column = nil
              alias_attribute :label, :name
              def self.name = "RactorWidget"
            end
            child = Class.new(parent)
            assert_not_predicate parent, :attribute_methods_generated?

            result = on_ractor(child) do |child|
              record = child.new(label: "new")
              child.insert_all([{ name: "inserted", price: 1 }])
              [record.name, record.name_changed?, record.price?, child.first.label]
            end

            assert_equal ["new", true, false, "inserted"], result
            assert_predicate parent, :attribute_methods_generated?
            assert_equal "inserted", parent.first.label
          end

          def test_queries_a_model_without_encrypted_attributes_when_extending_encryption_queries
            table = widgets_table
            model = Class.new(ActiveRecord::Base) do
              self.table_name = table
              def self.name = "RactorWidget"
            end
            # Insert without the model, so that its first read of the encrypted attributes is on the Ractor.
            ActiveRecord::Base.lease_connection.execute("INSERT INTO #{table} (name, price) VALUES ('first', 5)")

            actual = on_ractor(model) do |model|
              [model.where(name: "first").pluck(:price), model.exists?(name: "second")]
            end

            assert_equal [[5], false], actual
          end

          class RactorParrot < ActiveRecord::Base
            self.table_name = "parrots"
            self.inheritance_column = nil

            has_many :loots, as: :looter, class_name: "RactorTreasure"
            has_and_belongs_to_many :treasures, class_name: "RactorTreasure",
              foreign_key: "parrot_id", association_foreign_key: "treasure_id"
          end

          class RactorTreasure < ActiveRecord::Base
            self.table_name = "treasures"
            self.inheritance_column = nil

            belongs_to :looter, polymorphic: true, optional: true
          end

          def test_loads_associations_on_a_ractor
            parrot = RactorParrot.create!(name: "polly")
            loot = parrot.loots.create!(name: "loot")
            treasure = parrot.treasures.create!(name: "treasure")

            ActiveSupport::Ractors.with(unshareable_proc_action: :raise) do
              [RactorParrot, RactorParrot.const_get(:HABTM_Treasures), RactorTreasure].each(&:make_reflections_shareable!)
            end

            actual = on_ractor(parrot.id, loot.id) do |parrot_id, loot_id|
              lazy = RactorParrot.find(parrot_id)
              preloaded = RactorParrot.preload(:loots, :treasures).find(parrot_id)

              [
                lazy.loots.map(&:name), preloaded.loots.map(&:name),
                lazy.treasures.map(&:name), preloaded.treasures.map(&:name),
                lazy.loots.where(name: "loot").count, RactorTreasure.find(loot_id).looter.name,
              ]
            end

            assert_equal [["loot"], ["loot"], ["treasure"], ["treasure"], 1, "polly"], actual
          ensure
            parrot.treasures.clear
            [loot, treasure, parrot].each(&:delete)
          end

          def test_resolves_the_table_name_of_a_habtm_join_model_first_used_on_a_ractor
            join_model = RactorParrot.const_get(:HABTM_Treasures)
            assert_nil join_model.instance_variable_get(:@table_name)

            # The second read is of the name that the main Ractor memoized.
            table_names = on_ractor(join_model) { |model| [model.table_name, model.table_name] }

            assert_equal ["parrots_treasures", "parrots_treasures"], table_names
          end

          def test_saves_and_destroys_associated_records_on_a_ractor
            owner, item = ActiveSupport::Ractors.with(unshareable_proc_action: :raise) { define_ship_and_treasure }

            actual = on_ractor(owner, item) do |owner, item|
              ship = owner.create!(name: "ship", treasures_attributes: [{ name: "gold" }, { name: "" }])
              ship.treasures.create!(name: "silver")
              added = ship.added
              names = ship.reload.treasures.map(&:name).sort
              count = ship.treasures_count
              ship.destroy!

              [added, names, count, item.where(ship_id: ship.id).count]
            end

            assert_equal [["gold", "silver"], ["gold", "silver"], 2, 0], actual
          end

          def test_insert_all_and_upsert_all_build_sql_on_a_ractor
            table = widgets_table
            model = Class.new(ActiveRecord::Base) do
              self.table_name = table
              def self.name = "RactorWidget"
            end
            model.insert_all([{ id: 1, name: "existing", price: 1 }])

            on_ractor(model) do |model|
              model.insert_all([{ id: 1, name: "skipped", price: 2 }, { id: 2, name: "inserted", price: 3 }])
              model.upsert_all([{ id: 1, name: "upserted", price: 4 }])
              nil
            end

            assert_equal [[1, "upserted", 4], [2, "inserted", 3]], model.order(:id).pluck(:id, :name, :price)
          end

          def test_insert_all_takes_the_same_round_trips_for_any_number_of_rows
            without_ractor_proxy do
              ActiveRecord::Base.lease_connection.change_table(widgets_table) do |t|
                t.binary :data
                t.timestamps
              end
              ActiveRecord::Base.connection_handler.clear_active_connections!
            end
            table = widgets_table
            model = Class.new(ActiveRecord::Base) { self.table_name = table }

            conn = proxy_connection
            round_trips = 0
            conn.define_singleton_method(:main_transaction_operation) do |*args, &block|
              round_trips += 1
              super(*args, &block)
            end

            build_sql = ->(connection, count) do
              rows = Array.new(count) { |i| { id: nil, name: "it's \\ #{i}", price: Arel.sql("1 + 1"), data: "\x00\xff" } }
              InsertAll.new(model.all, connection, rows, on_duplicate: :raise).to_sql
            end
            expected = without_ractor_proxy { build_sql.(ActiveRecord::Base.lease_connection, 20) }

            build_sql.(conn, 1) # caches the quoted names
            round_trips = 0
            build_sql.(conn, 2)
            round_trips_for_two_rows = round_trips
            round_trips = 0

            assert_equal expected, build_sql.(conn, 20)
            assert_equal round_trips_for_two_rows, round_trips
          end

          def test_compiles_arel_locally_matching_the_main_side_compile
            t = Arel::Table.new(name: "topics")
            ast = t.project(Arel.star).where(t[:id].eq(Arel::Nodes::BindParam.new(1))).ast
            expected = without_ractor_proxy do
              ActiveRecord::Base.lease_connection.to_sql_and_binds(ast)
            end

            compiled = on_ractor do
              table = Arel::Table.new(name: "topics")
              arel = table.project(Arel.star).where(table[:id].eq(Arel::Nodes::BindParam.new(1))).ast
              ActiveRecord::Base.with_connection { |conn| conn.to_sql_and_binds(arel) }
            end

            assert_equal expected, compiled
          end

          def test_checkin_all_connections_releases_the_tokens_of_live_ractors
            leased = Ractor::Port.new
            worker = Ractor.new(leased) do |port|
              ActiveRecord::Base.lease_connection
              port << :leased
              Ractor.receive
            end
            leased.receive

            assert_equal 1, RactorConnectionHandler::Proxy.connections.size
            RactorConnectionHandler::Proxy.checkin_all_connections
            assert_empty RactorConnectionHandler::Proxy.connections
          ensure
            worker&.<< :finish
            worker&.join
          end

          def test_waiting_for_a_connection_does_not_block_its_release
            pool = main_pool
            held = Array.new(pool.size - 1) { pool.checkout }

            leased = Ractor::Port.new
            holder = Ractor.new(leased) do |port|
              ActiveRecord::Base.with_connection do
                port << :leased
                Ractor.receive
              end
              nil
            end
            leased.receive

            waiter = Ractor.new { ActiveRecord::Base.with_connection { |conn| conn.select_value("SELECT 1") } }
            begin
              wait_until { pool.num_waiting_in_queue == 1 }
            ensure
              holder << :release
            end

            assert_equal 1, waiter.value
          ensure
            holder&.join
            held&.each { |connection| pool.checkin(connection) }
          end

          def test_returns_the_connection_of_a_terminated_ractor_and_rolls_back
            on_ractor(widgets_table) do |widgets|
              conn = ActiveRecord::Base.lease_connection
              conn.begin_transaction
              conn.execute("INSERT INTO #{widgets} (name, price) VALUES ('abandoned', 1)")
              nil
            end

            wait_until { main_pool.stat[:busy] == 0 }
            assert_empty RactorConnectionHandler::Proxy.connections
            assert_equal 0, main_pool.with_connection { |conn| conn.select_value("SELECT COUNT(*) FROM #{widgets_table}") }
          end

          def test_returns_the_unused_connection_of_a_terminated_ractor_without_connecting
            held = main_pool.checkout

            on_ractor do
              ActiveRecord::Base.lease_connection.begin_transaction
              nil
            end

            wait_until { main_pool.stat[:busy] == 1 }
            returned = main_pool.connections - [held]
            assert_equal 1, returned.size
            assert_not_predicate returned.first, :connected?
            assert_equal 0, returned.first.open_transactions
          ensure
            main_pool.checkin(held) if held
          end

          def test_returns_the_connection_of_a_terminated_thread_when_another_thread_connects
            tokens = on_ractor do
              abandoned = Thread.new { ActiveRecord::Base.lease_connection.instance_variable_get(:@connection_token) }.value
              current = ActiveRecord::Base.lease_connection.instance_variable_get(:@connection_token)
              deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 5
              while RactorConnectionHandler::Proxy.connection_pinned?(abandoned) && Process.clock_gettime(Process::CLOCK_MONOTONIC) < deadline
                sleep 0.01
              end
              [abandoned, current].map { |token| RactorConnectionHandler::Proxy.connection_pinned?(token) }
            end

            assert_equal [false, true], tokens
          end

          def test_an_interrupted_operation_does_not_affect_the_next_one
            results = on_ractor do
              thread = Thread.current
              Thread.new do
                sleep 0.1
                thread.raise(Interrupt)
              end

              interrupted = begin
                RactorConnectionHandler::Proxy.main_operation { sleep 0.3; :first }
              rescue Interrupt
                :interrupted
              end
              [interrupted, RactorConnectionHandler::Proxy.main_operation { :second }]
            end

            assert_equal [:interrupted, :second], results
          end

          private
            def wait_until(timeout: 5)
              deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
              until yield
                flunk "Timed out" if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
                sleep 0.01
              end
            end

            def install_shareable_notifications_snapshot
              ActiveSupport::Notifications.notifier_subscriptions =
                ActiveSupport::Notifications::Fanout::Registry.new
            end

            def define_ship_and_treasure
              owner = self.class.const_set(:RactorShip, Class.new(ActiveRecord::Base) do
                self.table_name = "ships"
                attr_reader :added
                has_many :treasures, class_name: "RactorShipTreasure", foreign_key: :ship_id, inverse_of: :ship,
                  dependent: :destroy, before_add: ->(ship, treasure) { ship.note(treasure.name) }
                accepts_nested_attributes_for :treasures, reject_if: ->(attributes) { attributes[:name].empty? }

                def note(name)
                  (@added ||= []) << name
                end
              end)
              item = self.class.const_set(:RactorShipTreasure, Class.new(ActiveRecord::Base) do
                self.table_name = "treasures"
                self.inheritance_column = nil
                belongs_to :ship, class_name: "RactorShip", inverse_of: :treasures, counter_cache: :treasures_count, touch: true
              end)

              [owner, item].each(&:make_reflections_shareable!)
            end

            def driver_error_namespace
              error = assert_raises(ActiveRecord::StatementInvalid) do
                main_pool.with_connection { |connection| connection.select_value("SELECT * FROM nonexistent_ractor_table") }
              end
              error.cause.class.name.split("::").first
            end

            def with_worker_deadline(timeout, &block)
              executor = WorkerOnlyExecutor.new(Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout)
              ActiveSupport.with(executor: ActiveSupport::Ractors.make_shareable(executor), &block)
            end
        end
      end

      private
        def widgets_table
          @widgets_table ||= "ractor_widgets_#{Process.pid}"
        end

        def create_widgets_table
          without_ractor_proxy do
            ActiveRecord::Base.lease_connection.create_table(widgets_table, force: true) do |t|
              t.string :name
              t.integer :price
            end
            ActiveRecord::Base.connection_handler.clear_active_connections!
          end
        end

        def drop_widgets_table
          ActiveRecord::Base.lease_connection.drop_table(widgets_table, if_exists: true)
        rescue ActiveRecord::ActiveRecordError
          nil
        end

        def main_pool
          without_ractor_proxy { ActiveRecord::Base.connection_pool }
        end

        def proxy_pool
          RactorConnectionHandler.instance.retrieve_connection_pool("ActiveRecord::Base")
        end

        def proxy_connection
          RactorConnectionHandler.instance.retrieve_connection("ActiveRecord::Base")
        end
    end
  end
end
