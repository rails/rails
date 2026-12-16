*   Keep `private` in a `Cache-Control: private, no-cache` header.

    The header was reduced to `no-cache`, which lets shared caches such as CDNs
    store the response as long as they revalidate it. `private, no-store` and
    `public, no-cache` were already kept.

    If `config.action_dispatch.default_headers` sets a `Cache-Control` with
    `private`, `expires_now` now sends `private, no-cache`.

    *Samer Masry*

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

*   Patch Rack to prevent submitting requested parameters encoded in arbitrary encodings.

    This is a part of the HTTP specification that has little to no legitimate use
    but has been used several times in exploit chains targetting Rails applications.

    Rails now patches Rack by default to disable that dangerous behavior.

    It is likely that Rack 4.0 will make this the default.

    In the unlikely case that your application do depend on that behavior, you
    can prevent the patch from being applied by setting
    `config.action_dispatch.allow_rack_multipart_encoding = true`.

    *Jean Boussier*

*   Fix `url_for` to leave out an optional part of a route when its value is a
    blank string, the same way it already does for `nil`.

    Before, the blank string ended up in the path, producing a URL the route
    itself cannot match:

    ```ruby
    get "(/locale/:locale)/products(/:id)", to: "products#show"

    url_for(controller: "products", action: "show", locale: "", id: 123)
    # Before: "/locale//products/123"
    # After:  "/products/123"
    ```

    Blank strings for required parameters behave as before.

    *Carl Dawson*

*   Fix path normalization to handle mixed-case percent-encoding.

    *Andrii Furmanets*

*   Avoid loading `ActionController::Live` early in initializer, and introduce
    `action_controller_live` load hook.

    *Adrianna Chang*

*   Set the browser binary when preloading the Selenium driver for system tests.

    Selenium 4.45 stopped setting it as a side effect of getting the driver path,
    causing tests to fail with "cannot find Chrome binary".

    *Titus Fortner*

*   Fix `Session::CacheStore` to not generate a new session after dropping the current one.

    *Kenta Ishizaki*

*   Parse all three HTTP-date formats in the `If-Modified-Since` request header.

    `If-Modified-Since` carries an HTTP-date, which RFC 9110 allows in any of
    three formats (IMF-fixdate, RFC 850, or asctime), and requires recipients to
    accept all three. The header was parsed with `Time.rfc2822`, which only
    accepts the IMF-fixdate format, and the parse failure was swallowed — so a
    conditional `GET` using an RFC 850 or asctime date silently failed to produce
    a `304 Not Modified` and re-sent the full response. It is now parsed with
    `Time.httpdate`, consistent with how `Last-Modified` and `Date` are read.

    *Kenta Ishizaki*

*   Fix response steam buffers compatibility with `IO.copy_stream`.

    `IO.copy_stream(src, response.stream)` raised `TypeError: no implicit
    conversion of Array into Integer` because `Buffer#write` returned the
    buffer array instead of an Integer (bytes written). Additionally, the
    written data could be silently corrupted because `IO.copy_stream`
    reuses its internal string buffer after `write` returns — storing a
    reference without `dup` meant the buffered content was later mutated.

    Both `ActionDispatch::Response::Buffer#write` and
    `ActionController::Live::Buffer#write` are affected.

    *Gabriel Quaresma*


## Rails 8.0.5.2 (November 03, 2026) ##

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

*   `ActionController::Parameters#each_key` returns `self` when given a block.

    It returned the internal `ActiveSupport::HashWithIndifferentAccess`, which
    does not respond to `permitted?`, so passing that return value to mass
    assignment skipped the Strong Parameters check. `each`, `each_pair` and
    `each_value` already return `self`.

    Document that `ActionController::Parameters#as_json` returns every
    parameter, permitted or not, in a hash that mass assignment does not check.

    [GHSA-wm3x-v3qw-4jh3]

    *Mike Dalessio*

## Rails 8.0.5.1 (July 29, 2026) ##

*   No changes.


## Rails 8.0.5 (March 24, 2026) ##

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

    *Eileen M. Uchitelle*


## Rails 8.0.4.1 (March 23, 2026) ##

*   No changes.


## Rails 8.0.4 (October 28, 2025) ##

