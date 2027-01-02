*   Fix nested transactions raising `ActiveRecord::TransactionIsolationError` inside
    `ActiveRecord.with_transaction_isolation_level` and
    `with_pool_transaction_isolation_level`.

    The isolation level now applies only to the outermost transaction.

    ```ruby
    ActiveRecord.with_transaction_isolation_level(:read_committed) do
      Tag.transaction do
        # Before: cannot set transaction isolation in a nested transaction
        Tag.create_or_find_by!(name: "rails")
      end
    end
    ```

    *Rafael Mendonça França*

*   Fix using a relation loaded with `load_async` in another query canceling its
    own query.

    If the query hadn't started yet, reading the relation afterwards raised:

    ```ruby
    posts = Post.order(:title).load_async
    first_posts = posts.limit(3).to_a

    posts.to_a
    # Before: raises ActiveRecord::FutureResult::Canceled
    # After:  the posts
    ```

    *Rafael Mendonça França*

*   Don't mark a serialized attribute as changed when its stored value is only
    encoded differently from what the coder writes.

    Reading a serialized or `store` attribute compared the stored bytes with a
    fresh encoding of the value, so a value encoded any other way made the record
    dirty as soon as it was read: JSON written with the HTML escaping
    `ActiveRecord::Coders::JSON` used before 8.1.4 or by a database's own JSON
    functions (`{"identified": true}`), and an empty value stored as `{}` instead
    of `NULL`. Every such record issued a needless UPDATE when saved, and Active
    Storage didn't save a preview image attached to such a blob, because `attach`
    defers saving a record that already has changes. When the bytes differ, the
    loaded values are now compared, and equal ones by what the coder writes.

    *Andrew K. Fader*

*   Fix `update_all` and `delete_all` raising `NoMethodError` on MySQL for models
    with a composite primary key, for example with an `offset`, with `group` and
    `having`, or with joins and an `order`.

    ```ruby
    class Order < ActiveRecord::Base
      self.primary_key = [:shop_id, :id]
    end

    Order.order(:created_at).offset(10).delete_all
    # Before: undefined method 'name' for an instance of Array (NoMethodError)
    ```

    *Rafael Mendonça França*

*   Fix `limit` and `offset` with an eager loaded collection on models with a
    composite primary key.

    The limited keys were matched column by column, which also matched other
    combinations of their values:

    ```ruby
    # Primary key: [:shop_id, :number]
    Order.eager_load(:line_items).limit(4).delete_all
    # Before: could delete more than 4 orders.
    # After: deletes 4 orders.
    ```

    *Andy Wang*

*   Fix YAML serialized columns raising `Psych::DisallowedClass` when assigned
    an `ActiveSupport::HashWithIndifferentAccess`.

    `accepts_nested_attributes_for` and strong parameters can hand an indifferent
    hash to the attribute, including inside a regular Hash or Array. If safe YAML
    rejects the value, Rails retries after converting unpermitted indifferent
    hashes to regular Hashes. Values that safe YAML accepts are dumped as is.

    Fixes #46684.

    *Bindles, Ryuta Kamizono*

*   Continue flushing idle connections if a connection fails to disconnect.

    The connection pool reports the error and disconnects the remaining idle
    connections. A failure during this step no longer stops the pool reaper.

    *Andy Wang*

*   Fix `remove_foreign_key` and `remove_check_constraint` on MySQL and MariaDB
    when the constraint name needs quoting, such as `order-fk`.

    *Yasuo Honda*

*   Fix `has_many :through` with `disable_joins: true` ignoring the polymorphic
    type condition of an `as:` association in the chain.

    ```ruby
    class Post < ActiveRecord::Base
      has_many :taggings, as: :taggable
      has_many :tags, through: :taggings, disable_joins: true
    end

    post.tags
    # Before: SELECT "taggings"."tag_id" FROM "taggings" WHERE "taggings"."taggable_id" = ?
    # After:  SELECT "taggings"."tag_id" FROM "taggings" WHERE "taggings"."taggable_id" = ? AND "taggings"."taggable_type" = ?
    ```

    *Ryuta Kamizono*

*   Fix a deadlock between the connection pool reaper and removing a pool.

    When a pool was removed, replaced or disconnected with
    `ActiveRecord.disconnect_all!` while the reaper opened that pool's first
    connection, both threads waited for each other forever.

    *Rafael Mendonça França*

*   Fix joining an association after a join on an aliased Arel function.

    Since Rails 8.1, `joins` with an association, or `includes` with a reference
    to another table, raised `NoMethodError` when the relation also had such a
    join:

    ```ruby
    series = Arel::Nodes::NamedFunction.new("generate_series", [1, 3]).as("series")
    on = Arel::Nodes::On.new(Arel.sql("1 = 1"))

    Post.joins(Arel::Nodes::InnerJoin.new(series, on)).joins(:comments)
    ```

    *Rafael Mendonça França*

*   Fix `NoMethodError` when `includes` is used with `joins` on an association
    whose scope has a string join and a condition on the joined table.

    ```ruby
    class User < ApplicationRecord
      has_one :profile
      has_many :comments_on_published_posts, -> {
        joins("JOIN posts ON posts.id = comments.post_id").where(posts: { published: true })
      }, class_name: "Comment"
    end

    User.includes(:profile).joins(:comments_on_published_posts).where(profiles: { id: 1 })
    # => undefined method 'scan' for an instance of Arel::Nodes::And
    ```

    Fixes #56835.

    *Rafael Mendonça França*

*   Drop a thread's lease on a borrowed connection that is no longer pinned.

    With transactional tests, threads share the pinned connection. A thread
    that was still working when the test ended, such as an Active Job `:async`
    worker, kept its lease on that connection after it went back to the pool.
    It could then run queries on a connection another thread had checked out,
    and raise `Cannot expire connection` when it released it. The lease is now
    dropped when the thread looks it up after the connection was unpinned,
    unless the connection has been pinned again.

    *Tong-bit-art*

*   Don't check out a connection in `cache_version`.

    On SQLite, `cache_version` and `cache_key` checked out a connection only to
    read its default timezone. They raised `ActiveRecord::ConnectionTimeoutError`
    when all the connections of the pool were in use, even for a loaded record.

    *Marcello Costagliola*

*   Fix the PostgreSQL adapter raising `NoMethodError: undefined method 'add_coder'`
    when it reconnects after `ActiveRecord.default_timezone` changed.

    *Miles McGuire*

*   Fix a pinned connection staying connected when an interrupt such as
    `Timeout.timeout` or `Thread#raise` lands while it is thrown away.

    A connection pinned to a thread, as in transactional tests, is locked with
    a monitor that let an interrupt into its block even when the caller had
    masked interrupts. `throw_away!` could then remove the connection from the
    pool and be interrupted before closing it, leaving it open.

    *Rafael Mendonça França*

*   Fix `explain(:generic_plan)` returning a custom plan on PostgreSQL 16+.

    With prepared statements enabled, `explain(:generic_plan)` now
    returns a generic plan that is independent of the supplied bind
    values.

    *Esteve Castells*

*   Omit nil-valued session variables from `PGOPTIONS` in PostgreSQL `dbconsole`.

    Previously, a variable configured with a `nil` value (for example,
    `variables: { statement_timeout: nil }`) was passed to `psql` as an empty
    startup option (`-c statement_timeout=`), which connection poolers such as
    PgBouncer can reject. Nil-valued variables are now skipped, matching how
    regular connections handle them in `configure_connection`.

    *Azmi Muwahid*

*   Open a new connection instead of waiting for one whose background maintenance stalled.

    A checkout no longer waits for a reaper preconnect or keepalive that has
    run longer than `checkout_timeout` when the pool has room for another connection.

    *Matheus Dutra Lima*

*   Raise instead of returning from a `transaction` block when a nested
    `requires_new: true` block, an inner block that sent no query, was
    interrupted after it returned and the application rescued the interrupt.
    The outer block took the savepoint for its own transaction, sent no
    `COMMIT`, and returned with nothing committed.

    *Rafael Mendonça França*

*   Fix writing and querying `bytea[]` columns on PostgreSQL.

    A binary value inside an array was sent as a bind parameter hash instead of
    text, so saving a record raised `PG::InvalidTextRepresentation`:

    ```ruby
    # t.binary :chunks, array: true
    Upload.create!(chunks: ["\x00\xFF".b])
    # => ActiveRecord::StatementInvalid before, saved now
    ```

    *Esteve Castells*

