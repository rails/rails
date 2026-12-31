*   Deprecate streaming more than once from the same broadcasting in a channel
    instance.

    Each extra `stream_from` or `stream_for` call adds another subscriber, so by
    default the client receives every broadcast more than once, and a client that
    keeps repeating an action keeps adding load to the pub/sub system. The extra
    calls still work, but will raise an error in Rails 8.3.

    Call `stop_stream_from` or `stop_stream_for` first to replace the stream, or
    handle its messages in a single callback:

    ```ruby
    def follow(data)
      stop_all_streams
      stream_from "comments_for_#{data["recording_id"]}"
    end
    ```

    Several subscriptions on one connection can still stream from the same
    broadcasting.

    *Rafael Mendonça França*

*   Fix `stop_stream_from` and `stop_all_streams` leaving a stream running when a
    channel streamed from the same broadcasting more than once.

    Only the last stream was stopped. The earlier ones kept sending broadcasts to
    the client, and stayed subscribed after it disconnected.

    *Andy Wang*

*   Speed up unsubscribing from a stream with many subscribers.

    Removing a subscriber scanned every subscriber of the stream while holding
    the lock that broadcasts to every other stream need, so when thousands of
    connections left one stream at once, broadcasts to unrelated streams waited
    for seconds.

    *Daniele Pestilli*

*   Prefix `action_cable_meta_tag`'s mount path with `config.relative_url_root`.

    The tag used `config.action_cable.mount_path` unchanged, so an application
    served from a subdirectory pointed browsers at `/cable` while Action Cable
    was mounted at `/subdir/cable`. An explicit `config.action_cable.url` is
    left unchanged.

    *Daniil Malai*

*   Fix the Action Cable JS client calling `connected`, `rejected`, `received` or
    `disconnected` on a subscription that an earlier callback in the same pass
    unsubscribed.

    When one message notified several subscriptions and a callback unsubscribed a
    sibling, the sibling was still notified, so its `connected` callback could
    `perform` for a subscription the page had already unsubscribed.

    *Rafael Mendonça França*

*   Fix a race when a connection opens that could lose a client's command or run
    it before the commands it sent earlier.

    A command that arrived while the commands buffered before the connection opened
    were being processed could run ahead of them, so an `unsubscribe` followed by a
    `subscribe` for the same identifier left the client confirmed with no
    subscription on the server. A command that arrived just as processing started
    could be left in the buffer and never run.

    *Rafael Mendonça França*

*   Fix subscriptions in the Action Cable JS client getting stuck or lost when
    a channel is unsubscribed and subscribed again quickly.

    A second subscription to an identifier that is already confirmed now connects
    without sending another `subscribe`, and a confirmation that arrives after an
    unsubscribe no longer leaves the next subscription pending forever.

    For servers that may run a connection's commands out of order, set
    `ActionCable.Subscriptions.subscribeCooldownInterval` (in milliseconds) to hold
    back a `subscribe` after an `unsubscribe` of the same identifier.

    *Vladimir Dementyev*

*   Allow replacing the WebSocket server and the executor of Action Cable.

    `config.action_cable.websocket_server` and `config.action_cable.executor`
    take a callable that receives `ActionCable.server` and returns the object to use:

    ```ruby
    config.action_cable.websocket_server = ->(server) { MyWebSocketServer.new(server) }
    config.action_cable.executor = ->(server) { MyExecutor.new(server) }
    ```

    `ActionCable.server.worker_pool` and `ActionCable.server.event_loop` are deprecated
    in favor of `ActionCable.server.websocket_server.worker_pool` and `.event_loop`.

    *Vladimir Dementyev*

*   Allow configuring the Redis adapter's connection pool with the `pool` option.

    By default, the pool holds up to 5 connections, and a broadcast waits up to
    5 seconds for one of them.

    ```yaml
    production:
      adapter: redis
      url: <%= ENV["REDIS_URL"] %>
      pool:
        size: 10
        timeout: 5
    ```

    *Chris Oliver*

*   Stop a channel's streams and periodic timers even when its `unsubscribed`
    callback raises.

    When the connection closes, such an exception no longer keeps its other
    channels from unsubscribing or `disconnect` from being called.

    *Samer Masry*

