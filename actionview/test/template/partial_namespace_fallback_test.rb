# frozen_string_literal: true

require "abstract_unit"
require "controller/fake_models"

class PartialNamespaceFallbackTest < ActiveSupport::TestCase
  test "prefers the partial within the controller's namespace" do
    assert_equal "admin", render(Customer.new, from: "admin/customers", templates: {
      "admin/customers/_customer.html.erb" => "admin",
      "customers/_customer.html.erb" => "root"
    })
  end

  test "falls back to the object's own partial" do
    assert_equal "David", render(Customer.new("David"), from: "admin/customers", templates: {
      "customers/_customer.html.erb" => "<%= customer.name %>"
    })
  end

  test "falls back to the innermost enclosing namespace" do
    assert_equal "admin", render(Customer.new, from: "admin/reports/customers", templates: {
      "admin/customers/_customer.html.erb" => "admin",
      "reports/customers/_customer.html.erb" => "reports",
      "customers/_customer.html.erb" => "root"
    })
  end

  test "falls back for each object in a collection" do
    assert_equal "David, admin post", render([Customer.new("David"), Blog::Post.new], from: "admin/customers", templates: {
      "customers/_customer.html.erb" => "<%= customer.name %>, ",
      "admin/blog/posts/_post.html.erb" => "admin post"
    })
  end

  test "does not drop the object's own namespace" do
    assert_raises ActionView::MissingTemplate, match: "Missing partial admin/blog/posts/_post" do
      render Blog::Post.new, from: "admin/posts", templates: { "posts/_post.html.erb" => "another model" }
    end
  end

  test "does not fall back when the namespaced partial is missing the requested format" do
    assert_raises ActionView::MissingTemplate, match: "Missing partial admin/customers/_customer" do
      render Customer.new, from: "admin/customers", formats: [:json], templates: {
        "admin/customers/_customer.html.erb" => "html",
        "customers/_customer.json.erb" => "json"
      }
    end
  end

  test "does not fall back when the namespaced partial is available in the requested locale" do
    assert_equal "admin", render(Customer.new, from: "admin/customers", locale: [:da], templates: {
      "admin/customers/_customer.da.html.erb" => "admin",
      "customers/_customer.html.erb" => "root"
    })
  end

  test "does not fall back when prefix_partial_path_with_controller_namespace is false" do
    ActionView::Base.with(prefix_partial_path_with_controller_namespace: false) do
      assert_raises ActionView::MissingTemplate, match: "Missing partial blog/posts/_post" do
        render Blog::Post.new, from: "admin/posts", templates: { "admin/blog/posts/_post.html.erb" => "admin" }
      end
    end
  end

  test "does not share fragments cached by a fallback partial between namespaces" do
    templates = {
      "customers/_customer.html.erb" => "<% cache 'posts' do %><%= render Blog::Post.new %><% end %>",
      "admin/blog/posts/_post.html.erb" => "admin",
      "blog/posts/_post.html.erb" => "root"
    }

    [Customer.new, [Customer.new], [Customer.new, Blog::Post.new]].each do |renderable|
      cache_store = ActiveSupport::Cache::MemoryStore.new

      assert_match(/\Aadmin/, render(renderable, from: "admin/customers", templates:, cache_store:))
      assert_match(/\Aroot/, render(renderable, from: "customers", templates:, cache_store:))
    end
  end

  test "does not share cached collections of a fallback partial between namespaces" do
    templates = {
      "customers/_customer.html.erb" => "<%= render Blog::Post.new %>",
      "admin/blog/posts/_post.html.erb" => "admin",
      "blog/posts/_post.html.erb" => "root"
    }

    ActionView::PartialRenderer.with(collection_cache: ActiveSupport::Cache::MemoryStore.new) do
      assert_equal "admin", render([Customer.new("David", 1)], from: "admin/customers", cached: true, templates:)
      assert_equal "root", render([Customer.new("David", 1)], from: "customers", cached: true, templates:)
    end
  end

  private
    def render(renderable, from:, templates:, cache_store: :memory_store, **options)
      controller = ActionController::Base.new
      controller.perform_caching = true
      controller.cache_store = cache_store
      lookup_context = ActionView::LookupContext.new([ActionView::FixtureResolver.new(templates)], {}, [from])

      controller.view_context_class.with_empty_template_cache.new(lookup_context, {}, controller).render(partial: renderable, **options)
    end
end
