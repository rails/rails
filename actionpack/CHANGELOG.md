*   Fix `ActionController::Parameters#permit` to support numeric keys with array values

    The generic permit syntax now works for numeric keys containing array values
    (arrays of hashes), making it consistent with how numeric keys with hash
    values already work.

    ```ruby
    params = ActionController::Parameters.new(
      post: {
        comments_attributes: {
          "0" => [{ "id" => 1, "body" => "First comment" }],
          "1" => [{ "id" => 2, "body" => "Second comment" }]
        }
      }
    )
    params.permit(post: { comments_attributes: [:id, :body] })
    # => {"post"=>{"comments_attributes"=>{"0"=>[{"id"=>1, "body"=>"First comment"}], "1"=>[{"id"=>2, "body"=>"Second comment"}]}}}
    ```

    Previously, this would return an empty hash, requiring explicit numeric key specification as a workaround.

    *Said Kaldybaev*

*   Report errors raised by `config.exceptions_app` to `Rails.error`.

    Rails still returns the failsafe 500 response. Subscribers can now receive the
    exceptions app's error with the original request error as its cause, instead
    of a separate report for the original error.

    *Nicholas Turner*

*   Only redirect to a path on the same host from `ActionDispatch::ActionableExceptions`.

    The middleware accepted any `http` or `https` URL, as well as
    protocol-relative locations such as `//example.com`, as the `location` to
    redirect to after running an action from the development error page. The
    error page only ever submits the current request path.

    *Richard Desmarais*

*   Reject cross-origin requests in `ActionDispatch::ActionableExceptions`.

    In development, a page on another site could submit a form to
    `/rails/actions` and dispatch an action of the error page, such as "Run
    pending migrations". The middleware now responds with 403 Forbidden when
    the `Sec-Fetch-Site` header isn't `same-origin` or, if the browser didn't
    send it, when the `Origin` header doesn't match the request's base URL.

    *Lasha Abulashvili*

*   Build fewer routing states for routes with optional segments.

    Paths that met again after an optional segment, such as `scope "(:locale)"`,
    built separate copies of the rest of the route, so the state count doubled
    with each optional group. A route with 16 optional groups now builds 69 states
    instead of 360,448.

    *Daniele Pestilli*

*   Add `config.action_dispatch.request_timeout` to set a cooperative deadline for each request.

    See `ActiveSupport.deadline`.

    *Jean Boussier*

*   Respond with `503 Service Unavailable` to `ActiveSupport::Deadline::Exceeded`.

    *Jean Boussier*

*   Make `expires_in` override an earlier `expires_now`.

    `expires_in` already replaced an earlier `no_store`, but it kept the
    `no-cache` directive set by `expires_now`. The header then stayed
    `no-cache` and dropped `max-age` and the other directives passed to
    `expires_in`.

    *Andy Wang*

*   Keep `private` in a `Cache-Control: private, no-cache` header.

    The header was reduced to `no-cache`, which lets shared caches such as CDNs
    store the response as long as they revalidate it. `private, no-store` and
    `public, no-cache` were already kept.

    *Samer Masry*

*   Respond with `400 Bad Request` to requests that fail the IP spoofing check.

    `Rails::Rack::Logger` usually raised `ActionDispatch::RemoteIp::IpSpoofAttackError`
    above `ActionDispatch::ShowExceptions`, so any client could cause a 500 with
    conflicting `Client-Ip` and `X-Forwarded-For` headers.

    The error is now mapped to `:bad_request` in `config.action_dispatch.rescue_responses`,
    and `ShowExceptions` is now above `Rails::Rack::Logger`, so it also renders
    exceptions raised by the logger and its log tags. Lines logged by a custom
    `config.exceptions_app` no longer have the tags from `config.log_tags`, and
    middleware inserted after `ShowExceptions` now runs before the logger.
    Like other errors in `rescue_responses`, `IpSpoofAttackError` is no longer
    reported to `Rails.error`.

    Fixes #46003.

    *Yaroslav Shmarov*

*   Remove the effect of `config.action_controller.escape_json_responses = true`.

    JSON responses are no longer HTML-escaped. Setting the config to `true` is
    deprecated and the config will be removed in Rails 8.3. Pass `escape: true`
    to `render json:` to escape a response.

    *Rafael Mendonça França*

*   Remove deprecated `ActionDispatch::QueryParser.strict_query_string_separator`.

    *Rafael Mendonça França*

*   Remove deprecated `ActionDispatch::ParamBuilder.ignore_leading_brackets`.

    *Rafael Mendonça França*

*   Remove deprecated support for passing hash arguments to routing methods.

    `mount`, `match`, `get`, `post`, `patch`, `put`, `delete`, `options`,
    `connect`, `scope`, `namespace`, `resource` and `resources` now raise
    `ArgumentError` when given a positional hash. Pass the options as
    keyword arguments instead:

    ```ruby
    # Before
    get "/posts", { to: "posts#index" }

    # After
    get "/posts", to: "posts#index"
    ```

    *Rafael Mendonça França*

