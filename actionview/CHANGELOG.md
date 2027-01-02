*   Treat `customelementregistry`, `disablepictureinpicture`,
    `disableremoteplayback`, `switch` and `webkitdirectory` as boolean
    attributes in the tag helpers.

    `tag.input(type: "file", webkitdirectory: false)` used to render
    `webkitdirectory="false"`, which turns the attribute on. `false` and `nil`
    now omit these attributes, and `true` renders `webkitdirectory="webkitdirectory"`,
    like the other boolean attributes.

    *Marco Roth*

*   Fix memory growing with every `render inline:`.

    Each inline template compiled a method with a new name, and Ruby never
    frees the Symbol a method is named with, so every inline render added a
    Symbol for the life of the process. Inline templates now reuse the method
    names of collected ones.

    *Vikash Agarwal*

*   Render `crossorigin: true` and `download: true` with an empty value, and
    omit the attributes for `false`, in the tag helpers.

    `download: true` used to suggest "true" as the filename, `download: false`
    still made the link a download, and `crossorigin: false` still made a CORS
    request. Strings and symbols render as is.

    ```ruby
    link_to "Report", "/report.pdf", download: true
    # Before: <a download="true" href="/report.pdf">Report</a>
    # After:  <a download="" href="/report.pdf">Report</a>

    image_tag "/logo.png", crossorigin: false
    # Before: <img crossorigin="false" src="/logo.png" />
    # After:  <img src="/logo.png" />
    ```

    `stylesheet_link_tag` and `javascript_include_tag` also leave
    `crossorigin` out of the preload `Link` header for `false`.

    *Rafael Mendonça França*

*   Render `popover: true` as `popover=""` and omit the attribute for `false`
    in the tag helpers.

    `tag.div(popover: true)` used to render `popover="true"`, an invalid value
    that browsers read as a manual popover instead of an auto one, and
    `popover: false` rendered `popover="false"`, which still made the element a
    popover. Strings and symbols such as `"manual"` or `:hint` render as is.

    Elements rendered with `popover: true` now get light dismiss and close
    other open auto popovers when shown, and those rendered with
    `popover: false` are no longer hidden popovers. CSS or
    JavaScript selecting `[popover="true"]` no longer matches them. Pass
    `popover: "manual"` to keep the previous behavior.

    *Clément Joubert*

*   Introduce `label_text` form helper

    Generate the text-only label contents for a field:

    ```ruby
    # Helper method
    label_text :article, :title # => "Title"

    # FormBuilder method
    fields model: @article do |form|
      form.label :title         # => "<label for=\"article_title\">Title</label>"
      form.label_text :title    # => "Title"
    end
    ```

    `label` with `value: false` now looks up its translation under the
    `false` key, the way `value: true` already did.

    *Sean Doyle*

*   Fix `token_list` and `class_names` raising `ArgumentError` on values whose
    HTML character references decode to invalid UTF-8.

    A value that holds a character reference to a surrogate code point, such as
    `&#xD800;`, was unescaped into an invalid byte sequence, and `token_list`
    then raised while splitting the value into tokens. Such a value is now kept
    as given and escaped on output, the same as `tag`'s `class` attribute
    already does.

    *Gannon McGibbon*

*   Fix threads and fibers started during a request changing the locale of the request.

    With i18n 1.15 and later, they inherit a copy of `ActionView::I18nProxy`,
    which still wrote locale changes into the request's I18n config and lookup context.
    They now have a locale of their own, for translations and for finding templates.

    *M Ibtehaj Nasar*, *Rafael Mendonça França*

*   Fix the `:ruby` render tracker skipping `render` calls that pass an option
    it doesn't recognize, like `cached:`, `locale:`, `variants:`, or `handlers:`,
    or that pass a double splat or a key that isn't a symbol.

    A `cache` block around such a call didn't change its digest when the
    rendered partial changed, so it kept serving the old fragment.

    *Jose Farias*

*   Fix an unused block warning when the default value of a strict local uses
    the safe navigation operator.

    *Shu Masuda*

*   Support `Set` values in class attributes and token lists.

    *Alexander Senko*