*   Add `deliver_broadcast` to `ActionCable::Channel::TestCase` to test what a
    channel does when a broadcast arrives on one of its streams.

    The message goes through the handler that `stream_from` or `stream_for`
    built, so their block, callback, and coder run, and so does an override of
    the channel's `stream_handler`. Without a block or callback, the message is
    transmitted to the subscriber:

    ```ruby
    subscribe room: "15"

    deliver_broadcast "chat_15", { text: "Hi!" }

    assert_equal [{ "text" => "Hi!" }], transmissions
    ```

    *Esteve Castells*

*   Decode a broadcast once and encode it once per channel identifier, rather
    than once per subscriber, for streams without a callback or coder.

    *Vladimir Dementyev*

*   Add a pub/sub channel again for its next subscriber when the adapter
    raised while adding it.

    When a subscription adapter's `add_channel` raised, for example because its
    database could not be reached, the subscriber stayed registered and the
    channel was never added again. Later streams from that channel were
    confirmed but received no broadcasts until all of its subscribers in the
    process were gone.

    *Esteve Castells*

*   Keep the PostgreSQL adapter from starting a listener or confirming a
    subscription once it was shut down.

    A stream that subscribed after `ActionCable.server.restart`, as on a code
    reload in development, started a listener and a database connection that
    nothing ended, could raise `Concurrent::RejectedExecutionError` in the main
    thread, and was sent `confirm_subscription` although nothing listened for
    its broadcasts. Such a subscribe is now ignored.

    *Rafael Mendonça França*

*   Keep the Redis adapter from confirming a subscription once it was shut down.

    A stream that subscribed after `ActionCable.server.restart`, as on a code
    reload in development, to a channel that still had a subscriber was sent
    `confirm_subscription` although nothing listened for its broadcasts.

    *Rafael Mendonça França*

*   Fix `ActionCable.server.restart` raising `Concurrent::RejectedExecutionError`
    when the Redis adapter's listener handles a message during the restart.

    The restart, which runs on code reloads in development, now shuts the
    pub/sub adapter down before the executor its listener posts to.

    *Rafael Mendonça França*

*   Keep the Redis adapter from starting a listener once it was shut down.

    A stream that subscribed after `ActionCable.server.restart`, as on a code
    reload in development, started a listener thread and Redis subscriptions
    that nothing ended. Such a subscribe is now ignored.

    *Rafael Mendonça França*

*   Fix races in the Redis adapter's listener that lost subscriptions, raised
    `NoMethodError` on shutdown, or kept a shutdown from returning.

    A channel added or removed while the listener connected could be left
    unsubscribed in Redis, or end the listener. A confirmation added while the
    listener handled an acknowledgement could be lost. A shutdown while the
    listener connected could raise `NoMethodError` in the main thread, which
    `ActionCable.server.restart` hits on code reloads in development, and a
    shutdown whose UNSUBSCRIBE raised, or that Redis never answered, raised
    or never returned.

    *Rafael Mendonça França*

*   Keep the Redis adapter's listener reconnecting after `reconnect_attempts`
    are used up.

    The listener used to give up, leaving every channel it had without
    broadcasts until the process restarted. It now keeps retrying, waiting from
    one second up to 30 seconds between attempts with some jitter, and subscribes
    to its channels again once Redis can be reached. While it retries, it logs
    when its wait grows and then every five minutes, and once when it reconnects.

    *Rafael Mendonça França*

*   Restore existing Redis subscriptions when a new channel restarts a listener
    whose thread died.

    *Jay Liu*

*   Fix Redis adapter confirmations kept across a reconnect being consumed by
    the wrong subscription.

    When the connection dropped, `Listener#reset` kept every pending subscribe
    confirmation while `resubscribe` sent only one SUBSCRIBE per channel, so a
    re-added subscription's confirmation could wait forever and a stale
    confirmation could swallow the acknowledgement of a later subscribe.
    Confirmations for channels without subscribers are now dropped when the
    listener resubscribes, and each remaining channel's pending confirmations
    are merged so the single resubscribe acknowledgement runs them all.

    *Azmi Muwahid*

*   Add and remove stream subscribers in the order they were requested.

    The async, Redis and PostgreSQL adapters added and removed subscribers on
    the server's thread pool, so a removal could run before the addition it
    followed and leave the subscriber registered. A channel that called
    `stream_from` and `reject` in the same `subscribed` call could keep
    receiving the stream's broadcasts after its rejection.

    *saddestmartian*

*   Fix channels that use `stream_from` sometimes sending `confirm_subscription` twice.

    *Sampo Kuokkanen*