*   On Ruby 3.4 and 4.0, the debug exceptions page highlights the error
    location only when the prism gem in the bundle is the version shipped
    with Ruby.

    With another prism version, the page shows the source lines without a
    highlight. Another version can number syntax tree nodes differently, so
    the highlight could be missing or on a wrong line, as with prism 2.2.0
    and later. To keep the highlight, use the prism version shipped with
    Ruby, such as `gem "prism", "1.8.2"` in the Gemfile on Ruby 4.0.10.
    Ruby 4.1 is not affected.

    *Yasuo Honda*

*   Don't mutate the options hash passed to `ActionDispatch::Cookies::CookieJar`.

    `CookieJar#[]=`, `#delete`, and `#deleted?` symbolized and normalized the
    caller's options hash in place. A `domain: :all` option was replaced with
    the request's resolved domain, so an application that reused one options
    hash across requests sent a stale domain on later cookies, and passing a
    frozen options hash raised `FrozenError`. The methods now operate on a copy
    of the given options.

    *Gannon McGibbon*

*   Don't deserialize the session again when `CacheStore` checks that it still
    exists before writing it back.

    The check used `exist?`, which reads and deserializes the whole entry, so
    every request that loaded a session deserialized it twice. It now reads the
    entry raw, so the Redis and Memcached stores skip deserializing it.

    *Oleksii Chebotar*

*   Close the response body when the router passes a cascaded response.

    When a route's application answered with an `X-Cascade: "pass"` header,
    the router moved on to the next matching route and discarded that
    response without closing its body. A body whose `close` releases a
    resource — such as the mutex held by `Rack::Lock` in a mounted engine's
    own middleware stack — was then never released. The router now closes a
    passed response's body before continuing, as the Rack SPEC requires for a
    body that is not sent to the server.

    *Gannon McGibbon*

*   Reject the `DEL` control character (`0x7F`) in `redirect_to` URLs.

    `ActionController::Redirecting::ILLEGAL_HEADER_VALUE_REGEX` matched the
    control characters that RFC 7230 §3.2.6 excludes from HTTP header field
    values, but omitted `DEL` (`0x7F`), which that section also excludes. A
    `redirect_to` to a URL containing `DEL` now raises
    `ActionController::Redirecting::UnsafeRedirectError`, as the other control
    characters already did.

    *Gannon McGibbon*

*   Allow `content_security_policy_report_only` to accept a block, so a
    `Content-Security-Policy-Report-Only` header can be sent alongside the
    `Content-Security-Policy` header.

    Fixes #40452.

    *Shaun Russell*

*   Add `app:` to `ActionDispatch::SystemTestCase.served_by` to serve another
    Rack application in system tests.

    ```ruby
    class ApplicationSystemTestCase < ActionDispatch::SystemTestCase
      served_by app: Rack::Builder.new {
        map("/tiles") { run Rack::Files.new(Rails.root.join("test/fixtures/files/tiles")) }
        run Rails.application
      }
    end
    ```

    Unlike an app set with `Capybara.app=`, its responses finish before the
    test is torn down. `served_by` no longer requires both `:host` and `:port`.

    *Rafael Mendonça França*

*   System tests wait for streaming responses to finish before tearing down.

    A response that was still streaming when its test ended, like an
    `ActionController::Live` action, kept running after the test released
    its database connection. Its writes were committed outside the test
    transaction or showed up in the next test.

    *Rafael Mendonça França*

*   Fix per-form CSRF tokens for forms with a relative action.

    The token of a form such as `form_with url: "search"` was generated for the
    action appended to the path of the current request. A browser resolves the
    action against the URL of the page instead, so from `/posts` the form is
    submitted to `/search`, not `/posts/search`, and the token failed
    verification there. The action is now resolved against the path of the
    page, including `./` and `../` segments.

    *Singye Dorji*

*   Filter `rack.request.form_pairs` from `ActionDispatch::Request#filtered_env`.

    Since Rack 3, the parsed form body is cached in the env as `rack.request.form_pairs`,
    which `filter_parameters` did not apply to, so raw POST data could show up in
    error pages and exception notifications.

    *Joe Francis*

*   Deprecate a blank `password:` in `http_basic_authenticate_with` and
    `http_basic_authenticate_or_request_with`.

    A blank password, such as the result of `ENV["PASSWORD"].to_s` when the
    variable is not set, lets any request that sends the configured name with
    an empty password authenticate.

    ```ruby
    http_basic_authenticate_with name: "admin", password: ENV["PASSWORD"].to_s
    # DEPRECATION WARNING: Passing a blank `password:` to `http_basic_authenticate_with` is deprecated ...
    ```

    In Rails 8.3, both methods raise an `ArgumentError` for a blank password.

    *Jesse Waites*

*   Check the keys of JSON request parameters for valid encoding, as query string and form keys are.

    *Darron Schall*

*   Correctly parse escaped characters in quoted `Accept` header parameters.

    Fixes #33980.

    *Masaki Ozawa*

*   The Active Record railtie prevents `ActionController::Live` streams from using the request's query cache.

    Since the query cache state moved to `IsolatedExecutionState`, the streaming
    thread inherited the request's query cache, so repeated reads inside a stream
    returned stale results.

    *Cestercian*