*   Throw away a connection whose transaction was interrupted again while it
    was being cleaned up, instead of returning it to the pool inside that
    transaction, where the next request's writes are never committed.

    *Rafael Mendonça França*

*   Keep `readonly` and strict loading when `becomes` returns another class.

    `becomes` with a different class dropped the record's readonly flag and
    its strict loading setting, so a readonly record could be saved through
    the returned instance. Calling `becomes` with the same class already kept
    them.

    *Islam Gagiev*

*   Stop reconnecting a connection thrown away by a failed transaction
    rollback, which leaked it and its database session outside the pool.

    When the rollback of a nested transaction failed, the connection was
    removed from the pool and disconnected, but the outer transaction's
    rollback connected it again, and nothing ever closed it.

    *Rafael Mendonça França*

*   Keep a transaction block in its transaction when a reconnect for its first
    query fails while configuring the new connection, instead of running the
    block's next statements outside any transaction.

    *Rafael Mendonça França*

*   Roll back a transaction interrupted right after its `BEGIN`, instead of
    returning the connection to the pool inside that transaction.

    *Rafael Mendonça França*

*   Reconnect a PostgreSQL connection left busy by a query interrupted with
    `Timeout.timeout` or `Thread#raise`, instead of waiting for that query to
    finish.

    The interrupted query keeps running on the server until it finishes or
    reaches the server's `statement_timeout`, which can be set with the
    `variables` option in `database.yml`.

    *Cestercian*

*   Raise instead of returning from a transaction block whose connection was
    lost, when the `COMMIT` would otherwise reconnect and succeed on a
    connection with nothing to commit.

    *Rafael Mendonça França*

*   Fix `save` and `destroy` returning a truthy value when a `before_commit`
    callback rolls the transaction back with `ActiveRecord::Rollback`.

    The rollback was swallowed after the persistence call had captured its
    return status, so `save` returned `true` and `destroy!` did not raise
    although nothing was committed.

    *Andy Wang*

*   Fix a deadlock in `ConnectionPool#checkout` when the pinned connection or
    its lock is replaced concurrently.

    When using transactional tests, the pinned connection is unpinned at the end
    of an example and a new one is pinned at the start of the next. If another
    thread was in `checkout` during that window, it could lock the old connection
    and then verify the *new* pinned connection while holding the old one's lock,
    causing an ABBA deadlock with a thread checking out the new connection.

    `checkout` now captures the pinned connection and its lock, and only verifies
    the connection if both are still current after acquiring the locks, retrying
    otherwise.

    *VANDENBOGAERDE Nicolas*

*   Fix `parallelize_teardown` blocks running against discarded connection pools.

    Since 8.1.4, Active Record discarded every connection pool before the
    application's `parallelize_teardown` blocks ran, so a block that used the
    database raised. The parent process also ran those blocks again, with no
    worker number. They now run only in the workers, with usable pools, and the
    parent discards its pools after the workers have exited.

    *Alan Lacerda*

*   Restore a savepoint when `reconnect!` loses the connection while sending its `SAVEPOINT`.

    The `SAVEPOINT` marked its own transaction as dirty, so the retry of
    `reconnect!` restored no transaction and returned with none open. Writes
    inside the `transaction` blocks were then committed at once, and a rollback
    of those blocks did not undo them.

    *Rafael Mendonça França*

*   Keep the enclosing `prevent_writes` when `connected_to` or `connected_to_all_shards`
    swaps only the shard.

    Writes inside `connected_to(shard:)` or `connected_to_all_shards` within
    `while_preventing_writes` or `connected_to(..., prevent_writes: true)` now
    raise `ActiveRecord::ReadOnlyError`.

    *Asım Mirza Çiftler*

*   Fix duplicate `after_commit` callback registration for `dependent: :destroy_async` in class inheritance.

    *Yuji Teshima*

*   Fix `where` with a `Range` of value objects on a single-mapping `composed_of`
    attribute.

    Range endpoints now go through the mapping, like single values and arrays do.
    Before, they were used as-is, so both ends became `NULL`:

    ```ruby
    Customer.where(balance: Money.new(150)..Money.new(250))
    # before: ... WHERE "customers"."balance" BETWEEN NULL AND NULL
    # after:  ... WHERE "customers"."balance" BETWEEN 150 AND 250
    ```

    *Kushagra Singh*

*   Stop `connected_to` from changing the role and shard of a thread that shares
    the execution state.

    `ActionController::Live` copies the request's execution state into the
    streaming thread, but both threads kept using the same `connected_to` stack.
    When the request thread left a `connected_to` block, for example the one
    opened by the shard selector middleware, the streaming thread lost its shard
    and role too. The stack is now replaced instead of modified in place.

    *Suliman Abdulrazzaq*

*   Stop treating Arel nodes that generate different SQL as equal.

    `Arel::Nodes::Matches`, `Regexp`, `InfixOperation` and `UnaryOperation`
    inherited `eql?` and `hash` from `Binary`/`Unary`, which only compare the
    operands. Their escape character, case sensitivity and operator were
    ignored, so `Relation#or` and `#merge` deduplicated predicates that render
    differently and silently dropped one of them:

    ```ruby
    title = Post.arel_table[:title]
    Post.where(title.matches("100%", "!")).or(Post.where(title.matches("100%")))
    # before: ... WHERE "posts"."title" LIKE '100%' ESCAPE '!'
    # after:  ... WHERE ("posts"."title" LIKE '100%' ESCAPE '!' OR "posts"."title" LIKE '100%')
    ```

    *Akash Saini*


## Rails 8.1.4.1 (November 03, 2026) ##

*   No changes.


## Rails 8.1.4 (September 24, 2026) ##

*   Avoid deadlocks when concurrent `find_or_create_by` calls read back the same
    record within MySQL transactions.

    Use a shared lock for the read after a duplicate insert, preserving visibility
    under REPEATABLE READ without upgrading competing shared locks to exclusive locks.
    This also applies to `create_or_find_by` and the bang variants of both methods.

    Fixes #54281.

    *Kirsten Westeinde*

*   Filter the database password out of failed `db:` task command error messages.

    *Ngan Pham*

*   Fix `ActiveRecord::TypeCaster::Connection` sometimes leaking a checked-out
    connection.

    *Hartley McGuire*

*   Fix PostgreSQL exclusion constraints with multiline expressions being parsed
    incorrectly during schema introspection.

    *Jake McAllister*

*   Fix async `ActiveRecord::StatementCache#execute` raising an error for
    out-of-range bind values instead of returning an empty result.

    *viralpraxis*

*   Fix `where` clauses with column-tuple syntax not resolving references to
    other tables.

    *Chris Gunther*

*   Fix `distinct: true` being ignored by `average`.

    *Kenta Ishizaki*

*   Fix `belongs_to` change tracking for composite foreign keys.

    Only the first foreign key column was checked for changes; now all foreign
    key columns are checked.

    *Anas Khan*

*   Make `add_column(if_not_exists: true)` reversible.

    *Kenta Ishizaki*

*   Quote the index name in MySQL `enable_index` and `disable_index`.

    Unquoted index names containing special characters could cause SQL syntax
    errors.

    *Kenta Ishizaki*

*   Make `remove_foreign_key(if_exists: true)` reversible.

    *Kenta Ishizaki*

*   Fix `distinct: true` being ignored by grouped `sum`.

    *Kenta Ishizaki*

*   Return an `ActiveRecord::Promise` from `async_ids` on a contradictory
    relation, instead of a plain `ActiveRecord::Result`.

    *Kenta Ishizaki*

*   Fix reversibility check for `drop_virtual_table`.

    The wrong argument was extracted, so the check for whether options were
    given could pass or fail incorrectly.

    *Kenta Ishizaki*

*   Fix `remove_check_constraint(if_exists: true)` incorrectly raising when
    removing by expression.

    The `if_exists` check did not pass the expression to
    `check_constraint_exists?`, so it could not find the constraint.

    *Kenta Ishizaki*

*   Clear PostgreSQL notices as they are handled, preventing warnings from
    leaking to subsequent queries.

    *Matthew Draper*

