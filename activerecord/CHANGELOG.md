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

*   Omit nil-valued session variables from `PGOPTIONS` in PostgreSQL `dbconsole`.

    Previously, a variable configured with a `nil` value (for example,
    `variables: { statement_timeout: nil }`) was passed to `psql` as an empty
    startup option (`-c statement_timeout=`), which connection poolers such as
    PgBouncer can reject. Nil-valued variables are now skipped, matching how
    regular connections handle them in `configure_connection`.

    *Azmi Muwahid*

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

*   Restore a savepoint when `reconnect!` loses the connection while sending its `SAVEPOINT`.

    The `SAVEPOINT` marked its own transaction as dirty, so the retry of
    `reconnect!` restored no transaction and returned with none open. Writes
    inside the `transaction` blocks were then committed at once, and a rollback
    of those blocks did not undo them.

    *Rafael Mendonça França*

*   Save nested autosave changes of records added to an autosave `has_and_belongs_to_many`
    or `has_many :through` collection.

    An existing record without changes of its own lost the changes of its autosave
    associations when it was added to such a collection of a new record. They are now
    saved with the owner.

    Fixes #32476.

    *Édipo Féderle* and *Rafael Mendonça França*

*   Keep the enclosing `prevent_writes` when `connected_to` or `connected_to_all_shards`
    swaps only the shard.

    Writes inside `connected_to(shard:)` or `connected_to_all_shards` within
    `while_preventing_writes` or `connected_to(..., prevent_writes: true)` now
    raise `ActiveRecord::ReadOnlyError`.

    *Asım Mirza Çiftler*

*   Fix `encrypts` in a subclass adding the attribute to the `encrypted_attributes`
    of its parent and siblings.

    *Asım Mirza Çiftler*

*   Fix `in_batches` and `find_each` on a relation with an offset.

    The offset was applied again to every batch query and kept on the yielded
    relations, so batches skipped records and `update_all` / `delete_all` on
    them missed records.

    ```ruby
    Post.order(:id).offset(1).limit(3).in_batches(of: 2).update_all(views: 1)
    # Before: updates 1 record
    # After:  updates 3 records
    ```

    *Ryuta Kamizono*

*   Fix duplicate `after_commit` callback registration for `dependent: :destroy_async` in class inheritance.

    *Yuji Teshima*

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

*   Fix performance regression in `method_missing` for virtual SELECT alias
    attributes.

    Fixes #57183.

    *Hammad Khan*

*   Preserve the declared parent order when dumping PostgreSQL `INHERITS` table options.

    The schema dumper read a table's inherited parents without an `ORDER BY`, so the
    `INHERITS (...)` clause in `schema.rb` could be emitted in a nondeterministic order.
    Parents are now ordered by `pg_inherits.inhseqno`.

    *viralpraxis*

*   Preserve SQLite partial and expression indexes when their stored SQL contains newlines.

    *Javi Ramírez*

*   Mark a connection unverified when a non-`StandardError` interrupts a query.

    A query interrupted by a non-`StandardError`, such as a fiber scheduler's
    cancel or a `Timeout`, leaves the connection desynced. Active Record
    previously returned it to the pool still marked verified, so the next
    checkout reused it and failed on a dead socket. The connection is now
    marked unverified, so it re-verifies and reconnects before its next use.

    *Eliseu Daroit*

*   Fix `ActiveRecord::Base.with` to call `Object#with` when given a block.

    The class-level `with` delegates to the relation's CTE query method, which
    does not accept a block. When a block is passed, it now delegates to
    `Object#with` instead, so it can be used to temporarily set attributes on
    the class for the duration of the block.

    *Janko Marohnić*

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

*   Fix `strict_loading` violations ignored when using `pluck`

    *Johnson Chan*

*   Fix incorrect callback execution order when `config.active_record.run_after_transaction_callbacks_in_order_defined = true`
    and using `after_commit` and `after_rollback` callbacks with `prepend: true`.

    *Joshua Young*