*   Give `ActionController::Live` actions the event reporter context and tags of their request.

    Live actions run on a pooled thread, which kept the `Rails.event` context and
    tags of the request that created it. Events from later requests on that
    thread had another user's context, and context set by the request itself
    was missing.

    *Bruno Costanzo*

*   Raise `ActionController::BadRequest` for every `Rack::BadRequest` error raised while parsing request parameters.

    `ActionDispatch::Request#POST` only converted three explicit Rack errors into
    `ActionController::BadRequest`. Other malformed-body errors that Rack tags with
    `Rack::BadRequest`, such as `Rack::Multipart::BoundaryTooLongError` or
    `Rack::Multipart::MultipartPartLimitError`, escaped as 500s instead of 400s.

    *Navid Emad*

*   Patch Rack to prevent submitting requested parameters encoded in arbitrary encodings.

    This is a part of the HTTP specification that has little to no legitimate use
    but has been used several times in exploit chains targetting Rails applications.

    Rails now patches Rack by default to disable that dangerous behavior.

    It is likely that Rack 4.0 will make this the default.

    In the unlikely case that your application do depend on that behavior, you
    can prevent the patch from being applied by setting
    `config.action_dispatch.allow_rack_multipart_encoding = true`.

    *Jean Boussier*

*   Apply `config.action_dispatch.cookies_same_site_protection` to every session
    store.

    `ActionDispatch::Session::CacheStore`, `MemCacheStore` and third-party
    stores built on `AbstractStore` or the session mixins sent session cookies
    with no `SameSite` attribute. Only `CookieStore` applied the configured
    default.

    [GHSA-gmj8-hvj3-49mw]

    *Jean Boussier*

*   Prevent `ActionController::Live` streams from blocking when a full buffer is
    closed or aborted.

    [GHSA-rwvh-fw6r-pwvp]

    *Jeremy Daer*

*   Set and extend the `Vary` header for rendered responses according to the
    request headers used in format negotiation.

    `Vary: Accept` was only added when the request carried a usable `Accept`
    header. A response to a request without one, negotiated to HTML or
    JavaScript, could be stored by a shared cache and served to later clients
    that requested a different representation.

    Responses now vary on `Accept` and `X-Requested-With` whenever the format is
    not given by the URL. XHR requests without `Accept` also vary on
    `Content-Type`, which Rails uses as a legacy format fallback. When
    `config.action_dispatch.ignore_accept_header` is enabled, responses vary
    only on `X-Requested-With`.

    These fields are appended to an existing `Vary` value without duplicating
    fields case-insensitively. `Vary: *` remains unchanged.

    [GHSA-r9jg-fmfx-2gv6]

    *Jeremy Daer*

*   Skip writing a `CacheStore` session that another request deleted while this
    one ran.

    A request that loaded a session from `ActionDispatch::Session::CacheStore`
    wrote it back when it finished, even after a concurrent `reset_session` or a
    server-side delete had removed it, so the old session ID worked again.

    [GHSA-2586-8ghr-69fj]

    *Mike Dalessio*

*   Don't write upgraded cookies to a response that skips the session.

    Reading a signed or encrypted cookie written under a rotated secret, or in
    the format a `:hybrid` serializer migrates from, writes it back in the
    current format. That write ignored `request.session_options[:skip]`, so a
    response that skips the session, such as the Active Storage proxy's
    public, cacheable response, could still carry the session cookie in
    `Set-Cookie`. Such a response now leaves the cookie unchanged, and a later
    request that does not skip the session upgrades it. An application that
    skips the session on every request no longer upgrades its signed or
    encrypted cookies. Cookies the application sets are still written.

    [GHSA-x6mj-8jx9-qhqv]

    *Mike Dalessio*

*   Detect conflicts between the `Forwarded` and `X-Forwarded-For` headers in
    `ActionDispatch::RemoteIp`.

    When `ip_spoofing_check` is enabled (the default), requests carrying both
    headers with conflicting client addresses now raise
    `ActionDispatch::RemoteIp::IpSpoofAttackError`.

    [GHSA-2gff-2mmg-m73p]

    *Gannon McGibbon*, *Mike Dalessio*

*   `ActionController::Parameters#each_key` returns `self` when given a block.

    It returned the internal `ActiveSupport::HashWithIndifferentAccess`, which
    does not respond to `permitted?`, so passing that return value to mass
    assignment skipped the Strong Parameters check. `each`, `each_pair` and
    `each_value` already return `self`.

    Document that `ActionController::Parameters#as_json` returns every
    parameter, permitted or not, in a hash that mass assignment does not check.

    [GHSA-wm3x-v3qw-4jh3]

    *Mike Dalessio*

*   Compute `action_methods` without converting every public instance method to a String.

    Speeds up eager loading for applications whose controllers include the url helpers.

    *Igor Wiedler*

*   Accept a Symbol for the routing `format:` option.

    `format: :json` now sets the same format requirement and `"json"` default as
    `format: "json"`. `scope format: :json` and `resources ..., format: :json`
    use the same path.

    *Cestercian*