*   Fix `WeakThreadKeyMap` raising "can't add a new key into hash during
    iteration" when connections are checked in from multiple threads.

    *Matthew Draper*

*   Continue pool disconnect after a connection's cleanup or disconnect raises.

    Previously, a failure on one connection aborted the teardown, stranding
    remaining connections and their resources.

    *Matthew Draper*

*   Fix race condition between `preconnect` and the connection pool reaper.

    *Yasuo Honda*

*   Fix `in_order_of` raising when the column is a CTE reference.

    *viralpraxis*

*   Fix `content_columns` including composite primary key components.

    Only the first primary key column was excluded; now all primary key columns
    are excluded.

    *Kenta Ishizaki*

*   Treat `remove_column` with options but no type as irreversible.

    Previously, `remove_column(:table, :column, default: nil)` would not raise
    `IrreversibleMigration` because the options hash was mistaken for a column
    type.

    *Kenta Ishizaki*

*   Fix `counter_cache_column` crashing when `:counter_cache` is given as a
    Hash without a `:column` key.

    *Kenta Ishizaki*

*   Coerce `seeds` and `use_metadata_table` to booleans in `UrlConfig`.

    When configured via `DATABASE_URL`, these options were left as strings
    instead of being coerced to booleans like `replica` and `database_tasks`.

    *Kenta Ishizaki*

*   Fix `excluding` (and its `without` alias) to work with composite primary key
    models. Records passed to `excluding` are now matched by their full composite id
    instead of being looked up by a single primary key column.

    *Kenta Ishizaki*

*   Fix `Relation#delete` raising on a single composite primary key id.

    `Model.delete(id)` now wraps a single composite id in an array before building
    the `WHERE` clause, so a single record can be deleted by its composite id.

    *Kenta Ishizaki*

*   Fix reading a composite primary key after a partial `select` returning the
    raw value instead of `nil` for unselected key columns.

    The attribute defaults builder excluded only the single primary key column from
    defaults; for composite primary keys it left the unselected key columns in the
    defaults, so `record.id` returned an array of raw column values instead of
    `[nil, nil]`. All primary key columns are now excluded.

    *Kenta Ishizaki*

*   Fix `find` with an empty array on a composite primary key model returning the
    argument array instead of `[]`.

    `Model.find([])` now returns a fresh empty array for composite primary key
    models, matching single-key models.

    *Kenta Ishizaki*

*   Fix `find` with an order clause and an offset past the end of the ids raising
    `RecordNotFound` instead of returning an empty result.

    *Kenta Ishizaki*

*   Fix `in_order_of` dropping values that cannot be serialized for the column
    instead of turning them into an `IS NULL` match.

    Out-of-range integers and unknown enum keys are now ignored rather than
    silently matching rows with `NULL` in that column. When all requested values
    are unrepresentable, the relation returns no rows instead of building an empty
    `CASE` expression.

    *Kenta Ishizaki*

*   Fix stale `finder_needs_type_condition?` memo after the schema cache is reloaded.

    When an STI model's `type` column was removed and re-added (e.g. via a
    migration) and `reset_column_information` was called, the cached
    `finder_needs_type_condition` value was not cleared, so queries could omit the
    STI type condition. The memo is now reset on `reload_schema_from_cache`.

    *Kenta Ishizaki*

*   Fix PostgreSQL schema dump to qualify `enum_type` when the same enum name exists
    in different schemas.

    Previously the dumped `enum_type` used the bare type name, which could resolve to
    the wrong enum in another schema. It now uses the schema-qualified name.

    *fatkodima*

*   Fix PostgreSQL index introspection to parse opclasses from another schema.

    Index expressions using a schema-qualified opclass (e.g.
    `USING gin(position test_schema.gin_trgm_ops)`) are now parsed correctly so the
    opclass is captured without the schema prefix.

    *Nicolas Vandenboegaerde*

*   Fix `belongs_to` `:touch` with composite foreign keys.

    Touching the parent record when a `belongs_to` with a composite foreign key
    changes or is destroyed now correctly resolves the old and new parent by all
    foreign key columns.

    *Romulo Storel*

*   Fix `add_index` `comment:` option on a schema-qualified PostgreSQL table.

    The `COMMENT ON INDEX` statement now schema-qualifies the index name, so the
    comment is applied to the index in the correct schema instead of raising.

    *Tobias Egli*

*   Fix `check_all_foreign_keys_valid!` on PostgreSQL partitioned tables.

    The validation query previously matched constraints by name across all tables in
    the schema, marking unrelated constraints (including partition children) as not
    validated. It now scopes the update to the specific table.

    *Alexis Andrieu*

*   Revert stable sorting of columns and indexes in serialized schema caches.

    `SchemaCache#encode_with` no longer sorts a table's columns and indexes by name
    when writing the cache, restoring the pre-8.1 behavior.

    *Jean Boussier*

*   Fix `only_columns` to enumerate columns in the `SELECT` clause.

    Models using `only_columns` were generating `SELECT *` instead of an explicit
    column list, which could select columns that were meant to be excluded.

    *sarub0b0*

*   Fix `eager_load` with a composite primary key and an explicit `select`.

    The join dependency used the single primary key value to build aliases; for
    composite primary keys it now uses the full array of primary key columns, so
    eager loading with a custom `select` no longer drops the association records.

    *fatkodima*

*   Fix `find_signed` with a composite primary key.

    `find_signed` now wraps the decoded id in an array so `find_by` matches against
    all primary key columns, instead of silently returning `nil`.

    *Kenta Ishizaki*

*   Fix `with_connection(prevent_permanent_checkout: true)` clearing a sticky lease
    that was already set by `lease_connection`.

    A `with_connection` call with `prevent_permanent_checkout: true` no longer resets
    `lease.sticky` to its previous value when the connection was already sticky, so
    the connection remains checked out after the block.

    *Ben Sheldon*

*   Fix `reset_counters` to cast string ids to the primary key type.

    `reset_counters` called with a string id (the form ids take from request params)
    failed to find the record for both single and composite primary keys. Each id is
    now cast against its own column type.

    *fatkodima*

*   Fix `belongs_to` presence validation for composite foreign keys.

    The required-association validation only checked the first foreign key column.
    For composite foreign keys it now considers the association present only when
    none of the foreign key columns are `nil`, and changed when any of them changed.

    *Felix Descoteaux*

*   Fix preloading a `belongs_to` with a composite foreign key when some key columns
    are `nil`.

    The preloader now skips owners whose composite key has any `nil` component
    instead of issuing a query that matches unrelated rows.

    *Rose Wiegley*

*   Fix `belongs_to` inverse matching with composite foreign keys.

    `inversable?` compared a single foreign key column against a single primary key,
    so `belongs_to` associations with composite foreign keys never matched their
    inverse. Foreign key and primary key values are now compared component by
    component.

    *Martin Samson*

*   Fix `validate_table_length!` to ignore the schema prefix on PostgreSQL.

    Schema-qualified table names (e.g. `"schema.very_long_table_name"`) were
    incorrectly rejected as exceeding the table name length limit because the schema
    prefix was counted. The schema is now stripped before checking the length.

    *fatkodima*

*   Fix passing Trilogy SSL options to `mysql` and `mysqldump` commands.

    *Ngan Pham*

*   Fix `keepalive: false` in `database.yml` falling back to the
    600 second default.

    *Joe Sak*

*   Fix connection checkout blocking past the configured `checkout_timeout` while
    waiting behind background connection maintenance.

    `ConnectionPool#try_to_queue_for_background_connection` waited up to a
    hardcoded 100 seconds for a connection tied up in maintenance (e.g. a keepalive
    ping), regardless of the pool's configured `checkout_timeout`. If maintenance
    stalled (a slow or unresponsive database server), checkout could block for far
    longer than the caller asked for.

    *Joe Sak*

*   Fix encrypted fixtures for JSON columns.

    Encrypted fixture values were serialized twice: once by the encrypted
    attribute type and again by the column type when the rows were inserted.
    For `json`/`jsonb` columns this stored the encrypted payload as a JSON
    string, which then failed to decrypt. The payload is now handed back in
    the column's cast form so it round-trips through the column type.

    *Carlos Daniel Pohlod*

*   Fix performance regression in `method_missing` for virtual SELECT alias
    attributes.

    Fixes #57183.

    *Hammad Khan*