*   Fix `becomes` to preserve `previously_new_record?`.

    *a5-stable*

*   Fix `becomes` to preserve `marked_for_destruction?`.

    *Vincent Robert*

*   MySQL error 1046 (`ER_NO_DB_ERROR: No database selected`) is now retryable as a `ConnectionFailed` exception

    *Clay Harmon*


## Rails 8.0.5.2 (November 03, 2026) ##

*   No changes.


## Rails 8.0.5.1 (July 29, 2026) ##

*   No changes.


## Rails 8.0.5 (March 24, 2026) ##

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

*   Fix `eager_load` when loading `has_many` assocations with composite primary keys.

    This would result in some records being loaded multiple times.

    *Martin-Alexander*


## Rails 8.0.4.1 (March 23, 2026) ##

*   No changes.


## Rails 8.0.4 (October 28, 2025) ##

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

*   Add support for bound SQL literals in CTEs.

    *Nicolas Bachschmidt*

*   Fix `belongs_to` associations not to clear the entire composite primary key.

    When clearing a `belongs_to` association that references a model with composite primary key,
    only the optional part of the key should be cleared.

    *zzak*

*   Fix invalid records being autosaved when distantly associated records are marked for deletion.

    *Ian Terrell*, *axlekb AB*


## Rails 8.0.3 (September 22, 2025) ##

*   Fix query cache for pinned connections in multi threaded transactional tests

    When a pinned connection is used across separate threads, they now use a separate cache store
    for each thread.

    This improve accuracy of system tests, and any test using multiple threads.

    *Heinrich Lee Yu*, *Jean Boussier*

*   Don't add `id_value` attribute alias when attribute/column with that name already exists.

    *Rob Lewis*

*   Fix false positive change detection involving STI and polymorphic has one relationships.

    Polymorphic `has_one` relationships would always be considered changed when defined in a STI child
    class, causing nedless extra autosaves.

    *David Fritsch*

*   Skip calling `PG::Connection#cancel` in `cancel_any_running_query`
    when using libpq >= 18 with pg < 1.6.0, due to incompatibility.
    Rollback still runs, but may take longer.

    *Yasuo Honda*, *Lars Kanis*

*   Fix stale association detection for polymorphic `belongs_to`.

    *Florent Beaurain*, *Thomas Crambert*

*   Fix removal of PostgreSQL version comments in `structure.sql` for latest PostgreSQL versions which include `\restrict`

    *Brendan Weibrecht*

*   Allow setting `schema_format` in database configuration.

    ```
    primary:
      schema_format: ruby
    ```

    Useful in multi-database setups to have different formats per-database.

    *T S Vallender*

*   Use ntuples to populate row_count instead of count for Postgres

    *Jonathan Calvert*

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

*   Fix inline `has_and_belongs_to_many` fixtures for tables with composite primary keys.

    *fatkodima*

*   Fix migration log message for down operations.

    *Bernardo Barreto*

*   Prepend `extra_flags` in postgres' `structure_load`

    When specifying `structure_load_flags` with a postgres adapter, the flags
    were appended to the default flags, instead of prepended.
    This caused issues with flags not being taken into account by postgres.

    *Alice Loeser*

*   Fix `annotate` comments to propagate to `update_all`/`delete_all`.

    *fatkodima*

*   Fix checking whether an unpersisted record is `include?`d in a strictly
    loaded `has_and_belongs_to_many` association.

    *Hartley McGuire*

*   `create_or_find_by` will now correctly rollback a transaction.

    When using `create_or_find_by`, raising a ActiveRecord::Rollback error
    in a `after_save` callback had no effect, the transaction was committed
    and a record created.

    *Edouard Chin*