*   Reset the parsed HTML document after `options` in integration tests.

    `options` was the only request helper that the integration test runner
    did not define, so it reached the session through `method_missing` and left
    `html_document` (and so `assert_select`) reading the previous response.

    *Tagami Daiki*

*   Don't render authenticity tokens under the `:header_only` CSRF strategy.

    `:header_only` verifies requests by their `Sec-Fetch-Site` header and never
    reads a token, yet forms, `button_to` and `csrf_meta_tags` still minted a
    masked one on every render, and the session stored the token behind it.
    Under `:header_only` they now render none, so a page's bytes no longer
    change from one request to the next. A form that posts to a controller still
    checking tokens can ask for one with `authenticity_token: true`.

    *Sam Ruby*

*   Match URL-decoded query parameter names when filtering request and redirect logs.

    A parameter such as `%70assword` is now matched by a `:password` filter.
    Preserve the original URL encoding, parameter order, and duplicate keys in
    the filtered URL. Actual redirect locations are unchanged.

    *Basti*

*   Keep route redirects from a string template on the request host.

    For `redirect("/%{path}")`, the request `GET /old/%2Finjected.example` made
    the target `//injected.example`, which browsers follow to another host. So did
    a scheme in a param at the start of the template, as in `redirect("%{path}")`.
    When interpolation would give the target a scheme or host that the template
    lacks, the delimiter is now percent-encoded. Templates that name a scheme or
    host, such as `redirect("//cdn.example.com/%{path}")`, are unchanged.

    *Mike Dalessio*

*   Deprecate the `ssl_default_redirect_status:` argument of `ActionDispatch::SSL`.

    As of Rails 6.1, the default status is 308. This deprecates overriding it.
    `ActionDispatch::SSL` used directly without the argument now also uses 308
    instead of 307.

    *Ben Sheldon*

*   Short-circuit route matching for static paths.

    The route set now precomputes an exact-match table from request method
    and path to the route that is certain to be their first match: anchored
    routes with a single request method, no extra request constraints, and
    no dynamic segments outside trailing optional groups (so
    `GET /posts(.:format)` is registered under `GET /posts`). Paths that an
    earlier route could also match are excluded at build time, preserving
    precedence, and anything not in the table takes the regular matcher.

    Dispatching a request to such a route skips the simulator walk, the
    pattern match, and parameter extraction: in a 193-route set, routing a
    request to a static route takes ~0.8μs instead of 1.4–2.4μs, while
    dynamic routes are unaffected. Matching behavior is unchanged.

    *Akira Matsuda*

*   Remove support for dynamic `:controller` and `:action` route segments.

    A route may no longer read the controller or the action out of the URL:

    ```ruby
    get ":controller(/:action(/:id))"
    ```

    Drawing such a route raises an `ArgumentError`. Deprecated since Rails 5.0,
    so write out the routes the application serves instead:

    ```ruby
    get "photos", to: "photos#index"
    get "photos/:id", to: "photos#show"
    ```

    Passing a controller class without an action relied on the same mechanism,
    so `get "show", to: PhotosController` now needs `action: "show"`, and a
    `Regexp` for `:controller` or `:action` raises rather than drawing a route
    that can never match.

    `Request#controller_class` now raises `ActionDispatch::MissingController`
    when the request has no `:controller` path parameter (for example, before
    routing, or for a request routed to a Rack endpoint), instead of returning
    a placeholder controller that responded with a 404.

    *Aaron Patterson*

*   Fix `Server-Timing` durations for nested same-name notifications.

    Nested events such as `render_partial.action_view` report inclusive
    durations, so summing them double-counted child work and could exceed
    wall-clock / total request time. Server Timing now aggregates exclusive
    time per event name.

    Fixes #48375.

    *Edil Talantbek uulu*

*   Include default headers in `ActionController::Live` responses.

    Previously, responses from `ActionController::Live` controllers, including
    the Active Storage proxy controllers, were served over HTTP/1.1 without
    `config.action_dispatch.default_headers` such as `X-Content-Type-Options`
    and `X-Frame-Options`.

    Fixes #53402.

    *Tony Novak*

*   Check `PATCH` and `QUERY` in `assert_recognizes` and `assert_routing` with `method: :all`.

    Both assertions only recognized the path for `GET`, `POST`, `PUT` and
    `DELETE`, so a route that did not accept `PATCH` or `QUERY` still passed an
    assertion meant to cover every verb.

    An assertion that passes today on a route drawn without those verbs now
    fails, which is what it was meant to do.

    *Carlos Daniel Pohlod*

*   Allow `translate`'s (and `t`'s) `scope:` option to be resolved relative to
    the current controller and action when it starts with a period,
    mirroring the existing behavior for the key argument.

    Calling `translate("bar", scope: ".foo")` from `PostsController#index` is
    now equivalent to calling `translate("bar", scope: "posts.index.foo")`.

    *Ben Sheldon*