*   Implement `button_to` in terms of `form_tag`.

    Forms rendered by `button_to` include `[accept-charset="UTF-8"]` and
    render their hidden fields before the button, rather than after it.

    The `:form` option accepts the options supported by `form_tag`, such as
    `:multipart`.

    The `:method` option is case-insensitive, so `method: "DELETE"` renders a
    `_method` field and `method: "GET"` renders a `GET` form. Verbs other than
    `GET` and `POST` are passed through directly as the `_method` field's
    value, rather than only `PATCH`, `PUT`, and `DELETE`.

    *Sean Doyle*

*   Skip attribute names in tag helpers that are blank once converted to a
    string.

    A Symbol such as `:" "` is not blank, because `Symbol#blank?` is
    `Symbol#empty?`, so it reached the escaping step and produced an attribute
    with no name. The asset helpers symbolize their keys, so an ordinary String
    key reached the same place.

    [GHSA-68p9-83h6-5wpj]

    *Mike Dalessio*

*   Fix `strip_tags` to encode `"` and `'` in its output.

    `strip_tags` returns an `html_safe` string, but was not encoding quotation
    marks. The method now encodes all five HTML-significant characters (`&`,
    `<`, `>`, `"`, `'`), consistent with the existing `html_safe` convention.

    Output used outside HTML, such as in a text template or JSON, now contains
    `&quot;` and `&#39;` where it contained `"` and `'`. `CGI.unescapeHTML`
    decodes them.

    [GHSA-rq8q-p985-fjq7]

    *Mike Dalessio*

*   Escape the matched phrase before substituting it into `highlight`'s
    `:highlighter`.

    A match was copied into each `\1` of the highlighter as it appeared in
    the sanitized text, which keeps `"` and `'` as they are, so a match
    containing a quote ended a quoted attribute value such as the
    documented `'<a href="search?q=\1">\1</a>'` and added attributes of
    its own. Each substituted group now goes through
    `ERB::Util.html_escape_once`, so quotes in a match render as `&quot;`
    and `&#39;`. Only the numbered placeholders `\0` to `\9` are expanded,
    and a match never replaces the `>` that closes a tag.

    [GHSA-v6rj-xm57-3p59]

    *Jeremy Daer*

*   Require rails-html-sanitizer 1.7.2 or later.

    With the HTML5 sanitizer, Nokogiri before 1.19.5 left `<` and `>`
    unescaped in attribute values. `highlight` and `simple_format`, which
    edit the sanitized HTML as a string, could then turn markup inside an
    attribute value into live elements. rails-html-sanitizer 1.7.2 requires
    Loofah 2.25.3, which requires Nokogiri 1.19.5.

    [GHSA-2p2f-4rq4-gjwc]

    *Mike Dalessio*

*   Percent-encode `<`, `>`, whitespace and control characters in the `href`
    of `Link` header entries built by `preload_link_tag`, `stylesheet_link_tag`
    and `javascript_include_tag`.

    A URL containing `>` used to close the URI reference early, so the rest of
    the URL was parsed as extra link parameters or extra links. The HTML tag
    is unchanged.

    *Richard Desmarais*

*   Treat `alpha`, `headingreset`, `shadowrootclonable`,
    `shadowrootcustomelementregistry`, `shadowrootdelegatesfocus` and
    `shadowrootserializable` as boolean attributes in the tag helpers.

    `tag.template(shadowrootmode: "open", shadowrootdelegatesfocus: false)` used
    to render `shadowrootdelegatesfocus="false"`, which turns the attribute on.
    `false` and `nil` now omit these attributes, like the other boolean
    attributes.

    *Wleeaf*

*   Render a string or symbol value of the `hidden` attribute as is, so
    `tag.div(hidden: "until-found")` produces `hidden="until-found"` instead of
    `hidden="hidden"`. `true` and `false` still render `hidden="hidden"` and no
    attribute.

    *Wleeaf*

*   Fix the debug page for errors raised in view templates on Ruby 4.1.

    Ruby 4.1 builds prism into the interpreter as `Ruby::Prism`, and
    error_highlight accepts only its nodes. `ActionView::Template#spot` now
    uses `Ruby::Prism` when it is available instead of the prism gem.

    *Yasuo Honda*