*   Filter parameters from the message logged when a command can't be handled.

    When a channel action raised, the error log included the raw WebSocket message,
    so values hidden by `filter_parameters` in the action's debug log were written
    in clear at the error level. The message, its identifier and its data are now
    filtered, and a message that can't be decoded or filtered is replaced by
    `[FILTERED]` and its size. The identifier and command quoted by subscription
    errors, and the identifier in the "Unsubscribing from channel" log, are
    filtered too.

    *Clément Joubert*

*   Close the connection when the event loop can't attach its socket.

    If `NIO::Selector#register` raised, as it does on JRuby for UNIX sockets,
    the stream was never closed and the client hung. The socket is now closed
    and the connection torn down. The socket is also closed when it can't be
    removed from the event loop.

    *Sampo Kuokkanen*

*   Process each connection's commands in the order the client sent them.

    Commands were handed to the worker pool independently, so two commands from
    one connection could run at the same time or out of order. When a client
    unsubscribed from a channel and subscribed to it again, as page navigations
    do, the subscribe could run first and be rejected as a duplicate, leaving the
    client without a subscription until it re-sent the command. A connection's
    work (opening, commands, stream callbacks, periodic timers and closing) now
    runs one at a time, in order, still on the worker pool's threads.

    *Sam Ruby*

*   Move `ActionCable::Server::Configuration` to `ActionCable::Configuration`.

    The old constant remains available as an alias.

    *Samuel Williams*

*   Respect calls to `#reject` in `before_subscribe` callbacks.

    It doesn't call `#subscribed` if a `before_subscribe` callback calls `#reject`.

    *Joshua Young*

*   Extract low-level Action Cable server responsibilities into `ActionCable::Server`
    abstractions.

    This refactoring separates socket handling, concurrency primitives, and
    other transport-specific behavior from application-level connections and
    channels. It makes Action Cable more flexible as a framework and opens the
    door to alternative server implementations. Most application channel and
    connection code keeps working, but connections no longer respond to
    `event_loop`, `worker_pool` and `send_async`, and `connection.server` is
    now private. Overriding `allow_request_origin?` in the connection no longer
    has any effect, as the server now checks the origin.

    Channel and connection tests now build the connection through
    `initialize(server, socket)`, on an `ActionCable::Connection::TestSocket` and
    an `ActionCable::Connection::TestServer`, instead of stubs and mixins.
    `ActionCable::Channel::ConnectionStub`, `ActionCable::Channel::ChannelStub`,
    `ActionCable::Connection::TestConnection` and
    `ActionCable::Connection::TestRequest` are removed: test helpers and gems
    that used them can build on `TestSocket`, whose `TestSocket::Request`
    (from `TestSocket.build_request`) replaces `TestRequest`, and `TestServer`.
    In `ActionCable::Channel::TestCase`:

    *   `connection` is an instance of the class returned by
        `config.action_cable.connection_class` (`ApplicationCable::Connection`
        by default), or of the class given to `tests_connection`, so the
        identifiers passed to `stub_connection` must be declared there with
        `identified_by`.
    *   `stub_connection` takes keyword arguments, `stub_connection(user: alice)`:
        a positional hash raises `ArgumentError`, and `server:` is reserved.
    *   `assert_no_streams`, `assert_has_stream`, `assert_has_no_stream`,
        `assert_has_stream_for` and `assert_has_no_stream_for` raise
        "Must be subscribed!" when the subscription is rejected, where
        `assert_no_streams`, `assert_has_no_stream` and
        `assert_has_no_stream_for` used to pass.
    *   `socket.transmissions` replaces `connection.transmissions`.
    *   `subscription.stream_names` replaces `subscription.streams`.
    *   Periodic timers, which used to be skipped, are now registered, and fire
        when the test calls `advance_time`.

    *Vladimir Dementyev*

*   Fix Action Cable origin check to respect `X-Forwarded-Host` behind reverse proxies.

    The `allow_same_origin_as_host` check previously compared against the raw
    `HTTP_HOST` header, which fails when a proxy forwards requests with a
    different internal host. It now uses `request.host_with_port`, consistent
    with the rest of Rails.

    *Jordan Brough*

*   Channel generator now detects which JS package manager to use when
    installing javascript dependencies.

    *David Lowenfels*

Please check [8-1-stable](https://github.com/rails/rails/blob/8-1-stable/actioncable/CHANGELOG.md) for previous changes.
