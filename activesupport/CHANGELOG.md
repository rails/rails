*   Parallel test runs with processes end up to 0.2 seconds sooner.

    A worker without tests left now runs its `parallelize_teardown` hooks at
    once, while other workers may still be running tests.

    *Rafael Mendonça França*

*   Freeze the inflection rules once the application has booted.

    Adding or clearing rules after that raises a `FrozenError`. This includes
    code that first runs or runs again after boot, such as a model autoloaded in
    development or a `to_prepare` block on a reload. Define the rules in an
    initializer instead:

    ```ruby
    # config/initializers/inflections.rb
    ActiveSupport::Inflector.inflections(:en) do |inflect|
      inflect.irregular "cactus", "cacti"
    end
    ```

    A locale that is first used after boot isn't frozen.

    *Edouard Chin*

*   Fix `Enumerable#pick` to read all keys from the first element.

    Previously it iterated the enumerable more than once, so on streaming
    enumerables like `CSV` it returned values from different elements.

    ```ruby
    rows = CSV.new("id,name\n1,Ada\n2,Bob\n3,Eve\n", headers: true)
    rows.pick("id", "name") # => ["1", "Ada"] (was ["2", "Eve"])
    ```

    It also returns `nil` when the first element is `nil` or `false`, even if
    other elements follow, instead of raising `NoMethodError`.

    *Daniele Pestilli*

*   Remove deprecated `ActiveSupport::Concurrency::LoadInterlockAwareMonitor`.

    *Rafael Mendonça França*

*   Remove deprecated `ActiveSupport::Dependencies::Interlock#loading`.

    *Rafael Mendonça França*

*   Remove deprecated `ActiveSupport::Dependencies.load_interlock`.

    *Rafael Mendonça França*

*   Add `ActiveSupport::Cache::Store#increment_multi` and `#decrement_multi`.

    They take a hash of names to amounts and return a hash of names to the
    updated values, with `nil` for counters that couldn't be changed.

    ```ruby
    cache.increment_multi("views" => 1, "clicks" => 3) # => { "views" => 1, "clicks" => 3 }
    ```

    *Jean Boussier*

*   Fix `TimeWithZone#strftime` dropping repeated `%Z` directives.

    For example, `strftime("%Z%Z")` on an Eastern Standard Time value now
    returns `"ESTEST"` instead of `"EST"`.

    *Sampo Kuokkanen*

*   Avoid deserializing cached values during `MemoryStore#cleanup` and decompressing compressed entries during size accounting.

    *Daniele Pestilli*

*   Fix `ActiveSupport::Duration#divmod` and `#modulo` to be consistent with `#%`.

    Previously both were delegated to the underlying number, so `divmod` returned
    a remainder with incorrect parts and `modulo` with a Numeric argument returned
    a plain number instead of a `Duration`.

    ```ruby
    1.day.divmod(7.hours) # => [3, 3 hours] (was [3, -21 hours and 86400 seconds])
    10.seconds.modulo(3)  # => 1 second     (was 1)
    ```

    *Orlando Contreras*

*   Add `ActiveSupport::Deadline` and `ActiveSupport.deadline`.

    When the executor is given a timeout, `ActiveSupport.deadline` returns the
    deadline of the current unit of work, which clients can use to shorten
    their own timeouts:

    ```ruby
    http.read_timeout = ActiveSupport.deadline.clamp(5)
    ```

    `RedisCacheStore` and `MemCacheStore` respect it, and raise
    `ActiveSupport::Deadline::Exceeded` once it is past. Every error raised
    because a deadline was exceeded includes `ActiveSupport::Deadline::Error`.

    *Jean Boussier*

*   Event subscribers can define `needs_source_location?` to skip capturing the
    caller's source location.

    `ActiveSupport::EventReporter#notify` walks the call stack for
    `event[:source_location]` on every event. When no subscriber receiving an
    event needs it, the key is now left out. `EventReporter::LogSubscriber`
    subclasses opt out with `self.needs_source_location = false`, which the
    framework log subscribers do, saving 5 allocations per event.

    *Sampo Kuokkanen*

*   Avoid evicting live `MemoryStore` entries when removing expired entries brings
    the cache down to its prune target.

    *Andy Wang*

*   `ActiveSupport::Cache::FileStore#write(name, val, unless_exist: true)` now correctly writes expired keys.

    *Andy Wang*