*   Submit test requests using `as: :html` with `Content-Type: x-www-form-urlencoded`

    *Sean Doyle*


## Rails 8.0.3 (September 22, 2025) ##

*   URL helpers for engines mounted at the application root handle `SCRIPT_NAME` correctly.

    Fixed an issue where `SCRIPT_NAME` is not applied to paths generated for routes in an engine
    mounted at "/".

    *Mike Dalessio*

*   Fix `Rails.application.reload_routes!` from clearing almost all routes.

    When calling `Rails.application.reload_routes!` inside a middleware of
    a Rake task, it was possible under certain conditions that all routes would be cleared.
    If ran inside a middleware, this would result in getting a 404 on most page you visit.
    This issue was only happening in development.

    *Edouard Chin*

*   Address `rack 3.2` deprecations warnings.

    ```
    warning: Status code :unprocessable_entity is deprecated and will be removed in a future version of Rack.
    Please use :unprocessable_content instead.
    ```

    Rails API will transparently convert one into the other for the foreseeable future.

    *Earlopain*, *Jean Boussier*

*   Support hash-source in Content Security Policy.

    *madogiwa*

*   Always return empty body for HEAD requests in `PublicExceptions` and
    `DebugExceptions`.

    This is required by `Rack::Lint` (per RFC9110).

    *Hartley McGuire*


## Rails 8.0.2.1 (August 13, 2025) ##

*   No changes.

## Rails 8.0.2 (March 12, 2025) ##

*   Improve `with_routing` test helper to not rebuild the middleware stack.

    Otherwise some middleware configuration could be lost.

    *Édouard Chin*

*   Add resource name to the `ArgumentError` that's raised when invalid `:only` or `:except` options are given to `#resource` or `#resources`

    This makes it easier to locate the source of the problem, especially for routes drawn by gems.

    Before:
    ```
    :only and :except must include only [:index, :create, :new, :show, :update, :destroy, :edit], but also included [:foo, :bar]
    ```

    After:
    ```
    Route `resources :products` - :only and :except must include only [:index, :create, :new, :show, :update, :destroy, :edit], but also included [:foo, :bar]
    ```

    *Jeremy Green*

*   Fix `url_for` to handle `:path_params` gracefully when it's not a `Hash`.

    Prevents various security scanners from causing exceptions.

    *Martin Emde*

*   Fix `ActionDispatch::Executor` to unwrap exceptions like other error reporting middlewares.

    *Jean Boussier*


## Rails 8.0.1 (December 13, 2024) ##

*   Add `ActionDispatch::Request::Session#store` method to conform Rack spec.

    *Yaroslav*


## Rails 8.0.0.1 (December 10, 2024) ##

*   Add validation to content security policies to disallow spaces and semicolons.
    Developers should use multiple arguments, and different directive methods instead.

    [CVE-2024-54133]

    *Gannon McGibbon*


## Rails 8.0.0 (November 07, 2024) ##

*   No changes.


## Rails 8.0.0.rc2 (October 30, 2024) ##

*   Fix routes with `::` in the path.

    *Rafael Mendonça França*

*   Maintain Rack 2 parameter parsing behaviour.

    *Matthew Draper*


## Rails 8.0.0.rc1 (October 19, 2024) ##

*   Remove `Rails.application.config.action_controller.allow_deprecated_parameters_hash_equality`.

    *Rafael Mendonça França*

*   Improve `ActionController::TestCase` to expose a binary encoded `request.body`.

    The rack spec clearly states:

    > The input stream is an IO-like object which contains the raw HTTP POST data.
    > When applicable, its external encoding must be “ASCII-8BIT” and it must be opened in binary mode.

    Until now its encoding was generally UTF-8, which doesn't accurately reflect production
    behavior.

    *Jean Boussier*

*   Update `ActionController::AllowBrowser` to support passing method names to `:block`

    ```ruby
    class ApplicationController < ActionController::Base
      allow_browser versions: :modern, block: :handle_outdated_browser

      private
        def handle_outdated_browser
          render file: Rails.root.join("public/custom-error.html"), status: :not_acceptable
        end
    end
    ```

    *Sean Doyle*

*   Raise an `ArgumentError` when invalid `:only` or `:except` options are passed into `#resource` and `#resources`.

    *Joshua Young*