*   Column defaults are no longer eagerly deserialized.

    Restore the Active Record 8.0 and older behavior.
    Column defaults are now whatever is returned by the database, generally a string.

    This was changed in 8.1.0 to make the attribute API more consistent,
    however it caused problems when the attribute type is later changed in the model.

    Typically, some databases treat boolean columns as small integers, ance once the
    default integer is casted to a boolean, it's not longer possible to change the
    attribute back into an integer in the model.

    Before:

    ```ruby
    Person.columns_hash["age"].default # => 0
    ```

    After:

    ```ruby
    Person.columns_hash["age"].default # => "0"
    ```

    See https://github.com/rails/rails/issues/58292.

    *Jean Boussier*

*   Preserve the declared parent order when dumping PostgreSQL `INHERITS` table options.

    The schema dumper read a table's inherited parents without an `ORDER BY`, so the
    `INHERITS (...)` clause in `schema.rb` could be emitted in a nondeterministic order.
    Parents are now ordered by `pg_inherits.inhseqno`.

    *viralpraxis*

*   Preserve SQLite partial and expression indexes when their stored SQL contains newlines.

    *Javi Ramírez*

*   Only use multi statement for `SET TRANSACTION ISOLATION LEVEL; BEGIN` if
    MySQL connection is configured to use multi statement.

    *Eliseu Daroit*, *Hartley McGuire*, *Matthew Draper*

*   Mark a connection unverified when a non-`StandardError` interrupts a query.

    A query interrupted by a non-`StandardError`, such as a fiber scheduler's
    cancel or a `Timeout`, leaves the connection desynced. Active Record
    previously returned it to the pool still marked verified, so the next
    checkout reused it and failed on a dead socket. The connection is now
    marked unverified, so it re-verifies and reconnects before its next use.

    *Eliseu Daroit*

*   Fix `has_many` and `has_one` associations on a new record returning an empty
    result when the owner has a composite primary key, even when every primary
    key column is populated.

    *Jean-Samuel Aubry-Guzzi*

*   Fix inverse association matching for `has_many` and `has_one` associations
    with association-specific composite primary keys.

    *Hugo Vacher*

*   Fix `ActiveRecord::Base.with` to call `Object#with` when given a block.

    The class-level `with` delegates to the relation's CTE query method, which
    does not accept a block. When a block is passed, it now delegates to
    `Object#with` instead, so it can be used to temporarily set attributes on
    the class for the duration of the block.

    *Janko Marohnić*

*   Fix `serialize` with `coder: ActiveRecord::Coders::JSON` silently double-encoding
    a native `json`/`jsonb` column.

    *Kenta Ishizaki*

*   Fix `update_all` / `delete_all` ignoring `group` and `having`, updating or
    deleting every row in the table instead of only the rows that satisfy the
    `HAVING` clause.

    *Kenta Ishizaki*

*   Fix `ActiveRecord::Relation#cache_key` / `cache_version` for a loaded collection
    containing a record without a timestamp.

    *Kenta Ishizaki*

*   Fix model `filter_attributes` to not add useless filters into `config.filter_parameters`.

    Proc and Regexp filters would be improperly turned into string matchers.
    Now they are skipped.

    *Jonathan Calvert*

*   Fix `ActiveRecord::MessagePack` serialization raising `NoMethodError`
    for any record with a populated `time` column, which made such records
    uncacheable through the MessagePack cache serializer.

    *Kenta Ishizaki*

*   Fix replacing or clearing a polymorphic `has_one` leaving a stale type column
    on the removed record.

    *Kenta Ishizaki*

*   Fix `accepts_nested_attributes_for` `:limit` miscounting a single-record hash.

    *Kenta Ishizaki*

*   Fix `rename_index` to preserve a partial index's `WHERE` for SQLite and older MySQL/MariaDB versions.

    *Kenta Ishizaki*

*   Fix PostgreSQL `foreign_keys` returning a corrupted `to_table` for a foreign key
    that references a table in a quoted schema.

    *Kenta Ishizaki*

*   Fix grouped calculations (e.g. `count`) grouped by a `belongs_to` association
    that points to a composite primary key model.

    `Book.group(:order).count`, where `Book belongs_to :order` and `Order` has a
    composite primary key, raised `ArgumentError: Expected corresponding value
    for ["shop_id", "id"] to be an Array`. The grouped result is now keyed by the
    associated records as it already is for single-column keys.

    *Kenta Ishizaki*

*   Fix `has_many`/`has_one :through` associations with `disable_joins: true`
    silently returning an empty result when the source points to a composite
    primary key model.

    *Kenta Ishizaki*

*   Fix collection association `ids=` writers (e.g. `author.book_ids=`) raising
    `ActiveRecord::RecordNotFound` for existing records when a composite primary
    key model is assigned string ids (the shape ids take from request params).

    Each id component is now cast against its own column type, instead of casting
    the whole tuple against an array of column names, which `type_for_attribute`
    can't resolve to a real type (so the cast was a no-op and the string ids
    never matched the loaded records).

    *Kenta Ishizaki*

*   Fix `find` with multiple composite primary key ids passed as strings
    silently returning `[]`.

    `Model.find([["1", "10"], ["1", "20"]])` (the shape ids take when they come
    from request parameters) returned an empty array instead of the records and
    without raising `RecordNotFound`. The ids were cast against the array of key
    column names as a whole — which is a no-op — so the string tuples never
    compared equal to the records' integer ids when ordering the result. Each
    component is now cast against its own column type, matching the documented
    coercion already performed for single-column keys.

    *Kenta Ishizaki*

*   Fix PostgreSQL `daterange` / `tsrange` / `tstzrange` schema dump producing
    invalid Ruby.

    The schema dumper used to render range defaults via `Range#inspect`, which
    falls back to `Date#inspect` / `Time#inspect` for the bounds. The resulting
    `schema.rb` literal (for example `default: Mon, 01 Jan 2024..Wed, 01 Jan 2025`)
    raised a `SyntaxError` on `db:schema:load`. The bounds are now rendered via
    the subtype's `type_cast_for_schema`, so date and timestamp range defaults
    round-trip through `schema.rb` like any other column.

    *Kenta Ishizaki*

*   Fix deadlock when pool-less connection materializes while fetching database
    server version.

    *Hartley McGuire*

*   Fix PostgreSQL range columns corrupting bounds that contain a comma.

    `PostgreSQL::OID::Range#extract_bounds` split a range's textual
    representation on the first comma, but PostgreSQL double-quotes any bound
    that itself contains a comma (e.g. a range over a text subtype). A value
    such as `["a,b","c,d")` was therefore split inside the first quoted bound
    and read back with both endpoints corrupted. The split now skips over
    double-quoted segments when locating the separating comma.

    *Kenta Ishizaki*

*   Fix store accessor `*_change` and `saved_change_to_*` reporting a change
    for unchanged keys.

    When one key of a `store` column changed, the generated `<key>_change` and
    `saved_change_to_<key>` methods returned a `[value, value]` pair for the
    column's *other* keys too, even though their matching `<key>_changed?` /
    `saved_change_to_<key>?` correctly returned `false` and standard attribute
    `_change` / `saved_change_to_*` methods return `nil` when unchanged. The
    methods now return `nil` unless that specific key actually changed,
    matching their predicate counterparts.

    *Kenta Ishizaki*

*   Reduce number of queries when introspecting MySQL/MariaDB tables.

    A fix to support MariaDB function defaults caused the MySQL adapters to
    issue one query per column when introspecting tables.

    Now it only issue a single extra query per table, and only when using MariaDB.

    *Iliana Hadzhiatanasova*

*   Fully qualify query criterias in `has_and_belongs_to_many` associations.

    Ensure that scopes with the same column name but in different tables aren't lost
    when following an HABTM association.

    *Philip Maina*

*   Fix Active Record Pool Reaper thread leak after `Parallelization#shutdown`.

    After parallelized test runs, the parent process leaked the Active Record Pool
    Reaper thread, holding open connection pools and file descriptors for up to
    `reaping_frequency` seconds (or indefinitely if never reaped).

    Three fixes: `Parallelization#shutdown` now calls `run_cleanup_hooks`;
    Active Record registers a cleanup hook that discards all connection pools; and
    `ConnectionPool#discard!` now calls `Reaper.discard_pool`, which immediately
    kills and joins the reaper thread when no pools remain at that frequency.

    *Ruy Rocha*