*   Add support for the HTTP QUERY method defined in RFC 10008.

    QUERY is a safe and idempotent HTTP method that conveys the query in the
    request content, making it suitable for queries too large or structured
    for a URL query string:

        # config/routes.rb
        query "search", to: "search#index"
        match "filter", to: "search#filter", via: :query

        # request handling
        request.query?                # => true
        request.request_method_symbol # => :query

        # integration tests
        query "/search", params: { filters: { status: "active" } }, as: :json

    Like GET and HEAD, QUERY requests are exempt from forgery protection:
    HTML forms cannot emit QUERY requests, and cross-origin QUERY requests
    always require a CORS preflight. The exemption applies only to requests
    that actually arrive with the QUERY method: a `_method=query` override
    tunneled through a form POST is verified like any other POST.

    Routes drawn with `via: :all` (and custom constraints that don't check
    the request method) now receive QUERY requests, where previously such
    requests were refused with a 405 before routing ran.

    Note that the application server must also accept the method. For
    example, Puma only accepts the eight standard HTTP methods by default;
    QUERY can be enabled with its `supported_http_methods` option.

    *Magno Gouveia*, *Jeremy Daer*

*   Split keyword arguments off `#args` on `Rails.application.middleware` entries.

    Middleware entries now expose keyword arguments through a new `#kwargs`
    accessor. `#args` previously bundled kwargs as a trailing hash inside the
    positional array (via `Hash.ruby2_keywords_hash`); it now returns
    positional arguments only. Code that inspects `middleware.args` directly
    needs to also read `middleware.kwargs`.

    *Ryuta Kamizono*

*   Deprecate registering and unregistering MIME types after application initialization.

    `Mime::Type.register`, `Mime::Type.register_alias`, and `Mime::Type.unregister` will raise
    a `FrozenError` when called after application initialization in the next version of Rails.
    Instead, register or unregister MIME types during initialization (e.g. in
    `config/initializers/mime_types.rb` or a Railtie `initializer` block).

    *Étienne Barrié*

*   Deprecate `Mime::Type.register_callback`.

    It was never intended as a public API and has no replacement.

    *Étienne Barrié*

*   Allow HTTP token authentication to require specific authentication schemes.

    Pass `scheme:` to `authenticate_or_request_with_http_token` (and the other
    token authentication methods) with a scheme name, or an array of names, to
    require one of those schemes and use them in the `WWW-Authenticate`
    challenge:

    ```ruby
    authenticate_or_request_with_http_token(scheme: ["Bearer", "DPoP"]) do |token, options, scheme|
      # ...
    end
    ```

    Any scheme name can be required. Without `scheme:`, `Token`, `Bearer`, and
    `DPoP` are accepted. The request's scheme is yielded to the authentication
    block as a downcased symbol in an optional third argument.

    *Chad Cole*

*   Fix route recognition still matching routes that were removed by redrawing
    a route set as empty.

    `Journey::Routes#clear` did not invalidate the memoized recognition data
    (`ast` / `simulator`); only `add_route` did. After `RouteSet#draw` cleared
    the set, a draw block that added no routes left the stale recognition data
    in place, so previously drawn routes were still recognized.

    *Kenta Ishizaki*

*   Deprecate `ActionDispatch::Cookies::HTTP_HEADER`.

    Use `Rack::SET_COOKIE` instead.

    *Nikita Vasilevsky*

*   Fix `ActionController::Live` streams hanging on client disconnect.

    `ActionController::Live::Buffer#abort` cleared the streaming queue but never
    enqueued the terminator that `each_chunk` uses to exit, so a reader thread
    blocked in `SizedQueue#pop` was never woken and the request thread hung
    indefinitely. `#abort` now enqueues the terminator, mirroring `#close`.

    *Winfield Peterson*

*   Deprecated the ActionController::Renderers::RENDERERS constant.

    This constant was for internal usage but had a documentation and wasn't set
    as private or :nodoc:.
    Applications that needs to add or remove renderers should be using the public API instead:

    ```ruby
    ActionController.add_renderer(:rtf) do
    end

    ActionController.remove_renderer(:rtf)
    ```

    Gems or applications that used the constant to see the list of renderers, can now use a frozen
    reader:

    ```ruby
    ActionController::Renderers.all.include?(:csv)
    ```

    *Edouard Chin*

*   Deprecate `Mime::SET`, `Mime::LOOKUP`, `Mime::EXTENSION_LOOKUP`.

    Use `Mime.symbols`, `Mime::Type.lookup` and `Mime::Type.lookup_by_extension` respectively instead.

    `Mime.extensions` is also added to enumerate every registered extension
    (including synonyms), replacing `Mime::EXTENSION_LOOKUP.map(&:first)`.

    *Étienne Barrié*

*   Add `config.action_dispatch.strict_accept_header` to stop forcing an
    HTML response when the `Accept` header contains the `*/*` wildcard.

    Rails used to treat any `Accept` header containing `*/*` as a browser and default
    to HTML. When enabled, a request with `Accept: application/json, */*` returns JSON.

    Defaults to `false`; new applications enable it via `load_defaults 8.2`.

    *Willian Tenfen Wazilewski*, *Hartley McGuire*

*   Rate limiting calls `cache_key` on `by:` if the object responds to it.

    ```ruby
    class CommentsController < ApplicationController
      # Cache key in the store would be `rate-limit:comments:user/1`
      rate_limit to: 2, within: 2.seconds, by: -> { current_user }
    end
    ```

    *Daniel Sabourin*

