*   Fix `stop_stream_from` and `stop_all_streams` leaving a stream running when a
    channel streamed from the same broadcasting more than once.

    Only the last stream was stopped. The earlier ones kept sending broadcasts to
    the client, and stayed subscribed after it disconnected.

    *Andy Wang*

*   Prefix `action_cable_meta_tag`'s mount path with `config.relative_url_root`.

    The tag used `config.action_cable.mount_path` unchanged, so an application
    served from a subdirectory pointed browsers at `/cable` while Action Cable
    was mounted at `/subdir/cable`. An explicit `config.action_cable.url` is
    left unchanged.

    *Daniil Malai*

*   Fix a race when a connection opens that could lose a client's command.

    A command that arrived just as the commands buffered before the connection
    opened started being processed could be left in the buffer and never run.

    *Rafael Mendonça França*

*   Stop a channel's streams and periodic timers even when its `unsubscribed`
    callback raises.

    When the connection closes, such an exception no longer keeps its other
    channels from unsubscribing or `disconnect` from being called.

    *Samer Masry*

*   Add a pub/sub channel again for its next subscriber when the adapter
    raised while adding it.

    When a subscription adapter's `add_channel` raised, for example because its
    database could not be reached, the subscriber stayed registered and the
    channel was never added again. Later streams from that channel were
    confirmed but received no broadcasts until all of its subscribers in the
    process were gone.

    *Esteve Castells*

*   Fix channels that use `stream_from` sometimes sending `confirm_subscription` twice.

    *Sampo Kuokkanen*


## Rails 8.1.4.1 (November 03, 2026) ##

*   No changes.


## Rails 8.1.4 (September 24, 2026) ##

*   Allow `redis-rb` 6 in the Action Cable Redis subscription adapter.

    *Shuta Mugikura*

*   Fix the PostgreSQL subscription adapter dropping broadcasts to long multibyte stream names.

    PostgreSQL identifiers are limited to 63 *bytes*, and the adapter hashes any
    name over that limit to avoid silent truncation. The length check was done on
    character count rather than byte size, so a multibyte stream name with 63 or
    fewer characters but more than 63 bytes was silently truncated by PostgreSQL.

    *Kenta Ishizaki*


## Rails 8.1.3.1 (July 29, 2026) ##

*   No changes.


## Rails 8.1.3 (March 24, 2026) ##

*   No changes.


## Rails 8.1.2.1 (March 23, 2026) ##

*   No changes.


## Rails 8.1.2 (January 08, 2026) ##

*   No changes.


## Rails 8.1.1 (October 28, 2025) ##

*   No changes.


## Rails 8.1.0 (October 22, 2025) ##

*   Allow passing composite channels to `ActionCable::Channel#stream_for` – e.g. `stream_for [ group, group.owner ]`

    *hey-leon*

*   Allow setting nil as subscription connection identifier for Redis.

    *Nguyen Nguyen*

Please check [8-0-stable](https://github.com/rails/rails/blob/8-0-stable/actioncable/CHANGELOG.md) for previous changes.