*   Allow setting `config.action_view.erb_implementation` to `:herb` to
    compile HTML+ERB templates through Herb.

    With `config.load_defaults 8.2`, templates with the HTML format compile
    through Herb, an ERB implementation that parses HTML+ERB and reports
    structural problems, such as an unclosed tag, at compile time with their
    template location. Valid templates render the same output as with Erubi.
    All other template formats keep compiling through Erubi.

    Set `config.action_view.erb_implementation` to `:erubi` to continue to
    compile every template through Erubi.

    *Marco Roth*

*   Add a `herb:check` rake task to verify that the application's HTML+ERB
    templates compile through Herb.

    The task lists every template Herb rejects with its path and error, and
    exits with a non-zero status when there are any.

    *Marco Roth*

*   Allow `translate`'s (and `t`'s) `scope:` option to be resolved relative to
    the current template when it starts with a period, mirroring the existing
    behavior for the key argument.

    Calling `translate("bar", scope: ".foo")` from `posts/index.html.erb` is
    now equivalent to calling `translate("posts.index.foo.bar")`.

    *Ben Sheldon*

*   Join an Array `:accept` option with commas in `file_field_tag`.

    Previously, passing `accept: ["image/png", "image/gif"]` rendered
    `accept="image/png image/gif"`, while the HTML `accept` attribute is a
    comma-separated list. It now renders `accept="image/png,image/gif"`,
    matching the object-based `file_field`.

    *Kenta Ishizaki*

*   Fix partial path de-duplication when the controller and model namespaces
    overlap.

    When `prefix_partial_path_with_controller_namespace` is enabled, the
    controller namespace is merged into the model's partial path. The previous
    logic compared segments position by position and stopped at the first match,
    which dropped non-overlapping segments (e.g. `learning/quiz/extra` +
    `courses/quiz/questions` became `learning/courses/quiz/questions`) and failed
    to de-duplicate when the namespaces were not aligned (e.g.
    `learning/courses/quiz/questions` + `courses/quiz/questions` repeated
    `courses/quiz`). The overlap between the trailing controller segments and the
    leading model segments is now detected regardless of alignment.

    *Ben Younes*

