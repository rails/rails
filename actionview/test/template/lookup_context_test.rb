# frozen_string_literal: true

require "abstract_unit"
require "abstract_controller/rendering"
require "active_support/testing/ractors_assertions"

class LookupContextTest < ActiveSupport::TestCase
  def setup
    @lookup_context = build_lookup_context(FIXTURE_LOAD_PATH, {})
    ActionView::LookupContext::DetailsKey.clear
  end

  def build_lookup_context(paths, details)
    ActionView::LookupContext.new(paths, details)
  end

  def teardown
    I18n.locale = :en
  end

  def with_i18n_proxy_and_copy
    original_config = I18n.config
    I18n.config = proxy = ActionView::I18nProxy.new(original_config, @lookup_context)
    yield proxy, proxy.dup
  ensure
    I18n.config = original_config
  end

  test "allows to override default_formats with ActionView::Base.default_formats" do
    formats = ActionView::Base.default_formats
    ActionView::Base.default_formats = [:foo, :bar]

    assert_equal [:foo, :bar], ActionView::LookupContext.new([]).default_formats
  ensure
    ActionView::Base.default_formats = formats
  end

  test "process view paths on initialization" do
    assert_kind_of ActionView::PathSet, @lookup_context.view_paths
  end

  test "normalizes details on initialization" do
    assert_equal Mime.symbols, @lookup_context.formats
    assert_equal :en, @lookup_context.locale
  end

  test "allows me to freeze and retrieve frozen formats" do
    @lookup_context.formats.freeze
    assert_predicate @lookup_context.formats, :frozen?
  end

  test "provides getters and setters for variants" do
    @lookup_context.variants = [:mobile]
    assert_equal [:mobile], @lookup_context.variants
  end

  test "provides getters and setters for formats" do
    @lookup_context.formats = [:html]
    assert_equal [:html], @lookup_context.formats
  end

  test "handles */* formats" do
    @lookup_context.formats = ["*/*"]
    assert_equal Mime.symbols, @lookup_context.formats
  end

  test "handles explicitly defined */* formats fallback to :js" do
    @lookup_context.formats = [:js, Mime::ALL]
    assert_equal [:js, *Mime.symbols].uniq, @lookup_context.formats
  end

  test "adds :html fallback to :js formats" do
    @lookup_context.formats = [:js]
    assert_equal [:js, :html], @lookup_context.formats
  end

  test "clears the implicit JS fallback when formats are reassigned" do
    [[:js, :html], ["*/*"], nil].each do |formats|
      @lookup_context.formats = [:js]
      assert_predicate @lookup_context, :html_fallback_for_js

      @lookup_context.formats = formats
      assert_not @lookup_context.html_fallback_for_js
    end
  end

  test "invalid formats preserve the current JS fallback" do
    @lookup_context.formats = [:js]
    assert_raises(ArgumentError) { @lookup_context.formats = [:invalid] }
    assert_equal [:js, :html], @lookup_context.formats
    assert_predicate @lookup_context, :html_fallback_for_js
  end

  test "raises on invalid format assignment" do
    ex = assert_raises ArgumentError do
      @lookup_context.formats = [:html, :invalid, "also bad"]
    end

    assert_equal 'Invalid formats: :invalid, "also bad"', ex.message

    ex = assert_raises ArgumentError do
      @lookup_context.formats = [:invalid, "*/*", :invalid]
    end

    assert_equal "Invalid formats: :invalid", ex.message
  end

  test "prepending formats validates them even when the format already leads" do
    lookup_context = ActionView::LookupContext.new([], formats: [])
    ex = assert_raises ArgumentError do
      ActionView::TemplateRenderer.new(lookup_context).send(:prepend_formats, [nil])
    end
    assert_equal "Invalid formats: nil", ex.message

    lookup_context = ActionView::LookupContext.new([], formats: [:html, :invalid])
    ex = assert_raises ArgumentError do
      ActionView::TemplateRenderer.new(lookup_context).send(:prepend_formats, :html)
    end
    assert_equal "Invalid formats: :invalid", ex.message
  end

  test "provides getters and setters for locale" do
    @lookup_context.locale = :pt
    assert_equal :pt, @lookup_context.locale
  end

  test "changing lookup_context locale, changes I18n.locale" do
    @lookup_context.locale = :pt
    assert_equal :pt, I18n.locale
  end

  test "delegates changing the locale to the I18n configuration object if it contains a lookup_context object" do
    begin
      I18n.config = ActionView::I18nProxy.new(I18n.config, @lookup_context)
      @lookup_context.locale = :pt
      assert_equal :pt, I18n.locale
      assert_equal :pt, @lookup_context.locale
    ensure
      I18n.config = I18n.config.original_config
    end

    assert_equal :pt, I18n.locale
  end

  test "changing the locale of a copy of the I18n proxy does not change the locale of the request" do
    original_config = I18n.config
    copy = ActionView::I18nProxy.new(original_config, @lookup_context).dup

    copy.locale = :pt

    assert_equal :pt, copy.locale
    assert_equal :en, original_config.locale
    assert_equal :en, @lookup_context.locale
  end

  test "a copy of the I18n proxy finds templates in its own locale" do
    with_i18n_proxy_and_copy do |proxy, copy|
      copy.locale = :da

      I18n.config = copy
      copy_digest_cache = @lookup_context.digest_cache
      assert_equal "Hey verden", @lookup_context.find("hello_world", %w(test)).source
      assert_equal :da, @lookup_context.locale

      I18n.config = proxy
      assert_equal "Hello world!", @lookup_context.find("hello_world", %w(test)).source
      assert_equal :en, @lookup_context.locale
      assert_not_same copy_digest_cache, @lookup_context.digest_cache
    end
  end

  test "a copy of a copy of the I18n proxy finds templates in its own locale" do
    with_i18n_proxy_and_copy do |_, copy|
      copy.locale = :da
      copy_of_copy = copy.dup

      I18n.config = copy_of_copy
      assert_equal "Hey verden", @lookup_context.find("hello_world", %w(test)).source

      copy_of_copy.locale = :en
      assert_equal "Hello world!", @lookup_context.find("hello_world", %w(test)).source

      I18n.config = copy
      assert_equal "Hey verden", @lookup_context.find("hello_world", %w(test)).source
    end
  end

  test "a copy of the I18n proxy keeps its locale when the locale of the request changes" do
    with_i18n_proxy_and_copy do |_, copy|
      I18n.locale = :da
      assert_equal "Hey verden", @lookup_context.find("hello_world", %w(test)).source

      I18n.config = copy
      assert_equal :en, I18n.locale
      assert_equal "Hello world!", @lookup_context.find("hello_world", %w(test)).source
    end
  end

  test "changing lookup_context locale under a copy of the I18n proxy does not change the locale of the request" do
    with_i18n_proxy_and_copy do |proxy, copy|
      I18n.config = copy
      @lookup_context.locale = :da
      assert_equal :da, I18n.locale
      assert_equal :da, @lookup_context.locale

      I18n.config = proxy
      assert_equal :en, I18n.locale
      assert_equal :en, @lookup_context.locale
    end
  end

  test "find_template returns the template, or raises when there is none" do
    assert_equal "Hello world!", @lookup_context.find_template("hello_world", %w(test)).source
    assert_raise(ActionView::MissingTemplate) { @lookup_context.find_template("missing", %w(test)) }
  end

  test "find templates using the given view paths and configured details" do
    template = @lookup_context.find("hello_world", %w(test))
    assert_equal "Hello world!", template.source

    @lookup_context.locale = :da
    template = @lookup_context.find("hello_world", %w(test))
    assert_equal "Hey verden", template.source
  end

  test "find templates with given variants" do
    @lookup_context.formats  = [:html]
    @lookup_context.variants = [:phone]

    template = @lookup_context.find("hello_world", %w(test))
    assert_equal "Hello phone!", template.source

    @lookup_context.variants = [:phone]
    @lookup_context.formats  = [:text]

    template = @lookup_context.find("hello_world", %w(test))
    assert_equal "Hello texty phone!", template.source
  end

  test "found templates have nil format if one cannot be found from template or handler" do
    assert_called(ActionView::Template::Handlers::Builder, :default_format, returns: nil) do
      @lookup_context.formats = [:text]
      template = @lookup_context.find("hello", %w(test))
      assert_nil template.format
    end
  end

  test "generates a new details key for each details hash" do
    keys = []
    keys << @lookup_context.details_key
    assert_equal 1, keys.uniq.size

    @lookup_context.locale = :da
    keys << @lookup_context.details_key
    assert_equal 2, keys.uniq.size

    @lookup_context.locale = :en
    keys << @lookup_context.details_key
    assert_equal 2, keys.uniq.size

    @lookup_context.formats = [:html]
    keys << @lookup_context.details_key
    assert_equal 3, keys.uniq.size

    @lookup_context.formats = nil
    keys << @lookup_context.details_key
    assert_equal 3, keys.uniq.size
  end

  test "uses details as part of cache key" do
    fixtures = {
      "test/_foo.erb" => "Foo",
      "test/_foo.da.erb" => "Bar",
    }
    @lookup_context = build_lookup_context(ActionView::FixtureResolver.new(fixtures), {})

    template = @lookup_context.find("foo", %w(test), true)
    original_template = template
    assert_equal "Foo", template.source

    # We should get the same template
    template = @lookup_context.find("foo", %w(test), true)
    assert_same original_template, template

    # Using a different locale we get a different view
    @lookup_context.locale = :da
    template = @lookup_context.find("foo", %w(test), true)
    assert_equal "Bar", template.source

    # Using en we get the original view
    @lookup_context.locale = :en
    template = @lookup_context.find("foo", %w(test), true)
    assert_same original_template, template
  end

  test "can disable the cache on demand" do
    @lookup_context = build_lookup_context(ActionView::FixtureResolver.new("test/_foo.erb" => "Foo"), {})
    old_template = @lookup_context.find("foo", %w(test), true)

    template = @lookup_context.find("foo", %w(test), true)
    assert_equal template, old_template

    assert @lookup_context.cache
    template = @lookup_context.disable_cache do
      assert_not @lookup_context.cache
      @lookup_context.find("foo", %w(test), true)
    end
    assert @lookup_context.cache

    assert_not_equal template, old_template
  end

  test "responds to #prefixes" do
    assert_equal [], @lookup_context.prefixes
    @lookup_context.prefixes = ["foo"]
    assert_equal ["foo"], @lookup_context.prefixes
  end