*   Keep the caller's interrupt mask during a `MemCacheStore` call.

    A cache call made inside `Thread.handle_interrupt(Object => :never)`
    could be interrupted before it returned, because the store's connection
    pool ran the call with interrupts enabled. Now the pool defers
    interrupts only while it checks a connection out and back in.

    *Rafael Mendonça França*

*   Remove deprecated `ActiveSupport::Configurable`.

    *Rafael Mendonça França*

*   Remove deprecated `config.active_support.to_time_preserves_timezone`.

    *Rafael Mendonça França*

*   Fix `ActiveSupport::CurrentAttributes` subclasses missing attribute defaults added to their parent class later.

    *Carlos Daniel Pohlod*

*   Fix parallel tests hanging forever when a worker stops early.

    A worker that left its loop with an exception other than `Interrupt`
    (a `parallelize_setup` hook raising `LoadError` or calling `exit`, a
    test calling `exit` or receiving `SIGTERM`, or a reporter that raises)
    unregistered itself as if it had finished, so the server waited forever
    for the tests left in its queue. The worker now reports why it stopped,
    which fails the run, and the server handles it as a worker that died.

    *Rafael Mendonça França*

*   Add `ActiveSupport::Duration#in_quarters`

    ```ruby
    3.months.in_quarters # => 1.0
    1.year.in_quarters # => 4.0
    ```

    *Sean Doyle*

*   Fix parallel tests hanging forever when a worker dies right after it is forked.

    The server only knew a worker once the worker had registered itself, so
    when one was killed before that, the server waited forever for the tests
    in its queue. A worker that registered late could also run a test after
    the server had given up on it, and the test had no result if the worker
    died in it. The parent now registers each worker when it forks it, so a
    worker that dies early fails the run instead of hanging it, and the test
    of a late worker is reported as not reported. As when a worker dies with
    tests left in its queue, those tests get no result without work stealing.

    *Rafael Mendonça França*

*   Fix parallel tests passing when a worker exits with a non-zero status.

    A worker whose `parallelize_teardown` raised an exception that is not a
    `StandardError` (a failed assertion, `NotImplementedError`), called
    `exit!`, or was killed after recording its last result, exited without
    reporting a failure, and the run passed. The parent now keeps each
    worker's exit status when it reaps it, and records a non-zero one as a
    failed `parallelize_teardown` result, so the run fails.

    *Rafael Mendonça França*

*   Fix parallel tests hanging forever when a worker dies with tests left in its queue.

    When a worker process was killed (a segfault or the OOM killer) while tests
    were still assigned to it, the server waited forever for its queue to
    drain. It now reaps dead workers while it waits, and reports the test the
    worker was running as not reported.

    *Rafael Mendonça França*

*   Fix a worker whose `parallelize_teardown` raises not failing the test run.

    When a cleanup hook raised in a worker, the worker died before calling
    `stop_worker`, so the server reaped it silently and Minitest reported
    success. The worker now reports the error to the server (and always calls
    `stop_worker`), and the server records it as a failed result during
    shutdown, so the run fails and the summary counts the error.

    *Azmi Muwahid*

*   Add `assert_true` and `assert_false` to `ActiveSupport::Testing::Assertions`.

    These assertions require the exact boolean values `true` and `false`,
    respectively, rather than checking truthiness or falsiness.

    *Xavier Noria*

*   Add group and step filtering to `ActiveSupport::ContinuousIntegration`.

    Use `bin/ci --group Checks` (`-g`) to run a named group or
    `bin/ci --step "Style: Ruby"` (`-s`) to run a named step. Names match
    exactly and case-insensitively. Either option can be repeated, and
    `--group` scopes `--step` when both are given. Use `bin/ci --help` (`-h`)
    to see all options.

    *Thibaud Guillaume-Gentil*

