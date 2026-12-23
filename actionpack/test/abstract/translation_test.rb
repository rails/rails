# frozen_string_literal: true

require "abstract_unit"

module AbstractController
  module Testing
    class TranslationController < AbstractController::Base
      include AbstractController::Translation
    end

    class TranslationControllerTest < ActiveSupport::TestCase
      def setup
        @controller = TranslationController.new
        I18n.backend.store_translations(:en,
          one: {
            two: "bar",
          },
          abstract_controller: {
            testing: {
              translation: {
                index: {
                  foo: "bar",
                  hello: "<a>Hello World</a>",
                  hello_html: "<a>Hello World</a>",
                  interpolated_html: "<a>Hello %{word}</a>",
                  nested: { html: "<a>nested</a>" }
                },
                no_action: "no_action_tr",
              },
            },
          })
      end

      def test_action_controller_base_responds_to_translate
        assert_respond_to @controller, :translate
      end

      def test_action_controller_base_responds_to_t
        assert_respond_to @controller, :t
      end

      def test_action_controller_base_responds_to_localize
        assert_respond_to @controller, :localize
      end

      def test_action_controller_base_responds_to_l
        assert_respond_to @controller, :l
      end

      def test_raises_missing_translation_message_with_raise_option
        assert_raise(I18n::MissingTranslationData) do
          @controller.t(:"translations.missing", raise: true)
        end
      end

      def test_lazy_lookup
        @controller.stub :action_name, :index do
          assert_equal "bar", @controller.t(".foo")
        end
      end

      def test_nil_key_lookup
        default = "foo"
        assert_equal default, @controller.t(nil, default: default)
      end

      def test_lazy_lookup_with_symbol
        @controller.stub :action_name, :index do
          assert_equal "bar", @controller.t(:'.foo')
        end
      end

      def test_lazy_lookup_fallback
        @controller.stub :action_name, :index do
          assert_equal "no_action_tr", @controller.t(:'.no_action')
        end
      end

      def test_lazy_scope_lookup
        @controller.stub :action_name, :index do
          assert_equal "<a>nested</a>", @controller.t("html", scope: ".nested")
        end
      end

      def test_lazy_scope_lookup_with_symbol
        @controller.stub :action_name, :index do
          assert_equal "<a>nested</a>", @controller.t("html", scope: :".nested")
        end
      end

      def test_relative_key_takes_precedence_over_relative_scope
        @controller.stub :action_name, :index do
          matcher_called = false
          matcher = ->(key, options) do
            matcher_called = true
            assert_equal "abstract_controller.testing.translation.index.bar", key
            assert_equal ".foo", options[:scope]
          end

          I18n.stub(:translate, matcher) do
            @controller.t(".bar", scope: ".foo")
          end

          assert matcher_called
        end
      end

      def test_absolute_scope_lookup_is_unaffected
        @controller.stub :action_name, :index do
          assert_equal "bar", @controller.t("two", scope: "one")
        end
      end

      def test_default_translation
        @controller.stub :action_name, :index do
          assert_equal "bar", @controller.t("one.two")
          assert_equal "baz", @controller.t(".twoz", default: ["baz", :twoz])
        end
      end

      def test_default_translation_as_unsafe_html
        @controller.stub :action_name, :index do
          translation = @controller.t(".twoz", default: ["<tag>"])
          assert_equal "<tag>", translation
          assert_false translation.html_safe?
        end
      end

      def test_default_translation_as_safe_html
        @controller.stub :action_name, :index do
          translation = @controller.t(".twoz_html", default: ["<tag>"])
          assert_equal "&lt;tag&gt;", translation
          assert_true translation.html_safe?
        end
      end

      def test_proc_default_translation_as_unsafe_html
        translation = @controller.t("missing", default: proc { "<tag>" })
        assert_equal "<tag>", translation
        assert_false translation.html_safe?
      end

      def test_proc_default_translation_as_safe_html
        [
          proc { "<tag>" },
          ->(_object, **) { "<tag>" },
          [:also_missing, proc { "<tag>" }],
        ].each do |default|
          translation = @controller.t("missing_html", default: default)
          assert_equal "&lt;tag&gt;", translation
          assert_true translation.html_safe?
        end
      end

      def test_proc_default_translation_does_not_escape_safe_html
        translation = @controller.t("missing_html", default: proc { "<b>bold</b>".html_safe })
        assert_equal "<b>bold</b>", translation
        assert_true translation.html_safe?
      end

      def test_proc_default_translation_returning_a_key_as_safe_html
        @controller.stub :action_name, :index do
          translation = @controller.t("missing_html", default: proc { :"abstract_controller.testing.translation.index.hello_html" })
          assert_equal "<a>Hello World</a>", translation
          assert_true translation.html_safe?
        end
      end

      def test_proc_default_translation_with_interpolation_as_safe_html
        translation = @controller.t("missing_html", word: "<World>", default: ->(_object, **options) { "<b>#{options[:word]}</b> %{word}" })
        assert_equal "&lt;b&gt;&lt;World&gt;&lt;/b&gt; &lt;World&gt;", translation
        assert_true translation.html_safe?
      end

      def test_proc_default_translation_returning_an_array_as_safe_html
        translation = @controller.t("missing_html", default: proc { ["<one>", "<two>"] })
        assert_equal ["&lt;one&gt;", "&lt;two&gt;"], translation
        assert translation.all?(&:html_safe?)
      end

      def test_enumerable_default_translation_as_safe_html
        [Set["<tag>"], [Set["<tag>"]], [["<tag>"]], proc { Set["<tag>"] }].each do |default|
          # I18n::Backend::Fallbacks unwraps nested defaults.
          translation = Array(@controller.t("missing_html", default: default))
          assert_equal ["&lt;tag&gt;"], translation
          assert translation.all?(&:html_safe?)
        end
      end

      def test_proc_default_translation_using_the_object_as_safe_html
        translation = @controller.t("missing_html", object: "<tag>", default: ->(object, **) { object })
        assert_equal "&lt;tag&gt;", translation
        assert_true translation.html_safe?
      end

      def test_missing_default_translation_key_as_safe_html
        translation = @controller.t("missing_html", default: :also_missing)
        assert_includes translation, "en.missing_html"
        assert_includes translation, "en.also_missing"
      end

      def test_proc_default_translation_does_not_escape_entities_twice
        translation = @controller.t("missing_html", default: proc { "<tag> &amp; &" })
        assert_equal "&lt;tag&gt; &amp; &amp;", translation
        assert_true translation.html_safe?
      end

      def test_pluralized_default_translation_as_safe_html
        default = { one: "<one>", other: "<other>" }

        [default, [default], proc { default }].each do |value|
          { 1 => "&lt;one&gt;", 2 => "&lt;other&gt;" }.each do |count, expected|
            translation = @controller.t("missing_html", count: count, default: value)
            assert_equal expected, translation
            assert_true translation.html_safe?
          end
        end
      end

      def test_pluralized_default_translation_with_relative_key_as_safe_html
        @controller.stub :action_name, :index do
          translation = @controller.t(".missing_html", count: 1, default: { one: "<one>", other: "<other>" })
          assert_equal "&lt;one&gt;", translation
          assert_true translation.html_safe?
        end
      end

      def test_default_translation_with_raise_as_unsafe_html
        @controller.stub :action_name, :index do
          translation = @controller.t(".twoz", raise: true, default: ["<tag>"])
          assert_equal "<tag>", translation
          assert_false translation.html_safe?
        end
      end

      def test_default_translation_with_raise_as_safe_html
        @controller.stub :action_name, :index do
          translation = @controller.t(".twoz_html", raise: true, default: ["<tag>"])
          assert_equal "&lt;tag&gt;", translation
          assert_true translation.html_safe?
        end
      end

      def test_localize
        time, expected = Time.gm(2000), "Sat, 01 Jan 2000 00:00:00 +0000"
        I18n.stub :localize, expected do
          assert_equal expected, @controller.l(time)
        end
      end

      def test_translate_does_not_mark_plain_text_as_safe_html
        @controller.stub :action_name, :index do
          translation = @controller.t(".hello")
          assert_equal "<a>Hello World</a>", translation
          assert_false translation.html_safe?
        end
      end

      def test_translate_marks_translations_with_a_html_suffix_as_safe_html
        @controller.stub :action_name, :index do
          translation = @controller.t(".hello_html")
          assert_equal "<a>Hello World</a>", translation
          assert_true translation.html_safe?
        end
      end

      def test_translate_marks_translation_with_nested_html_key
        @controller.stub :action_name, :index do
          translation = @controller.t(".nested.html")
          assert_equal "<a>nested</a>", translation
          assert_true translation.html_safe?
        end
      end

      def test_translate_escapes_interpolations_in_translations_with_a_html_suffix
        word_struct = Struct.new(:to_s)
        @controller.stub :action_name, :index do
          translation = @controller.t(".interpolated_html", word: "<World>")
          assert_equal "<a>Hello &lt;World&gt;</a>", translation
          assert_true translation.html_safe?

          translation = @controller.t(".interpolated_html", word: word_struct.new("<World>"))
          assert_equal "<a>Hello &lt;World&gt;</a>", translation
          assert_true translation.html_safe?
        end
      end

      def test_translate_marks_translation_with_missing_html_key_as_safe_html
        @controller.stub :action_name, :index do
          translation = @controller.t("<tag>.html")
          assert_false translation.html_safe?
          assert_equal "Translation missing: en.<tag>.html", translation
        end
      end
      def test_translate_marks_translation_with_missing_nested_html_key_as_safe_html
        @controller.stub :action_name, :index do
          translation = @controller.t(".<tag>.html")
          assert_false translation.html_safe?
          assert_equal(<<~MSG.strip, translation)
            Translation missing. Options considered were:
            - en.abstract_controller.testing.translation.index.<tag>.html
            - en.abstract_controller.testing.translation.<tag>.html
          MSG
        end
      end
    end
  end
end
