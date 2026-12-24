# encoding: US-ASCII
# frozen_string_literal: true

require "abstract_unit"

class TestERBTemplate < ActiveSupport::TestCase
  ERBHandler = ActionView::Template::Handlers::ERB.new

  class LookupContext
    def disable_cache
      yield
    end

    def find_template(*args)
    end

    attr_accessor :formats
  end

  class Context < ActionView::Base
    def initialize(*)
      super
      @output_buffer << "original"
      @virtual_path = nil
    end

    def hello
      "Hello"
    end

    def apostrophe
      "l'apostrophe"
    end

    def partial
      ActionView::Template.new(
        "<%= @virtual_path %>",
        "partial",
        ERBHandler,
        virtual_path: "partial",
        format: :html,
        locals: []
      )
    end

    def lookup_context
      @lookup_context ||= LookupContext.new
    end

    def logger
      ActiveSupport::Logger.new(STDERR)
    end

    def my_buffer
      @output_buffer.to_s
    end
  end

  def new_template(body = "<%= hello %>", details = {})
    details = { format: :html, locals: [] }.merge details
    ActionView::Template.new(body.dup, "hello template", details.delete(:handler) || ERBHandler, virtual_path: "hello", **details)
  end

  def new_inline_template(body = "<%= hello %>")
    ActionView::Template::Inline.new(body.dup, "inline template", ERBHandler, format: :html, locals: [])
  end

  def assert_reuses_inline_method_names
    count = -> { Symbol.all_symbols.count { |symbol| symbol.name.start_with?("_inline_template_") } }
    before = count.call

    100.times do |i|
      yield
      GC.start if i % 10 == 0
    end

    assert_operator count.call - before, :<, 50
  end

  def render(implicit_locals: [], **locals)
    @template.render(@context, locals, implicit_locals: implicit_locals)
  end

  def spot_highlight(compiled, highlight, first_column: nil, **options)
    # rindex by default since our tests usually put the highlight last
    first_column ||= compiled.byterindex(highlight) || 999
    last_column = first_column + highlight.bytesize
    spot = {
      first_column:, last_column:, snippet: compiled,
      first_lineno: 1, last_lineno: 1, script_lines: compiled.lines,
    }
    spot.merge!(options)
    spot
  end

  def setup
    @context = Context.with_empty_template_cache.empty
    super
  end

  def test_render_instruments_render_template_when_subscribed
    @template = new_template
    events = []
    callback = ->(name, _start, _finish, _id, payload) { events << [name, payload] }

    ActiveSupport::Notifications.subscribed(callback, "!render_template.action_view") do
      assert_equal "Hello", render
    end

    assert_equal [["!render_template.action_view", { virtual_path: "hello", identifier: "hello template" }]], events
  end

  def test_basic_template
    @template = new_template
    assert_equal "Hello", render
  end

  def test_inline_template_reuses_the_method_name_of_a_collected_one
    template = new_inline_template
    assert_equal "Hello", template.render(@context, {})
    method_name, mod = template.method_name, @context.compiled_method_container
    assert mod.method_defined?(method_name)

    ActionView::Template::Inline::MethodNames.clear
    # What runs once the template is garbage collected.
    ActionView::Template::Inline::Finalizer[method_name, mod].call

    assert_not mod.method_defined?(method_name)
    assert_equal method_name, new_inline_template.method_name
  end

  def test_rendering_inline_templates_does_not_create_a_symbol_each_time
    assert_reuses_inline_method_names do
      new_inline_template.render(@context, {})
    end
  end

  def test_inline_template_renders_after_its_copies_are_collected
    template = new_inline_template
    assert_equal "Hello", template.render(@context, {})

    Thread.new { 10.times { template.dup }; nil }.join
    GC.start

    assert_equal "Hello", template.render(@context, {})
  end

  def test_inline_template_compiled_twice_gives_its_method_name_back_once
    mod = @context.compiled_method_container
    ActionView::Template::Inline::MethodNames.clear

    silence_warnings do
      Thread.new { 10.times { new_inline_template.then { |template| 2.times { template.compile(mod) } } }; nil }.join
    end
    GC.start

    names = Array.new(ActionView::Template::Inline::MethodNames.size) { ActionView::Template::Inline::MethodNames.pop }
    assert_not_empty names
    assert_equal names.uniq, names
  end

  def test_inline_templates_that_fail_to_compile_do_not_create_a_symbol_each_time
    assert_reuses_inline_method_names do
      assert_raises(ActionView::Template::Error) do
        new_inline_template("<%# locals: (foo) %>").render(@context, {})
      end
    end
  end

  def test_method_name_predicate_matches_every_method_name
    identifiers = ["hello template", "/app/views/Foo-Bar/\u00FCber.html.erb", "virtual/template", "1/2.erb"]

    identifiers.each do |identifier|
      method_name = ActionView::Template.new("", identifier, ERBHandler, format: :html, locals: []).method_name
      assert ActionView::Template.method_name?(method_name), "expected #{method_name.inspect} to be a template method name"
    end
  end

  def test_method_name_predicate_matches_method_name_for_either_sign_of_the_identifier_hash
    [[42, "template__42_"], [-42, "template___42_"]].each do |hash, expected|
      identifier = +"hello template"
      identifier.define_singleton_method(:hash) { hash }

      method_name = ActionView::Template.new("", identifier, ERBHandler, format: :html, locals: []).method_name
      assert_includes method_name, expected
      assert ActionView::Template.method_name?(method_name), "expected #{method_name.inspect} to be a template method name"
    end
  end

  def test_method_name_predicate_does_not_match_other_methods
    ["_run_process_action_callbacks", "__send__", "_render_template", "render", "", nil].each do |name|
      assert_not ActionView::Template.method_name?(name), "expected #{name.inspect} not to be a template method name"
    end
  end

  def test_render_with_a_different_compiled_method_container_raises
    @template = new_template
    assert_equal "Hello", render

    other_context = Context.with_empty_template_cache.empty
    error = assert_raises(ActionView::Template::Error) do
      @template.render(other_context, {})
    end
    assert_kind_of ArgumentError, error.cause
    assert_match "compiled to render with", error.message
  end

  def test_basic_template_does_html_escape
    @template = new_template("<%= apostrophe %>")
    assert_equal "l&#39;apostrophe", render
  end

  def test_text_template_does_not_html_escape
    @template = new_template("<%= apostrophe %> <%== apostrophe %>", format: :text)
    assert_equal "l'apostrophe l'apostrophe", render
  end

  def test_raw_template
    @template = new_template("<%= hello %>", handler: ActionView::Template::Handlers::Raw.new)
    assert_equal "<%= hello %>", render
  end

  def test_template_does_not_lose_its_source_after_rendering
    @template = new_template
    render
    assert_equal "<%= hello %>", @template.source
  end

  def test_template_does_not_lose_its_source_after_rendering_if_it_does_not_have_a_virtual_path
    @template = new_template("Hello", virtual_path: nil)
    render
    assert_equal "Hello", @template.source
  end

  def test_locals
    @template = new_template("<%= my_local %>", locals: [:my_local])
    assert_equal "I am a local", render(my_local: "I am a local")
  end

  def test_restores_buffer
    @template = new_template
    assert_equal "Hello", render
    assert_equal "original", @context.my_buffer
  end

  def test_virtual_path
    @template = new_template("<%= @virtual_path %>" \
                             "<%= partial.render(self, {}) %>" \
                             "<%= @virtual_path %>")
    assert_equal "hellopartialhello", render
  end

  def test_rendering_non_string
    my_object = Object.new
    eval_handler = ->(_template, source) { source }
    @template = ActionView::Template.new("my_object", "__id__", eval_handler, virtual_path: "hello", locals: [:my_object])
    result = render(my_object: my_object)
    assert_same my_object, result
  end

  def test_resulting_string_is_utf8
    @template = new_template
    assert_equal Encoding::UTF_8, render.encoding
  end

  def test_no_magic_comment_word_with_utf_8
    @template = new_template("hello \u{fc}mlat")
    assert_equal Encoding::UTF_8, render.encoding
    assert_equal "hello \u{fc}mlat", render
  end

  # This test ensures that if the default_external
  # is set to something other than UTF-8, we don't
  # get any errors and get back a UTF-8 String.
  def test_default_external_works
    with_external_encoding "ISO-8859-1" do
      @template = new_template("hello \xFCmlat")
      assert_equal Encoding::UTF_8, render.encoding
      assert_equal "hello \u{fc}mlat", render
    end
  end

  def test_encoding_can_be_specified_with_magic_comment
    @template = new_template("# encoding: ISO-8859-1\nhello \xFCmlat")
    assert_equal Encoding::UTF_8, render.encoding
    assert_equal "\nhello \u{fc}mlat", render
  end

  def test_locals_can_be_disabled
    error = assert_raises(ActionView::Template::Error) do
      @template = new_template("<%# locals: () -%>")
      render(foo: "bar")
    end

    assert_match(/no locals accepted for hello template/, error.message)
  end

  def test_locals_can_not_be_specified_with_positional_arguments
    error = assert_raises(ActionView::Template::Error) do
      @template = new_template("<%# locals: (foo) -%>")
      render(foo: "bar")
    end

    assert_match(/`foo` set as non-keyword argument/, error.message)
  end

  def test_locals_can_be_specified_with_splat_arguments
    @template = new_template("<%# locals: (**etc) -%><%= etc[:foo] %>")
    assert_equal "bar", render(foo: "bar")
  end

  def test_locals_can_be_specified_with_keyword_and_splat_arguments
    @template = new_template("<%# locals: (id:, **attributes) -%>\n<%= tag.hr(id: id, **attributes) %>")
    assert_equal '<hr id="1" class="h-1">', render(id: 1, class: "h-1")
  end

  def test_locals_cannot_be_specified_with_positional_arguments
    @template = new_template("<%# locals: (argument = 'content') -%>\n<%= argument %>")
    assert_raises ActionView::Template::Error, match: "`argument` set as non-keyword argument for hello template. Locals can only be set as keyword arguments." do
      render
    end
  end

  def test_locals_cannot_be_specified_with_block_arguments
    @template = new_template("<%# locals: (&block) -%>\n<%= tag.div(&block) %>")
    assert_raises ActionView::Template::Error, match: "`block` set as non-keyword argument for hello template. Locals can only be set as keyword arguments." do
      render { "content" }
    end
  end

  def test_locals_can_be_specified
    @template = new_template("<%# locals: (message:) -%>\n<%= message %>")
    assert_equal "Hello", render(message: "Hello")
  end

  def test_default_locals_can_be_specified
    @template = new_template("<%# locals: (message: 'Hello') -%>\n<%= message %>")
    assert_equal "Hello", render
  end

  def test_strict_locals_default_with_safe_navigation_accepts_a_render_block
    @template = new_template("<%# locals: (name: nil, message: name&.upcase) -%>\n<%= message %>")

    assert_silent do
      assert_equal "HELLO", @template.render(@context, { name: "Hello" }) { "content" }
    end
    assert_includes @context.method(@template.method_name).parameters, [:block, :_]
  end

  def test_strict_locals_can_explicitly_accept_the_render_block_with_safe_navigation
    @template = new_template("<%# locals: (name: nil, message: name&.upcase, &_) -%>\n<%= message %> <%= _.call %>")

    assert_equal "HELLO content", @template.render(@context, { name: "Hello" }) { "content" }
  end

  def test_required_locals_must_be_specified
    error = assert_raises(ActionView::Template::Error) do
      @template = new_template("<%# locals: (message:) -%>")
      render
    end

    assert_match(/missing local: :message for hello template/, error.message)
    assert_instance_of ActionView::StrictLocalsError, error.cause
  end

  def test_extra_locals_raises_strict_locals_error
    error = assert_raises(ActionView::Template::Error) do
      @template = new_template("<%# locals: (message:) -%>")
      render(message: "Hi", foo: "bar")
    end

    assert_match(/unknown local: :foo for hello template/, error.message)
    assert_instance_of ActionView::StrictLocalsError, error.cause
  end

  def test_argument_error_in_the_template_is_not_hijacked_by_strict_locals_checking
    error = assert_raises(ActionView::Template::Error) do
      @template = new_template("<%# locals: () -%>\n<%= hello(:invalid_argument) %>")
      render
    end

    assert_match(/in ['`].*hello'/, error.backtrace.first)
    assert_instance_of ArgumentError, error.cause
  end

  def test_rails_injected_locals_does_not_raise_error_if_not_passed
    @template = new_template("<%# locals: (message:) -%>")
    assert_nothing_raised do
      render(message: "Hi", message_counter: 1, message_iteration: 1, implicit_locals: %i[message_counter message_iteration])
    end
  end

  def test_rails_injected_locals_can_be_specified
    @template = new_template("<%# locals: (message: 'Hello') -%>\n<%= message %>")
    assert_equal "Hello", render(message: "Hello", implicit_locals: %i[message])
  end

  def test_rails_local_assigns_and_strict_locals
    @template = new_template("<%# locals: (class: ) -%>\n<%= local_assigns[:class] %>")
    assert_equal "some-class", render(class: "some-class", implicit_locals: %i[message])
  end

  def test_rails_injected_locals_can_be_specified_as_kwargs
    @template = new_template("<%# locals: (message: 'Hello', **kwargs) -%>\n<%= kwargs[:message_counter] %>-<%= kwargs[:message_iteration] %>")
    assert_equal "1-2", render(message: "Hello", message_counter: 1, message_iteration: 2, implicit_locals: %i[message_counter message_iteration])
  end

  def test_rails_injected_locals_can_be_specified_as_required_argument
    @template = new_template("<%# locals: (message: 'Hello', message_iteration:) -%>\n<%= message %>-<%= message_iteration %>")
    assert_equal "Hello-2", render(message: "Hello", message_counter: 1, message_iteration: 2, implicit_locals: %i[message_counter message_iteration])
  end

  # TODO: This is currently handled inside ERB. The case of explicitly
  # lying about encodings via the normal Rails API should be handled
  # inside Rails.
  def test_lying_with_magic_comment
    assert_raises(ActionView::Template::Error) do
      @template = new_template("# encoding: UTF-8\nhello \xFCmlat", virtual_path: nil)
      render
    end
  end

  def test_encoding_can_be_specified_with_magic_comment_in_erb
    with_external_encoding Encoding::UTF_8 do
      @template = new_template("<%# encoding: ISO-8859-1 %>hello \xFCmlat", virtual_path: nil)
      assert_equal Encoding::UTF_8, render.encoding
      assert_equal "hello \u{fc}mlat", render
    end
  end

  def test_encoding_and_arguments_can_be_specified_with_magic_comment_in_erb
    with_external_encoding Encoding::UTF_8 do
      @template = new_template("<%# encoding: ISO-8859-1 %>\n<%# locals: (message: 'Hi!') %>\nhello \xFCmlat\n<%= message %>", virtual_path: nil)
      assert_equal Encoding::UTF_8, render.encoding
      assert_match(/hello \u{fc}mlat\nHi!/, render)
    end
  end

  def test_strict_locals_with_non_ascii_default_values
    # \xC3\xA9 = U+00E9 (e with acute), \xC3\xBC = U+00FC (u with diaeresis)
    source = "<%# locals: (label: \"caf\xC3\xA9\") -%>\n<p><%= label %> \xC3\xBC</p>"
    assert_equal Encoding::ASCII_8BIT, source.encoding

    @template = new_template(source)
    assert_equal Encoding::UTF_8, render.encoding
    assert_equal "<p>caf\u{E9} \u{FC}</p>", render
  end

  def test_strict_locals_with_non_ascii_default_values_and_ascii_only_body
    # \xC3\xA9 = U+00E9 (e with acute)
    source = "<%# locals: (label: \"caf\xC3\xA9\") -%>\n<p><%= label %></p>"
    assert_equal Encoding::ASCII_8BIT, source.encoding

    @template = new_template(source)
    assert_equal Encoding::UTF_8, render.encoding
    assert_equal "<p>caf\u{E9}</p>", render
  end

  def test_error_when_template_isnt_valid_utf8
    e = assert_raises ActionView::Template::Error do
      @template = new_template("hello \xFCmlat", virtual_path: nil)
      render
    end
    # Hack: We write the regexp this way because the parser of RuboCop
    # errs with /\xFC/.
    assert_match(Regexp.new("\xFC"), e.message)
  end

  def test_template_is_marshalable
    template = new_template
    serialized = Marshal.load(Marshal.dump(template))
    assert_equal template.identifier, serialized.identifier
    assert_equal template.source, serialized.source
  end

  def with_external_encoding(encoding)
    old = Encoding.default_external
    Encoding::Converter.new old, encoding if old != encoding
    silence_warnings { Encoding.default_external = encoding }
    yield
  ensure
    silence_warnings { Encoding.default_external = old }
  end

  def test_short_identifier
    @template = new_template("hello")
    assert_equal "hello template", @template.short_identifier
  end

  def test_template_inspect
    @template = new_template("hello")
    assert_equal "#<ActionView::Template hello template locals=[]>", @template.inspect
  end

  def test_template_translate_location
    highlight = "nomethoderror"
    source = "<%= nomethoderror %>"
    compiled = "'.freeze; @output_buffer.append=  nomethoderror ; @output_buffer.safe_append='\n"

    spot = spot_highlight(compiled, highlight)
    expected = spot_highlight(source, highlight, snippet: compiled)

    assert_equal expected, new_template(source).translate_location(nil, spot)
  end

  def test_template_translate_location_with_multiline_code_source
    highlight = "nomethoderror"
    source = "<%=\ngood(\n nomethoderror\n) %>"
    extracted_line = " nomethoderror\n"
    compiled = "ValidatedOutputBuffer.wrap(@output_buffer, ({}), '\ngood(\n nomethoderror\n) '.freeze, true).safe_none_append=(\ngood(\n nomethoderror\n) );\n@output_buffer"

    spot = spot_highlight(compiled, highlight, first_column: 1, first_lineno: 6, last_lineno: 6, snippet: extracted_line)
    expected = spot_highlight(source, highlight, first_column: 1, first_lineno: 3, last_lineno: 3, snippet: extracted_line)

    assert_equal expected, new_template(source).translate_location(nil, spot)
  end

  def test_template_translate_location_with_multibyte_string_before_highlight
    highlight = "nope"
    # ensure the byte offset is enough to make us miss the highlight if wrong
    multibyte = String.new("\u{a5}\u{a5}\u{a5}\u{a5}\u{a5}\u{a5}\u{a5}", encoding: Encoding::UTF_8) # yen symbol
    source = "#{multibyte}<%= nope %>"
    compiled = "#{multibyte}'.freeze; @output_buffer.append=  nope ; @output_buffer.safe_append='\n"

    spot = spot_highlight(compiled, highlight)
    expected = spot_highlight(source, highlight, snippet: compiled)

    assert_equal expected, new_template(source).translate_location(nil, spot)
  end

  def test_template_translate_location_no_match_in_compiled
    highlight = "nomatch"
    source = "<%= nomatch %>"
    compiled = "this source does not contain the highlight, so the original spot is returned"

    spot = spot_highlight(compiled, highlight, first_column: 50)

    assert_equal spot, new_template(source).translate_location(nil, spot)
  end

  def test_template_translate_location_text_includes_highlight
    highlight = "nomethoderror"
    source = " nomethoderror <%= nomethoderror %>"
    compiled = " nomethoderror '.freeze; @output_buffer.append=  nomethoderror ; @output_buffer.safe_append='\n"

    spot = spot_highlight(compiled, highlight)
    expected = spot_highlight(source, highlight, snippet: compiled)

    assert_equal expected, new_template(source).translate_location(nil, spot)
  end

  def test_template_translate_location_space_separated_erb_tags
    highlight = "nomethoderror"
    source = "<%= goodcode %> <%= nomethoderror %>"
    compiled = "'.freeze; @output_buffer.append=  goodcode ; @output_buffer.safe_append=' '.freeze; @output_buffer.append=  nomethoderror ; @output_buffer.safe_append='\n"

    spot = spot_highlight(compiled, highlight)
    expected = spot_highlight(source, highlight, snippet: compiled)

    assert_equal expected, new_template(source).translate_location(nil, spot)
  end

  def test_template_translate_location_consecutive_erb_tags
    highlight = "nomethoderror"
    source = "<%= goodcode %><%= nomethoderror %>"
    compiled = "'.freeze; @output_buffer.append=  goodcode ; @output_buffer.append=  nomethoderror ; @output_buffer.safe_append='\n"

    spot = spot_highlight(compiled, highlight)
    expected = spot_highlight(source, highlight, snippet: compiled)

    assert_equal expected, new_template(source).translate_location(nil, spot)
  end

  def test_template_translate_location_repeated_highlight_in_compiled_template
    highlight = "nomethoderror"
    source = "<%= nomethoderror %>"
    compiled = "ValidatedOutputBuffer.wrap(@output_buffer, ({}), ' nomethoderror '.freeze, true).safe_none_append=  nomethoderror ; @output_buffer.safe_append='\n"

    spot = spot_highlight(compiled, highlight)
    expected = spot_highlight(source, highlight, snippet: compiled)

    assert_equal expected, new_template(source).translate_location(nil, spot)
  end

  def test_template_translate_location_flaky_pathological_template
    highlight = "flakymethod"
    source = "<%= flakymethod %> flakymethod <%= flakymethod " # fails on second call, no tailing %>
    compiled = "ValidatedOutputBuffer.wrap(@output_buffer, ({}), ' flakymethod '.freeze, true).safe_none_append=( flakymethod );@output_buffer.safe_append=' flakymethod '.freeze;ValidatedOutputBuffer.wrap(@output_buffer, ({}), ' flakymethod '.freeze, true).safe_none_append=( flakymethod "

    spot = spot_highlight(compiled, highlight)
    expected = spot_highlight(source, highlight, snippet: compiled)

    assert_equal expected, new_template(source).translate_location(nil, spot)
  end

  def test_html_templates_use_erb_implementation_by_default
    @template = new_template("<p><%= hello %>", format: :html)

    assert_equal "<p>Hello", render
  end

  def test_herb_compiles_html_templates
    previous = ActionView::Template::Handlers::ERB.erb_implementation
    ActionView::Base.erb_implementation = :herb
    @template = new_template("<div><%= hello %>", format: :html)

    exception = assert_raises(ActionView::SyntaxErrorInTemplate) { render }

    assert_includes exception.cause.message, "Opening tag `<div>` at (1:1) doesn't have a matching closing tag"
  ensure
    ActionView::Base.erb_implementation = previous
  end

  def test_herb_syntax_error_is_located_in_the_template
    previous = ActionView::Template::Handlers::ERB.erb_implementation
    ActionView::Base.erb_implementation = :herb
    @template = new_template("<p>one</p>\n<% end %>\n<p>three</p>\n", format: :html)

    exception = assert_raises(ActionView::SyntaxErrorInTemplate) { render }
    location = exception.backtrace_locations.first

    assert_equal "2", exception.line_number
    assert_equal "hello template", location.path
    assert_equal 2, location.lineno
  ensure
    ActionView::Base.erb_implementation = previous
  end

  def test_herb_compiles_other_formats_through_erubi
    previous = ActionView::Template::Handlers::ERB.erb_implementation
    ActionView::Base.erb_implementation = :herb
    @template = new_template("<div><%= hello %>", format: :text)

    assert_equal "<div>Hello", render
  ensure
    ActionView::Base.erb_implementation = previous
  end

  def test_erb_implementation_accepts_symbols
    previous = ActionView::Template::Handlers::ERB.erb_implementation

    ActionView::Base.erb_implementation = :herb

    assert_equal ActionView::Template::Handlers::ERB::Herb, ActionView::Template::Handlers::ERB.erb_implementation

    ActionView::Base.erb_implementation = :erubi

    assert_equal ActionView::Template::Handlers::ERB::Erubi, ActionView::Template::Handlers::ERB.erb_implementation
  ensure
    ActionView::Base.erb_implementation = previous
  end

  def test_erb_implementation_rejects_unknown_symbols
    error = assert_raises(ArgumentError) do
      ActionView::Base.erb_implementation = :haml
    end

    assert_includes error.message, ":haml"
  end
end