*   `Symbol#to_s` now returns `Symbol#name`, the symbol's interned frozen String,
    on Rubies before 4.1, which made that change in Ruby itself
    ([Feature #22137](https://bugs.ruby-lang.org/issues/22137)). Mutating the
    returned String raises `FrozenError`; Ruby 3.4 and 4.0 already warned about it.

    *Akira Matsuda*

*   Fix `Time#change` in the hour repeated when clocks are set back, for times
    with a zone object.

    With a `TZInfo::Timezone` zone and TZInfo's default ambiguity settings, or
    with an `ActiveSupport::TimeZone` when both occurrences have the same DST
    flag, it raised `TZInfo::AmbiguousTime`, also from Active Model's datetime
    cast when precision truncation is needed. Where the zone picks the other
    occurrence of the hour, as `ActiveSupport::TimeZone` does for Europe/Dublin,
    whose winter time counts as DST, it moved the time by an hour. It now keeps
    the time's UTC offset when the new local time can have it. When neither
    occurrence has the original offset, the zone picks as before.

    *Thomas Klemm*

*   Honor `Time::DATE_FORMATS` and `Date::DATE_FORMATS` overrides of built-in formats.

    `to_fs(:short)` kept the frozen built-in format whenever that key existed,
    so assigning `DATE_FORMATS[:short]` had no effect. An override now applies.
    `ActiveSupport::TimeFormats.register` and `ActiveSupport::DateFormats.register`
    still replace a built-in format.

    *Aditya*

*   Return a plain `String` when `String#truncate_bytes` cuts an `html_safe` string.

    Truncating a `SafeBuffer` escaped its markup and could return more bytes than
    requested. The cut result is now a plain, unescaped `String`, like `String#truncate`.

    ```ruby
    "<b>hello world</b>".html_safe.truncate_bytes(10)
    # Before: "&lt;b&gt;…" (12 bytes, html_safe)
    # After: "<b>hell…"
    ```

    *Carlos Daniel Pohlod*

*   Raise `ActiveSupport::EncryptedFile::InvalidKeyLengthError` when reading
    with a key of the wrong length, not only when writing.

    A key that lost its last character could still decrypt the file if that
    character was a `0`, so `EncryptedFile#read` and `EncryptedConfiguration`
    accepted it while `#write` raised. Reading now raises
    `InvalidKeyLengthError` for all keys of the wrong length, including keys
    that are two or more characters short, which used to raise OpenSSL's
    `ArgumentError`. With comma-separated keys, each key is checked.

    *Dennis Paagman*

*   Don't show the encryption key in `ActiveSupport::EncryptedFile#inspect`.

    Previously the key, read from the key file or environment variable, was
    included in the default `inspect` output, so it could end up in logs or
    error pages.

    *Dennis Paagman*

*   Shift a local time in a DST spring-forward gap forward by the gap's length
    instead of one hour.

    `TimeZone#local`, `TimeZone#parse`, and `TimeWithZone#change` assumed every
    gap was one hour long, which overshot in zones with a shorter gap and
    collapsed distinct local times onto the same instant in zones with a longer
    one.

    ```ruby
    ActiveSupport::TimeZone["Australia/Lord_Howe"].local(2025, 10, 5, 2, 15)
    # Before: 2025-10-05 03:15:00 +1100
    # After:  2025-10-05 02:45:00 +1100
    ```

    *Kenta Ishizaki*

*   Fix `FrozenError` when using a frozen `ActiveSupport::MessageVerifier` or
    `ActiveSupport::MessageEncryptor` that had not verified or decrypted a
    message yet, as after `Ractor.make_shareable`, and when freezing an already
    frozen `ActiveSupport::CachingKeyGenerator`.

    A `MessageVerifier` with an unknown digest now raises when it is frozen,
    instead of when it first signs or verifies a message.

    *Clément Joubert*

*   `ActiveSupport::MessagePack` no longer deserializes an unsafe
    `ActiveSupport::SafeBuffer` as `html_safe`.

    A `SafeBuffer` that was no longer `html_safe?`, for example after an
    in-place `gsub!`, was deserialized as an `html_safe` `SafeBuffer`. It is now
    serialized with an unsafe marker and deserialized as a `String`. Earlier
    versions of Rails cannot read an unsafe buffer serialized this way.

    [GHSA-2w9f-fxwj-w2qf]

    *Jean Boussier*

*   `ActiveSupport::Inflector#safe_constantize` matches the constant name in a
    `LoadError` message as a literal string instead of building a `Regexp`
    from it.

    The name's segments were interpolated unescaped into the pattern, so input
    that reaches `safe_constantize`, such as the channel identifier in an Action
    Cable subscribe command, chose the source passed to the regexp compiler.

    [GHSA-8474-xrp6-wh69]

    *Jeremy Daer*

*   Write `ActiveSupport::Duration#iso8601` values as plain decimal numbers.

    Very small or very large float parts were written in scientific notation and
    rational parts as fractions, which are not valid ISO 8601 and can't be read
    back with `ActiveSupport::Duration.parse`.

    ```ruby
    0.00005.seconds.iso8601     # => "PT0.00005S" (was "PT5.0e-05S")
    Rational(3, 2).days.iso8601 # => "P1.5D" (was "P3/2D")
    ```

    *Wleeaf*

*   Add `Northwest Territories` to `ActiveSupport::TimeZone::MAPPING`.

    The Northwest Territories no longer shares winter clocks with US Mountain
    time. The existing `Mountain Time (US & Canada)` entry remains mapped to
    `America/Denver` for compatibility. Prefer `Northwest Territories` (or the
    IANA identifier `America/Inuvik`) for users in that region.

    *Andrew Quinn*

*   `Symbol#to_param` now returns `Symbol#name`, the symbol's interned frozen
    String, instead of allocating a new one on every call before Ruby 4.1.

    *Akira Matsuda*

*   Fix `CurrentAttributes` defaults for attribute names given as strings.

    ```ruby
    class Current < ActiveSupport::CurrentAttributes
      attribute "currency", default: "USD"
    end

    Current.currency # => "USD" (was nil)
    ```

    *Ryuta Kamizono*

*   `ActiveSupport::Deprecation::DeprecatedObjectProxy` and
    `DeprecatedInstanceVariableProxy` now inherit from `BasicObject`, so methods
    added to `Object` after Active Support loads (such as `to_json`, `to_param`,
    `blank?` or `in?`) are forwarded to the deprecated object with a warning
    instead of running against the proxy itself.

    *Akira Matsuda*

*   Default `config.active_support.message_serializer` to `:json` for new apps.

    With `config.load_defaults 8.2`, messages from `MessageVerifier` and
    `MessageEncryptor` (signed IDs, signed GlobalIDs, Active Storage keys, etc.)
    no longer fall back to deserializing `Marshal` payloads.

    *Ben Sheldon*

*   `ActiveSupport::ParameterFilter#filter_param` now passes `{ key => value }` to
    `Proc` filters as their third argument, the same hash `filter` would pass for that
    single pair, instead of `nil`.

    *Kengo Johira, Akira Matsuda*

*   Skip building `ActiveSupport::EventReporter` events that no subscriber would consume.

    Subscribers can define `consumes?(name)` to say whether they would act on an
    event with that name. `Rails.event.notify` now returns before resolving the
    payload, capturing the source location and building the event when every
    matching subscriber declines, and `Rails.event.emitting?(name)` exposes the
    same answer so emitters can skip assembling payloads that would go nowhere:

    ```ruby
    if Rails.event.emitting?("user.created")
      Rails.event.notify("user.created", expensive_payload_for(user))
    end
    ```

    The framework log subscribers implement `consumes?` from their logger's level,
    so a production app logging at `:warn` no longer builds the per-request
    `action_controller.request_started` and `request_completed` events.

    *Akira Matsuda*

*   Freeze events emitted by `ActiveSupport::EventReporter`.

    Subscribers can no longer change the event seen by later subscribers.
    Modifying the event in place now raises `FrozenError`, so `dup` it first.

    *Keshav Biswa*

*   Speed up JSON escaping with `String#tr!` on Ruby 4.1+.

    `ActiveSupport::JSON.encode` escaped `<`, `>`, `&`, U+2028 and U+2029 by
    forcing the generated JSON to BINARY and running `gsub!` over it. Ruby 4.1
    accepts a Hash of pairs in `String#tr!`, which does the same substitution in
    a single pass, with no Regexp and no encoding round-trip.

    Escaping is 2x to 10x faster on documents that are large or contain many
    escapable characters, and allocates fewer intermediate strings. Documents
    smaller than roughly 128 bytes with nothing to escape are marginally
    slower, since `tr!` builds a translation table where a pre-compiled Regexp
    just fails to match. Raises `ArgumentError` when the passed
    JSON isn't valid UTF-8.

    *Jean Boussier*, *Federico Carrocera*

*   Add `Manitoba` to `ActiveSupport::TimeZone::MAPPING`.

    Manitoba no longer shares winter clocks with US Central time. The existing
    `Central Time (US & Canada)` entry remains mapped to `America/Chicago` for
    compatibility. Prefer `Manitoba` (or the IANA identifier `America/Winnipeg`)
    for users in that region.

    *Dan Williams*

*   Fix `ActiveSupport::BroadcastLogger#tagged` when broadcasting to more than
    one tagging logger..

    ```ruby
    broadcast = ActiveSupport::BroadcastLogger.new(logger1, logger2)
    broadcast.tagged("BCX").info("Hello") # => both loggers log "[BCX] Hello"
    ```

    *Ben Younes*

*   Preserve the requested key order in `ActiveSupport::Cache::Store#read_multi`
    when a local cache is active.

    `fetch_multi` was fixed for this, but `read_multi` still returned the local
    cache hits first instead of following the order of the requested keys.

    *Carlos Daniel Pohlod*

*   Preserve the requested key order in `ActiveSupport::Cache::Store#fetch_multi`
    when a local cache is active.

    Previously, if some keys were served from the local cache and others from the
    underlying store, `fetch_multi` returned the local cache hits first instead of
    following the order of the requested keys.

    *Mueez Afzal*

*   Return a UTC time from `Time.rfc3339` for strings with the "Z" UTC designator
    or the "-00:00" offset.

    ```ruby
    Time.rfc3339("2026-08-07T10:00:00Z")
    # Before: 2026-08-07 10:00:00 +0000 (utc? => false)
    # After:  2026-08-07 10:00:00 UTC   (utc? => true)

    Time.rfc3339("2026-08-07T10:00:00-00:00")
    # Before: 2026-08-07 10:00:00 +0000 (utc? => false)
    # After:  2026-08-07 10:00:00 UTC   (utc? => true)
    ```

    This matches Ruby's `Time.rfc3339`, which is expected to be included in
    Ruby 4.1. "+00:00" still returns a time with a fixed offset, as it does in
    Ruby.
    The resulting time value is unchanged, but serialized forms such as
    `as_json` now end in "Z" instead of "+00:00". Call `getlocal("+00:00")`
    to keep the previous representation:

    ```ruby
    Time.rfc3339("2026-08-07T10:00:00Z").getlocal("+00:00")
    # => 2026-08-07 10:00:00 +0000 (utc? => false)
    ```

    *Yasuo Honda*

*   Add `Pacific Time (Canada)` and `Alberta` to `ActiveSupport::TimeZone::MAPPING`.

    British Columbia and Alberta no longer share winter clocks with US Pacific
    and Mountain time. The existing `Pacific Time (US & Canada)` and
    `Mountain Time (US & Canada)` entries remain mapped to `America/Los_Angeles`
    and `America/Denver` for compatibility. Prefer `Pacific Time (Canada)` /
    `Alberta` (or the IANA identifiers `America/Vancouver` /
    `America/Edmonton`) for users in those regions.

    *Said Kaldybaev*

*   Fix `Range#sum` with a falsey initial value.

    Summing an integer range with a falsey starting value (such as nil or false)
    treated that value as zero. It now keeps the starting value as given, matching
    array and enumerable sum.

    *Said Kaldybaev*

*   Add `ActiveSupport.raise_on_invalid_time_zone_parse`.

    Raise `ArgumentError` on `ActiveSupport::TimeZone#parse` for any invalid
    string. Historically, strings without recognizable date information
    (e.g. `"foobar"`) returned `nil`, while strings with out-of-range date
    components (e.g. `"9000"`) raised `ArgumentError`. When enabled, both
    cases raise `ArgumentError`, matching the Ruby standard library's `Time.parse`.

    *Said Kaldybaev*

*   Raise `ActiveSupport::ConfigurationFile::FormatError` when parsing malformed YAML.

    *Nikita Vasilevsky*

*   Preserve sub-second precision when subtracting a `DateTime` from a `Time`.

    `Time - DateTime` converted both sides via `to_f`, so microsecond-level
    `DateTime` values lost precision. The difference is now computed from exact
    rational timestamps, matching `Time.at(DateTime)` and
    `ActiveSupport::TimeWithZone - DateTime`.

    *Said Kaldybaev*

*   Deprecate `ActiveSupport::Cache::RedisCacheStore::DEFAULT_REDIS_OPTIONS`.

    The `redis-client` implementation no longer reads this constant. Pass
    timeout options to `RedisCacheStore` or a configured `RedisClient` instead.

    *Nikita Vasilevsky*

*   Add `#this_quarter?` to Date/Time.

    It returns true if the date/time falls within the current quarter.

    ```ruby
    Date.current #=> Tue, 15 Feb 2000
    Date.new(2000, 3, 31).this_quarter?  # => true
    Date.new(2000, 4, 1).this_quarter?   # => false
    ```

    *Kenta Ishizaki*

*   Added `ActiveSupport::ProxyLogger`.

    The proxy logger, is a logger that forwards all received logs to another
    logger, but has its own independent severity level.

    This is useful when you want some library you have no control over to use
    the same logger as the rest of your application, but to have a different severity
    level because it is logging too much:

    ```ruby
    SomeLibrary.logger = ActiveSupport::ProxyLogger.new(Rails.logger, :error)
    ```

    Almost all of the standard Logger interface is supported.

    In addition it can be set to ignore messages matching given patterns.

    Useful to silence noisy logs from gems that your application may not care
    about, without needing to change the log level and losing other useful logs.

    ```ruby
    SomeLibrary.logger = ActiveSupport::ProxyLogger.new(Rails.logger).ignore(/Noisy/)
    ```

    *Jean Boussier*, *Federico Carrocera*

*   Include call options in `Cache#exist?` instrumentation payload,
    consistent with `read`, `write`, and `delete`.

    *Kenta Ishizaki*

*   Declare `assert_not_pattern` as an alias for `refute_pattern`

    *Sean Doyle*

*   `assert_difference`, `assert_no_difference`, `assert_changes`, and
    `assert_no_changes` now raise `ArgumentError` when given an expression that
    is not a callable (like a Proc), String, or Symbol.

    This helps catch issues where you accidentally pass a single static value
    (like `assert_no_changes(a.size)`). The same value would seen before
    and after the block, so no change would ever be found, silently passing
    the assertion even if there *was* an unexpected change.

    To be reevaluated correctly, the expression should wrapped in a lambda like
    `assert_no_changes(-> { a.size })`, or quoted in a String that can be `eval`-ed.

    *Alexander Momchilov*

*   Add `ActiveSupport::Notifications::NullInstrumenter`, a stateless no-op
    instrumenter that executes blocks without publishing any notifications.

    Available via `ActiveSupport::Notifications.null_instrumenter`, this is
    useful for suppressing instrumentation on specific components, such as
    database connections that don't need SQL notification overhead.

    *Rosa Gutierrez*

*   `ActiveSupport::Cache::RedisCacheStore` entirely reimplemented.

    Now depends on the much lighter `redis-client >= 0.28.0` instead of `redis >= 4.0.1`.

    The change shouldn't be noticeable unless the cache is configured with the `:redis` argument.
    In such case it will keep working for now, but will issue a deprecation warning.

    Prefer configuring Redis Cache Store with an `:url` argument instead, but if you need advanced options
    not supported by Redis Cache Store constructor, you can alternatively pass a custom `RedisClient::Config` instance
    via the `:client` argument.

    *Jean Boussier*

*   Fix `NumberHelper` raising `FloatDomainError` for `Infinity` / `NaN` with
    `significant: true`.

    `number_to_rounded(Float::INFINITY, precision: 3, significant: true)` (and
    its callers `number_to_percentage`, `number_to_currency`, etc.) raised
    `FloatDomainError` because `RoundingHelper#digit_count` called
    `Math.log10(Float::INFINITY).floor`. The non-`significant` path already
    formatted these values as `"Inf"` / `"-Inf"` / `"NaN"`; the two paths now
    agree.

    *Kenta Ishizaki*

*   Fix `number_to_delimited` mangling non-finite floats.

    `number_to_delimited(Float::INFINITY)` returned `"In,fin,ity"` because the
    fast-path manual slicing introduced in commit `2d485aecf5` and made the
    default in commit `33fbedb1b1` treated `Float::INFINITY.to_s` (the string
    `"Infinity"`) as a sequence of digits to group every three characters.
    `-Float::INFINITY` was similarly mangled to `"-In,fin,ity"`. `Float::NAN`
    happened to survive only because `"NaN"` is exactly three characters long.

    Now returns the underlying string representation (`"Infinity"`,
    `"-Infinity"`, `"NaN"`) for non-finite floats, matching the pre-`2d485aecf5`
    behavior.

    *Kenta Ishizaki*

*   Duplicate the `context` hash passed to `ActiveSupport::ErrorReport#handle` for each subscriber.
    This prevents mutations done on the `context` by one subscriber from effecting the others.

    *Andrew Novoselac*

*   Fix `ActiveSupport::Concurrency::ShareLock` to honor `isolation_level`.

    Lock ownership was keyed on `Thread.current`. Under
    `config.active_support.isolation_level = :fiber`, all request fibers
    on the same thread were treated as a single owner, and the reloader
    interlock could admit an exclusive `:unload` while another fiber
    still held a share — clearing autoloaded constants mid-request.

    `ShareLock` now keys ownership on
    `ActiveSupport::IsolatedExecutionState.context`, the same scope used
    by `CurrentAttributes` and other per-execution state. Behavior under
    `:thread` isolation is unchanged.

    *Joel Junström*

*   Introduce `ActiveSupport::TimeFormats` and `ActiveSupport::DateFormats`
    for registering custom date formats.

    This allows adding custom date formats to `to_fs` without modifying the
    global `Time::DATE_FORMATS` or `Date::DATE_FORMATS` hashes. Custom formats
    are added via `ActiveSupport::TimeFormats.register` or
    `ActiveSupport::DateFormats.register`, and will only be available to
    `Time#to_fs`, and `Date#to_fs` respectively.

    At the same time, the existing `Time::DATE_FORMATS` and `Date::DATE_FORMATS`
    constants are still supported for backward compatibility, but they are now
    deprecated and will be removed in the next version of Rails. This encourages
    users to migrate to the new approach for better encapsulation and to avoid
    potential conflicts with other libraries that may also modify the global
    date formats.

    ```ruby
    ActiveSupport::TimeFormats.register(:month_and_year, '%B %Y')
    ActiveSupport::DateFormats.register(
      :short_ordinal,
      ->(date) { date.strftime("%B #{date.day.ordinalize}") }
    )

    Time.now.to_fs(:month_and_year) # => "February 2024"
    Date.today.to_fs(:short_ordinal)  # => "February 21st"
    ```

    *Ufuk Kayserilioglu*

*   Add `start_day` argument to `this_week?` for consistency with `all_week`

    `this_week?` now accepts an optional `start_day` argument, matching the
    existing interface of `all_week`, `beginning_of_week`, and `end_of_week`.

        date.this_week?              # Uses Date.beginning_of_week (default)
        date.this_week?(:sunday)     # Checks against Sun-Sat week

    *Kenta Ishizaki*

*   Add `delete: true` option to `Rails.cache.read` for atomic read-and-delete (only supported by Redis cache store).

    Uses the Redis [GETDEL](https://redis.io/docs/latest/commands/getdel/) command to atomically return a cached value and remove
    it in a single operation. Useful for single-use values like OTP codes or
    one-time tokens.

    ```ruby
    Rails.cache.write("otp", "123456")
    Rails.cache.read("otp", delete: true)  # => "123456"
    Rails.cache.read("otp")                # => nil
    ```

    *Glauco Custodio*

*   Introduce `ActiveSupport::TestCase.around`

    Add a callback, which runs between `TestCase#setup` and `TestCase#teardown`.
    Yields the test class instance and the test case to the block:

    ```ruby
    class ClientTest < ActiveSupport::TestCase
      around do |test_case, block|
        Client.with(stubbed: true, &block)
      end
    end
    ```

    *Sean Doyle*

*   Add `prepend: true` option to `ActiveSupport::Notifications.subscribe`.

      When `prepend: true` is passed, the subscriber is added to the front of
      the subscriber list for the given event, ensuring it runs before any
      previously registered subscribers. This allows mutating the event payload
      before other subscribers process it.

      ```ruby
      ActiveSupport::Notifications.subscribe("sql.active_record", prepend: true) do |event|
        event.payload[:name] = "[IDC] #{event.payload[:name]}"
      end
      ```

      *Jean Boussier*, *Federico Carrocera*

*   Deprecate `require_dependency`.

    `require_dependency` is deprecated without replacement and will be removed in Rails 8.3.

    - Recommendations for applications:

        - If the call is an old one written in the days of the classic
          autoloader to ensure a certain constant is loaded for constant lookup
          to work as expected, you can simply remove it.

        - In order to preload classes when the application boots, which may be
          necessary for things like STIs or Kafka consumers, please check the
          autoloading guide for modern approaches.

    - Recommendations for engines that depend on Rails >= 7.0:

      Same recommendations as for applications, since the classic autoloader is
      no longer available starting with Rails 7.0.

    - Recommendations for engines that support Rails < 7.0:

      Guard the call with a version check just in case the parent application is
      using the classic autoloader:

      ```ruby
      require_dependency "some_file" if Rails::VERSION::MAJOR < 7
      ```

    *Xavier Noria*

*   Add `group` method to `ActiveSupport::ContinuousIntegration` for parallel step execution.

    Groups collect steps and run them concurrently using a thread pool, reducing CI times
    by running independent checks in parallel. Sub-groups run sequentially within a single
    parallel slot allowing dependent steps to be grouped together.

    ```ruby
    CI.run do
      step "Setup", "bin/setup --skip-server"

      group "Checks", parallel: 2 do
        step "Style: Ruby", "bin/rubocop"
        step "Security: Brakeman", "bin/brakeman --quiet"
        step "Security: Gem audit", "bin/bundler-audit"

        group "Tests" do
          step "Tests: Rails", "bin/rails test"
          step "Tests: Seeds", "env RAILS_ENV=test bin/rails db:seed:replant"
        end
      end
    end
    ```

    *Donal McBreen*

*   Introduce `this_week?`, `this_month?`, and `this_year?` methods to Date/Time

    Similar to `today?`, `tomorrow?`, and `yesterday?`, these methods are useful to
    query time instances against the current period.

    ```ruby
    unless post.created_at.this_week?
      link_to "See week recap", week_recap_path(date)
    end
    ```

    *Matheus Richard*

*   Removed the deprecated `ActiveSupport::Multibyte::Chars` class.

    As well as `String#mb_chars`

    *Jean Boussier*

*   Changed `ActiveSupport::EventReporter#subscribe` to only provide the event name during filtering.

    Otherwise the event reporter would need to always build the expensive payload even when there is
    no active subscriber, which is very wasteful.

    *Jean Boussier*

*   Fix inflections to better handle overlapping acronyms.

    ```ruby
    ActiveSupport::Inflector.inflections(:en) do |inflect|
      inflect.acronym "USD"
      inflect.acronym "USDC"
    end

    "USDC".underscore # => "usdc"
    ```

    *Said Kaldybaev*

*   Add `ActiveSupport::CombinedConfiguration` to offer interchangeable access to configuration provided by
    either ENV or encrypted credentials. Used by Rails to first look at ENV, then look in encrypted credentials,
    but can be configured separately with any number of API-compatible backends in a first-look order.

    The object is inspect safe and will only show keys, not values.

    *DHH*, *Emmanuel Hayford*

*   Add `ActiveSupport::EnvConfiguration` to provide access to ENV variables in a way that's compatible with
    `ActiveSupport::EncryptedConfiguration` and therefore can be used by `ActiveSupport::CombinedConfiguration`.

    The object is inspect safe and will only show keys, not values.

    Examples:

    ```ruby
    conf = ActiveSupport::EnvConfiguration.new
    conf.require(:db_host) # ENV.fetch("DB_HOST")
    conf.require(:aws, :access_key_id) # ENV.fetch("AWS__ACCESS_KEY_ID")
    conf.option(:cache_host) # ENV["CACHE_HOST"]
    conf.option(:cache_host, default: "cache-host-1") # ENV["CACHE_HOST"] || "cache-host-1"
    conf.option(:cache_host, default: -> { "cache-host-1" }) # ENV["CACHE_HOST"] || "cache-host-1"
    ```

    *DHH*, *Emmanuel Hayford*

*   Make flaky parallel tests easier to diagnose by deterministically assigning
    tests to workers.

    Rails assigns tests to workers in round-robin order so the same `--seed`
    and worker count will result in the same sequence of tests running on each
    worker (whether processes or threads) increasing the odds of reproducing
    test failures caused by test interdependence.

    This can make test runtime slower and spikier when one worker gets most of
    the slow tests. Enable `work_stealing: true` to allow idle workers to steal
    tests from busy workers in deterministic order, smoothing out runtime at the
    cost of less reproducible flaky-test failures.

    *Jeremy Daer*

*   Make `ActiveSupport::EventReporter#debug_mode?` true by default to emit debug events
    outside of Rails application contexts.

    *Gannon McGibbon*

*   Add `SecureRandom.base32` for generating case-insensitive keys that are unambiguous to humans.

    *Stanko Krtalic Rusendic & Miha Rekar*

*   Add a fast failure mode to `ActiveSupport::ContinuousIntegration` that stops the rest of
    the run after a step fails. Invoke by running `bin/ci --fail-fast` or `bin/ci -f`.

    *Dennis Paagman*

*   Implement LocalCache strategy on `ActiveSupport::Cache::MemoryStore`. The memory store
    needs to respond to the same interface as other cache stores (e.g. `ActiveSupport::NullStore`).

    *Mikey Gough*

*   Add a detailed failure summary to `ActiveSupport::ContinuousIntegration`.

    *Mike Dalessio*

*   Introduce `ActiveSupport::EventReporter::LogSubscriber` structured event logging.

    ```ruby
    class MyLogSubscriber < ActiveSupport::EventReporter::LogSubscriber
      self.namespace = "test"

      def something(event)
        info { "Event #{event[:name]} emitted." }
      end
    end
    ```

    *Gannon McGibbon*


Please check [8-1-stable](https://github.com/rails/rails/blob/8-1-stable/activesupport/CHANGELOG.md) for previous changes.
