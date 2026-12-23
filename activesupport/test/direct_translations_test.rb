# frozen_string_literal: true

require_relative "abstract_unit"
require "active_support/direct_translations"
require "active_support/testing/ractors_assertions"

class DirectTranslationsTest < ActiveSupport::TestCase
  include ActiveSupport::Testing::RactorsAssertions

  TRANSLATIONS = {
    greeting: "Hi",
    named: "Hi %{name}",
    several: "%{name} and %{other}, %{name}",
    dashed: "%{na-me}",
    percent: "100%",
    percent_with_name: "100% %{name}",
    escaped: "%%{name}",
    formatted: "%<name>s",
    alternative: "%{name|other}",
    reserved: "Hi %{scope}",
    link: :greeting,
    linked: :nested,
    broken: :missing,
    computed: -> (*) { "x" },
    nested: { one: "%{count} thing", other: "%{count} things", deep: { "1": "one", true: "yes" } },
    zero: { zero: "none", one: "one", other: "many" },
    incomplete: { one: "one" },
    list: ["a", "%{name}"],
    number: 1,
    float: 1.5,
    no: false,
    empty: "",
  }.freeze

  def setup
    @backend, @fallbacks = I18n.backend, I18n.fallbacks
    @available_locales = I18n.available_locales
    I18n.available_locales = [:en, :de, :nl]
    use I18n::Backend::Simple.new
  end

  def teardown
    I18n.available_locales = @available_locales
    I18n.backend, I18n.fallbacks = @backend, @fallbacks
  end

  def test_translates_like_i18n
    keys = TRANSLATIONS.keys + %w(nested.one nested.deep.1 nested.deep.true nested..one linked.one link.one greeting.one computed.x missing
      nested.missing) + ["", ".", nil, [:greeting, :named]]
    options = [{}, { name: "Bob" }, { name: nil }, { name: "50%{x}" }, { name: -> (*) { "Bob" } }, { other: "x" }, { name: "Bob", other: 3 }, { "na-me": "Bob" }, { count: 0 }, { count: 1 },
      { count: 2.5, name: "Bob" }, { count: nil }, { locale: :de }, { locale: "en" }, { locale: :xx }, { locale: false }, { scope: :nested }, { scope: [:nested, "deep"] },
      { scope: :link }, { scope: "" }, { default: "Hello %{name}", name: "Bob" }, { default: :greeting }, { default: [:missing, :named, "x"], name: "Bob" },
      { default: ["x", :greeting] }, { default: [] }, { default: nil }, { default: { one: "1", other: "2" }, count: 1 }, { default: 5 },
      { default: -> (*) { "y" } }, { default: [:link, "z"] }, { raise: true }, { throw: true }, { throw: true, default: nil }, { throw: true, default: [:missing] },
      { deep_interpolation: true, name: "Bob" }, { skip_interpolation: true, name: "Bob" }, { separator: "|" }, { "name" => "Bob" }]

    keys.product(options) { |key, values| assert_same_translation(key, **values) }
  end

  def test_translates_like_i18n_with_fallbacks
    use I18n::Backend::Simple.new.extend(I18n::Backend::Fallbacks)
    I18n.fallbacks = I18n::Locale::Fallbacks.new(de: [:nl, :en])
    I18n.backend.store_translations(:nl, dutch: "Hoi", missing: { one: "x" })

    [:greeting, :dutch, :german, :missing, :link].each do |key|
      [{}, { count: 1 }, { default: :dutch }, { default: [:missing, "x"] }, { default: "x" }, { throw: true }, { default: nil }].each do |options|
        assert_same_translation(key, locale: :de, **options)
        assert_same_translation(key, locale: :en, **options)
      end
    end
  end

  def test_returns_strings_that_can_be_modified
    translate(:greeting) << "!"
    translate(:missing, default: "Default") << "!"

    assert_equal "Hi", translate(:greeting)
  end

  def test_sees_changed_translations
    assert_equal "Hi", translate(:greeting)

    I18n.backend.store_translations(:en, greeting: "Hello")
    assert_equal "Hello", translate(:greeting)

    use I18n::Backend::Simple.new, greeting: "Hey"
    assert_equal "Hey", translate(:greeting)
  end

  def test_loads_translations_on_first_use
    Dir.mktmpdir do |dir|
      File.write("#{dir}/en.yml", "en: { greeting: Loaded }")

      I18n.stub(:load_path, ["#{dir}/en.yml"]) do
        I18n.backend = I18n::Backend::Simple.new
        assert_equal "Loaded", translate(:greeting)

        I18n.backend.reload!
        assert_equal "Loaded", translate(:greeting)
      end
    end
  end

  def test_uses_other_backends
    use I18n::Backend::Chain.new(I18n::Backend::Simple.new, I18n::Backend::Simple.new)
    assert_equal "Hi", translate(:greeting)

    use Class.new(I18n::Backend::Simple) { def lookup(*) = "looked up" }.new
    assert_equal "looked up", translate(:greeting)
  end

  def test_uses_replaced_methods_of_the_backend
    assert_equal "1 thing", translate(:nested, count: 1)

    I18n.backend.define_singleton_method(:pluralize) { |*| "pluralized" }
    assert_equal "pluralized", translate(:nested, count: 1)

    I18n.backend.define_singleton_method(:interpolate) { |*| "interpolated" }
    assert_equal "interpolated", translate(:named, name: "Bob")

    I18n.backend.define_singleton_method(:lookup) { |*| "looked up" }
    assert_equal "looked up", translate(:greeting)
  end

  def test_uses_replaced_methods_of_i18n
    assert_equal "Hi", translate(:greeting)

    I18n.stub(:translate, "replaced") { assert_equal "replaced", translate(:greeting) }
    I18n.stub(:t, "replaced") { assert_equal "replaced", ActiveSupport::DirectTranslations.t(:greeting) }
    assert_equal "Hi", translate(:greeting)
    assert_equal "Hi", ActiveSupport::DirectTranslations.t(:greeting)
  end

  def test_uses_methods_that_were_replaced_before_it_was_loaded
    [
      "I18n::Backend::Simple.prepend(Module.new { def lookup(...) = super && 'replaced' })",
      "I18n::Backend::Simple.include(Module.new { def translate(...) = super && 'replaced' }, I18n::Backend::Fallbacks)",
    ].each do |replacement|
      script = <<~RUBY
        require "i18n"
        #{replacement}
        require "active_support"
        require "active_support/direct_translations"
        I18n.available_locales = [:en]
        I18n.backend.store_translations(:en, greeting: "Hi")
        I18n.backend.eager_load!
        2.times { print ActiveSupport::DirectTranslations.translate(:greeting) }
      RUBY

      load_paths = $LOAD_PATH.flat_map { |path| ["-I", path.to_s] }
      assert_equal "replacedreplaced", IO.popen([RbConfig.ruby, *load_paths, "-e", script], &:read), replacement
    end
  end

  def test_uses_other_interpolation_patterns
    I18n.backend.store_translations(:en, braces: "Hi {{name}}")
    patterns = I18n.config.interpolation_patterns
    I18n.config.interpolation_patterns = [/\{\{(\w+)\}\}/]

    assert_equal "Hi Bob", translate(:braces, name: "Bob")
    assert_equal "Hi %{name}", translate(:named, name: "Bob")
  ensure
    I18n.config.interpolation_patterns = patterns
  end

  def test_uses_another_separator
    I18n.default_separator = "|"
    assert_equal "%{count} thing", translate("nested|one")
    assert_equal "default", translate("nested.one", default: "default")

    I18n.default_separator = "."
    assert_equal "%{count} thing", translate("nested.one")
  ensure
    I18n.default_separator = "."
  end

  def test_uses_another_locale
    I18n.backend.store_translations(:de, greeting: "Hallo")
    I18n.with_locale(:de) { assert_equal "Hallo", translate(:greeting) }
    I18n.with_locale(false) { assert_raises(I18n::Disabled) { translate(:greeting) } }
  end

  def test_localizes_like_i18n
    formats = { default: "%a %A %b %B %^a %^B %-d %Y", clock: "%H:%M %p %P", upcase_period: "at %^p", percent: "%%a", computed: -> (*) { "%Y" }, link: :default, named: "%{name}" }
    names = { abbr_day_names: %w(Su Mo Tu We Th Fr Sa), day_names: [], abbr_month_names: [nil, "ja"], month_names: [nil, "january", "february"] }
    I18n.backend.store_translations(:en, date: { formats: formats, **names }, time: { formats: formats.merge(default: "%B %H"), am: "am", pm: "pm" })

    [Date.new(2024, 1, 2), Time.utc(2024, 2, 3, 14), DateTime.new(2024, 1, 7), Time.utc(2024, 1, 2).in_time_zone("Berlin"), nil, "2024-01-01", 5].each do |object|
      [{}, { format: nil }, { format: "%b %d" }, { format: :missing }, { default: "x" }, { format: :default, locale: :de }, { format: :named, name: "%Y" },
       *formats.keys.map { |format| { format: format } }].each do |options|
        assert_equal(outcome { I18n.localize(object, **options) }, outcome { ActiveSupport::DirectTranslations.localize(object, **options) }, [object, options].inspect)
      end
    end
  end

  def test_uses_a_replaced_localize
    I18n.stub(:localize, "replaced") { assert_equal "replaced", ActiveSupport::DirectTranslations.localize(Date.new(2024, 1, 2)) }
  end

  # I18n.config can't be read in other Ractors yet, unless it's one like this.
  class RactorConfig < I18n::Config
    module Backend
      def self.translate(_locale, key, _options) = "#{key} from I18n"
      def self.localize(_locale, object, _format, _options) = "#{object} from I18n"
    end

    def locale = :en
    def backend = Backend
    def enforce_available_locales = false
  end

  def test_leaves_other_ractors_to_i18n
    config = I18n.config

    assert_equal ["greeting from I18n", "greeting from I18n", "2024-01-02 from I18n"], on_ractor {
      I18n.config = RactorConfig.new
      [ActiveSupport::DirectTranslations.translate(:greeting), ActiveSupport::DirectTranslations.t(:greeting),
        ActiveSupport::DirectTranslations.localize(Date.new(2024, 1, 2))]
    }
  ensure
    I18n.config = config
  end

  private
    def use(backend, **translations)
      I18n.backend = backend
      backend.store_translations(:en, TRANSLATIONS.merge(translations))
      backend.store_translations(:de, german: "Hallo")
      backend.eager_load!
    end

    def translate(...)
      ActiveSupport::DirectTranslations.translate(...)
    end

    def assert_same_translation(key, **options)
      expected = outcome { I18n.translate(key, **options) }
      actual = outcome { translate(key, **options) }
      expected.nil? ? assert_nil(actual, [key, options].inspect) : assert_equal(expected, actual, [key, options].inspect)
    end

    # Returns the result of the block, or a description of what it raises or throws.
    def outcome
      thrown = true
      result = catch(:exception) { yield.tap { thrown = false } }
      thrown ? [:thrown, result.class, result.message] : result
    rescue => error
      [error.class, error.message]
    end
end
