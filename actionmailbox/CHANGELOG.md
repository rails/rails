*   Accept each signed Mailgun inbound email only once.

    The Mailgun ingress now remembers the token of every request it accepts and
    rejects a later request that carries the same token, as Mailgun recommends.
    Tokens are held in `Rails.cache` for the length of the timestamp window, so
    configure a store that every process handling inbound mail shares and that
    expires entries, such as a Redis or Memcached store; a repeat handled
    elsewhere is otherwise not detected.

    *Gannon McGibbon*

*   Only draw the conductor routes in the development and test environments,
    and hide them from `bin/rails routes`.

    *Matt Robinson*

*   Reject Mailgun inbound emails whose timestamp is more than 2 minutes ahead
    of local time.

    [GHSA-5957-c7qm-m469]

    *Mike Dalessio*

*   Return `422 Unprocessable Content` for malformed Mailgun, Postmark, and SendGrid raw email parameters.

    *Andrii Furmanets*

*   Return `422 Unprocessable Content` for malformed Mailgun and Postmark original recipient parameters.

    *Andrii Furmanets*

*   Return `401 Unauthorized` for malformed Mailgun signatures.

    *Andrii Furmanets*

*   Return `422 Unprocessable Content` for Mandrill inbound events that are missing a raw message.

    *Andrii Furmanets*

*   Return `422 Unprocessable Content` for Mandrill events payloads that don't parse to a JSON array of objects.

    Previously, valid JSON of the wrong shape (e.g. `null`, a scalar, an object, or an array containing non-objects)
    raised an unhandled `NoMethodError` and resulted in a 500. This now matches the existing behavior for invalid JSON.

    *Nesan Vettivel*

*   Return `422 Unprocessable Content` for malformed SendGrid envelopes.

    *Andrii Furmanets*

*   Deprecate `Mail::Address.wrap` because it isn't used.

    *Gannon McGibbon*

Please check [8-1-stable](https://github.com/rails/rails/blob/8-1-stable/actionmailbox/CHANGELOG.md) for previous changes.