*   Fix duplicate `WHERE` conditions in `create_or_find_by`.

    When `create_or_find_by` catches a `RecordNotUnique` error and retries the query, it now uses `rewhere` and `take!` to prevent duplicating existing scope conditions.

    *Yavor Dashev*

*   Fix `ActiveRecord::QueryMethods#in_order_of` when passing an out-of-range Integer

    To match the behavior of the `Enumerable` version, `in_order_of` now ignores an out-of-range Integer.

    *tejanium*

*   Revert alphabetical sorting of table columns inside `schema.rb`.

    Alphabetical sorting of table columns inside the schema creates improper production tables when using `db:prepare`.

    *Bert McCutchen*

*   Fix `strict_loading` violations ignored when using `pluck`

    *Johnson Chan*

*   Fix incorrect callback execution order when `config.active_record.run_after_transaction_callbacks_in_order_defined = true`
    and using `after_commit` and `after_rollback` callbacks with `prepend: true`.

    *Joshua Young*

*   Fix `becomes` to preserve `marked_for_destruction?`.

    *Vincent Robert*

*   MySQL error 1046 (`ER_NO_DB_ERROR: No database selected`) is now retryable as a `ConnectionFailed` exception

    *Clay Harmon*


## Rails 8.1.3.1 (July 29, 2026) ##

*   No changes.


## Rails 8.1.3 (March 24, 2026) ##

*   Fix `insert_all` and `upsert_all` log message when called on anonymous classes.

    *Gabriel Sobrinho*

*   Respect `ActiveRecord::SchemaDumper.ignore_tables` when dumping SQLite virtual tables.

    *Hans Schnedlitz*

*   Restore previous instrumenter after `execute_or_skip`

    `FutureResult#execute_or_skip` replaces the thread's instrumenter with an
    `EventBuffer` to collect events published during async query execution.
    If the global async executor is saturated and the `caller_runs` fallback
    executes the task on the calling thread, we need to make sure the previous
    instrumenter is restored or the stale `EventBuffer` would stay in place and
    permanently swallow all subsequent `sql.active_record` notifications on
    that thread.

    *Rosa Gutierrez*

*   Bump the minimum PostgreSQL version to 9.5, due to usage of `array_position` function.

    *Ivan Kuchin*

*   Fix Ruby 4.0 delegator warning when calling inspect on ActiveRecord::Type::Serialized.

    *Hammad Khan*

*   Fix support for table names containing hyphens.

    *Evgeniy Demin*

*   Fix column deduplication for SQLite3 and PostgreSQL virtual (generated) columns.

    `Column#==` and `Column#hash` now account for `virtual?` so that the
    `Deduplicable` registry does not treat a generated column and a regular
    column with the same name and type as identical. Previously, if a
    generated column was registered first, a regular column on a different
    table could be deduplicated to the generated instance, silently
    excluding it from INSERT/UPDATE statements.

    *Jay Huber*

*   Fix PostgreSQL schema dumping to handle schema-qualified table names in foreign_key references that span different schemas.

        # before
        add_foreign_key "hst.event_log_attributes", "hst.event_logs" # emits correctly because they're in the same schema (hst)
        add_foreign_key "hst.event_log_attributes", "hst.usr.user_profiles", column: "created_by_id" # emits hst.user.* when user.* is expected

        # after
        add_foreign_key "hst.event_log_attributes", "hst.event_logs"
        add_foreign_key "hst.event_log_attributes", "usr.user_profiles", column: "created_by_id"

    *Chiperific*


## Rails 8.1.2.1 (March 23, 2026) ##

*   No changes.


## Rails 8.1.2 (January 08, 2026) ##

*   Fix counting cached queries in `ActiveRecord::RuntimeRegistry`.

    *fatkodima*

*   Fix merging relations with arel equality predicates with null relations.

    *fatkodima*

*   Fix SQLite3 schema dump for non-autoincrement integer primary keys.

    Previously, `schema.rb` should incorrectly restore that table with an auto incrementing
    primary key.

    *Chris Hasiński*

*   Fix PostgreSQL `schema_search_path` not being reapplied after `reset!` or `reconnect!`.

    The `schema_search_path` configured in `database.yml` is now correctly
    reapplied instead of falling back to PostgreSQL defaults.

    *Tobias Egli*

*   Restore the ability of enum to be foats.

    ```ruby
    enum :rating, { low: 0.0, medium: 0.5, high: 1.0 },
    ```

    In Rails 8.1.0, enum values are eagerly validated, and floats weren't expected.

    *Said Kaldybaev*

*   Ensure batched preloaded associations accounts for klass when grouping to avoid issues with STI.

    *zzak*, *Stjepan Hadjic*

*   Fix `ActiveRecord::SoleRecordExceeded#record` to return the relation.

    This was the case until Rails 7.2, but starting from 8.0 it
    started mistakenly returning the model class.

    *Jean Boussier*

*   Improve PostgreSQLAdapter resilience to Timeout.timeout.

    Better handle asynchronous exceptions being thrown inside
    the `reconnect!` method.

    This may fixes some deep errors such as:

    ```
    undefined method `key?' for nil:NilClass (NoMethodError)
              if !type_map.key?(oid)
    ```

    *Jean Boussier*

*   Fix structured events for Active Record was not being emitted.

    *Yuji Yaginuma*

*   Fix `eager_load` when loading `has_many` assocations with composite primary keys.

    This would result in some records being loaded multiple times.

    *Martin-Alexander*


## Rails 8.1.1 (October 28, 2025) ##

*   No changes.


## Rails 8.1.0 (October 22, 2025) ##

*   Fix SQLite3 data loss during table alterations with CASCADE foreign keys.

    When altering a table in SQLite3 that is referenced by child tables with
    `ON DELETE CASCADE` foreign keys, ActiveRecord would silently delete all
    data from the child tables. This occurred because SQLite requires table
    recreation for schema changes, and during this process the original table
    is temporarily dropped, triggering CASCADE deletes on child tables.

    The root cause was incorrect ordering of operations. The original code
    wrapped `disable_referential_integrity` inside a transaction, but
    `PRAGMA foreign_keys` cannot be modified inside a transaction in SQLite -
    attempting to do so simply has no effect. This meant foreign keys remained
    enabled during table recreation, causing CASCADE deletes to fire.

    The fix reverses the order to follow the official SQLite 12-step ALTER TABLE
    procedure: `disable_referential_integrity` now wraps the transaction instead
    of being wrapped by it. This ensures foreign keys are properly disabled
    before the transaction starts and re-enabled after it commits, preventing
    CASCADE deletes while maintaining data integrity through atomic transactions.

    *Ruy Rocha*

*   Add replicas to test database parallelization setup.

    Setup and configuration of databases for parallel testing now includes replicas.

    This fixes an issue when using a replica database, database selector middleware,
    and non-transactional tests, where integration tests running in parallel would select
    the base test database, i.e. `db_test`, instead of the numbered parallel worker database,
    i.e. `db_test_{n}`.

    *Adam Maas*

*   Support virtual (not persisted) generated columns on PostgreSQL 18+

    PostgreSQL 18 introduces virtual (not persisted) generated columns,
    which are now the default unless the `stored: true` option is explicitly specified on PostgreSQL 18+.

    ```ruby
    create_table :users do |t|
      t.string :name
      t.virtual :lower_name,  type: :string,  as: "LOWER(name)", stored: false
      t.virtual :name_length, type: :integer, as: "LENGTH(name)"
    end
    ```

    *Yasuo Honda*

*   Optimize schema dumping to prevent duplicate file generation.

    `ActiveRecord::Tasks::DatabaseTasks.dump_all` now tracks which schema files
    have already been dumped and skips dumping the same file multiple times.
    This improves performance when multiple database configurations share the
    same schema dump path.

    *Mikey Gough*, *Hartley McGuire*

*   Add structured events for Active Record:
    - `active_record.strict_loading_violation`
    - `active_record.sql`

    *Gannon McGibbon*

*   Add support for integer shard keys.
    ```ruby
    # Now accepts symbols as shard keys.
    ActiveRecord::Base.connects_to(shards: {
      1: { writing: :primary_shard_one, reading: :primary_shard_one },
      2: { writing: :primary_shard_two, reading: :primary_shard_two},
    })

    ActiveRecord::Base.connected_to(shard: 1) do
      # ..
    end
    ```

    *Nony Dutton*

*   Add `ActiveRecord::Base.only_columns`

    Similar in use case to `ignored_columns` but listing columns to consider rather than the ones
    to ignore.

    Can be useful when working with a legacy or shared database schema, or to make safe schema change
    in two deploys rather than three.

    *Anton Kandratski*

*   Use `PG::Connection#close_prepared` (protocol level Close) to deallocate
    prepared statements when available.

    To enable its use, you must have pg >= 1.6.0, libpq >= 17, and a PostgreSQL
    database version >= 17.

    *Hartley McGuire*, *Andrew Jackson*