*   Gracefully handle `Timeout.timeout` firing during connection configuration.

    Use of `Timeout.timeout` could result in improperly initialized database connection.

    This could lead to a partially configured connection being used, resulting in various exceptions,
    the most common being with the PostgreSQLAdapter raising `undefined method 'key?' for nil`
    or `TypeError: wrong argument type nil (expected PG::TypeMap)`.

    *Jean Boussier*

*   Fix stale state for composite foreign keys in belongs_to associations.

    *Varun Sharma*


## Rails 8.0.2.1 (August 13, 2025) ##

*   Call inspect on ids in RecordNotFound error

    [CVE-2025-55193]

    *Gannon McGibbon*, *John Hawthorn*


## Rails 8.0.2 (March 12, 2025) ##

*   Fix inverting `rename_enum_value` when `:from`/`:to` are provided.

    *fatkodima*

*   Prevent persisting invalid record.

    *Edouard Chin*

*   Fix inverting `drop_table` without options.

    *fatkodima*

*   Fix count with group by qualified name on loaded relation.

    *Ryuta Kamizono*

*   Fix `sum` with qualified name on loaded relation.

    *Chris Gunther*

*   The SQLite3 adapter quotes non-finite Numeric values like "Infinity" and "NaN".

    *Mike Dalessio*

*   Handle libpq returning a database version of 0 on no/bad connection in `PostgreSQLAdapter`.

    Before, this version would be cached and an error would be raised during connection configuration when
    comparing it with the minimum required version for the adapter. This meant that the connection could
    never be successfully configured on subsequent reconnection attempts.

    Now, this is treated as a connection failure consistent with libpq, raising a `ActiveRecord::ConnectionFailed`
    and ensuring the version isn't cached, which allows the version to be retrieved on the next connection attempt.

    *Joshua Young*, *Rian McGuire*

*   Fix error handling during connection configuration.

    Active Record wasn't properly handling errors during the connection configuration phase.
    This could lead to a partially configured connection being used, resulting in various exceptions,
    the most common being with the PostgreSQLAdapter raising `undefined method `key?' for nil`
    or `TypeError: wrong argument type nil (expected PG::TypeMap)`.

    *Jean Boussier*

*   Fix a case where a non-retryable query could be marked retryable.

    *Hartley McGuire*

*   Handle circular references when autosaving associations.

    *zzak*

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

*   Fix support for PostgreSQL enum types with commas in their name.

    *Arthur Hess*

*   Fix inserts on MySQL with no RETURNING support for a table with multiple auto populated columns.

    *Nikita Vasilevsky*

*   Fix joining on a scoped association with string joins and bind parameters.

    ```ruby
    class Instructor < ActiveRecord::Base
      has_many :instructor_roles, -> { active }
    end

    class InstructorRole < ActiveRecord::Base
      scope :active, -> {
        joins("JOIN students ON instructor_roles.student_id = students.id")
        .where(students { status: 1 })
      }
    end

    Instructor.joins(:instructor_roles).first
    ```

    The above example would result in `ActiveRecord::StatementInvalid` because the
    `active` scope bind parameters would be lost.

    *Jean Boussier*

*   Fix a potential race condition with system tests and transactional fixtures.

    *Sjoerd Lagarde*

*   Fix autosave associations to no longer validated unmodified associated records.

    Active Record was incorrectly performing validation on associated record that
    weren't created nor modified as part of the transaction:

    ```ruby
    Post.create!(author: User.find(1)) # Fail if user is invalid
    ```

    *Jean Boussier*

*   Remember when a database connection has recently been verified (for
    two seconds, by default), to avoid repeated reverifications during a
    single request.

    This should recreate a similar rate of verification as in Rails 7.1,
    where connections are leased for the duration of a request, and thus
    only verified once.

    *Matthew Draper*


## Rails 8.0.1 (December 13, 2024) ##

*   Fix removing foreign keys with :restrict action for MySQL.

    *fatkodima*