## Rails 8.0.0.beta1 (September 26, 2024) ##

*   Fix non-GET requests not updating cookies in `ActionController::TestCase`.

    *Jon Moss*, *Hartley McGuire*

*   Update `ActionController::Live` to use a thread-pool to reuse threads across requests.

    *Adam Renberg Tamm*

*   Introduce safer, more explicit params handling method with `params#expect` such that
    `params.expect(table: [ :attr ])` replaces `params.require(:table).permit(:attr)`

    Ensures params are filtered with consideration for the expected
    types of values, improving handling of params and avoiding ignorable
    errors caused by params tampering.

    ```ruby
    # If the url is altered to ?person=hacked
    # Before
    params.require(:person).permit(:name, :age, pets: [:name])
    # raises NoMethodError, causing a 500 and potential error reporting

    # After
    params.expect(person: [ :name, :age, pets: [[:name]] ])
    # raises ActionController::ParameterMissing, correctly returning a 400 error
    ```

    You may also notice the new double array `[[:name]]`. In order to
    declare when a param is expected to be an array of parameter hashes,
    this new double array syntax is used to explicitly declare an array.
    `expect` requires you to declare expected arrays in this way, and will
    ignore arrays that are passed when, for example, `pet: [:name]` is used.

    In order to preserve compatibility, `permit` does not adopt the new
    double array syntax and is therefore more permissive about unexpected
    types. Using `expect` everywhere is recommended.

    We suggest replacing `params.require(:person).permit(:name, :age)`
    with the direct replacement `params.expect(person: [:name, :age])`
    to prevent external users from manipulating params to trigger 500
    errors. A 400 error will be returned instead, using public/400.html

    Usage of `params.require(:id)` should likewise be replaced with
    `params.expect(:id)` which is designed to ensure that `params[:id]`
    is a scalar and not an array or hash, also requiring the param.

    ```ruby
    # Before
    User.find(params.require(:id)) # allows an array, altering behavior

    # After
    User.find(params.expect(:id)) # expect only returns non-blank permitted scalars (excludes Hash, Array, nil, "", etc)
    ```

    *Martin Emde*

*   System Testing: Disable Chrome's search engine choice by default in system tests.

    *glaszig*

*   Fix `Request#raw_post` raising `NoMethodError` when `rack.input` is `nil`.

    *Hartley McGuire*

*   Remove `racc` dependency by manually writing `ActionDispatch::Journey::Scanner`.

    *Gannon McGibbon*

*   Speed up `ActionDispatch::Routing::Mapper::Scope#[]` by merging frame hashes.

    *Gannon McGibbon*

*   Allow bots to ignore `allow_browser`.

    *Matthew Nguyen*

*   Deprecate drawing routes with multiple paths to make routing faster.
    You may use `with_options` or a loop to make drawing multiple paths easier.

    ```ruby
    # Before
    get "/users", "/other_path", to: "users#index"

    # After
    get "/users", to: "users#index"
    get "/other_path", to: "users#index"
    ```

    *Gannon McGibbon*

*   Make `http_cache_forever` use `immutable: true`

    *Nate Matykiewicz*

*   Add `config.action_dispatch.strict_freshness`.

    When set to `true`, the `ETag` header takes precedence over the `Last-Modified` header when both are present,
    as specified by RFC 7232, Section 6.

    Defaults to `false` to maintain compatibility with previous versions of Rails, but is enabled as part of
    Rails 8.0 defaults.

    *heka1024*

*   Support `immutable` directive in Cache-Control

    ```ruby
    expires_in 1.minute, public: true, immutable: true
    # Cache-Control: public, max-age=60, immutable
    ```

    *heka1024*

*   Add `:wasm_unsafe_eval` mapping for `content_security_policy`

    ```ruby
    # Before
    policy.script_src "'wasm-unsafe-eval'"

    # After
    policy.script_src :wasm_unsafe_eval
    ```

    *Joe Haig*

*   Add `display_capture` and `keyboard_map` in `permissions_policy`

    *Cyril Blaecke*

*   Add `connect` route helper.

    *Samuel Williams*

Please check [7-2-stable](https://github.com/rails/rails/blob/7-2-stable/actionpack/CHANGELOG.md) for previous changes.