*   Fix query cache for pinned connections in multi threaded transactional tests

    When a pinned connection is used across separate threads, they now use a separate cache store
    for each thread.

    This improve accuracy of system tests, and any test using multiple threads.

    *Heinrich Lee Yu*, *Jean Boussier*

*   Fix time attribute dirty tracking with timezone conversions.

    Time-only attributes now maintain a fixed date of 2000-01-01 during timezone conversions,
    preventing them from being incorrectly marked as changed due to date shifts.

    This fixes an issue where time attributes would be marked as changed when setting the same time value
    due to timezone conversion causing internal date shifts.

    *Prateek Choudhary*

*   Skip calling `PG::Connection#cancel` in `cancel_any_running_query`
    when using libpq >= 18 with pg < 1.6.0, due to incompatibility.
    Rollback still runs, but may take longer.

    *Yasuo Honda*, *Lars Kanis*

*   Don't add `id_value` attribute alias when attribute/column with that name already exists.

    *Rob Lewis*

*   Remove deprecated `:unsigned_float` and `:unsigned_decimal` column methods for MySQL.

    *Rafael Mendonça França*

*   Remove deprecated `:retries` option for the SQLite3 adapter.

    *Rafael Mendonça França*

*   Introduce new database configuration options `keepalive`, `max_age`, and
    `min_connections` -- and rename `pool` to `max_connections` to match.

    There are no changes to default behavior, but these allow for more specific
    control over pool behavior.

    *Matthew Draper*, *Chris AtLee*, *Rachael Wright-Munn*

*   Move `LIMIT` validation from query generation to when `limit()` is called.

    *Hartley McGuire*, *Shuyang*

*   Add `ActiveRecord::CheckViolation` error class for check constraint violations.

    *Ryuta Kamizono*

*   Add `ActiveRecord::ExclusionViolation` error class for exclusion constraint violations.

    When an exclusion constraint is violated in PostgreSQL, the error will now be raised
    as `ActiveRecord::ExclusionViolation` instead of the generic `ActiveRecord::StatementInvalid`,
    making it easier to handle these specific constraint violations in application code.

    This follows the same pattern as other constraint violation error classes like
    `RecordNotUnique` for unique constraint violations and `InvalidForeignKey` for
    foreign key constraint violations.

    *Ryuta Kamizono*

*   Attributes filtered by `filter_attributes` will now also be filtered by `filter_parameters`
    so sensitive information is not leaked.

    *Jill Klang*

*   Add `connection.current_transaction.isolation` API to check current transaction's isolation level.

    Returns the isolation level if it was explicitly set via the `isolation:` parameter
    or through `ActiveRecord.with_transaction_isolation_level`, otherwise returns `nil`.
    Nested transactions return the parent transaction's isolation level.

    ```ruby
    # Returns nil when no transaction
    User.connection.current_transaction.isolation # => nil

    # Returns explicitly set isolation level
    User.transaction(isolation: :serializable) do
      User.connection.current_transaction.isolation # => :serializable
    end

    # Returns nil when isolation not explicitly set
    User.transaction do
      User.connection.current_transaction.isolation # => nil
    end

    # Nested transactions inherit parent's isolation
    User.transaction(isolation: :read_committed) do
      User.transaction do
        User.connection.current_transaction.isolation # => :read_committed
      end
    end
    ```

    *Kir Shatrov*

*   Fix `#merge` with `#or` or `#and` and a mixture of attributes and SQL strings resulting in an incorrect query.

    ```ruby
    base = Comment.joins(:post).where(user_id: 1).where("recent = 1")
    puts base.merge(base.where(draft: true).or(Post.where(archived: true))).to_sql
    ```

    Before:

    ```SQL
    SELECT "comments".* FROM "comments"
    INNER JOIN "posts" ON "posts"."id" = "comments"."post_id"
    WHERE (recent = 1)
    AND (
      "comments"."user_id" = 1
      AND (recent = 1)
      AND "comments"."draft" = 1
      OR "posts"."archived" = 1
    )
    ```

    After:

    ```SQL
    SELECT "comments".* FROM "comments"
    INNER JOIN "posts" ON "posts"."id" = "comments"."post_id"
    WHERE "comments"."user_id" = 1
    AND (recent = 1)
    AND (
      "comments"."user_id" = 1
      AND (recent = 1)
      AND "comments"."draft" = 1
      OR "posts"."archived" = 1
    )
    ```

    *Joshua Young*

*   Make schema dumper to account for `ActiveRecord.dump_schemas` when dumping in `:ruby` format.

    *fatkodima*

*   Add `:touch` option to `update_column`/`update_columns` methods.

    ```ruby
    # Will update :updated_at/:updated_on alongside :nice column.
    user.update_column(:nice, true, touch: true)

    # Will update :updated_at/:updated_on alongside :last_ip column
    user.update_columns(last_ip: request.remote_ip, touch: true)
    ```

    *Dmitrii Ivliev*

*   Optimize Active Record batching further when using ranges.

    Tested on a PostgreSQL table with 10M records and batches of 10k records, the generation
    of relations for the 1000 batches was `4.8x` faster (`6.8s` vs. `1.4s`), used `900x`
    less bandwidth (`180MB` vs. `0.2MB`) and allocated `45x` less memory (`490MB` vs. `11MB`).

    *Maxime Réty*, *fatkodima*

*   Include current character length in error messages for index and table name length validations.

    *Joshua Young*

*   Add `rename_schema` method for PostgreSQL.

    *T S Vallender*

*   Implement support for deprecating associations:

    ```ruby
    has_many :posts, deprecated: true
    ```

    With that, Active Record will report any usage of the `posts` association.

    Three reporting modes are supported (`:warn`, `:raise`, and `:notify`), and
    backtraces can be enabled or disabled. Defaults are `:warn` mode and
    disabled backtraces.

    Please, check the docs for further details.

    *Xavier Noria*

*   PostgreSQL adapter create DB now supports `locale_provider` and `locale`.

    *Bengt-Ove Hollaender*

*   Use ntuples to populate row_count instead of count for Postgres

    *Jonathan Calvert*

*   Fix checking whether an unpersisted record is `include?`d in a strictly
    loaded `has_and_belongs_to_many` association.

    *Hartley McGuire*

*   Add ability to change transaction isolation for all pools within a block.

    This functionality is useful if your application needs to change the database
    transaction isolation for a request or action.

    Calling `ActiveRecord.with_transaction_isolation_level(level) {}` in an around filter or
    middleware will set the transaction isolation for all pools accessed within the block,
    but not for the pools that aren't.

    This works with explicit and implicit transactions:

    ```ruby
    ActiveRecord.with_transaction_isolation_level(:read_committed) do
      Tag.transaction do # opens a transaction explicitly
        Tag.create!
      end
    end
    ```

    ```ruby
    ActiveRecord.with_transaction_isolation_level(:read_committed) do
      Tag.create! # opens a transaction implicitly
    end
    ```

    *Eileen M. Uchitelle*

*   Raise `ActiveRecord::MissingRequiredOrderError` when order dependent finder methods (e.g. `#first`, `#last`) are
    called without `order` values on the relation, and the model does not have any order columns (`implicit_order_column`,
    `query_constraints`, or `primary_key`) to fall back on.

    This change will be introduced with a new framework default for Rails 8.1, and the current behavior of not raising
    an error has been deprecated with the aim of removing the configuration option in Rails 8.2.

    ```ruby
    config.active_record.raise_on_missing_required_finder_order_columns = true
    ```

    *Joshua Young*

