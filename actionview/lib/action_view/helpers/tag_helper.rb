# frozen_string_literal: true

require "active_support/code_generator"
require "active_support/core_ext/enumerable"
require "active_support/core_ext/string/output_safety"
require "active_support/core_ext/string/inflections"
require "action_view/helpers/capture_helper"
require "action_view/helpers/output_safety_helper"

module ActionView
  module Helpers # :nodoc:
    # Action View Tag \Helpers
    # ========================
    #
    # Provides methods to generate HTML tags programmatically both as a modern
    # HTML5 compliant builder style and legacy XHTML compliant tags.
    module TagHelper
      include CaptureHelper
      include OutputSafetyHelper

      BOOLEAN_ATTRIBUTES = %w(allowfullscreen allowpaymentrequest alpha async
                              autofocus autoplay checked compact controls declare
                              default defaultchecked defaultmuted defaultselected
                              defer disabled enabled formnovalidate headingreset
                              hidden indeterminate inert ismap itemscope loop
                              multiple muted nohref nomodule noresize noshade
                              novalidate nowrap open pauseonexit playsinline
                              readonly required reversed scoped seamless selected
                              shadowrootclonable shadowrootcustomelementregistry
                              shadowrootdelegatesfocus shadowrootserializable
                              sortable truespeed typemustmatch visible).to_set

      BOOLEAN_ATTRIBUTES.merge(BOOLEAN_ATTRIBUTES.map(&:to_sym))
      BOOLEAN_ATTRIBUTES.freeze

      ARIA_PREFIXES = ["aria", :aria].to_set.freeze
      DATA_PREFIXES = ["data", :data].to_set.freeze
      CLASS_PREFIXES = ["class", :class].to_set.freeze
      EMPTY_VALUE_ATTRIBUTES = ["crossorigin", :crossorigin, "download", :download, "popover", :popover].to_set.freeze

      TAG_TYPES = {} # rubocop:disable Style/MutableConstant
      TAG_TYPES.merge! BOOLEAN_ATTRIBUTES.index_with(:boolean)
      TAG_TYPES.merge! DATA_PREFIXES.index_with(:data)
      TAG_TYPES.merge! ARIA_PREFIXES.index_with(:aria)
      TAG_TYPES.merge! CLASS_PREFIXES.index_with(:class)
      TAG_TYPES.merge! EMPTY_VALUE_ATTRIBUTES.index_with(:empty_value)
      TAG_TYPES.freeze

      PRE_CONTENT_STRINGS = {
        textarea: "\n",
        "textarea" => "\n",
      }.freeze

      # Action View Tag Builder
      # =======================
      #
      # Returns an HTML tag.
      #
      # Builds HTML5 compliant tags with a tag proxy. Every tag can be built with:
      #
      # ```
      # tag.<tag name>(optional content, options)
      # ```
      #
      # where tag name can be e.g. `br`, `div`, `section`, `article`, or any tag really.
      # To render an HTML custom element, replace the `-` in the tag's name
      # with `_`. For example:
      #
      # ```
      # tag.turbo_frame id: "a-turbo-frame"
      #
      # # => <turbo-frame id="a-turbo-frame"></turbo-frame>
      # ```
      #
      # #### Passing content
      #
      # Tags can pass content to embed within it:
      #
      # ```
      # tag.h1 'All titles fit to print' # => <h1>All titles fit to print</h1>
      #
      # tag.div tag.p('Hello world!')  # => <div><p>Hello world!</p></div>
      # ```
      #
      # Content can also be captured with a block, which is useful in templates:
      #
      # ```
      # <%= tag.p do %>
      #   The next great American novel starts here.
      # <% end %>
      # # => <p>The next great American novel starts here.</p>
      # ```
      #
      # #### Options
      #
      # Use symbol keyed options to add attributes to the generated tag.
      #
      # ```
      # tag.section class: %w( kitties puppies )
      # # => <section class="kitties puppies"></section>
      #
      # tag.section id: dom_id(@post)
      # # => <section id="<generated dom id>"></section>
      # ```
      #
      # Pass `true` for any attributes that can render with no values, like `disabled` and `readonly`.
      #
      # ```
      # tag.input type: 'text', disabled: true
      # # => <input type="text" disabled="disabled">
      # ```
      #
      # HTML5 `data-*` and `aria-*` attributes can be set with a
      # single `data` or `aria` key pointing to a hash of sub-attributes.
      #
      # To play nicely with JavaScript conventions, sub-attributes are dasherized.
      #
      # ```
      # tag.article data: { user_id: 123 }
      # # => <article data-user-id="123"></article>
      # ```
      #
      # Thus `data-user-id` can be accessed as `dataset.userId`.
      #
      # Data attribute values are encoded to JSON, with the exception of strings, symbols, and
      # BigDecimals.
      # This may come in handy when using jQuery's HTML5-aware `.data()`
      # from 1.4.3.
      #
      # ```
      # tag.div data: { city_state: %w( Chicago IL ) }
      # # => <div data-city-state="[&quot;Chicago&quot;,&quot;IL&quot;]"></div>
      # ```
      #
      # In addition to `:data` and `:aria`, nest sub-attribute
      # hashes for any keys:
      #
      # ```
      # tag.button "POST to /clicked", hx: { post: "/clicked", swap: :outerHTML }
      #
      # # => <button hx-post="/clicked" hx-swap="outerHTML">POST to /clicked</button>
      # ```
      #
      # The generated tag names and attributes are escaped by default. This can be disabled using
      # `escape`.
      #
      # ```
      # tag.img src: 'open & shut.png'
      # # => <img src="open &amp; shut.png">
      #
      # tag.img src: 'open & shut.png', escape: false
      # # => <img src="open & shut.png">
      # ```
      #
      # The tag builder respects
      # [HTML5 void elements](https://www.w3.org/TR/html5/syntax.html#void-elements)
      # if no content is passed, and omits closing tags for those elements.
      #
      # ```
      # # A standard element:
      # tag.div # => <div></div>
      #
      # # A void element:
      # tag.br  # => <br>
      # ```
      #
      # Note that when using the block form options should be wrapped in
      # parenthesis.
      #
      # ```
      # <%= tag.a(href: "/about", class: "font-bold") do %>
      #   About the author
      # <% end %>
      # # => <a href="/about" class="font-bold">About the author</a>
      # ```
      #
      # ### Building HTML attributes
      #
      # Transforms a Hash into HTML attributes, ready to be interpolated into
      # ERB. Includes or omits boolean attributes based on their truthiness.
      # Transforms keys nested within
      # `aria:` or `data:` objects into `aria-` and `data-`
      # prefixed attributes:
      #
      # ```
      # <input <%= tag.attributes(type: :text, aria: { label: "Search" }) %>>
      # # => <input type="text" aria-label="Search">
      #
      # <button <%= tag.attributes id: "call-to-action", disabled: false, aria: { expanded: false } %> class="primary">Get Started!</button>
      # # => <button id="call-to-action" aria-expanded="false" class="primary">Get Started!</button>
      # ```
      class TagBuilder
        ##
        # :method: area
        #
        # :call-seq: area(content = nil, **options, &block)
        #
        # Renders a void area HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: base
        #
        # :call-seq: base(content = nil, escape: true, **options, &block)
        #
        # Renders a void base HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: br
        #
        # :call-seq: br(content = nil, escape: true, **options, &block)
        #
        # Renders a void br HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: col
        #
        # :call-seq: col(content = nil, escape: true, **options, &block)
        #
        # Renders a void col HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: embed
        #
        # :call-seq: embed(content = nil, escape: true, **options, &block)
        #
        # Renders a void embed HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: hr
        #
        # :call-seq: hr(content = nil, escape: true, **options, &block)
        #
        # Renders a void hr HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: img
        #
        # :call-seq: img(content = nil, escape: true, **options, &block)
        #
        # Renders a void img HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: input
        #
        # :call-seq: input(content = nil, escape: true, **options, &block)
        #
        # Renders a void input HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: keygen
        #
        # :call-seq: keygen(content = nil, escape: true, **options, &block)
        #
        # Renders a void keygen HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: link
        #
        # :call-seq: link(content = nil, escape: true, **options, &block)
        #
        # Renders a void link HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: meta
        #
        # :call-seq: meta(content = nil, escape: true, **options, &block)
        #
        # Renders a void meta HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: source
        #
        # :call-seq: source(content = nil, escape: true, **options, &block)
        #
        # Renders a void source HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: track
        #
        # :call-seq: track(content = nil, escape: true, **options, &block)
        #
        # Renders a void track HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: wbr
        #
        # :call-seq: wbr(content = nil, escape: true, **options, &block)
        #
        # Renders a void wbr HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: animate
        #
        # :call-seq: animate(content = nil, escape: true, **options, &block)
        #
        # Renders a self-closing animate HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: animate_motion
        #
        # :call-seq: animate_motion(content = nil, escape: true, **options, &block)
        #
        # Renders a self-closing animateMotion HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: animate_transform
        #
        # :call-seq: animate_transform(content = nil, escape: true, **options, &block)
        #
        # Renders a self-closing animateTransform HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: circle
        #
        # :call-seq: circle(content = nil, escape: true, **options, &block)
        #
        # Renders a self-closing circle HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: ellipse
        #
        # :call-seq: ellipse(content = nil, escape: true, **options, &block)
        #
        # Renders a self-closing ellipse HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: line
        #
        # :call-seq: line(content = nil, escape: true, **options, &block)
        #
        # Renders a self-closing line HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: path
        #
        # :call-seq: path(content = nil, escape: true, **options, &block)
        #
        # Renders a self-closing path HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: polygon
        #
        # :call-seq: polygon(content = nil, escape: true, **options, &block)
        #
        # Renders a self-closing polygon HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: polyline
        #
        # :call-seq: polyline(content = nil, escape: true, **options, &block)
        #
        # Renders a self-closing polyline HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: rect
        #
        # :call-seq: rect(content = nil, escape: true, **options, &block)
        #
        # Renders a self-closing rect HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: set
        #
        # :call-seq: set(content = nil, escape: true, **options, &block)
        #
        # Renders a self-closing set HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: stop
        #
        # :call-seq: stop(content = nil, escape: true, **options, &block)
        #
        # Renders a self-closing stop HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: use
        #
        # :call-seq: use(content = nil, escape: true, **options, &block)
        #
        # Renders a self-closing use HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: view
        #
        # :call-seq: view(content = nil, escape: true, **options, &block)
        #
        # Renders a self-closing view HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: a
        #
        # :call-seq: a(content = nil, escape: true, **options, &block)
        #
        # Renders an a HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: abbr
        #
        # :call-seq: abbr(content = nil, escape: true, **options, &block)
        #
        # Renders a abbr HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: address
        #
        # :call-seq: address(content = nil, escape: true, **options, &block)
        #
        # Renders an address HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: article
        #
        # :call-seq: article(content = nil, escape: true, **options, &block)
        #
        # Renders an article HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: aside
        #
        # :call-seq: aside(content = nil, escape: true, **options, &block)
        #
        # Renders an aside HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: audio
        #
        # :call-seq: audio(content = nil, escape: true, **options, &block)
        #
        # Renders an audio HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: b
        #
        # :call-seq: b(content = nil, escape: true, **options, &block)
        #
        # Renders a b HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: bdi
        #
        # :call-seq: bdi(content = nil, escape: true, **options, &block)
        #
        # Renders a bdi HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: bdo
        #
        # :call-seq: bdo(content = nil, escape: true, **options, &block)
        #
        # Renders a bdo HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: blockquote
        #
        # :call-seq: blockquote(content = nil, escape: true, **options, &block)
        #
        # Renders a blockquote HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: body
        #
        # :call-seq: body(content = nil, escape: true, **options, &block)
        #
        # Renders a body HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: button
        #
        # :call-seq: button(content = nil, escape: true, **options, &block)
        #
        # Renders a button HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: canvas
        #
        # :call-seq: canvas(content = nil, escape: true, **options, &block)
        #
        # Renders a canvas HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: caption
        #
        # :call-seq: caption(content = nil, escape: true, **options, &block)
        #
        # Renders a caption HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: cite
        #
        # :call-seq: cite(content = nil, escape: true, **options, &block)
        #
        # Renders a cite HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: code
        #
        # :call-seq: code(content = nil, escape: true, **options, &block)
        #
        # Renders a code HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: colgroup
        #
        # :call-seq: colgroup(content = nil, escape: true, **options, &block)
        #
        # Renders a colgroup HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: data
        #
        # :call-seq: data(content = nil, escape: true, **options, &block)
        #
        # Renders a data HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: datalist
        #
        # :call-seq: datalist(content = nil, escape: true, **options, &block)
        #
        # Renders a datalist HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: dd
        #
        # :call-seq: dd(content = nil, escape: true, **options, &block)
        #
        # Renders a dd HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: del
        #
        # :call-seq: del(content = nil, escape: true, **options, &block)
        #
        # Renders a del HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: details
        #
        # :call-seq: details(content = nil, escape: true, **options, &block)
        #
        # Renders a details HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: dfn
        #
        # :call-seq: dfn(content = nil, escape: true, **options, &block)
        #
        # Renders a dfn HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: dialog
        #
        # :call-seq: dialog(content = nil, escape: true, **options, &block)
        #
        # Renders a dialog HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: div
        #
        # :call-seq: div(content = nil, escape: true, **options, &block)
        #
        # Renders a div HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: dl
        #
        # :call-seq: dl(content = nil, escape: true, **options, &block)
        #
        # Renders a dl HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: dt
        #
        # :call-seq: dt(content = nil, escape: true, **options, &block)
        #
        # Renders a dt HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: em
        #
        # :call-seq: em(content = nil, escape: true, **options, &block)
        #
        # Renders an em HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: fieldset
        #
        # :call-seq: fieldset(content = nil, escape: true, **options, &block)
        #
        # Renders a fieldset HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: figcaption
        #
        # :call-seq: figcaption(content = nil, escape: true, **options, &block)
        #
        # Renders a figcaption HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: figure
        #
        # :call-seq: figure(content = nil, escape: true, **options, &block)
        #
        # Renders a figure HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: footer
        #
        # :call-seq: footer(content = nil, escape: true, **options, &block)
        #
        # Renders a footer HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: form
        #
        # :call-seq: form(content = nil, escape: true, **options, &block)
        #
        # Renders a form HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: h1
        #
        # :call-seq: h1(content = nil, escape: true, **options, &block)
        #
        # Renders an h1 HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: h2
        #
        # :call-seq: h2(content = nil, escape: true, **options, &block)
        #
        # Renders an h2 HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: h3
        #
        # :call-seq: h3(content = nil, escape: true, **options, &block)
        #
        # Renders an h3 HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: h4
        #
        # :call-seq: h4(content = nil, escape: true, **options, &block)
        #
        # Renders an h4 HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: h5
        #
        # :call-seq: h5(content = nil, escape: true, **options, &block)
        #
        # Renders an h5 HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: h6
        #
        # :call-seq: h6(content = nil, escape: true, **options, &block)
        #
        # Renders an h6 HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: head
        #
        # :call-seq: head(content = nil, escape: true, **options, &block)
        #
        # Renders a head HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: header
        #
        # :call-seq: header(content = nil, escape: true, **options, &block)
        #
        # Renders a header HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: hgroup
        #
        # :call-seq: hgroup(content = nil, escape: true, **options, &block)
        #
        # Renders an hgroup HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: html
        #
        # :call-seq: html(content = nil, escape: true, **options, &block)
        #
        # Renders an html HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: i
        #
        # :call-seq: i(content = nil, escape: true, **options, &block)
        #
        # Renders an i HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: iframe
        #
        # :call-seq: iframe(content = nil, escape: true, **options, &block)
        #
        # Renders an iframe HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: ins
        #
        # :call-seq: ins(content = nil, escape: true, **options, &block)
        #
        # Renders an ins HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: kbd
        #
        # :call-seq: kbd(content = nil, escape: true, **options, &block)
        #
        # Renders a kbd HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: label
        #
        # :call-seq: label(content = nil, escape: true, **options, &block)
        #
        # Renders a label HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: legend
        #
        # :call-seq: legend(content = nil, escape: true, **options, &block)
        #
        # Renders a legend HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: li
        #
        # :call-seq: li(content = nil, escape: true, **options, &block)
        #
        # Renders an li HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: main
        #
        # :call-seq: main(content = nil, escape: true, **options, &block)
        #
        # Renders a main HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: map
        #
        # :call-seq: map(content = nil, escape: true, **options, &block)
        #
        # Renders a map HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: mark
        #
        # :call-seq: mark(content = nil, escape: true, **options, &block)
        #
        # Renders a mark HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: menu
        #
        # :call-seq: menu(content = nil, escape: true, **options, &block)
        #
        # Renders a menu HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: meter
        #
        # :call-seq: meter(content = nil, escape: true, **options, &block)
        #
        # Renders a meter HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: nav
        #
        # :call-seq: nav(content = nil, escape: true, **options, &block)
        #
        # Renders a nav HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: noscript
        #
        # :call-seq: noscript(content = nil, escape: true, **options, &block)
        #
        # Renders a noscript HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: object
        #
        # :call-seq: object(content = nil, escape: true, **options, &block)
        #
        # Renders an object HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: ol
        #
        # :call-seq: ol(content = nil, escape: true, **options, &block)
        #
        # Renders an ol HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: optgroup
        #
        # :call-seq: optgroup(content = nil, escape: true, **options, &block)
        #
        # Renders an optgroup HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: option
        #
        # :call-seq: option(content = nil, escape: true, **options, &block)
        #
        # Renders an option HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: output
        #
        # :call-seq: output(content = nil, escape: true, **options, &block)
        #
        # Renders an output HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: p
        #
        # :call-seq: p(content = nil, escape: true, **options, &block)
        #
        # Renders a p HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: picture
        #
        # :call-seq: picture(content = nil, escape: true, **options, &block)
        #
        # Renders a picture HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: portal
        #
        # :call-seq: portal(content = nil, escape: true, **options, &block)
        #
        # Renders a portal HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: pre
        #
        # :call-seq: pre(content = nil, escape: true, **options, &block)
        #
        # Renders a pre HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: progress
        #
        # :call-seq: progress(content = nil, escape: true, **options, &block)
        #
        # Renders a progress HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: q
        #
        # :call-seq: q(content = nil, escape: true, **options, &block)
        #
        # Renders a q HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: rp
        #
        # :call-seq: rp(content = nil, escape: true, **options, &block)
        #
        # Renders an rp HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: rt
        #
        # :call-seq: rt(content = nil, escape: true, **options, &block)
        #
        # Renders an rt HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: ruby
        #
        # :call-seq: ruby(content = nil, escape: true, **options, &block)
        #
        # Renders a ruby HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: s
        #
        # :call-seq: s(content = nil, escape: true, **options, &block)
        #
        # Renders an s HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: samp
        #
        # :call-seq: samp(content = nil, escape: true, **options, &block)
        #
        # Renders a samp HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: script
        #
        # :call-seq: script(content = nil, escape: true, **options, &block)
        #
        # Renders a script HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: search
        #
        # :call-seq: search(content = nil, escape: true, **options, &block)
        #
        # Renders a search HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: section
        #
        # :call-seq: section(content = nil, escape: true, **options, &block)
        #
        # Renders a section HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: select
        #
        # :call-seq: select(content = nil, escape: true, **options, &block)
        #
        # Renders a select HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: slot
        #
        # :call-seq: slot(content = nil, escape: true, **options, &block)
        #
        # Renders a slot HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: small
        #
        # :call-seq: small(content = nil, escape: true, **options, &block)
        #
        # Renders a small HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: span
        #
        # :call-seq: span(content = nil, escape: true, **options, &block)
        #
        # Renders a span HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: strong
        #
        # :call-seq: strong(content = nil, escape: true, **options, &block)
        #
        # Renders a strong HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: style
        #
        # :call-seq: style(content = nil, escape: true, **options, &block)
        #
        # Renders a style HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: sub
        #
        # :call-seq: sub(content = nil, escape: true, **options, &block)
        #
        # Renders a sub HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: summary
        #
        # :call-seq: summary(content = nil, escape: true, **options, &block)
        #
        # Renders a summary HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: sup
        #
        # :call-seq: sup(content = nil, escape: true, **options, &block)
        #
        # Renders a sup HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: table
        #
        # :call-seq: table(content = nil, escape: true, **options, &block)
        #
        # Renders a table HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: tbody
        #
        # :call-seq: tbody(content = nil, escape: true, **options, &block)
        #
        # Renders a tbody HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: td
        #
        # :call-seq: td(content = nil, escape: true, **options, &block)
        #
        # Renders a td HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: template
        #
        # :call-seq: template(content = nil, escape: true, **options, &block)
        #
        # Renders a template HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: textarea
        #
        # :call-seq: textarea(content = nil, escape: true, **options, &block)
        #
        # Renders a textarea HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: tfoot
        #
        # :call-seq: tfoot(content = nil, escape: true, **options, &block)
        #
        # Renders a tfoot HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: th
        #
        # :call-seq: th(content = nil, escape: true, **options, &block)
        #
        # Renders a th HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: thead
        #
        # :call-seq: thead(content = nil, escape: true, **options, &block)
        #
        # Renders a thead HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: time
        #
        # :call-seq: time(content = nil, escape: true, **options, &block)
        #
        # Renders a time HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: title
        #
        # :call-seq: title(content = nil, escape: true, **options, &block)
        #
        # Renders a title HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: tr
        #
        # :call-seq: tr(content = nil, escape: true, **options, &block)
        #
        # Renders a tr HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: u
        #
        # :call-seq: u(content = nil, escape: true, **options, &block)
        #
        # Renders a u HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: ul
        #
        # :call-seq: ul(content = nil, escape: true, **options, &block)
        #
        # Renders a ul HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: var
        #
        # :call-seq: var(content = nil, escape: true, **options, &block)
        #
        # Renders a var HTML element
        #
        # Refer to the class documentation for more details.

        ##
        # :method: video
        #
        # :call-seq: video(content = nil, escape: true, **options, &block)
        #
        # Renders a video HTML element
        #
        # Refer to the class documentation for more details.

        def self.define_element(name, code_generator:, method_name: name) # :nodoc:
          return if method_defined?(name)

          code_generator.class_eval do |batch|
            batch << "\n" <<
              "def #{method_name}(content = nil, escape: true, **options, &block)" <<
              "  tag_string(#{name.inspect}, options, content, escape: escape, &block)" <<
              "end"
          end
        end

        def self.define_void_element(name, code_generator:, method_name: name) # :nodoc:
          code_generator.class_eval do |batch|
            batch << "\n" <<
              "def #{method_name}(escape: true, **options, &block)" <<
              "  self_closing_tag_string(#{name.inspect}, options, escape, '>')" <<
              "end"
          end
        end

        def self.define_self_closing_element(name, code_generator:, method_name: name) # :nodoc:
          code_generator.class_eval do |batch|
            batch << "\n" <<
              "def #{method_name}(content = nil, escape: true, **options, &block)" <<
              "  if content || block" <<
              "    tag_string(#{name.inspect}, options, content, escape: escape, &block)" <<
              "  else" <<
              "   self_closing_tag_string(#{name.inspect}, options, escape)" <<
              "  end" <<
              "end"
          end
        end

        ActiveSupport::CodeGenerator.batch(self, __FILE__, __LINE__) do |code_generator|
          define_void_element :area, code_generator: code_generator
          define_void_element :base, code_generator: code_generator
          define_void_element :br, code_generator: code_generator
          define_void_element :col, code_generator: code_generator
          define_void_element :embed, code_generator: code_generator
          define_void_element :hr, code_generator: code_generator
          define_void_element :img, code_generator: code_generator
          define_void_element :input, code_generator: code_generator
          define_void_element :keygen, code_generator: code_generator
          define_void_element :link, code_generator: code_generator
          define_void_element :meta, code_generator: code_generator
          define_void_element :source, code_generator: code_generator
          define_void_element :track, code_generator: code_generator
          define_void_element :wbr, code_generator: code_generator

          define_self_closing_element :animate, code_generator: code_generator
          define_self_closing_element :animateMotion, code_generator: code_generator, method_name: :animate_motion
          define_self_closing_element :animateTransform, code_generator: code_generator, method_name: :animate_transform
          define_self_closing_element :circle, code_generator: code_generator
          define_self_closing_element :ellipse, code_generator: code_generator
          define_self_closing_element :line, code_generator: code_generator
          define_self_closing_element :path, code_generator: code_generator
          define_self_closing_element :polygon, code_generator: code_generator
          define_self_closing_element :polyline, code_generator: code_generator
          define_self_closing_element :rect, code_generator: code_generator
          define_self_closing_element :set, code_generator: code_generator
          define_self_closing_element :stop, code_generator: code_generator
          define_self_closing_element :use, code_generator: code_generator
          define_self_closing_element :view, code_generator: code_generator

          define_element :a, code_generator: code_generator
          define_element :abbr, code_generator: code_generator
          define_element :address, code_generator: code_generator
          define_element :article, code_generator: code_generator
          define_element :aside, code_generator: code_generator
          define_element :audio, code_generator: code_generator
          define_element :b, code_generator: code_generator
          define_element :bdi, code_generator: code_generator
          define_element :bdo, code_generator: code_generator
          define_element :blockquote, code_generator: code_generator
          define_element :body, code_generator: code_generator
          define_element :button, code_generator: code_generator
          define_element :canvas, code_generator: code_generator
          define_element :caption, code_generator: code_generator
          define_element :cite, code_generator: code_generator
          define_element :code, code_generator: code_generator
          define_element :colgroup, code_generator: code_generator
          define_element :data, code_generator: code_generator
          define_element :datalist, code_generator: code_generator
          define_element :dd, code_generator: code_generator
          define_element :del, code_generator: code_generator
          define_element :details, code_generator: code_generator
          define_element :dfn, code_generator: code_generator
          define_element :dialog, code_generator: code_generator
          define_element :div, code_generator: code_generator
          define_element :dl, code_generator: code_generator
          define_element :dt, code_generator: code_generator
          define_element :em, code_generator: code_generator
          define_element :fieldset, code_generator: code_generator
          define_element :figcaption, code_generator: code_generator
          define_element :figure, code_generator: code_generator
          define_element :footer, code_generator: code_generator
          define_element :form, code_generator: code_generator
          define_element :h1, code_generator: code_generator
          define_element :h2, code_generator: code_generator
          define_element :h3, code_generator: code_generator
          define_element :h4, code_generator: code_generator
          define_element :h5, code_generator: code_generator
          define_element :h6, code_generator: code_generator
          define_element :head, code_generator: code_generator
          define_element :header, code_generator: code_generator
          define_element :hgroup, code_generator: code_generator
          define_element :html, code_generator: code_generator
          define_element :i, code_generator: code_generator
          define_element :iframe, code_generator: code_generator
          define_element :ins, code_generator: code_generator
          define_element :kbd, code_generator: code_generator
          define_element :label, code_generator: code_generator
          define_element :legend, code_generator: code_generator
          define_element :li, code_generator: code_generator
          define_element :main, code_generator: code_generator
          define_element :map, code_generator: code_generator
          define_element :mark, code_generator: code_generator
          define_element :menu, code_generator: code_generator
          define_element :meter, code_generator: code_generator
          define_element :nav, code_generator: code_generator
          define_element :noscript, code_generator: code_generator
          define_element :object, code_generator: code_generator
          define_element :ol, code_generator: code_generator
          define_element :optgroup, code_generator: code_generator
          define_element :option, code_generator: code_generator
          define_element :output, code_generator: code_generator
          define_element :p, code_generator: code_generator
          define_element :picture, code_generator: code_generator
          define_element :portal, code_generator: code_generator
          define_element :pre, code_generator: code_generator
          define_element :progress, code_generator: code_generator
          define_element :q, code_generator: code_generator
          define_element :rp, code_generator: code_generator
          define_element :rt, code_generator: code_generator
          define_element :ruby, code_generator: code_generator
          define_element :s, code_generator: code_generator
          define_element :samp, code_generator: code_generator
          define_element :script, code_generator: code_generator
          define_element :search, code_generator: code_generator
          define_element :section, code_generator: code_generator
          define_element :select, code_generator: code_generator
          define_element :slot, code_generator: code_generator
          define_element :small, code_generator: code_generator
          define_element :span, code_generator: code_generator
          define_element :strong, code_generator: code_generator
          define_element :style, code_generator: code_generator
          define_element :sub, code_generator: code_generator
          define_element :summary, code_generator: code_generator
          define_element :sup, code_generator: code_generator
          define_element :table, code_generator: code_generator
          define_element :tbody, code_generator: code_generator
          define_element :td, code_generator: code_generator
          define_element :template, code_generator: code_generator
          define_element :textarea, code_generator: code_generator
          define_element :tfoot, code_generator: code_generator
          define_element :th, code_generator: code_generator
          define_element :thead, code_generator: code_generator
          define_element :time, code_generator: code_generator
          define_element :title, code_generator: code_generator
          define_element :tr, code_generator: code_generator
          define_element :u, code_generator: code_generator
          define_element :ul, code_generator: code_generator
          define_element :var, code_generator: code_generator
          define_element :video, code_generator: code_generator
        end

        def initialize(view_context) # :nodoc:
          @view_context = view_context
        end

        # Transforms a Hash into HTML Attributes, ready to be interpolated into
        # ERB.
        #
        # Includes or omits boolean attributes based on their truthiness.
        # Transforms keys nested within
        # `aria:` or `data:` objects into `aria-` and `data-`
        # prefixed attributes:
        #
        # ```
        # <input <%= tag.attributes(type: :text, aria: { label: "Search" }) %> >
        # # => <input type="text" aria-label="Search">
        #
        # <button <%= tag.attributes id: "call_to_action", disabled: false, aria: { expanded: false } %>>Get Started!</button>
        # # => <button id="call_to_action" aria-expanded="false">Get Started!</button>
        # ```
        def attributes(attributes = nil)
          tag_options(attributes.to_h).to_s.strip.html_safe
        end

        def content_tag_string(name, content, options, escape = true) # :nodoc:
          tag_options = tag_options(options, escape) if options

          if escape && content.present?
            content = ERB::Util.unwrapped_html_escape(content)
          end
          # Freezing first lets the SafeBuffer share this string's contents, instead
          # of Ruby allocating a hidden string for both to share.
          "<#{name}#{tag_options}>#{PRE_CONTENT_STRINGS[name]}#{content}</#{name}>".freeze.html_safe
        end

        SAFE_XML_NAME_RE = /\A[@:a-zA-Z_][@:a-zA-Z0-9_.-]*\z/
        SAFE_XML_FOLLOWING_RE = /\A[@:a-zA-Z0-9_.-]+\z/
        private_constant :SAFE_XML_NAME_RE, :SAFE_XML_FOLLOWING_RE

        def tag_options(options, escape = true) # :nodoc:
          return if options.blank?
          output = +""
          sep    = " "
          options.each_pair do |key, value|
            name =
              case key
              when Symbol
                key.name
              when String
                key
              else
                next if key.blank?
                key.to_s
              end
            next if name.blank?

            type = TAG_TYPES[key]
            if type != :aria && type != :class && value.is_a?(Hash)
              value.each_pair do |k, v|
                next if v.nil?

                nested_name =
                  case k
                  when Symbol
                    k.name
                  when String
                    k
                  else
                    next if k.blank?
                    k.to_s
                  end
                next if nested_name.blank?

                output << sep
                append_prefix_tag_option(output, name, nested_name, v, escape)
              end
            elsif type == :aria && value.is_a?(Hash)
              value.each_pair do |k, v|
                next if v.nil?

                nested_name =
                  case k
                  when Symbol
                    k.name
                  when String
                    k
                  else
                    next if k.blank?
                    k.to_s
                  end
                next if nested_name.blank?

                case v
                when Array, Hash
                  tokens = TagHelper.build_tag_values(v)
                  next if tokens.empty?

                  v = @view_context.safe_join(tokens, " ")
                else
                  v = v.to_s
                end

                output << sep
                append_prefix_tag_option(output, name, nested_name, v, escape)
              end
            elsif type == :boolean
              if value
                output << sep
                if (String === value || Symbol === value) && (key == :hidden || key == "hidden")
                  # hidden also takes a keyword, such as "until-found"
                  append_tag_option(output, name, value, escape)
                else
                  append_boolean_tag_option(output, name)
                end
              end
            elsif type == :empty_value
              if value
                output << sep
                # "true" would be a manual popover or a file named "true", "" turns the attribute on
                append_tag_option(output, name, value == true ? "" : value, escape)
              end
            elsif !value.nil?
              output << sep
              append_tag_option(output, name, value, escape)
            end
          end
          output unless output.empty?
        end

        private
          def tag_string(name, options, content = nil, escape: true, &block)
            if content && block_given?
              content += @view_context.capture(self, &block)
            elsif block_given?
              content = @view_context.capture(self, &block)
            end

            content_tag_string(name, content, options, escape)
          end

          def self_closing_tag_string(name, options, escape = true, tag_suffix = " />")
            "<#{name}#{tag_options(options, escape)}#{tag_suffix}".freeze.html_safe
          end

          def boolean_tag_option(key)
            output = +""
            append_boolean_tag_option(output, key)
            output
          end

          def append_boolean_tag_option(output, key)
            key = key.to_s
            output << key
            output << "=\""
            output << key
            output << "\""
          end

          def tag_option(key, value, escape)
            output = +""
            append_tag_option(output, key, value, escape)
            output
          end

          # Appends a single attribute to +output+ without allocating an
          # intermediate string per attribute.
          def append_tag_option(output, key, value, escape)
            key = key.is_a?(String) ? key : key.to_s
            key = ERB::Util.xml_name_escape(key) if escape && !SAFE_XML_NAME_RE.match?(key)

            if key == "class" && (value.is_a?(Array) || value.is_a?(Hash) || value.is_a?(Set))
              output << key << "=\""
              append_class_tag_values(output, value, escape, true)
              output << "\""
              return
            end

            output << key
            append_tag_option_value(output, value, escape)
          end

          def append_tag_option_value(output, value, escape)
            case value
            when String
              value = escape ? ERB::Util.unwrapped_html_escape(value) : value.to_s
            when Array, Hash, Set
              value = escape ? @view_context.safe_join(value, " ") : value.join(" ")
            when Regexp
              value = escape ? ERB::Util.unwrapped_html_escape(value.source) : value.source
            else
              value = escape ? ERB::Util.unwrapped_html_escape(value) : value.to_s
            end
            value = value.gsub('"', "&quot;") if value.include?('"')

            output << "=\"" << value << "\""
          end

          def append_class_tag_values(output, tag_value, escape, first)
            case tag_value
            when Hash
              tag_value.each_pair do |k, v|
                next unless v && k.present?

                str = k.is_a?(Symbol) ? k.name : k.to_s
                str = ERB::Util.unwrapped_html_escape(str) if escape
                str = str.gsub('"', "&quot;") if str.include?('"')
                output << " " unless first
                output << str
                first = false
              end
            when Array, Set
              tag_value.each do |elem|
                first = append_class_tag_values(output, elem, escape, first)
              end
            else
              if tag_value.present?
                str = tag_value.is_a?(Symbol) ? tag_value.name : tag_value.to_s
                str = ERB::Util.unwrapped_html_escape(str) if escape
                str = str.gsub('"', "&quot;") if str.include?('"')
                output << " " unless first
                output << str
                first = false
              end
            end

            first
          end

          def prefix_tag_option(prefix, key, value, escape)
            output = +""
            append_prefix_tag_option(output, prefix, key, value, escape)
            output
          end

          def append_prefix_tag_option(output, prefix, key, value, escape)
            prefix_str = prefix.is_a?(String) ? prefix : prefix.to_s
            key_str = key.is_a?(String) ? key : key.to_s
            dasherized = key_str.include?("_") ? key_str.tr("_", "-") : key_str

            unless value.is_a?(String) || value.is_a?(Symbol) || value.is_a?(BigDecimal)
              value = value.to_json
            end

            if !escape || (SAFE_XML_NAME_RE.match?(prefix_str) && SAFE_XML_FOLLOWING_RE.match?(dasherized))
              output << prefix_str << "-" << dasherized
              append_tag_option_value(output, value, escape)
            else
              append_tag_option(output, "#{prefix_str}-#{dasherized}", value, escape)
            end
          end

          def respond_to_missing?(*args)
            true
          end

          def method_missing(called, *args, escape: true, **options, &block)
            name = called.name.dasherize

            TagHelper.ensure_valid_html5_tag_name(name)

            tag_string(name, options, *args, escape: escape, &block)
          end
      end

      # ### Modern syntax
      #
      # Builds HTML5 compliant tags with a tag proxy. Every tag can be built with:
      #
      # ```
      # tag.<tag name>(optional content, options)
      # ```
      #
      # where tag name can be e.g. br, div, section, article, or any tag really.
      #
      # Returns an instance of TagBuilder when invoked without positional,
      # keyword, or block arguments.
      #
      # ### Legacy syntax
      #
      # Returns an HTML tag.
      #
      # The following format is for legacy syntax support. It will be deprecated in future versions of \Rails.
      #
      # ```
      # tag(name, options = nil, open = false, escape = true)
      # ```
      #
      # It returns an empty HTML tag of type `name` which by default is XHTML
      # compliant. Set `open` to true to create an open tag compatible
      # with HTML 4.0 and below. Add HTML attributes by passing an attributes
      # hash to `options`. Set `escape` to false to disable attribute value
      # escaping.
      #
      # #### Options
      #
      # You can use symbols or strings for the attribute names.
      #
      # Use `true` with boolean attributes that can render with no value, like
      # `disabled` and `readonly`.
      #
      # HTML5 `data-*` attributes can be set with a single `data` key
      # pointing to a hash of sub-attributes.
      #
      # #### Examples
      #
      # ```
      # tag("br")
      # # => <br />
      #
      # tag("br", nil, true)
      # # => <br>
      #
      # tag("input", type: 'text', disabled: true)
      # # => <input type="text" disabled="disabled" />
      #
      # tag("input", type: 'text', class: ["strong", "highlight"])
      # # => <input class="strong highlight" type="text" />
      #
      # tag("input", type: 'text', class: Set["strong", "highlight"])
      # # => <input class="strong highlight" type="text" />
      #
      # tag("img", src: "open & shut.png")
      # # => <img src="open &amp; shut.png" />
      #
      # tag("img", { src: "open &amp; shut.png" }, false, false)
      # # => <img src="open &amp; shut.png" />
      #
      # tag("div", data: { name: 'Stephen', city_state: %w(Chicago IL) })
      # # => <div data-name="Stephen" data-city-state="[&quot;Chicago&quot;,&quot;IL&quot;]" />
      #
      # tag("div", class: { highlight: current_user.admin? })
      # # => <div class="highlight" />
      # ```
      def tag(name = nil, options = nil, open = false, escape = true)
        if name.nil?
          tag_builder
        else
          ensure_valid_html5_tag_name(name)
          "<#{name}#{tag_builder.tag_options(options, escape) if options}#{open ? ">" : " />"}".freeze.html_safe
        end
      end

      # Returns an HTML block tag of type `name` surrounding the `content`. Add
      # HTML attributes by passing an attributes hash to `options`.
      # Instead of passing the content as an argument, you can also use a block
      # in which case, you pass your `options` as the second parameter.
      # Set escape to false to disable escaping.
      # Note: this is legacy syntax, see `tag` method description for details.
      #
      # #### Options
      #
      # The `options` hash can be used with attributes with no value like (`disabled` and
      # `readonly`), which you can give a value of true in the `options` hash. You can use
      # symbols or strings for the attribute names.
      #
      # #### Examples
      #
      # ```
      # content_tag(:p, "Hello world!")
      #  # => <p>Hello world!</p>
      # content_tag(:div, content_tag(:p, "Hello world!"), class: "strong")
      #  # => <div class="strong"><p>Hello world!</p></div>
      # content_tag(:div, "Hello world!", class: ["strong", "highlight"])
      #  # => <div class="strong highlight">Hello world!</div>
      # content_tag(:div, "Hello world!", class: ["strong", { highlight: current_user.admin? }])
      #  # => <div class="strong highlight">Hello world!</div>
      # content_tag("select", options, multiple: true)
      #  # => <select multiple="multiple">...options...</select>
      #
      # <%= content_tag :div, class: "strong" do -%>
      #   Hello world!
      # <% end -%>
      #  # => <div class="strong">Hello world!</div>
      # ```
      def content_tag(name, content_or_options_with_block = nil, options = nil, escape = true, &block)
        ensure_valid_html5_tag_name(name)

        if block_given?
          options = content_or_options_with_block if content_or_options_with_block.is_a?(Hash)
          tag_builder.content_tag_string(name, capture(&block), options, escape)
        else
          tag_builder.content_tag_string(name, content_or_options_with_block, options, escape)
        end
      end

      # Returns a string of tokens built from `args`.
      #
      # #### Examples
      #
      # ```
      # token_list("foo", "bar")
      #  # => "foo bar"
      # token_list("foo", "foo bar")
      #  # => "foo bar"
      # token_list({ foo: true, bar: false })
      #  # => "foo"
      # token_list(nil, false, 123, "", "foo", { bar: true })
      #  # => "123 foo bar"
      # ```
      def token_list(*args)
        tokens = []
        append_token_list_values(tokens, args)
        tokens.uniq! if tokens.size > 1

        # Inlined safe_join: the tokens are already a flat array.
        tokens.map! { |token| ERB::Util.unwrapped_html_escape(token) }.join(" ").freeze.html_safe
      end
      alias_method :class_names, :token_list

      # Returns a CDATA section with the given `content`. CDATA sections
      # are used to escape blocks of text containing characters which would
      # otherwise be recognized as markup. CDATA sections begin with the string
      # `<![CDATA[` and end with (and may not contain) the string `]]>`.
      #
      # ```
      # cdata_section("<hello world>")
      # # => <![CDATA[<hello world>]]>
      #
      # cdata_section(File.read("hello_world.txt"))
      # # => <![CDATA[<hello from a text file]]>
      #
      # cdata_section("hello]]>world")
      # # => <![CDATA[hello]]]]><![CDATA[>world]]>
      # ```
      def cdata_section(content)
        splitted = content.to_s.gsub(/\]\]>/, "]]]]><![CDATA[>")
        "<![CDATA[#{splitted}]]>".html_safe
      end

      # Returns an escaped version of `html` without affecting existing escaped entities.
      #
      # ```
      # escape_once("1 < 2 &amp; 3")
      # # => "1 &lt; 2 &amp; 3"
      #
      # escape_once("&lt;&lt; Accept & Checkout")
      # # => "&lt;&lt; Accept &amp; Checkout"
      # ```
      def escape_once(html)
        ERB::Util.html_escape_once(html)
      end

      private
        def ensure_valid_html5_tag_name(name)
          raise ArgumentError, "Invalid HTML5 tag name: #{name.inspect}" unless /\A[a-zA-Z][^\s\/>]*\z/.match?(name)
        end
        module_function :ensure_valid_html5_tag_name

        def build_tag_values(*args)
          append_tag_values([], args)
        end
        module_function :build_tag_values # :nodoc:

        def append_tag_values(tag_values, args)
          args.each do |tag_value|
            case tag_value
            when Hash
              tag_value.each_pair do |key, val|
                tag_values << (key.is_a?(Symbol) ? key.name : key.to_s) if val && key.present?
              end
            when Array, Set
              append_tag_values(tag_values, tag_value)
            else
              tag_values << (tag_value.is_a?(Symbol) ? tag_value.name : tag_value.to_s) if tag_value.present?
            end
          end

          tag_values
        end
        module_function :append_tag_values # :nodoc:

        def append_token_list_values(tokens, args)
          args.each do |tag_value|
            case tag_value
            when Hash
              tag_value.each_pair do |key, val|
                append_token(tokens, key.is_a?(Symbol) ? key.name : key.to_s) if val && key.present?
              end
            when Array, Set
              append_token_list_values(tokens, tag_value)
            else
              append_token(tokens, tag_value.is_a?(Symbol) ? tag_value.name : tag_value.to_s) if tag_value.present?
            end
          end
        end

        def append_token(tokens, value)
          if value.include?("&")
            unescaped = CGI.unescape_html(value)
            value = unescaped if unescaped.valid_encoding?
          end
          if /\s/.match?(value)
            # The block form of split yields each token without building an
            # array per value.
            value.split(/\s+/) { |token| tokens << token }
          else
            value = String.new(value) if value.html_safe?
            tokens << value
          end
        end

        def tag_builder
          @tag_builder ||= TagBuilder.new(self)
        end
    end
  end
end