*   Fix a race condition in `ActiveRecord::Base#method_missing` when lazily defining attributes.

    If multiple thread were concurrently triggering attribute definition on the same model,
    it could result in a `NoMethodError` being raised.

    *Jean Boussier*

*   Fix MySQL default functions getting dropped when changing a column's nullability.

    *Bastian Bartmann*

*   Fix `add_unique_constraint`/`add_check_constraint`/`add_foreign_key` to be revertible when given invalid options.

    *fatkodima*

*   Fix asynchronous destroying of polymorphic `belongs_to` associations.

    *fatkodima*

*   Fix `insert_all` to not update existing records.

    *fatkodima*

*   `NOT VALID` constraints should not dump in `create_table`.

    *Ryuta Kamizono*

*   Fix finding by nil composite primary key association.

    *fatkodima*

*   Properly reset composite primary key configuration when setting a primary key.

    *fatkodima*

*   Fix Mysql2Adapter support for prepared statements

    Using prepared statements with MySQL could result in a `NoMethodError` exception.

    *Jean Boussier*, *Leo Arnold*, *zzak*

*   Fix parsing of SQLite foreign key names when they contain non-ASCII characters

    *Zacharias Knudsen*

*   Fix parsing of MySQL 8.0.16+ CHECK constraints when they contain new lines.

    *Steve Hill*

*   Ensure normalized attribute queries use `IS NULL` consistently for `nil` and normalized `nil` values.

    *Joshua Young*

*   Fix `sum` when performing a grouped calculation.

    `User.group(:friendly).sum` no longer worked. This is fixed.

    *Edouard Chin*

*   Restore back the ability to pass only database name to `DATABASE_URL`.

    *fatkodima*


## Rails 8.0.0.1 (December 10, 2024) ##

*   No changes.


## Rails 8.0.0 (November 07, 2024) ##

*   Fix support for `query_cache: false` in `database.yml`.

    `query_cache: false` would no longer entirely disable the Active Record query cache.

    *zzak*


## Rails 8.0.0.rc2 (October 30, 2024) ##

*   NULLS NOT DISTINCT works with UNIQUE CONSTRAINT as well as UNIQUE INDEX.

    *Ryuta Kamizono*

*   The `db:prepare` task no longer loads seeds when a non-primary database is created.

    Previously, the `db:prepare` task would load seeds whenever a new database
    is created, leading to potential loss of data if a database is added to an
    existing environment.

    Introduces a new database config property `seeds` to control whether seeds
    are loaded during `db:prepare` which defaults to `true` for primary database
    configs and `false` otherwise.

    Fixes #53348.

    *Mike Dalessio*

*   `PG::UnableToSend: no connection to the server` is now retryable as a connection-related exception

    *Kazuma Watanabe*

*   Fix strict loading propagation even if statement cache is not used.

    *Ryuta Kamizono*

*   Allow `rename_enum` accepts two from/to name arguments as `rename_table` does so.

    *Ryuta Kamizono*


## Rails 8.0.0.rc1 (October 19, 2024) ##

*   Remove deprecated support to setting `ENV["SCHEMA_CACHE"]`.

    *Rafael Mendonça França*

*   Remove deprecated support to passing a database name to `cache_dump_filename`.

    *Rafael Mendonça França*

*   Remove deprecated `ActiveRecord::ConnectionAdapters::ConnectionPool#connection`.

    *Rafael Mendonça França*

*   Remove deprecated `config.active_record.sqlite3_deprecated_warning`.

    *Rafael Mendonça França*

*   Remove deprecated `config.active_record.warn_on_records_fetched_greater_than`.

    *Rafael Mendonça França*

*   Remove deprecated support for defining `enum` with keyword arguments.

    *Rafael Mendonça França*

*   Remove deprecated support to finding database adapters that aren't registered to Active Record.

    *Rafael Mendonça França*

*   Remove deprecated `config.active_record.allow_deprecated_singular_associations_name`.

    *Rafael Mendonça França*