end

if RUBY_VERSION >= "4.0"
  class LookupContextRactorTest < ActiveSupport::TestCase
    include ActiveSupport::Testing::Isolation
    include ActiveSupport::Testing::RactorsAssertions

    test "view_context_class has a Ractor-local compiled method container" do
      main_class = ActionView::LookupContext.view_context_class

      worker_class, singleton_container, instance_container, reset_class, reset_instance_container = on_ractor do
        klass = ActionView::LookupContext.view_context_class
        ActionView::LookupContext.reset_view_context_class
        reset_klass = ActionView::LookupContext.view_context_class
        [klass, klass.compiled_method_container, klass.allocate.compiled_method_container,
          reset_klass, reset_klass.allocate.compiled_method_container]
      end

      assert_operator worker_class, :<, main_class
      assert_same worker_class, singleton_container
      assert_same worker_class, instance_container
      assert_not_same worker_class, reset_class
      assert_operator reset_class, :<, main_class
      assert_same reset_class, reset_instance_container
    end

    test "controller view_context_class is Ractor-local" do
      controller = Class.new(AbstractController::Base) do
        include AbstractController::Rendering
        include ActionView::Rendering
      end
      main_class = controller.view_context_class

      worker_base_class, worker_class, compiled_method_container, reset_base_class, reset_class = on_ractor(controller) do |klass|
        base_class = ActionView::LookupContext.view_context_class
        view_class = klass.view_context_class
        ActionView::LookupContext.reset_view_context_class
        # Use a name that is not an outer local: Ractor.shareable_proc rejects blocks that write outer variables.
        reset_base = ActionView::LookupContext.view_context_class
        [base_class, view_class, view_class.allocate.compiled_method_container, reset_base, klass.view_context_class]
      end

      assert_not_same main_class, worker_class
      assert_same worker_base_class, worker_class.superclass
      assert_same worker_base_class, compiled_method_container
      assert_not_same worker_class, reset_class
      assert_same reset_base_class, reset_class.superclass
    end

    if RUBY_VERSION >= "4.0"
      test "builds lookup contexts and interns their details keys inside a non-main Ractor" do
        Mime.eager_load!

        same_key, worker_key_id, defaulted_variants = on_ractor do
          details = { locale: [:en], formats: [:html], variants: [], handlers: [:erb] }
          a = ActionView::LookupContext.new([], details)
          b = ActionView::LookupContext.new([], details.dup)
          interned_same = a.details_key.equal?(b.details_key)
          key_id = a.details_key.object_id
          # check default_ methods can be called (defaulted_variants in this case)
          a.variants = nil
          [interned_same, key_id, a.variants]
        end

        assert same_key
        assert_equal [], defaulted_variants

        details = { locale: [:en], formats: [:html], variants: [], handlers: [:erb] }
        main_key_id = ActionView::LookupContext.new([], details).details_key.object_id
        assert_not_equal main_key_id, worker_key_id
      end
    end

    test "interns details keys and builds digest caches inside a non-main Ractor" do
      interned, digest_cache = on_ractor do
        details = { locale: [:en], formats: nil, variants: [], handlers: [:erb] }
        key = ActionView::LookupContext::DetailsKey.details_cache_key(details)
        cache = ActionView::LookupContext::DetailsKey.digest_cache(details)
        [key.class.name, cache.class.name]
      end

      assert_equal "ActionView::TemplateDetails::Requested", interned
      assert_equal "Concurrent::Map", digest_cache
    end
  end