*   Add a configuration for `ActionDispatch::ExceptionWrapper.silent_exceptions` at `config.action_dispatch.silent_exceptions`.

    Exceptions on this list do not fall back to framework-level backtraces when there is no application backtrace.

    *Andrew Novoselac*

*   Add a configuration for `ActionDispatch::ExceptionWrapper.wrapper_exceptions` at `config.action_dispatch.wrapper_exceptions`.

    Exceptions on this list are unwrapped by the middleware and their cause is reported on instead.

    *Andrew Novoselac*

*   Release the executor state eagerly on rack hijack in
    `ActionDispatch::Executor`.

    The executor completed its state via the response body's `close`
    callback (or `rack.response_finished` where available). For WebSocket
    upgrades and full rack hijack the body becomes a long-lived streaming
    connection, so `close` never fires until the socket closes. Under
    Puma this was masked because Action Cable's hijack detaches to a
    worker pool; under fiber-scheduled servers (e.g. Falcon) the request
    fiber stays inline and the reloader share is held until the client
    disconnects, blocking every subsequent reload.

    The executor now detects hijacked responses -- HTTP 101 upgrades and
    `rack.hijack_io` -- and completes the state immediately rather than
    waiting on body close.

    *Joel Junström*

*   Add `ActionController::Parameters#deep_transform_values` and `deep_transform_values!`.

    Mirrors the existing `deep_transform_keys` / `deep_transform_keys!` pair,
    and matches `Hash#deep_transform_values` from Active Support. The block is
    yielded only for leaf values; nested hashes, arrays, and `Parameters`
    instances are traversed automatically. The returned instance carries the
    same `permitted?` status as the receiver.

    Previously, transforming every nested value required dropping out of the
    strong-parameters guardrails:

    ```ruby
    params.to_unsafe_h.deep_transform_values { |v| v.is_a?(String) ? v.strip : v }
    ```

    With this addition, the same transformation keeps the result inside
    `ActionController::Parameters`, so it still has to be filtered through
    `permit` / `expect` before mass assignment:

    ```ruby
    params = ActionController::Parameters.new(
      user: { email: "  ALICE@EXAMPLE.COM  ", profile: { bio: "  Hello world  " } }
    )
    params.deep_transform_values { |v| v.is_a?(String) ? v.strip.downcase : v }
    # => #<ActionController::Parameters {"user"=>{"email"=>"alice@example.com", "profile"=>{"bio"=>"hello world"}}} permitted: false>
    ```

    *Edil Talantbek uulu*

*   `http_cache_forever` now accept an optional `last_modified:` keyword parameter.

    It still defaults to January 1st 2011, but you now can substitute it for a relevant
    time if there is one.

    *Jean Boussier*

*   Accept render options and block in `render` calls made with `:renderable`

    ```ruby
    class Greeting
      def render_in(view_context, **)
        if block_given?
          view_context.render(html: yield)
        else
          view_context.render(inline: <<~ERB.strip, **)
            Hello, <%= local_assigns[:name] || "World" %>
          ERB
        end
      end
    end

    ApplicationController.render(Greeting.new)                                        # => "Hello, World"
    ApplicationController.render(Greeting.new) { "Hello, Block" }                     # => "Hello, Block"
    ApplicationController.render(renderable: Greeting.new)                            # => "Hello, World"
    ApplicationController.render(renderable: Greeting.new, locals: { name: "Local" }) # => "Hello, Local"

    *Sean Doyle*

*   Support multiple arguments in `ActionController::Parameters#merge` and `#merge!`

    Both methods now accept multiple hashes, matching Ruby's `Hash#merge` behavior.

    ```ruby
    params1 = ActionController::Parameters.new(a: 1)
    params2 = ActionController::Parameters.new(b: 2)
    params1.merge(params2, { c: 3 })
    # => #<ActionController::Parameters {"a"=>1, "b"=>2, "c"=>3} permitted: false>
    ```

    *Bernie Chiu*

*   Add `ActionController::Parameters#fetch_values` for fetching multiple parameter values

    ```ruby
    params = ActionController::Parameters.new(name: "Francesco", age: 22)
    name, age = params.fetch_values(:name, :age)
    # => ["Francesco", 22]

    # With default values via block
    name, email = params.fetch_values(:name, :email) { |key| "default_#{key}" }
    # => ["Francesco", "default_email"]
    ```

    *Said Kaldybaev*

*   Serve static CSS and HTML files with `charset=utf-8` in the Content-Type header.

    Static CSS and HTML files served by `ActionDispatch::Static` now include
    `; charset=utf-8` in their Content-Type response header, fixing browser
    encoding issues with CSS files containing non-ASCII characters.

    *Mike Dalessio*

*   Add `query:` and `body:` kwargs to integration test request helpers.

    `params:` was ambiguous for GET requests with `as: :json` — unclear
    whether params should go in the query string or request body. This
    caused failures in API-only apps which exclude `Rack::MethodOverride`.

    Use `query:` to explicitly send params in the URL query string (any
    HTTP method), and `body:` to send an encoded request body. They can
    be combined.

    `params:` retains existing behavior: GET → query string,
    other methods → request body.

        get  "/search", query: { q: "rails" }, as: :json
        post "/search", query: { page: 1 }, body: { filters: {} }, as: :json

    Fixes #57131.

    *Denis Savchuk*