*   `current_page?` matches HTTP QUERY requests
    ([RFC 10008](https://www.rfc-editor.org/rfc/rfc10008)) with
    `method: :query`. The default `method: :get` deliberately does not match
    QUERY.

    *Jeremy Daer*

*   Configuring ERB options is now to be made on the ActionView::Base class.

    The `ActionView::Template::Handlers::ERB` class is now private API. Applications
    that used to configure ERB options such as `escape_ignore_list` now need
    to do this on the `ActionView::Base` class or on the railtie `config.action_view`
    configuration.

    ```ruby
    ActionView::Base.erb_trim_mode = nil
    ActionView::Base.erb_implementation = ERB
    ActionView::Base.escape_ignore_list = ["text/csv"]
    ActionView::Base.strip_trailing_newlines = false
    ```

    *Edouard Chin*

*   Fix `search_field` raising `NameError` when passed `autosave: true`.

    *Hammad Khan*

*   Deprecate registering dependency trackers after application initialization.

    Calling `ActionView::DependencyTracker.register_tracker` after application initialization will
    raise a FrozenError in the next version of Rails.

    Instead, register trackers during application initialization, wrapped in a call to
    `ActiveSupport.on_load(:action_view)` to wait until Action View is available.

    *Étienne Barrié*

*   Extract `current_page?`, `button_to`, and `link_to` methods to
    `ActionView::Helpers::NavigationHelper`

    *Sean Doyle*

*   Accept `Date` and `Numeric` inputs in `relative_time_in_words`.

    Passing a `Date` or a `Numeric` raised `ArgumentError` instead of returning
    a distance string, unlike `distance_of_time_in_words` which accepts them.

    *Kenta Ishizaki*

*   Support endless and beginless ranges in `number_field_tag` and
    `range_field_tag`.

    Previously, passing an endless (`18..`) or beginless (`..10`) range as the
    `:in`/`:within` option raised `RangeError`. Now an endless range renders
    `min` without `max`, and a beginless range renders `max` without `min`,
    matching `number_field` and `range_field`.

    *Kenta Ishizaki*

*   Honor an explicit `value:` option in `color_field`, including `nil`.

    Previously, passing `value: nil` was ignored and the field still pre-filled
    from the model's stored color. Now an explicitly provided `value:` is
    honored, and the stored color is only used when no `value:` option is given.

    *Kenta Ishizaki*

*   Calling `safe_join` in a view no longer fallbacks to the `$,` global variable.

    Previously, calling `safe_join` would use `$,` by default to separate elements.
    Ruby has deprecated the usage of setting `$,` for more than 10 years and its usage
    in `safe_join` was never documented.

    If your application relied on this behaviour, make sure to explicitly pass the separator
    to `safe_join` as the default is now `nil` (no separation).

    *Edouard Chin*

*   Fix `ActionView::TestCase#render` to reset `rendered`.
    The behavior was changed when memoization was added in #51093. Now it once again conforms to the documentation.

    *Jeroen Versteeg*

*   Fix `FormBuilder#to_partial_path` returning `nil` for subclasses whose
    name does not end in `Builder`.

    *Kenta Ishizaki*

*   Fix `collection_radio_buttons` and `collection_check_boxes` generating
    a label `for` attribute that does not match the input `id` when a
    collection value is `nil`.

    *Kenta Ishizaki*

*   Pass render options and block to calls to `#render_in`

    ```ruby
    class Greeting
      def render_in(view_context, **)
        if block_given?
          view_context.render(html: yield)
        else
          view_context.render(inline: <<~ERB.strip, **)
            Hello <%= local_assigns[:name] || "World" %>
          ERB
        end
      end
    end

    render(Greeting.new)                                        # => "Hello, World"
    render(Greeting.new, name: "Local")                         # => "Hello, Local"
    render(renderable: Greeting.new, locals: { name: "Local" }) # => "Hello, Local"
    render(Greeting.new) { "Hello, Block" }                     # => "Hello, Block"
    ```

    *Sean Doyle*

*   Add `f.datalist` to `FormBuilder`

    Example:

        <%= form_with model: @post do |f| %>
           <%# Wire the input to the datalist using the same derived id: %>
           <%= f.text_field :country, list: f.field_id(:country, :datalist) %>
           <%= f.datalist  :country, ["Argentina", "Brazil", "Chile"] %>
        <% end %>

          Produces:
          <input list="post_country_datalist" type="text"
                 name="post[country]" id="post_country" />
          <datalist id="post_country_datalist">
            <option value="Argentina">Argentina</option>
            <option value="Brazil">Brazil</option>
            <option value="Chile">Chile</option>
          </datalist>

      *Tahsin Hasan*

*   Add `datalist_tag` to create `datalist` form elements.

    Example:

        datalist_tag('countries_datalist', ['Argentina', ['Brazil', { class: 'brazilian_option' }],
                     ['Chile', 'CL', { disabled: true }]], { class: 'sa-countries-sample' })
        => <datalist id="countries_datalist" class="sa-countries-sample">
             <option value="Argentina">Argentina</option>
             <option value="Brazil" class="brazilian_option">Brazil</option>
             <option value="CL" disabled="disabled">Chile</option>
           </datalist>

    *Willian Gustavo Veiga*

*   Render `Hash` and keyword options as dasherized HTML attributes

    ```ruby
    tag.button "POST to /clicked", hx: { post: "/clicked", swap: :outerHTML, data: { json: true } }

    # => <button hx-post="/clicked" hx-swap="outerHTML" hx-data="{&quot;json&quot;:true}">POST to /clicked</button>
    ```

    *Sean Doyle*

*   `ViewReloader#deactivate` removes the `file_system_resolver_hooks` callback
    so forked processes that clear reloaders no longer trigger filesystem scans
    on every `prepend_view_path`.

    *Dave Ariens*

*   Defer the View watcher build until view paths are actually registered.

    *Hugo Vacher*

*   Skip blank attribute names in tag helpers to avoid generating invalid HTML.

    *Mike Dalessio*

*   Fix tag parameter content being overwritten instead of combined with tag block content.
    Before `tag.div("Hello ") { "World" }` would just return `<div>World</div>`, now it returns `<div>Hello World</div>`.

    *DHH*

*   Add ability to pass a block when rendering collection. The block will be executed for each rendered element in the collection.

    *Vincent Robert*

*   Add `key:` and `expires_in:` options under `cached:` to `render` when used with `collection:`

    *Jarrett Lusso*

Please check [8-1-stable](https://github.com/rails/rails/blob/8-1-stable/actionview/CHANGELOG.md) for previous changes.