*   Remove deprecated `config.active_record.commit_transaction_on_non_local_return`.

    *Rafael Mendonça França*

*   Fix incorrect SQL query when passing an empty hash to `ActiveRecord::Base.insert`.

    *David Stosik*

*   Allow to save records with polymorphic join tables that have `inverse_of`
    specified.

    *Markus Doits*

*   Fix association scopes applying on the incorrect join when using a polymorphic `has_many through:`.

    *Joshua Young*

*   Allow `ActiveRecord::Base#pluck` to accept hash arguments with symbol and string values.

    ```ruby
    Post.joins(:comments).pluck(:id, comments: :id)
    Post.joins(:comments).pluck("id", "comments" => "id")
    ```

    *Joshua Young*

*   Make Float distinguish between `float4` and `float8` in PostgreSQL.

    Fixes #52742

    *Ryota Kitazawa*, *Takayuki Nagatomi*


## Rails 8.0.0.beta1 (September 26, 2024) ##

*   Allow `drop_table` to accept an array of table names.

    This will let you to drop multiple tables in a single call.

    ```ruby
    ActiveRecord::Base.lease_connection.drop_table(:users, :posts)
    ```

    *Gabriel Sobrinho*

*   Add support for PostgreSQL `IF NOT EXISTS` via the `:if_not_exists` option
    on the `add_enum_value` method.

    *Ariel Rzezak*

*   When running `db:migrate` on a fresh database, load the databases schemas before running migrations.

    *Andrew Novoselac*, *Marek Kasztelnik*

*   Fix an issue where `.left_outer_joins` used with multiple associations that have
    the same child association but different parents does not join all parents.

    Previously, using `.left_outer_joins` with the same child association would only join one of the parents.

    Now it will correctly join both parents.

    Fixes #41498.

    *Garrett Blehm*

*   Deprecate `unsigned_float` and `unsigned_decimal` short-hand column methods.

    As of MySQL 8.0.17, the UNSIGNED attribute is deprecated for columns of type FLOAT, DOUBLE,
    and DECIMAL. Consider using a simple CHECK constraint instead for such columns.

    https://dev.mysql.com/doc/refman/8.0/en/numeric-type-syntax.html

    *Ryuta Kamizono*

*   Drop MySQL 5.5 support.

    MySQL 5.5 is the only version that does not support datetime with precision,
    which we have supported in the core. Now we support MySQL 5.6.4 or later, which
    is the first version to support datetime with precision.

    *Ryuta Kamizono*

*   Make Active Record asynchronous queries compatible with transactional fixtures.

    Previously transactional fixtures would disable asynchronous queries, because transactional
    fixtures impose all queries use the same connection.

    Now asynchronous queries will use the connection pinned by transactional fixtures, and behave
    much closer to production.

    *Jean Boussier*

*   Deserialize binary data before decrypting

    This ensures that we call `PG::Connection.unescape_bytea` on PostgreSQL before decryption.

    *Donal McBreen*

*   Ensure `ActiveRecord::Encryption.config` is always ready before access.

    Previously, `ActiveRecord::Encryption` configuration was deferred until `ActiveRecord::Base`
    was loaded. Therefore, accessing `ActiveRecord::Encryption.config` properties before
    `ActiveRecord::Base` was loaded would give incorrect results.

    `ActiveRecord::Encryption` now has its own loading hook so that its configuration is set as
    soon as needed.

    When `ActiveRecord::Base` is loaded, even lazily, it in turn triggers the loading of
    `ActiveRecord::Encryption`, thus preserving the original behavior of having its config ready
    before any use of `ActiveRecord::Base`.

    *Maxime Réty*

*   Add `TimeZoneConverter#==` method, so objects will be properly compared by
    their type, scale, limit & precision.

    Address #52699.

    *Ruy Rocha*