*   `:class_name` is now invalid in polymorphic `belongs_to` associations.

    Reason is `:class_name` does not make sense in those associations because
    the class name of target records is dynamic and stored in the type column.

    Existing polymorphic associations setting this option can just delete it.
    While it did not raise, it had no effect anyway.

    *Xavier Noria*

*   Add support for multiple databases to `db:migrate:reset`.

    *Joé Dupuis*

*   Add `affected_rows` to `ActiveRecord::Result`.

    *Jenny Shen*

*   Enable passing retryable SqlLiterals to `#where`.

    *Hartley McGuire*

*   Set default for primary keys in `insert_all`/`upsert_all`.

    Previously in Postgres, updating and inserting new records in one upsert wasn't possible
    due to null primary key values. `nil` primary key values passed into `insert_all`/`upsert_all`
    are now implicitly set to the default insert value specified by adapter.

    *Jenny Shen*

*   Add a load hook `active_record_database_configurations` for `ActiveRecord::DatabaseConfigurations`

    *Mike Dalessio*

*   Use `TRUE` and `FALSE` for SQLite queries with boolean columns.

    *Hartley McGuire*

*   Bump minimum supported SQLite to 3.23.0.

    *Hartley McGuire*

*   Allow allocated Active Records to lookup associations.

    Previously, the association cache isn't setup on allocated record objects, so association
    lookups will crash. Test frameworks like mocha use allocate to check for stubbable instance
    methods, which can trigger an association lookup.

    *Gannon McGibbon*

*   Encryption now supports `support_unencrypted_data: true` being set per-attribute.

    Previously this only worked if `ActiveRecord::Encryption.config.support_unencrypted_data == true`.
    Now, if the global config is turned off, you can still opt in for a specific attribute.

    ```ruby
    # ActiveRecord::Encryption.config.support_unencrypted_data = true
    class User < ActiveRecord::Base
      encrypts :name, support_unencrypted_data: false # only supports encrypted data
      encrypts :email # supports encrypted or unencrypted data
    end
    ```

    ```ruby
    # ActiveRecord::Encryption.config.support_unencrypted_data = false
    class User < ActiveRecord::Base
      encrypts :name, support_unencrypted_data: true # supports encrypted or unencrypted data
      encrypts :email  # only supports encrypted data
    end
    ```

    *Alex Ghiculescu*

*   Model generator no longer needs a database connection to validate column types.

    *Mike Dalessio*

*   Allow signed ID verifiers to be configurable via `Rails.application.message_verifiers`

    Prior to this change, the primary way to configure signed ID verifiers was
    to set `signed_id_verifier` on each model class:

      ```ruby
      Post.signed_id_verifier = ActiveSupport::MessageVerifier.new(...)
      Comment.signed_id_verifier = ActiveSupport::MessageVerifier.new(...)
      ```

    And if the developer did not set `signed_id_verifier`, a verifier would be
    instantiated with a secret derived from `secret_key_base` and the following
    options:

      ```ruby
      { digest: "SHA256", serializer: JSON, url_safe: true }
      ```

    Thus it was cumbersome to rotate configuration for all verifiers.

    This change defines a new Rails config: [`config.active_record.use_legacy_signed_id_verifier`][].
    The default value is `:generate_and_verify`, which preserves the previous
    behavior. However, when set to `:verify`, signed ID verifiers will use
    configuration from `Rails.application.message_verifiers` (specifically,
    `Rails.application.message_verifiers["active_record/signed_id"]`) to
    generate and verify signed IDs, but will also verify signed IDs using the
    older configuration.

    To avoid complication, the new behavior only applies when `signed_id_verifier_secret`
    is not set on a model class or any of its ancestors. Additionally,
    `signed_id_verifier_secret` is now deprecated. If you are currently setting
    `signed_id_verifier_secret` on a model class, you can set `signed_id_verifier`
    instead:

      ```ruby
      # BEFORE
      Post.signed_id_verifier_secret = "my secret"

      # AFTER
      Post.signed_id_verifier = ActiveSupport::MessageVerifier.new("my secret", digest: "SHA256", serializer: JSON, url_safe: true)
      ```

    To ease migration, `signed_id_verifier` has also been changed to behave as a
    `class_attribute` (i.e. inheritable), but _only when `signed_id_verifier_secret`
    is not set_:

      ```ruby
      # BEFORE
      ActiveRecord::Base.signed_id_verifier = ActiveSupport::MessageVerifier.new(...)
      Post.signed_id_verifier == ActiveRecord::Base.signed_id_verifier # => false

      # AFTER
      ActiveRecord::Base.signed_id_verifier = ActiveSupport::MessageVerifier.new(...)
      Post.signed_id_verifier == ActiveRecord::Base.signed_id_verifier # => true

      Post.signed_id_verifier_secret = "my secret" # => deprecation warning
      Post.signed_id_verifier == ActiveRecord::Base.signed_id_verifier # => false
      ```

    Note, however, that it is recommended to eventually migrate from
    model-specific verifiers to a unified configuration managed by
    `Rails.application.message_verifiers`. `ActiveSupport::MessageVerifier#rotate`
    can facilitate that transition. For example:

      ```ruby
      # BEFORE
      # Generate and verify signed Post IDs using Post-specific configuration
      Post.signed_id_verifier = ActiveSupport::MessageVerifier.new("post secret", ...)

      # AFTER
      # Generate and verify signed Post IDs using the unified configuration
      Post.signed_id_verifier = Post.signed_id_verifier.dup
      # Fall back to Post-specific configuration when verifying signed IDs
      Post.signed_id_verifier.rotate("post secret", ...)
      ```

    [`config.active_record.use_legacy_signed_id_verifier`]: https://guides.rubyonrails.org/v8.1/configuring.html#config-active-record-use-legacy-signed-id-verifier

    *Ali Sepehri*, *Jonathan Hefner*

*   Prepend `extra_flags` in postgres' `structure_load`

    When specifying `structure_load_flags` with a postgres adapter, the flags
    were appended to the default flags, instead of prepended.
    This caused issues with flags not being taken into account by postgres.

    *Alice Loeser*

*   Allow bypassing primary key/constraint addition in `implicit_order_column`

    When specifying multiple columns in an array for `implicit_order_column`, adding
    `nil` as the last element will prevent appending the primary key to order
    conditions. This allows more precise control of indexes used by
    generated queries. It should be noted that this feature does introduce the risk
    of API misbehavior if the specified columns are not fully unique.

    *Issy Long*

*   Allow setting the `schema_format` via database configuration.

    ```
    primary:
      schema_format: ruby
    ```

    Useful for multi-database setups when apps require different formats per-database.

    *T S Vallender*

*   Support disabling indexes for MySQL v8.0.0+ and MariaDB v10.6.0+

    MySQL 8.0.0 added an option to disable indexes from being used by the query
    optimizer by making them "invisible". This allows the index to still be maintained
    and updated but no queries will be permitted to use it. This can be useful for adding
    new invisible indexes or making existing indexes invisible before dropping them
    to ensure queries are not negatively affected.
    See https://dev.mysql.com/blog-archive/mysql-8-0-invisible-indexes/ for more details.

    MariaDB 10.6.0 also added support for this feature by allowing indexes to be "ignored"
    in queries. See https://mariadb.com/kb/en/ignored-indexes/ for more details.

    Active Record now supports this option for MySQL 8.0.0+ and MariaDB 10.6.0+ for
    index creation and alteration where the new index option `enabled: true/false` can be
    passed to column and index methods as below:

    ```ruby
    add_index :users, :email, enabled: false
    enable_index :users, :email
    add_column :users, :dob, :string, index: { enabled: false }

    change_table :users do |t|
      t.index :name, enabled: false
      t.index :dob
      t.disable_index :dob
      t.column :username, :string, index: { enabled: false }
      t.references :account, index: { enabled: false }
    end

    create_table :users do |t|
      t.string :name, index: { enabled: false }
      t.string :email
      t.index :email, enabled: false
    end
    ```

    *Merve Taner*

*   Respect `implicit_order_column` in `ActiveRecord::Relation#reverse_order`.

    *Joshua Young*

*   Add column types to `ActiveRecord::Result` for SQLite3.

    *Andrew Kane*

