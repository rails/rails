# frozen_string_literal: true

require "abstract_unit"
require "active_support/testing/ractors_assertions"

class HerbRactorTest < ActiveSupport::TestCase
  include ActiveSupport::Testing::Isolation
  include ActiveSupport::Testing::RactorsAssertions

  if RUBY_VERSION >= "4.0"
    def self.render(source)
      resolver = ActionView::FixtureResolver.new("test/_page.html.erb" => source)
      details = { locale: [:en], formats: [:html], variants: [], handlers: [:erb] }
      lookup_context = ActionView::LookupContext.new([resolver], details, ["test"])
      view = ActionView::Base.with_empty_template_cache.with_context(lookup_context)
      view.render(partial: "test/page")
    end

    setup do
      ActionView::Base.erb_implementation = :herb

      Mime.eager_load!
      ActionView::Template::Handlers::ERB.escape_ignore_list.freeze
      ActiveSupport::Ractors.unshareable_proc_action = :raise
      ActiveSupport::Notifications.send(:record_subscriptions)
      Ractor.make_shareable(ActiveSupport.event_reporter)
      I18n::Config.prepend(Module.new { def available_locales = [:en].freeze })
    end

    test "compiles a template inside a non-main Ractor" do
      assert_equal "<p>3</p>", on_ractor { HerbRactorTest.render("<p><%= 1 + 2 %></p>") }
    end

    test "compiles a template inside a non-main Ractor after compiling one on the main Ractor" do
      assert_equal "<p>3</p>", HerbRactorTest.render("<p><%= 1 + 2 %></p>")
      assert_equal "<p>3</p>", on_ractor { HerbRactorTest.render("<p><%= 1 + 2 %></p>") }
    end

    test "raises parse errors inside a non-main Ractor with the same message as on the main Ractor" do
      expected = assert_raises(ActionView::SyntaxErrorInTemplate) { HerbRactorTest.render("<div><% end %>") }

      in_ractor = on_ractor do
        HerbRactorTest.render("<div><% end %>")
      rescue ActionView::Template::Error => error
        [error.class, error.cause.message]
      end

      assert_equal [expected.class, expected.cause.message], in_ractor
    end

    test "keeps compiling templates inside a non-main Ractor after a parse error" do
      rendered = on_ractor do
        HerbRactorTest.render("<div><% end %>")
      rescue ActionView::Template::Error
        HerbRactorTest.render("<p><%= 1 + 2 %></p>")
      end

      assert_equal "<p>3</p>", rendered
    end

    test "raises parse errors inside a non-main Ractor when they can't be copied between Ractors" do
      # Like web-console, keep the binding of every exception raised on the main Ractor.
      trace = TracePoint.new(:raise) do |tp|
        tp.raised_exception.instance_variable_set(:@binding, tp.binding) if tp.raised_exception.is_a?(Herb::Engine::CompilationError)
      end
      trace.enable

      error_class = on_ractor do
        HerbRactorTest.render("<div><% end %>")
      rescue ActionView::Template::Error => error
        error.class
      end

      assert_equal ActionView::SyntaxErrorInTemplate, error_class
    ensure
      trace&.disable
    end
  end
end