*   Add support for SQLite3 full-text-search and other virtual tables.

    Previously, adding sqlite3 virtual tables messed up `schema.rb`.

    Now, virtual tables can safely be added using `create_virtual_table`.

    *Zacharias Knudsen*

*   Support use of alternative database interfaces via the `database_cli` ActiveRecord configuration option.

    ```ruby
    Rails.application.configure do
      config.active_record.database_cli = { postgresql: "pgcli" }
    end
    ```

    *T S Vallender*

*   Add support for dumping table inheritance and native partitioning table definitions for PostgeSQL adapter

    *Justin Talbott*

*   Add support for `ActiveRecord::Point` type casts using `Hash` values

    This allows `ActiveRecord::Point` to be cast or serialized from a hash
    with `:x` and `:y` keys of numeric values, mirroring the functionality of
    existing casts for string and array values. Both string and symbol keys are
    supported.

    ```ruby
    class PostgresqlPoint < ActiveRecord::Base
      attribute :x, :point
      attribute :y, :point
      attribute :z, :point
    end

    val = PostgresqlPoint.new({
      x: '(12.34, -43.21)',
      y: [12.34, '-43.21'],
      z: {x: '12.34', y: -43.21}
    })
    ActiveRecord::Point.new(12.32, -43.21) == val.x == val.y == val.z
    ```

    *Stephen Drew*

*   Replace `SQLite3::Database#busy_timeout` with `#busy_handler_timeout=`.

    Provides a non-GVL-blocking, fair retry interval busy handler implementation.

    *Stephen Margheim*

*   SQLite3Adapter: Translate `SQLite3::BusyException` into `ActiveRecord::StatementTimeout`.

    *Matthew Nguyen*

*   Include schema name in `enable_extension` statements in `db/schema.rb`.

    The schema dumper will now include the schema name in generated
    `enable_extension` statements if they differ from the current schema.

    For example, if you have a migration:

    ```ruby
    enable_extension "heroku_ext.pgcrypto"
    enable_extension "pg_stat_statements"
    ```

    then the generated schema dump will also contain:

    ```ruby
    enable_extension "heroku_ext.pgcrypto"
    enable_extension "pg_stat_statements"
    ```

    *Tony Novak*

*   Fix `ActiveRecord::Encryption::EncryptedAttributeType#type` to return
    actual cast type.

    *Vasiliy Ermolovich*

*   SQLite3Adapter: Bulk insert fixtures.

    Previously one insert command was executed for each fixture, now they are
    aggregated in a single bulk insert command.

    *Lázaro Nixon*

*   PostgreSQLAdapter: Allow `disable_extension` to be called with schema-qualified name.

    For parity with `enable_extension`, the `disable_extension` method can be called with a schema-qualified
    name (e.g. `disable_extension "myschema.pgcrypto"`). Note that PostgreSQL's `DROP EXTENSION` does not
    actually take a schema name (unlike `CREATE EXTENSION`), so the resulting SQL statement will only name
    the extension, e.g. `DROP EXTENSION IF EXISTS "pgcrypto"`.

    *Tony Novak*

*   Make `create_schema` / `drop_schema` reversible in migrations.

    Previously, `create_schema` and `drop_schema` were irreversible migration operations.

    *Tony Novak*

*   Support batching using custom columns.

    ```ruby
    Product.in_batches(cursor: [:shop_id, :id]) do |relation|
      # do something with relation
    end
    ```

    *fatkodima*

*   Use SQLite `IMMEDIATE` transactions when possible.

    Transactions run against the SQLite3 adapter default to IMMEDIATE mode to improve concurrency support and avoid busy exceptions.

    *Stephen Margheim*

*   Raise specific exception when a connection is not defined.

    The new `ConnectionNotDefined` exception provides connection name, shard and role accessors indicating the details of the connection that was requested.

    *Hana Harencarova*, *Matthew Draper*