*   Raise `ActiveRecord::ReadOnlyError` when pessimistically locking with a readonly role.

    *Joshua Young*

*   Fix using the `SQLite3Adapter`'s `dbconsole` method outside of a Rails application.

    *Hartley McGuire*

*   Fix migrating multiple databases with `ActiveRecord::PendingMigration` action.

    *Gannon McGibbon*

*   Enable automatically retrying idempotent association queries on connection
    errors.

    *Hartley McGuire*

*   Add `allow_retry` to `sql.active_record` instrumentation.

    This enables identifying queries which queries are automatically retryable on connection errors.

    *Hartley McGuire*

*   Better support UPDATE with JOIN for Postgresql and SQLite3

    Previously when generating update queries with one or more JOIN clauses,
    Active Record would use a sub query which would prevent to reference the joined
    tables in the `SET` clause, for instance:

    ```ruby
    Comment.joins(:post).update_all("title = posts.title")
    ```

    This is now supported as long as the relation doesn't also use a `LIMIT`, `ORDER` or
    `GROUP BY` clause. This was supported by the MySQL adapter for a long time.

    *Jean Boussier*

*   Introduce a before-fork hook in `ActiveSupport::Testing::Parallelization` to clear existing
    connections, to avoid fork-safety issues with the mysql2 adapter.

    Fixes #41776

    *Mike Dalessio*, *Donal McBreen*

*   PoolConfig no longer keeps a reference to the connection class.

    Keeping a reference to the class caused subtle issues when combined with reloading in
    development. Fixes #54343.

    *Mike Dalessio*

*   Fix SQL notifications sometimes not sent when using async queries.

    ```ruby
    Post.async_count
    ActiveSupport::Notifications.subscribed(->(*) { "Will never reach here" }) do
      Post.count
    end
    ```

    In rare circumstances and under the right race condition, Active Support notifications
    would no longer be dispatched after using an asynchronous query.
    This is now fixed.

    *Edouard Chin*

*   Eliminate queries loading dumped schema cache on Postgres

    Improve resiliency by avoiding needing to open a database connection to load the
    type map while defining attribute methods at boot when a schema cache file is
    configured on PostgreSQL databases.

    *James Coleman*

*   `ActiveRecord::Coder::JSON` can be instantiated

    Options can now be passed to `ActiveRecord::Coder::JSON` when instantiating the coder. This allows:
    ```ruby
    serialize :config, coder: ActiveRecord::Coder::JSON.new(symbolize_names: true)
    ```
    *matthaigh27*

*   Deprecate using `insert_all`/`upsert_all` with unpersisted records in associations.

    Using these methods on associations containing unpersisted records will now
    show a deprecation warning, as the unpersisted records will be lost after
    the operation.

    *Nick Schwaderer*

*   Make column name optional for `index_exists?`.

    This aligns well with `remove_index` signature as well, where
    index name doesn't need to be derived from the column names.

    *Ali Ismayiliov*

*   Change the payload name of `sql.active_record` notification for eager
    loading from "SQL" to "#{model.name} Eager Load".

    *zzak*

*   Enable automatically retrying idempotent `#exists?` queries on connection
    errors.

    *Hartley McGuire*, *classidied*

*   Deprecate usage of unsupported methods in conjunction with `update_all`:

    `update_all` will now print a deprecation message if a query includes either `WITH`,
    `WITH RECURSIVE` or `DISTINCT` statements. Those were never supported and were ignored
    when generating the SQL query.

    An error will be raised in a future Rails release. This behavior will be consistent
    with `delete_all` which currently raises an error for unsupported statements.

    *Edouard Chin*

*   The table columns inside `schema.rb` are now sorted alphabetically.

    Previously they'd be sorted by creation order, which can cause merge conflicts when two
    branches modify the same table concurrently.

    *John Duff*

*   Introduce versions formatter for the schema dumper.

    It is now possible to override how schema dumper formats versions information inside the
    `structure.sql` file. Currently, the versions are simply sorted in the decreasing order.
    Within large teams, this can potentially cause many merge conflicts near the top of the list.

    Now, the custom formatter can be provided with a custom sorting logic (e.g. by hash values
    of the versions), which can greatly reduce the number of conflicts.

    *fatkodima*

*   Serialized attributes can now be marked as comparable.

    A not rare issue when working with serialized attributes is that the serialized representation of an object
    can change over time. Either because you are migrating from one serializer to the other (e.g. YAML to JSON or to msgpack),
    or because the serializer used subtly changed its output.

    One example is libyaml that used to have some extra trailing whitespaces, and recently fixed that.
    When this sorts of thing happen, you end up with lots of records that report being changed even though
    they aren't, which in the best case leads to a lot more writes to the database and in the worst case lead to nasty bugs.

    The solution is to instead compare the deserialized representation of the object, however Active Record
    can't assume the deserialized object has a working `==` method. Hence why this new functionality is opt-in.

    ```ruby
    serialize :config, type: Hash, coder: JSON, comparable: true
    ```

    *Jean Boussier*

*   Fix MySQL default functions getting dropped when changing a column's nullability.

    *Bastian Bartmann*

*   SQLite extensions can be configured in `config/database.yml`.

    The database configuration option `extensions:` allows an application to load SQLite extensions
    when using `sqlite3` >= v2.4.0. The array members may be filesystem paths or the names of
    modules that respond to `.to_path`:

    ``` yaml
    development:
      adapter: sqlite3
      extensions:
        - SQLean::UUID                     # module name responding to `.to_path`
        - .sqlpkg/nalgeon/crypto/crypto.so # or a filesystem path
        - <%= AppExtensions.location %>    # or ruby code returning a path
    ```

    *Mike Dalessio*

*   `ActiveRecord::Middleware::ShardSelector` supports granular database connection switching.

    A new configuration option, `class_name:`, is introduced to
    `config.active_record.shard_selector` to allow an application to specify the abstract connection
    class to be switched by the shard selection middleware. The default class is
    `ActiveRecord::Base`.

    For example, this configuration tells `ShardSelector` to switch shards using
    `AnimalsRecord.connected_to`:

    ```
    config.active_record.shard_selector = { class_name: "AnimalsRecord" }
    ```

    *Mike Dalessio*

*   Reset relations after `insert_all`/`upsert_all`.

    Bulk insert/upsert methods will now call `reset` if used on a relation, matching the behavior of `update_all`.

    *Milo Winningham*

*   Use `_N` as a parallel tests databases suffixes

    Peviously, `-N` was used as a suffix. This can cause problems for RDBMSes
    which do not support dashes in database names.

    *fatkodima*

*   Remember when a database connection has recently been verified (for
    two seconds, by default), to avoid repeated reverifications during a
    single request.

    This should recreate a similar rate of verification as in Rails 7.1,
    where connections are leased for the duration of a request, and thus
    only verified once.

    *Matthew Draper*

*   Allow to reset cache counters for multiple records.

    ```
    Aircraft.reset_counters([1, 2, 3], :wheels_count)
    ```

    It produces much fewer queries compared to the custom implementation using looping over ids.
    Previously: `O(ids.size * counters.size)` queries, now: `O(ids.size + counters.size)` queries.

    *fatkodima*

*   Add `affected_rows` to `sql.active_record` Notification.

    *Hartley McGuire*

*   Fix `sum` when performing a grouped calculation.

    `User.group(:friendly).sum` no longer worked. This is fixed.

    *Edouard Chin*

*   Add support for enabling or disabling transactional tests per database.

    A test class can now override the default `use_transactional_tests` setting
    for individual databases, which can be useful if some databases need their
    current state to be accessible to an external process while tests are running.

    ```ruby
    class MostlyTransactionalTest < ActiveSupport::TestCase
      self.use_transactional_tests = true
      skip_transactional_tests_for_database :shared
    end
    ```

    *Matthew Cheetham*, *Morgan Mareve*

*   Cast `query_cache` value when using URL configuration.

    *zzak*

*   NULLS NOT DISTINCT works with UNIQUE CONSTRAINT as well as UNIQUE INDEX.

    *Ryuta Kamizono*

*   `PG::UnableToSend: no connection to the server` is now retryable as a connection-related exception

    *Kazuma Watanabe*

Please check [8-0-stable](https://github.com/rails/rails/blob/8-0-stable/activerecord/CHANGELOG.md) for previous changes.