*   Add `ActionDispatch::Request#safe_method?` and `#unsafe_method?`.

    `safe_method?` returns true for HTTP methods that are defined as safe per
    [RFC 9110 §9.2.1](https://httpwg.org/specs/rfc9110.html#safe.methods):
    GET, HEAD, OPTIONS, and TRACE. `unsafe_method?` is the inverse.

    ```ruby
    request.safe_method?   # => true for GET, HEAD, OPTIONS, TRACE
    request.unsafe_method? # => true for POST, PUT, PATCH, DELETE
    ```

    *Joseph Hale*

*   Add `content_type` option to HTTP authentication methods.

    `request_http_basic_authentication`, `request_http_digest_authentication`,
    and `request_http_token_authentication` now accept a `content_type`
    parameter to control the Content-Type of the 401 response. The default
    behavior is unchanged.

    ```ruby
    http_basic_authenticate_with(
      name: "admin", password: "secret",
      message: '{"error":"Access denied"}',
      content_type: "application/json"
    )
    ```

    *Iliana Hadzhiatanasova*

*   Add `RAILS_HOST_APP_PATH` environment variable to support editor links in devcontainer/Docker environments.

    When Rails runs inside a container, file paths in error pages are container-internal paths
    that don't exist on the host machine. Setting `RAILS_HOST_APP_PATH` to the host's application
    path enables proper translation of container paths to host paths for editor links.

    Example in `.devcontainer/devcontainer.json`:

    ```json
    {
      "containerEnv": {
        "EDITOR": "code",
        "RAILS_HOST_APP_PATH": "${localWorkspaceFolder}"
      }
    }
    ```

    This allows the "open in editor" feature to work correctly when developing in containers.

    *Victor Cobos*

*   Make `event_backtrace` attribute in `rescue_from_handled.action_controller` notifications the full backtrace, when `config.action_controller.rescue_from_event_backtrace` is `:array`.

    This also affects `action_controller.rescue_from_handled` events.

    *zzak*

*   Avoid loading `ActionController::Live` early in initializer, and introduce
    `action_controller_live` load hook.

    *Adrianna Chang*

*   Make CSRF header-only protection compatible with local installs using HTTP

    In local installations that don't use HTTPS and where the app is
    accessed within a local network, requests won't be performed from a
    secure context. In this case, the browser won't send the
    `Sec-Fetch-Site` header. This means non-GET requests will be rejected
    because CSRF protection will fail when using the header-only approach.

    With this change, we allow these requests with missing `Sec-Fetch-Site`
    headers if:

    - They happen over HTTP
    - The app is not configured to force SSL

    The `Origin` check always happens in any case.

    *Rosa Gutierrez*

*   Deprecate calling `protect_from_forgery` without specifying a strategy.

    When `protect_from_forgery` is called without the `:with` option, it currently defaults to
    `:null_session`. This is inconsistent with `config.action_controller.default_protect_from_forgery`,
    which uses `:exception`.

    A new configuration option `config.action_controller.default_protect_from_forgery_with` has been
    added to allow applications to configure the default strategy. It currently defaults to `:null_session`
    for backwards compatibility, but will change to `:exception` in a future version of Rails.

    Applications can opt into the new behavior now by setting:

    ```ruby
    config.action_controller.default_protect_from_forgery_with = :exception
    ```

    To silence the deprecation warning without changing behavior, explicitly pass the strategy:

    ```ruby
    protect_from_forgery with: :null_session
    ```

    *Said Kaldybaev*

*   Add `ActionDispatch::Request#bearer_token` to extract the bearer token from the Authorization header.
    Bearer tokens are commonly used for API and MCP requests.

    *DHH*

*   Add block support to `ActionController::Parameters#merge`

    `ActionController::Parameters#merge` now accepts a block to resolve conflicts,
    consistent with `Hash#merge` and `Parameters#merge!`.

    ```ruby
    params1 = ActionController::Parameters.new(a: 1, b: 2)
    params2 = ActionController::Parameters.new(b: 3, c: 4)
    params1.merge(params2) { |key, old_val, new_val| old_val + new_val }
    # => #<ActionController::Parameters {"a"=>1, "b"=>5, "c"=>4} permitted: false>
    ```

    *Said Kaldybaev*

*   Yield key to `ActionController::Parameters#fetch` block

    ```ruby
    key = params.fetch(:missing) { |missing_key| missing_key }
    key # => :missing

    key = params.fetch("missing") { |missing_key| missing_key }
    key # => "missing"
    ```

    *Sean Doyle*

*   Add `config.action_controller.live_streaming_excluded_keys` to control execution state sharing in ActionController::Live.

    When using ActionController::Live, actions are executed in a separate thread that shares
    state from the parent thread. This new configuration allows applications to opt-out specific
    state keys that should not be shared.

    This is useful when streaming inside a `connected_to` block, where you may want
    the streaming thread to use its own database connection context.

    ```ruby
    # config/application.rb
    config.action_controller.live_streaming_excluded_keys = [:active_record_connected_to_stack]
    ```

    By default, all keys are shared.

    *Eileen M. Alayce*

*   Add controller action source location to routes inspector.

    The routes inspector now shows where controller actions are defined.
    In `rails routes --expanded`, a new "Action Location" field displays
    the file and line number of each action method.

    On the routing error page, when `RAILS_EDITOR` or `EDITOR` is set,
    a clickable ✏️ icon appears next to each Controller#Action that opens
    the action directly in the editor.

    *Guillermo Iguaran*

*   Active Support notifications for CSRF warnings.

    Switches from direct logging to event-driven logging, allowing others to
    subscribe to and act on CSRF events:

    - `csrf_token_fallback.action_controller`
    - `csrf_request_blocked.action_controller`
    - `csrf_javascript_blocked.action_controller`

    *Jeremy Daer*

*   Modern header-based CSRF protection.

    Modern browsers send the `Sec-Fetch-Site` header to indicate the relationship
    between request initiator and target origins. Rails now uses this header to
    verify same-origin requests without requiring authenticity tokens.

    Two verification strategies are available via `protect_from_forgery using:`:

    * `:header_only` - Uses `Sec-Fetch-Site` header only. Rejects requests
      without a valid header. Default for new Rails 8.2 applications.

    * `:header_or_legacy_token` - Uses `Sec-Fetch-Site` header when present,
      falls back to authenticity token verification for older browsers.

    Configure trusted origins for legitimate cross-site requests (OAuth callbacks,
    third-party embeds) with `trusted_origins:`:

    ```ruby
    protect_from_forgery trusted_origins: %w[ https://accounts.google.com ]
    ```

    `InvalidAuthenticityToken` is deprecated in favor of `InvalidCrossOriginRequest`.

    *Rosa Gutierrez*

*   Fix `action_dispatch_request` early load hook call when building
    Rails app middleware.

    *Gannon McGibbon*

*   Emit a structured event when `action_on_open_redirect` is set to `:notify`
    in addition to the existing Active Support Notification.

    *Adrianna Chang*, *Hartley McGuire*

*   Support `text/markdown` format in `DebugExceptions` middleware.

    When `text/markdown` is requested via the Accept header, error responses
    are returned with `Content-Type: text/markdown` instead of HTML.
    The existing text templates are reused for markdown output, allowing
    CLI tools and other clients to receive byte-efficient error information.

    *Guillermo Iguaran*

*   Support dynamic `to:` and `within:` options in `rate_limit`.

    The `to:` and `within:` options now accept callables (lambdas or procs) and
    method names (as symbols), in addition to static values. This allows for
    dynamic rate limiting based on user attributes or other runtime conditions.

    ```ruby
    class APIController < ApplicationController
      rate_limit to: :max_requests, within: :time_window, by: -> { current_user.id }

      private
        def max_requests
          current_user.premium? ? 1000 : 100
        end

        def time_window
          current_user.premium? ? 1.hour : 1.minute
        end
    end
    ```

    *Murilo Duarte*

*   Define `ActionController::Parameters#deconstruct_keys` to support pattern matching

    ```ruby
    if params in { search:, page: }
      Article.search(search).limit(page)
    else
      …
    end

    case (value = params[:string_or_hash_with_nested_key])
    in String
      # do something with a String `value`…
    in { nested_key: }
      # do something with `nested_key` or `value`
    else
      # …
    end
    ```

    *Sean Doyle*

*   Submit test requests using `as: :html` with `Content-Type: x-www-form-urlencoded`

    *Sean Doyle*

*   Add `svg:` renderer:

    ```ruby
    class Page
      def to_svg
        body
      end
    end

    class PagesController < ActionController::Base
      def show
        @page = Page.find(params[:id])

        respond_to do |format|
          format.html
          format.svg { render svg: @page }
        end
      end
    end
    ```

    *Thiago Youssef*

*   Add the latest standardized features to `permissions_policy`

    Add the following features that have been standardized since the list was last updated:

    * `attribution-reporting`
    * `battery`
    * `bluetooth`
    * `ch-ua`
    * `ch-ua-arch`
    * `ch-ua-bitness`
    * `ch-ua-full-version`
    * `ch-ua-full-version-list`
    * `ch-ua-high-entropy-values`
    * `ch-ua-mobile`
    * `ch-ua-model`
    * `ch-ua-platform`
    * `ch-ua-platform-version`
    * `ch-ua-wow64`
    * `compute-pressure`
    * `cross-origin-isolated`
    * `direct-sockets`
    * `execution-while-not-rendered`
    * `execution-while-out-of-viewport`
    * `identity-credentials-get`
    * `mediasession`
    * `navigation-override`
    * `otp-credentials`
    * `publickey-credentials-get`
    * `storage-access`
    * `window-management`
    * `xr-spatial-tracking`

    *Ruben Arakelyan*

Please check [8-1-stable](https://github.com/rails/rails/blob/8-1-stable/actionpack/CHANGELOG.md) for previous changes.