*   Delete the deprecated constant `ActiveRecord::ImmutableRelation`.

    *Xavier Noria*

*   Fix duplicate callback execution when child autosaves parent with `has_one` and `belongs_to`.

    Before, persisting a new child record with a new associated parent record would run `before_validation`,
    `after_validation`, `before_save` and `after_save` callbacks twice.

    Now, these callbacks are only executed once as expected.

    *Joshua Young*

*   `ActiveRecord::Encryption::Encryptor` now supports a `:compressor` option to customize the compression algorithm used.

    ```ruby
    module ZstdCompressor
      def self.deflate(data)
        Zstd.compress(data)
      end

      def self.inflate(data)
        Zstd.decompress(data)
      end
    end

    class User
      encrypts :name, compressor: ZstdCompressor
    end
    ```

    You disable compression by passing `compress: false`.

    ```ruby
    class User
      encrypts :name, compress: false
    end
    ```

    *heka1024*

*   Add condensed `#inspect` for `ConnectionPool`, `AbstractAdapter`, and
    `DatabaseConfig`.

    *Hartley McGuire*

*   Add `.shard_keys`, `.sharded?`, & `.connected_to_all_shards` methods.

    ```ruby
    class ShardedBase < ActiveRecord::Base
        self.abstract_class = true

        connects_to shards: {
          shard_one: { writing: :shard_one },
          shard_two: { writing: :shard_two }
        }
    end

    class ShardedModel < ShardedBase
    end

    ShardedModel.shard_keys => [:shard_one, :shard_two]
    ShardedModel.sharded? => true
    ShardedBase.connected_to_all_shards { ShardedModel.current_shard } => [:shard_one, :shard_two]
    ```

    *Nony Dutton*

*   Add a `filter` option to `in_order_of` to prioritize certain values in the sorting without filtering the results
    by these values.

    *Igor Depolli*

*   Fix an issue where the IDs reader method did not return expected results
    for preloaded associations in models using composite primary keys.

    *Jay Ang*

*   Allow to configure `strict_loading_mode` globally or within a model.

    Defaults to `:all`, can be changed to `:n_plus_one_only`.

    *Garen Torikian*

*   Add `ActiveRecord::Relation#readonly?`.

    Reflects if the relation has been marked as readonly.

    *Theodor Tonum*

*   Improve `ActiveRecord::Store` to raise a descriptive exception if the column is not either
    structured (e.g., PostgreSQL +hstore+/+json+, or MySQL +json+) or declared serializable via
    `ActiveRecord.store`.

    Previously, a `NoMethodError` would be raised when the accessor was read or written:

        NoMethodError: undefined method `accessor' for an instance of ActiveRecord::Type::Text

    Now, a descriptive `ConfigurationError` is raised:

        ActiveRecord::ConfigurationError: the column 'metadata' has not been configured as a store.
          Please make sure the column is declared serializable via 'ActiveRecord.store' or, if your
          database supports it, use a structured column type like hstore or json.

    *Mike Dalessio*

*   Fix inference of association model on nested models with the same demodularized name.

    E.g. with the following setup:

    ```ruby
    class Nested::Post < ApplicationRecord
      has_one :post, through: :other
    end
    ```

    Before, `#post` would infer the model as `Nested::Post`, but now it correctly infers `Post`.

    *Joshua Young*

*   Add public method for checking if a table is ignored by the schema cache.

    Previously, an application would need to reimplement `ignored_table?` from the schema cache class to check if a table was set to be ignored. This adds a public method to support this and updates the schema cache to use that directly.

    ```ruby
    ActiveRecord.schema_cache_ignored_tables = ["developers"]
    ActiveRecord.schema_cache_ignored_table?("developers")
    => true
    ```

    *Eileen M. Uchitelle*

Please check [7-2-stable](https://github.com/rails/rails/blob/7-2-stable/activerecord/CHANGELOG.md) for previous changes.