end

class TestMissingTemplate < ActiveSupport::TestCase
  def setup
    @lookup_context = ActionView::LookupContext.new("/Path/to/views", {})
  end

  test "if no template was found we get a helpful error message including the inheritance chain" do
    e = assert_raise ActionView::MissingTemplate do
      @lookup_context.find!("foo", %w(parent child))
    end
    assert_match %r{Missing template parent/foo, child/foo with .*\n\nSearched in:\n  \* "/Path/to/views"\n}, e.message
  end

  test "if no partial was found we get a helpful error message including the inheritance chain" do
    e = assert_raise ActionView::MissingTemplate do
      @lookup_context.find!("foo", %w(parent child), true)
    end
    assert_match %r{Missing partial parent/_foo, child/_foo with .*\n\nSearched in:\n  \* "/Path/to/views"\n}, e.message
  end

  test "if a single prefix is passed as a string and the lookup fails, MissingTemplate accepts it" do
    e = assert_raise ActionView::MissingTemplate do
      details = { handlers: [], formats: [], variants: [], locale: [] }
      @lookup_context.view_paths.find!("foo", "parent", true, details, nil, [])
    end
    assert_match %r{Missing partial parent/_foo with .*\n\nSearched in:\n  \* "/Path/to/views"\n}, e.message
  end
end
